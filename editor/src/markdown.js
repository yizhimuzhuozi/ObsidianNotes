import MarkdownIt from 'markdown-it'

/**
 * 为 markdown-it 增加 TipTap TaskList/TaskItem 解析支持，
 * 精确识别 `- [ ] ` / `- [x] ` / `- [X] ` 及其嵌套子任务。
 */
function taskListPlugin(md) {
  md.core.ruler.after('inline', 'tiptap-task-lists', (state) => {
    const tokens = state.tokens
    const listStack = []

    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i]
      if (token.type === 'bullet_list_open') {
        listStack.push({ openIdx: i, hasTask: false })
      } else if (token.type === 'bullet_list_close') {
        const listInfo = listStack.pop()
        if (listInfo && listInfo.hasTask) {
          tokens[listInfo.openIdx].attrSet('data-type', 'taskList')
        }
      } else if (token.type === 'list_item_open' && listStack.length > 0) {
        if (
          i + 2 < tokens.length &&
          tokens[i + 1].type === 'paragraph_open' &&
          tokens[i + 2].type === 'inline'
        ) {
          const inlineToken = tokens[i + 2]
          const match = inlineToken.content.match(/^\[([ xX])\](?:\s+(.*)|$)/)
          if (match) {
            const checked = match[1].toLowerCase() === 'x'
            token.attrSet('data-type', 'taskItem')
            token.attrSet('data-checked', checked ? 'true' : 'false')
            listStack[listStack.length - 1].hasTask = true
            tokens[i + 1].hidden = false
            for (let j = i + 3; j < tokens.length; j++) {
              if (tokens[j].type === 'paragraph_close') {
                tokens[j].hidden = false
                break
              }
            }

            const prefixLen = inlineToken.content.startsWith(`[${match[1]}] `) ? 4 : 3
            inlineToken.content = inlineToken.content.slice(prefixLen)
            if (inlineToken.children && inlineToken.children.length > 0) {
              let remaining = prefixLen
              for (const child of inlineToken.children) {
                if (remaining <= 0) break
                if (child.type === 'text') {
                  if (child.content.length >= remaining) {
                    child.content = child.content.slice(remaining)
                    remaining = 0
                  } else {
                    remaining -= child.content.length
                    child.content = ''
                  }
                }
              }
            }
          }
        }
      }
    }
  })
}

function escapeHtmlAttr(str) {
  return String(str || '')
    .replace(/&/g, '&amp;')
    .replace(/"/g, '&quot;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
}

/**
 * 解析标准 Markdown 扩展链接语法（100% 兼容 Obsidian 原生渲染）：
 * - 行内提及：[网页标题](https://... "mention") -> <span data-type="link-mention" ...>
 * - 独立书签：[网页标题](https://... "bookmark") -> <div data-type="link-bookmark" ...>
 */
function richLinksPlugin(md) {
  md.core.ruler.after('tiptap-task-lists', 'obsidian-rich-links', (state) => {
    const tokens = state.tokens
    for (let i = 0; i < tokens.length; i++) {
      // 1. 检测独占一段的 `[标题](url "bookmark")` 升级为块级书签卡片
      if (
        tokens[i].type === 'paragraph_open' &&
        i + 2 < tokens.length &&
        tokens[i + 1].type === 'inline' &&
        tokens[i + 2].type === 'paragraph_close'
      ) {
        const children = tokens[i + 1].children || []
        const meaningful = children.filter((c) => !(c.type === 'text' && !c.content.trim()))
        if (
          meaningful.length >= 2 &&
          meaningful[0].type === 'link_open' &&
          meaningful[meaningful.length - 1].type === 'link_close'
        ) {
          const titleAttr = (meaningful[0].attrGet('title') || '').trim().toLowerCase()
          const href = meaningful[0].attrGet('href') || ''
          if (titleAttr === 'bookmark' && href) {
            const label = meaningful
              .slice(1, -1)
              .map((c) => c.content || '')
              .join('')
              .trim()
            const htmlToken = new state.Token('html_block', '', 0)
            htmlToken.content = `<div data-type="link-bookmark" data-url="${escapeHtmlAttr(href)}" data-title="${escapeHtmlAttr(label)}"></div>\n`
            tokens.splice(i, 3, htmlToken)
            continue
          }
        }
      }

      // 2. 检测任意行内的 `[标题](url "mention")` 升级为行内提及节点
      if (tokens[i].type === 'inline' && Array.isArray(tokens[i].children)) {
        const children = tokens[i].children
        const nextChildren = []
        for (let j = 0; j < children.length; j++) {
          const tok = children[j]
          if (tok.type === 'link_open') {
            const titleAttr = (tok.attrGet('title') || '').trim().toLowerCase()
            const href = tok.attrGet('href') || ''
            if (titleAttr === 'mention' && href) {
              let closeIdx = j + 1
              let label = ''
              while (closeIdx < children.length && children[closeIdx].type !== 'link_close') {
                label += children[closeIdx].content || ''
                closeIdx += 1
              }
              if (closeIdx < children.length && children[closeIdx].type === 'link_close') {
                const mentionToken = new state.Token('html_inline', '', 0)
                mentionToken.content = `<span data-type="link-mention" data-url="${escapeHtmlAttr(href)}" data-title="${escapeHtmlAttr(label.trim())}"></span>`
                nextChildren.push(mentionToken)
                j = closeIdx
                continue
              }
            }
          }
          nextChildren.push(tok)
        }
        tokens[i].children = nextChildren
      }
    }
  })
}

const mdParser = new MarkdownIt({
  html: false,
  breaks: true,
  linkify: true,
})
  .use(taskListPlugin)
  .use(richLinksPlugin)

// 自定义图片渲染：支持 Obsidian 宽度语法 `![alt|280](src)` -> `<img src="..." data-width="280px">`
const defaultImageRenderer = mdParser.renderer.rules.image
mdParser.renderer.rules.image = (tokens, idx, options, env, self) => {
  const token = tokens[idx]
  const alt = token.content || ''
  const widthMatch = alt.match(/^(.*?)\|(\d+)$/)
  if (widthMatch) {
    token.attrSet('data-width', `${widthMatch[2]}px`)
    token.content = widthMatch[1]
    if (token.children) {
      token.children.forEach((c) => {
        if (c.type === 'text') c.content = widthMatch[1]
      })
    }
  }
  return defaultImageRenderer ? defaultImageRenderer(tokens, idx, options, env, self) : self.renderToken(tokens, idx, options)
}

export function markdownToHtml(markdown) {
  if (!markdown || !markdown.trim()) {
    return '<p></p>'
  }
  // 将 Obsidian Wiki 图片语法 `![[path.png]]` 或 `![[path.png|300]]` 转为标准 Markdown 图片语法供解析
  const normalized = markdown.replace(/!\[\[([^\]|]+?)(?:\|(\d+))?\]\]/g, (_m, path, width) => {
    const cleanPath = path.trim()
    const alt = width ? `|${width}` : ''
    return `![${alt}](${cleanPath})`
  })
  return mdParser.render(normalized)
}

/**
 * 将 ProseMirror 文档树序列化回干净的 Obsidian 兼容 Markdown。
 */
export function docToMarkdown(doc) {
  const blocks = []
  doc.forEach((node) => {
    blocks.push(serializeBlock(node, 0))
  })
  return blocks.join('\n\n').replace(/\n{3,}/g, '\n\n')
}

function escapeLinkLabel(text) {
  return String(text || '').replace(/\[/g, '\\[').replace(/\]/g, '\\]')
}

function serializeImage(node) {
  const rawAlt = (node.attrs.alt || '').replace(/\|\d+$/, '')
  const src = node.attrs.src || ''
  const widthMatch = String(node.attrs.width || '').match(/^(\d+)/)
  const altWithWidth = widthMatch ? `${rawAlt}|${widthMatch[1]}` : rawAlt
  return `![${altWithWidth}](${src})`
}

function serializeInline(node) {
  let out = ''
  node.forEach((child) => {
    if (child.isText) {
      let text = child.text || ''
      const marks = child.marks || []
      const hasCode = marks.some((m) => m.type.name === 'code')

      if (hasCode) {
        const tick = text.includes('`') ? '``' : '`'
        text = `${tick}${text}${tick}`
      } else {
        const linkMark = marks.find((m) => m.type.name === 'link')
        for (const mark of marks) {
          switch (mark.type.name) {
            case 'bold':
              text = `**${text}**`
              break
            case 'italic':
              text = `*${text}*`
              break
            case 'strike':
              text = `~~${text}~~`
              break
            case 'underline':
              text = `<u>${text}</u>`
              break
          }
        }
        if (linkMark) {
          const href = linkMark.attrs.href || ''
          // 若展示文本与裸链接一致，保持最干净的裸链接形式
          if (text.trim() === href.trim()) {
            text = href
          } else {
            text = `[${text}](${href})`
          }
        }
      }
      out += text
    } else if (child.type.name === 'hardBreak') {
      out += '\n'
    } else if (child.type.name === 'image') {
      out += serializeImage(child)
    } else if (child.type.name === 'linkMention') {
      const url = child.attrs.url || ''
      const label = escapeLinkLabel(child.attrs.title || url)
      out += `[${label}](${url} "mention")`
    }
  })
  return out
}

function serializeBlock(node, indent) {
  switch (node.type.name) {
    case 'heading': {
      const level = node.attrs.level || 1
      return `${'#'.repeat(level)} ${serializeInline(node)}`
    }
    case 'paragraph': {
      return serializeInline(node)
    }
    case 'linkBookmark': {
      const url = node.attrs.url || ''
      const label = escapeLinkLabel(node.attrs.title || url)
      return `[${label}](${url} "bookmark")`
    }
    case 'blockquote': {
      const inner = []
      node.forEach((child) => inner.push(serializeBlock(child, 0)))
      return inner
        .join('\n\n')
        .split('\n')
        .map((line) => (line ? `> ${line}` : '>'))
        .join('\n')
    }
    case 'codeBlock': {
      const lang = node.attrs.language || ''
      const code = node.textContent || ''
      return `\`\`\`${lang}\n${code}\n\`\`\``
    }
    case 'horizontalRule': {
      return '---'
    }
    case 'image': {
      return serializeImage(node)
    }
    case 'taskList': {
      const lines = []
      node.forEach((item) => {
        lines.push(serializeListItem(item, indent, item.attrs.checked ? '- [x] ' : '- [ ] '))
      })
      return lines.join('\n')
    }
    case 'bulletList': {
      const lines = []
      node.forEach((item) => {
        lines.push(serializeListItem(item, indent, '- '))
      })
      return lines.join('\n')
    }
    case 'orderedList': {
      const lines = []
      let num = node.attrs.start || 1
      node.forEach((item) => {
        lines.push(serializeListItem(item, indent, `${num}. `))
        num += 1
      })
      return lines.join('\n')
    }
    default:
      return serializeInline(node)
  }
}

function serializeListItem(item, indent, marker) {
  const pad = '  '.repeat(indent)
  const parts = []
  let firstLine = true

  item.forEach((child) => {
    if (child.type.name === 'paragraph') {
      const text = serializeInline(child)
      if (firstLine) {
        parts.push(`${pad}${marker}${text}`)
        firstLine = false
      } else {
        parts.push(`${pad}  ${text}`)
      }
    } else if (
      child.type.name === 'taskList' ||
      child.type.name === 'bulletList' ||
      child.type.name === 'orderedList'
    ) {
      if (firstLine) {
        parts.push(`${pad}${marker}`.trimEnd())
        firstLine = false
      }
      parts.push(serializeBlock(child, indent + 1))
    } else {
      const blockText = serializeBlock(child, indent + 1)
      if (firstLine) {
        parts.push(`${pad}${marker}${blockText}`)
        firstLine = false
      } else if (child.type.name === 'linkBookmark') {
        // 列表项内的书签卡片需与上方文字隔一个空行，保证重新解析时稳定还原为独立块级书签
        parts.push('')
        parts.push(`${pad}  ${blockText}`)
      } else {
        parts.push(`${pad}  ${blockText}`)
      }
    }
  })

  if (firstLine) {
    parts.push(`${pad}${marker}`.trimEnd())
  }
  return parts.join('\n')
}
