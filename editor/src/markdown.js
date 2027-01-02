import MarkdownIt from 'markdown-it'

/**
 * 为 markdown-it 增加 TipTap TaskList/TaskItem 解析支持，
 * 精确识别 `- [ ] ` / `- [x] ` / `- [X] ` 及其嵌套子任务。
 */
function taskListPlugin(md) {
  md.core.ruler.after('inline', 'tiptap-task-lists', (state) => {
    const tokens = state.tokens
    const listStack = []

    // 1. 先标记哪些 list_item 是 taskItem，并记录每个 bullet_list 的混合情况
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i]
      if (token.type === 'bullet_list_open') {
        listStack.push({ openIdx: i, hasTask: false, hasNormal: false, items: [] })
      } else if (token.type === 'bullet_list_close') {
        const listInfo = listStack.pop()
        if (!listInfo) continue
        if (listInfo.hasTask && !listInfo.hasNormal) {
          tokens[listInfo.openIdx].attrSet('data-type', 'taskList')
        } else if (listInfo.hasTask && listInfo.hasNormal) {
          // 同一层级混排普通列表项与待办项：标记待拆分，避免 TipTap 把普通 li 错包进空 taskItem
          listInfo.closeIdx = i
          listInfo.needsSplit = true
          state.env.__mixedTaskLists = state.env.__mixedTaskLists || []
          state.env.__mixedTaskLists.push(listInfo)
        }
      } else if (token.type === 'list_item_open' && listStack.length > 0) {
        let isTask = false
        if (
          i + 2 < tokens.length &&
          tokens[i + 1].type === 'paragraph_open' &&
          tokens[i + 2].type === 'inline'
        ) {
          const inlineToken = tokens[i + 2]
          const match = inlineToken.content.match(/^\[([ xX\/!-])\](?:\s+(.*)|$)/)
          if (match) {
            isTask = true
            const rawFlag = match[1].toLowerCase()
            const statusMap = {
              ' ': 'todo',
              x: 'done',
              '/': 'in_progress',
              '!': 'urgent',
              '-': 'cancelled',
            }
            const status = statusMap[rawFlag] || 'todo'
            const checked = status === 'done'
            token.attrSet('data-type', 'taskItem')
            token.attrSet('data-checked', checked ? 'true' : 'false')
            token.attrSet('data-status', status)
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
        const currentList = listStack[listStack.length - 1]
        if (isTask) currentList.hasTask = true
        else currentList.hasNormal = true
        if (token.level === tokens[currentList.openIdx].level + 1) {
          currentList.items.push({ openIdx: i, isTask })
        }
      }
    }

    // 2. 按从后往前的顺序拆分混排的 bullet_list（避免下标偏移）
    const mixed = state.env.__mixedTaskLists
    if (!Array.isArray(mixed) || mixed.length === 0) return
    mixed.sort((a, b) => b.openIdx - a.openIdx)

    for (const info of mixed) {
      const openTok = tokens[info.openIdx]
      const closeTok = tokens[info.closeIdx]
      if (!openTok || !closeTok) continue

      const itemGroups = []
      let currentGroup = null
      for (let idx = 0; idx < info.items.length; idx++) {
        const item = info.items[idx]
        const nextItemStart = idx + 1 < info.items.length ? info.items[idx + 1].openIdx : info.closeIdx
        const slice = tokens.slice(item.openIdx, nextItemStart)
        if (!currentGroup || currentGroup.isTask !== item.isTask) {
          currentGroup = { isTask: item.isTask, tokens: [] }
          itemGroups.push(currentGroup)
        }
        currentGroup.tokens.push(...slice)
      }

      const replacement = []
      for (const group of itemGroups) {
        const newOpen = new state.Token('bullet_list_open', 'ul', 1)
        newOpen.level = openTok.level
        if (group.isTask) newOpen.attrSet('data-type', 'taskList')
        const newClose = new state.Token('bullet_list_close', 'ul', -1)
        newClose.level = closeTok.level
        replacement.push(newOpen, ...group.tokens, newClose)
      }
      tokens.splice(info.openIdx, info.closeIdx - info.openIdx + 1, ...replacement)
    }
    delete state.env.__mixedTaskLists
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

/**
 * 解析 Obsidian 原生双链语法 `[[目标]]` / `[[目标|别名]]` / `[[目标#标题]]`：
 * - 跳过图片嵌入 `![[...]]`、行内代码、普通链接内部，100% 兼容 Obsidian 原生写法
 */
function wikiLinksPlugin(md) {
  md.core.ruler.after('obsidian-rich-links', 'obsidian-wiki-links', (state) => {
    const tokens = state.tokens
    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== 'inline' || !Array.isArray(tokens[i].children)) continue
      const children = tokens[i].children
      const nextChildren = []
      let linkDepth = 0

      for (let j = 0; j < children.length; j++) {
        const tok = children[j]
        if (tok.type === 'link_open') {
          linkDepth += 1
          nextChildren.push(tok)
          continue
        }
        if (tok.type === 'link_close') {
          linkDepth = Math.max(0, linkDepth - 1)
          nextChildren.push(tok)
          continue
        }
        if (tok.type !== 'text' || linkDepth > 0 || !tok.content.includes('[[')) {
          nextChildren.push(tok)
          continue
        }

        const text = tok.content
        const regex = /(!)?\[\[([^\]\n]+)\]\]/g
        let lastIdx = 0
        let match
        let matchedAny = false

        while ((match = regex.exec(text)) !== null) {
          // 跳过图片语法 ![[...]]
          if (match[1] === '!') continue
          const rawInner = (match[2] || '').trim()
          if (!rawInner) continue

          matchedAny = true
          if (match.index > lastIdx) {
            const beforeTok = new state.Token('text', '', 0)
            beforeTok.content = text.slice(lastIdx, match.index)
            nextChildren.push(beforeTok)
          }

          const pipeIdx = rawInner.indexOf('|')
          let target = rawInner
          let alias = ''
          if (pipeIdx !== -1) {
            target = rawInner.slice(0, pipeIdx).replace(/\\$/, '').trim()
            alias = rawInner.slice(pipeIdx + 1).trim()
          }

          const wikiTok = new state.Token('html_inline', '', 0)
          wikiTok.content = `<span data-type="wiki-link" data-target="${escapeHtmlAttr(target)}" data-alias="${escapeHtmlAttr(alias)}"></span>`
          nextChildren.push(wikiTok)

          lastIdx = match.index + match[0].length
        }

        if (!matchedAny) {
          nextChildren.push(tok)
        } else if (lastIdx < text.length) {
          const tailTok = new state.Token('text', '', 0)
          tailTok.content = text.slice(lastIdx)
          nextChildren.push(tailTok)
        }
      }

      tokens[i].children = nextChildren
    }
  })
}

/**
 * 解析 Obsidian 原生划词注释语法 `==被注释文字==%% 注释内容 %%`（同时兼容旧版独立 `%% 注释 %%`）：
 * - 在 Obsidian Live Preview 中：`==文字==` 显示原生高亮，紧随其后的 `%% 注释 %%` 可直接查看和编辑
 * - 在 ObsidianNotes 中渲染为 Notion 风格蓝色划词高亮（span[data-comment]）
 */
function lineCommentsPlugin(md) {
  md.core.ruler.after('obsidian-wiki-links', 'obsidian-line-comments', (state) => {
    const tokens = state.tokens
    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== 'inline' || !Array.isArray(tokens[i].children)) continue
      const children = tokens[i].children
      const nextChildren = []
      let linkDepth = 0

      for (let j = 0; j < children.length; j++) {
        const tok = children[j]
        if (tok.type === 'link_open') {
          linkDepth += 1
          nextChildren.push(tok)
          continue
        }
        if (tok.type === 'link_close') {
          linkDepth = Math.max(0, linkDepth - 1)
          nextChildren.push(tok)
          continue
        }
        if (tok.type !== 'text' || linkDepth > 0 || !tok.content.includes('%%')) {
          nextChildren.push(tok)
          continue
        }

        const text = tok.content
        // 优先匹配划词注释 `==高亮文字==%% 注释 %%`
        const regex = /==([^=\n]+?)==[ \t]*%%([\s\S]+?)%%/g
        let lastIdx = 0
        let match
        let matchedAny = false

        while ((match = regex.exec(text)) !== null) {
          const targetText = match[1] || ''
          const commentBody = (match[2] || '').trim()
          if (!targetText || !commentBody) continue

          matchedAny = true
          if (match.index > lastIdx) {
            const beforeTok = new state.Token('text', '', 0)
            beforeTok.content = text.slice(lastIdx, match.index)
            nextChildren.push(beforeTok)
          }

          const openTok = new state.Token('html_inline', '', 0)
          openTok.content = `<span data-comment="${escapeHtmlAttr(commentBody)}">`
          const innerTok = new state.Token('text', '', 0)
          innerTok.content = targetText
          const closeTok = new state.Token('html_inline', '', 0)
          closeTok.content = `</span>`
          nextChildren.push(openTok, innerTok, closeTok)

          lastIdx = match.index + match[0].length
        }

        if (!matchedAny) {
          nextChildren.push(tok)
        } else if (lastIdx < text.length) {
          const tailTok = new state.Token('text', '', 0)
          tailTok.content = text.slice(lastIdx)
          nextChildren.push(tailTok)
        }
      }

      tokens[i].children = nextChildren
    }
  })
}

/**
 * 解析 Obsidian 原生行尾块 ID（` ^abc123`）：
 * - 从段落/标题末尾剥离并挂载到外层 `data-block-id` 属性上
 * - 编辑器内 100% 彻底隐藏，写回 Markdown 时无损恢复到行尾，保证与 Obsidian 完全互通
 */
function blockIdPlugin(md) {
  md.core.ruler.after('obsidian-line-comments', 'obsidian-block-id', (state) => {
    const tokens = state.tokens
    for (let i = 1; i < tokens.length; i++) {
      const tok = tokens[i]
      if (tok.type !== 'inline' || !Array.isArray(tok.children) || tok.children.length === 0) continue
      const openTok = tokens[i - 1]
      if (!openTok || (openTok.type !== 'paragraph_open' && openTok.type !== 'heading_open')) continue

      const children = tok.children
      let lastIdx = children.length - 1
      while (lastIdx >= 0 && children[lastIdx].type === 'text' && children[lastIdx].content === '') {
        lastIdx -= 1
      }
      if (lastIdx < 0) continue

      const tail = children[lastIdx]
      if (tail.type === 'text') {
        const match = tail.content.match(/(^|\s+)\^([A-Za-z0-9-]{4,})\s*$/)
        if (match) {
          const blockId = match[2]
          tail.content = tail.content.slice(0, tail.content.length - match[0].length)
          openTok.attrSet('data-block-id', blockId)
        }
      } else if (tail.type === 'link_close' && lastIdx >= 1 && children[lastIdx - 1].type === 'text') {
        // 兼容自愈旧版曾将 ^6位ID 误插到行尾超链接内部的情况（如 `[原文 ^213828](url)`）
        const innerText = children[lastIdx - 1]
        const match = innerText.content.match(/\s+\^([a-z0-9]{6})\s*$/)
        if (match) {
          innerText.content = innerText.content.slice(0, innerText.content.length - match[0].length)
          openTok.attrSet('data-block-id', match[1])
        }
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
  .use(wikiLinksPlugin)
  .use(lineCommentsPlugin)
  .use(blockIdPlugin)

// 自定义图片渲染：支持 Obsidian 宽度语法 `![alt|280](src)` 与扩展布局/自适应宽度 title（如 `"left w:58%"`）
const defaultImageRenderer = mdParser.renderer.rules.image
mdParser.renderer.rules.image = (tokens, idx, options, env, self) => {
  const token = tokens[idx]
  const alt = token.content || ''
  let pxWidth = null
  const widthMatch = alt.match(/^(.*?)\|(\d+)$/)
  if (widthMatch) {
    pxWidth = widthMatch[2]
    token.attrSet('data-px-width', pxWidth)
    token.content = widthMatch[1]
    if (token.children) {
      token.children.forEach((c) => {
        if (c.type === 'text') c.content = widthMatch[1]
      })
    }
  }

  let pctWidth = null
  let align = null
  const rawTitle = (token.attrGet('title') || '').trim()
  if (rawTitle) {
    const parts = rawTitle.split(/\s+/)
    const remaining = []
    for (const part of parts) {
      const lower = part.toLowerCase()
      if (!align && (lower === 'left' || lower === 'center' || lower === 'right' || lower === 'full')) {
        align = lower
        continue
      }
      const pctMatch = part.match(/^w:(\d+(?:\.\d+)?)%$/i)
      if (!pctWidth && pctMatch) {
        pctWidth = `${pctMatch[1]}%`
        continue
      }
      remaining.push(part)
    }
    if (remaining.length > 0) {
      token.attrSet('title', remaining.join(' '))
    } else if (token.attrs) {
      token.attrs = token.attrs.filter(([k]) => k !== 'title')
    }
  }

  if (align) {
    token.attrSet('data-align', align)
  }
  if (pctWidth) {
    token.attrSet('data-width', pctWidth)
  } else if (pxWidth && align !== 'full') {
    token.attrSet('data-width', `${pxWidth}px`)
  }
  return defaultImageRenderer ? defaultImageRenderer(tokens, idx, options, env, self) : self.renderToken(tokens, idx, options)
}

export function markdownToHtml(markdown) {
  if (!markdown || !markdown.trim()) {
    return '<p></p>'
  }
  // 1. 将 Obsidian Wiki 图片语法 `![[path.png]]` 或 `![[path.png|300]]` 转为标准 Markdown 图片语法（自动处理路径中的空格）
  let normalized = markdown.replace(/!\[\[([^\]|]+?)(?:\|(\d+))?\]\]/g, (_m, path, width) => {
    const cleanPath = path.trim().replace(/ /g, '%20')
    const alt = width ? `|${width}` : ''
    return `![${alt}](${cleanPath})`
  })
  // 2. 兼容标准 Markdown 中包含未编码空格的本地图片路径，如 `![](Attachments/CleanShot 2026.png)`
  normalized = normalized.replace(/!\[([^\]]*)\]\(([^)<>\n]+)\)/g, (full, alt, rawTarget) => {
    const trimmed = rawTarget.trim()
    if (!trimmed.includes(' ') || /^https?:\/\//i.test(trimmed) || /\s+["'][^"']*["']$/.test(trimmed)) {
      return full
    }
    return `![${alt}](${trimmed.replace(/ /g, '%20')})`
  })
  const html = mdParser.render(normalized)
  // 1. 剥离独占一段的图片外层 <p>...</p>，避免 ProseMirror 解析块级 Image 时在上方凭空生成幽灵空段落
  // 2. 清理列表项内紧贴图片的软换行 <br>，保证无空行缩进图片也能无损解析为列表子块
  return html
    .replace(/<p>\s*(<img\b[^>]*>)\s*<\/p>/g, '$1')
    .replace(/<br\s*\/?>\s*(?=<img\b)/g, '')
    .replace(/(<img\b[^>]*>)\s*<br\s*\/?>/g, '$1')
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
  const rawSrc = node.attrs.src || ''
  const src = rawSrc.includes(' ') ? rawSrc.replace(/ /g, '%20') : rawSrc
  const align = node.attrs.align || null
  const widthStr = String(node.attrs.width || '').trim()
  const pxAttr = node.attrs.pxWidth ? String(node.attrs.pxWidth).replace(/[^\d]/g, '') : ''

  let altPx = ''
  let pctToken = ''
  if (align !== 'full') {
    const pctMatch = widthStr.match(/^(\d+(?:\.\d+)?)%$/)
    if (pctMatch) {
      pctToken = `w:${pctMatch[1]}%`
      if (pxAttr) altPx = pxAttr
    } else {
      const pxMatch = widthStr.match(/^(\d+)/)
      if (pxMatch) altPx = pxMatch[1]
    }
  }

  const altWithWidth = altPx ? `${rawAlt}|${altPx}` : rawAlt
  const titleTokens = []
  if (align && (align === 'left' || align === 'center' || align === 'right' || align === 'full')) {
    titleTokens.push(align)
  }
  if (pctToken) {
    titleTokens.push(pctToken)
  }
  const cleanTitle = String(node.attrs.title || '').trim()
  if (cleanTitle) {
    titleTokens.push(cleanTitle.replace(/"/g, '\\"'))
  }
  if (titleTokens.length > 0) {
    return `![${altWithWidth}](${src} "${titleTokens.join(' ')}")`
  }
  return `![${altWithWidth}](${src})`
}

function serializeInline(node) {
  let out = ''
  const children = []
  node.forEach((child) => children.push(child))

  for (let i = 0; i < children.length; i++) {
    const child = children[i]
    if (child.isText) {
      // 若多个相邻文本节点带有同一个 commentMark（如划词内部包含粗体/斜体），合并包裹为同一个 `==...==%% 注释 %%`
      const commentMark = (child.marks || []).find((m) => m.type.name === 'commentMark' && m.attrs?.comment)
      if (commentMark) {
        const commentText = String(commentMark.attrs.comment || '')
          .replace(/%%/g, '% %')
          .replace(/\r?\n+/g, ' ')
          .trim()
        let groupText = serializeTextNodeWithoutComment(child)
        while (i + 1 < children.length && children[i + 1].isText) {
          const nextMark = (children[i + 1].marks || []).find((m) => m.type.name === 'commentMark')
          if (!nextMark || nextMark.attrs?.comment !== commentMark.attrs.comment) break
          i += 1
          groupText += serializeTextNodeWithoutComment(children[i])
        }
        if (commentText) {
          out += `==${groupText}==%% ${commentText} %%`
        } else {
          out += groupText
        }
      } else {
        out += serializeTextNodeWithoutComment(child)
      }
    } else if (child.type.name === 'hardBreak') {
      out += '\n'
    } else if (child.type.name === 'image') {
      out += serializeImage(child)
    } else if (child.type.name === 'linkMention') {
      const url = child.attrs.url || ''
      const label = escapeLinkLabel(child.attrs.title || url)
      out += `[${label}](${url} "mention")`
    } else if (child.type.name === 'wikiLink') {
      const target = (child.attrs.target || '').trim()
      const alias = (child.attrs.alias || '').trim()
      if (target) {
        out += alias ? `[[${target}|${alias}]]` : `[[${target}]]`
      }
    }
  }
  return out
}

function serializeTextNodeWithoutComment(child) {
  let text = child.text || ''
  const marks = (child.marks || []).filter((m) => m.type.name !== 'commentMark')
  const hasCode = marks.some((m) => m.type.name === 'code')

  if (hasCode) {
    const tick = text.includes('`') ? '``' : '`'
    return `${tick}${text}${tick}`
  }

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
    if (text.trim() === href.trim()) {
      text = href
    } else {
      text = `[${text}](${href})`
    }
  }
  return text
}

function serializeTextBlockWithId(node) {
  const text = serializeInline(node)
  const bid = String(node.attrs?.blockId || '').trim()
  if (!bid || !text.trim()) return text
  // 若正文中已含相同 ^id，避免重复拼接
  if (new RegExp(`(?:^|\\s)\\^${bid.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`, 'i').test(text)) {
    return text
  }
  return `${text} ^${bid}`
}

function serializeBlock(node, indent) {
  const indentStr = typeof indent === 'string' ? indent : '  '.repeat(indent || 0)
  switch (node.type.name) {
    case 'heading': {
      const level = node.attrs.level || 1
      return `${'#'.repeat(level)} ${serializeTextBlockWithId(node)}`
    }
    case 'paragraph': {
      return serializeTextBlockWithId(node)
    }
    case 'linkBookmark': {
      const url = node.attrs.url || ''
      const label = escapeLinkLabel(node.attrs.title || url)
      return `[${label}](${url} "bookmark")`
    }
    case 'blockquote': {
      const inner = []
      node.forEach((child) => inner.push(serializeBlock(child, '')))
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
    case 'table': {
      return serializeTable(node)
    }
    case 'taskList': {
      const lines = []
      const markerByStatus = {
        todo: '- [ ] ',
        in_progress: '- [/] ',
        urgent: '- [!] ',
        done: '- [x] ',
        cancelled: '- [-] ',
      }
      node.forEach((item) => {
        const status = item.attrs.status || (item.attrs.checked ? 'done' : 'todo')
        const marker = markerByStatus[status] || (item.attrs.checked ? '- [x] ' : '- [ ] ')
        lines.push(serializeListItem(item, indentStr, marker))
      })
      return lines.join('\n')
    }
    case 'bulletList': {
      const lines = []
      node.forEach((item) => {
        lines.push(serializeListItem(item, indentStr, '- '))
      })
      return lines.join('\n')
    }
    case 'orderedList': {
      const lines = []
      let num = node.attrs.start || 1
      node.forEach((item) => {
        lines.push(serializeListItem(item, indentStr, `${num}. `))
        num += 1
      })
      return lines.join('\n')
    }
    default:
      return serializeInline(node)
  }
}

function serializeListItem(item, indent, marker) {
  const pad = typeof indent === 'string' ? indent : '  '.repeat(indent || 0)
  // CommonMark 规范：有序列表 `1. ` / `10. ` 子块必须至少缩进 marker.length 空格（3/4 空格），
  // 无序列表 `- ` 与任务列表 `- [ ] ` 的列表标记本身是 `- `（2 空格）
  const contentIndentLen = /^\d+\.\s+$/.test(marker) ? marker.length : 2
  const childPad = `${pad}${' '.repeat(contentIndentLen)}`
  const parts = []
  let firstLine = true

  item.forEach((child) => {
    if (child.type.name === 'paragraph') {
      const text = serializeTextBlockWithId(child)
      if (firstLine) {
        parts.push(`${pad}${marker}${text}`)
        firstLine = false
      } else {
        parts.push(`${childPad}${text}`)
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
      parts.push(serializeBlock(child, childPad))
    } else {
      const blockText = serializeBlock(child, childPad)
      const indentLines = (text, prefix) =>
        text
          .split('\n')
          .map((line) => (line ? `${prefix}${line}` : ''))
          .join('\n')
      if (firstLine) {
        const lines = blockText.split('\n')
        const first = `${pad}${marker}${lines[0] || ''}`
        const rest = lines
          .slice(1)
          .map((line) => (line ? `${childPad}${line}` : ''))
        parts.push([first, ...rest].join('\n'))
        firstLine = false
      } else if (
        child.type.name === 'linkBookmark' ||
        child.type.name === 'blockquote' ||
        child.type.name === 'codeBlock'
      ) {
        // 列表项内的书签卡片、引用块、代码块与上方内容隔一个空行并按 childPad 缩进，
        // 保证 Obsidian 实时预览下块级边界清晰不粘连、重解析更稳定
        if (parts.length > 0 && parts[parts.length - 1] !== '') {
          parts.push('')
        }
        parts.push(indentLines(blockText, childPad))
      } else {
        parts.push(indentLines(blockText, childPad))
      }
    }
  })

  if (firstLine) {
    parts.push(`${pad}${marker}`.trimEnd())
  }
  return parts.join('\n')
}

function serializeTable(tableNode) {
  const rows = []
  const aligns = []
  let maxCols = 0

  tableNode.forEach((rowNode) => {
    if (rowNode.type.name !== 'tableRow') return
    const cells = []
    let colIdx = 0
    rowNode.forEach((cellNode) => {
      const content = serializeInline(cellNode)
        .replace(/\|/g, '\\|')
        .replace(/\n/g, '<br>')
        .trim()
      cells.push(content)
      if (!aligns[colIdx] && cellNode.attrs?.align) {
        aligns[colIdx] = cellNode.attrs.align
      }
      colIdx += 1
    })
    if (cells.length > maxCols) maxCols = cells.length
    rows.push(cells)
  })

  if (rows.length === 0 || maxCols === 0) return ''

  const formatRow = (cells) => {
    const padded = []
    for (let i = 0; i < maxCols; i++) {
      padded.push(cells[i] || '')
    }
    return `| ${padded.join(' | ')} |`
  }

  const sepCells = []
  for (let i = 0; i < maxCols; i++) {
    switch (aligns[i]) {
      case 'left':
        sepCells.push(':---')
        break
      case 'center':
        sepCells.push(':---:')
        break
      case 'right':
        sepCells.push('---:')
        break
      default:
        sepCells.push('---')
        break
    }
  }

  const out = [formatRow(rows[0]), `| ${sepCells.join(' | ')} |`]
  for (let i = 1; i < rows.length; i++) {
    out.push(formatRow(rows[i]))
  }
  return out.join('\n')
}
