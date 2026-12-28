import './style.css'
import { Editor } from '@tiptap/core'
import StarterKit from '@tiptap/starter-kit'
import TaskList from '@tiptap/extension-task-list'
import TaskItem from '@tiptap/extension-task-item'
import Link from '@tiptap/extension-link'
import Placeholder from '@tiptap/extension-placeholder'
import Underline from '@tiptap/extension-underline'
import { markdownToHtml, docToMarkdown } from './markdown.js'
import {
  EmojiSoftener,
  FoldableHeading,
  BlockDragHandle,
  SimpleTable,
  SimpleTableRow,
  SimpleTableHeader,
  SimpleTableCell,
  createRaycastImage,
  createRaycastCodeBlock,
  createLinkMention,
  createLinkBookmark,
  createWikiLink,
  CommentMark,
  COMMENT_BUBBLE_SVG,
  COMMENT_ADD_SVG,
  parseWikiLinkRaw,
  deliverLinkMeta,
  getCachedLinkMeta,
  normalizeUrlKey,
  refreshCodeBlockLocaleLabels,
  tEditor,
} from './extensions.js'

window.__obsidianLocale = (navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en'
document.documentElement.lang = window.__obsidianLocale === 'zh' ? 'zh-CN' : 'en'

let isLoadingExternal = false
let saveTimer = null
let lastEmittedMarkdown = ''

function postToSwift(payload) {
  try {
    window.webkit?.messageHandlers?.bridge?.postMessage(payload)
  } catch (err) {
    console.warn('Swift bridge unavailable:', err)
  }
}

function getSelectionState(editor) {
  return {
    h1: editor.isActive('heading', { level: 1 }),
    h2: editor.isActive('heading', { level: 2 }),
    h3: editor.isActive('heading', { level: 3 }),
    bold: editor.isActive('bold'),
    italic: editor.isActive('italic'),
    strike: editor.isActive('strike'),
    underline: editor.isActive('underline'),
    code: editor.isActive('code'),
    codeBlock: editor.isActive('codeBlock'),
    blockquote: editor.isActive('blockquote'),
    link: editor.isActive('link'),
    linkHref: editor.getAttributes('link')?.href || '',
    taskList: editor.isActive('taskList'),
    bulletList: editor.isActive('bulletList'),
    orderedList: editor.isActive('orderedList'),
  }
}

const RaycastImage = createRaycastImage((rawSrc) => {
  postToSwift({ type: 'quickLookImage', src: rawSrc })
})

const RaycastCodeBlock = createRaycastCodeBlock((text) => {
  postToSwift({ type: 'copyText', text })
})

const LinkMention = createLinkMention({
  onOpenLink: (url) => postToSwift({ type: 'openLink', url }),
  onRequestMeta: (url) => postToSwift({ type: 'fetchLinkMetadata', url }),
  onHoverNode: (info) => scheduleShowLinkPopover(info, false),
})

const LinkBookmark = createLinkBookmark({
  onOpenLink: (url) => postToSwift({ type: 'openLink', url }),
  onRequestMeta: (url) => postToSwift({ type: 'fetchLinkMetadata', url }),
  onHoverNode: (info) => scheduleShowLinkPopover(info, false),
})

const WikiLink = createWikiLink({
  onOpenWikiLink: (target, alias, forceObsidian) =>
    postToSwift({ type: 'openWikiLink', target, alias, forceObsidian: Boolean(forceObsidian) }),
  onHoverNode: (info) => scheduleShowLinkPopover(info, false),
})

function computeTextStats(editor) {
  const text = editor.state.doc.textBetween(0, editor.state.doc.content.size, '\n', ' ')
  const clean = text.replace(/\u200B/g, '')
  const chars = clean.replace(/\n/g, '').length
  const cjkMatches = clean.match(/[\u4e00-\u9fff\u3400-\u4dbf]/g) || []
  const latinMatches = clean
    .replace(/[\u4e00-\u9fff\u3400-\u4dbf]/g, ' ')
    .trim()
    .split(/\s+/)
    .filter(Boolean)
  const words = cjkMatches.length + latinMatches.length
  return { words, chars }
}

const scrollViewportEl = document.getElementById('scroll-viewport')

function getScrollTop() {
  return scrollViewportEl ? scrollViewportEl.scrollTop : window.scrollY
}

function setScrollTop(y) {
  if (scrollViewportEl) {
    scrollViewportEl.scrollTop = y
  } else {
    window.scrollTo(0, y)
  }
}

function scrollByY(delta) {
  if (scrollViewportEl) {
    scrollViewportEl.scrollTop += delta
  } else {
    window.scrollBy({ top: delta, behavior: 'auto' })
  }
}

/**
 * 动态计算顶部与底部渐隐范围：
 * - 顶部：scrollTop == 0 时渐隐高度为 0（大标题完全清晰），开始向下滚动后在 0~28px 内平滑展开至 82px 渐隐区
 * - 底部：内容下方超出视口时对底部 88px 区域平滑渐隐，避免文字硬切并衬托底部悬浮液态玻璃工具栏
 */
function updateScrollEdgeFades() {
  if (!scrollViewportEl) return
  const top = scrollViewportEl.scrollTop
  const maxScroll = Math.max(0, scrollViewportEl.scrollHeight - scrollViewportEl.clientHeight)
  const topProgress = Math.min(1, Math.max(0, top / 28))
  const topFade = Math.round(topProgress * 82)

  const remaining = Math.max(0, maxScroll - top)
  const bottomFade = maxScroll > 6 ? Math.round(Math.min(1, remaining / 24 + 0.15) * 88) : 0

  scrollViewportEl.style.setProperty('--top-fade', `${topFade}px`)
  scrollViewportEl.style.setProperty('--bottom-fade', `${Math.min(88, bottomFade)}px`)
}

let lastKeyboardScrollIntentAt = 0

/**
 * 光标边缘平滑跟随滚动：
 * 仅在用户通过键盘（回车、方向键、打字）移动光标后的短暂窗口内触发，
 * 避免鼠标点击悬浮工具条、切换链接模式或后台回填标题时把页面拉回文档底部。
 */
let caretScrollRAF = null
function ensureCaretVisible(ed) {
  if (isLoadingExternal || !ed || !ed.isFocused) return
  if (Date.now() - lastKeyboardScrollIntentAt > 260) return
  cancelAnimationFrame(caretScrollRAF)
  caretScrollRAF = requestAnimationFrame(() => {
    try {
      const sel = ed.state.selection
      if (!sel || !ed.view) return
      const coords = ed.view.coordsAtPos(sel.head)
      if (!coords) return
      const bottomSafeMargin = 96 // 避开底部悬浮玻璃工具栏与渐隐区
      const topSafeMargin = 78 // 避开顶部悬浮标题栏与渐隐区
      const vh = window.innerHeight
      if (coords.bottom > vh - bottomSafeMargin) {
        const delta = coords.bottom - (vh - bottomSafeMargin) + 14
        scrollByY(delta)
      } else if (coords.top < topSafeMargin) {
        const delta = coords.top - topSafeMargin - 14
        scrollByY(delta)
      }
    } catch {}
  })
}

function isStandaloneUrl(text) {
  const trimmed = String(text || '').trim()
  if (!trimmed || /\s/.test(trimmed)) return false
  return /^https?:\/\/[^\s<>"{}|\\^`[\]]+$/i.test(trimmed)
}

const editor = new Editor({
  element: document.getElementById('editor-root'),
  extensions: [
    StarterKit.configure({
      heading: false,
      codeBlock: false,
      gapcursor: false,
    }),
    FoldableHeading,
    SimpleTable,
    SimpleTableRow,
    SimpleTableHeader,
    SimpleTableCell,
    RaycastCodeBlock,
    RaycastImage.configure({
      inline: false,
      allowBase64: true,
    }),
    LinkMention,
    LinkBookmark,
    WikiLink,
    CommentMark,
    TaskList,
    TaskItem.configure({
      nested: true,
    }),
    Underline,
    Link.configure({
      openOnClick: false,
      autolink: true,
      HTMLAttributes: {
        rel: 'noopener noreferrer',
      },
    }),
    Placeholder.configure({
      placeholder: () => tEditor('开始输入笔记，或输入 - [ ] 创建待办任务…', 'Start typing, or enter - [ ] for a task…'),
    }),
    EmojiSoftener,
    BlockDragHandle,
  ],
  content: '<p></p>',
  autofocus: false,
  onUpdate({ editor, transaction }) {
    if (isLoadingExternal || transaction?.getMeta('headingFoldOnly')) return
    syncHeaderTitleFromDoc(editor.state.doc, false)
    postToSwift({ type: 'statsChanged', ...computeTextStats(editor) })
    if (!transaction?.getMeta('preserveScroll')) {
      ensureCaretVisible(editor)
    }
    requestAnimationFrame(updateScrollEdgeFades)
    const md = docToMarkdown(editor.state.doc)
    if (md === lastEmittedMarkdown) return

    clearTimeout(saveTimer)
    saveTimer = setTimeout(() => {
      lastEmittedMarkdown = md
      postToSwift({ type: 'contentChanged', markdown: md })
    }, 220)
  },
  onSelectionUpdate({ editor, transaction }) {
    postToSwift({ type: 'selectionState', state: getSelectionState(editor) })
    if (!transaction?.getMeta('preserveScroll')) {
      ensureCaretVisible(editor)
    }
    scheduleUpdateSelectionCommentPill()
    requestAnimationFrame(updateScrollEdgeFades)
  },
  onTransaction({ editor }) {
    postToSwift({ type: 'selectionState', state: getSelectionState(editor) })
  },
  editorProps: {
    scrollThreshold: { top: 76, bottom: 96, left: 0, right: 0 },
    scrollMargin: { top: 76, bottom: 96, left: 0, right: 0 },
    handlePaste(_view, event) {
      const items = event.clipboardData?.items
      if (items) {
        for (const item of items) {
          if (item.type && item.type.startsWith('image/')) {
            const file = item.getAsFile()
            if (file) {
              event.preventDefault()
              const reader = new FileReader()
              reader.onload = () => {
                if (typeof reader.result === 'string') {
                  postToSwift({
                    type: 'pasteImageBase64',
                    dataUrl: reader.result,
                    mimeType: item.type,
                  })
                }
              }
              reader.readAsDataURL(file)
              return true
            }
          }
        }
      }

      // 粘贴单个纯网址：先保持原网址插入，同时静默预抓元数据并弹出 Notion 式小浮条（网址 / 提及 / 书签）
      const plain = event.clipboardData?.getData('text/plain') || ''
      if (isStandaloneUrl(plain)) {
        const url = plain.trim()
        event.preventDefault()
        const { from } = editor.state.selection
        const linkMark = editor.schema.marks.link.create({ href: url })
        const textNode = editor.schema.text(url, [linkMark])
        const tr = editor.state.tr.replaceSelectionWith(textNode, false)
        editor.view.dispatch(tr)

        const to = from + url.length
        // 预先后台抓取网页标题和图标，点击「提及」或「书签」时几乎零等待
        postToSwift({ type: 'fetchLinkMetadata', url })

        requestAnimationFrame(() => {
          try {
            const coords = editor.view.coordsAtPos(Math.min(to, editor.state.doc.content.size))
            showLinkPopoverImmediate(
              {
                mode: 'url',
                url,
                title: '',
                from,
                to,
                rect: {
                  left: coords.left,
                  right: coords.right,
                  top: coords.top,
                  bottom: coords.bottom,
                },
              },
              true
            )
          } catch {}
        })
        return true
      }

      return false
    },
  },
})

// MARK: - Notion 风格链接模式切换浮条（网址 / 提及 / 书签 / 复制）

const linkPopoverEl = document.createElement('div')
linkPopoverEl.id = 'link-mode-popover'
linkPopoverEl.className = 'link-mode-popover hidden'
document.body.appendChild(linkPopoverEl)

let activePopoverCtx = null
let popoverHideTimer = null
let popoverHoverOpenTimer = null
let popoverAutoDismissTimer = null

function clearPopoverTimers() {
  clearTimeout(popoverHideTimer)
  clearTimeout(popoverHoverOpenTimer)
  clearTimeout(popoverAutoDismissTimer)
}

function hideLinkPopover() {
  clearPopoverTimers()
  isRenamingInPopover = false
  activePopoverCtx = null
  linkPopoverEl.classList.add('hidden')
  linkPopoverEl.classList.remove('visible')
}

function scheduleHideLinkPopover(delay = 220) {
  if (isRenamingInPopover) return
  clearTimeout(popoverHoverOpenTimer)
  clearTimeout(popoverHideTimer)
  popoverHideTimer = setTimeout(() => {
    if (!isRenamingInPopover) hideLinkPopover()
  }, delay)
}

function findLinkRangeInDoc(anchorEl, url) {
  const { state, view } = editor
  try {
    let pos = view.posAtDOM(anchorEl, 0)
    if (typeof pos === 'number') {
      const $pos = state.doc.resolve(Math.min(Math.max(pos, 0), state.doc.content.size))
      const parentStart = $pos.start()
      const parent = $pos.parent
      let offset = parentStart
      for (let i = 0; i < parent.childCount; i++) {
        const child = parent.child(i)
        const cFrom = offset
        const cTo = offset + child.nodeSize
        const lm = child.marks?.find((m) => m.type.name === 'link' && m.attrs.href === url)
        if (lm && pos >= cFrom && pos <= cTo) {
          // 合并相邻同 href 的文本段
          let start = cFrom
          let end = cTo
          let prevIdx = i - 1
          let backOffset = cFrom
          while (prevIdx >= 0) {
            const pChild = parent.child(prevIdx)
            const pLm = pChild.marks?.find((m) => m.type.name === 'link' && m.attrs.href === url)
            if (!pLm) break
            backOffset -= pChild.nodeSize
            start = backOffset
            prevIdx -= 1
          }
          let nextIdx = i + 1
          let fwdOffset = cTo
          while (nextIdx < parent.childCount) {
            const nChild = parent.child(nextIdx)
            const nLm = nChild.marks?.find((m) => m.type.name === 'link' && m.attrs.href === url)
            if (!nLm) break
            fwdOffset += nChild.nodeSize
            end = fwdOffset
            nextIdx += 1
          }
          return { from: start, to: end, text: state.doc.textBetween(start, end) }
        }
        offset = cTo
      }
    }
  } catch {}
  return null
}

function convertLinkMode(ctx, targetMode) {
  if (!ctx || !ctx.url || ctx.mode === targetMode) {
    hideLinkPopover()
    return
  }

  const url = ctx.url
  const cached = getCachedLinkMeta(url)
  const bestTitle = cached?.title || (ctx.title && ctx.title !== url ? ctx.title : '') || url
  const { state, schema } = editor

  // 先定位精确节点/选区范围
  let from = null
  let to = null
  if (ctx.mode === 'mention' || ctx.mode === 'bookmark') {
    const pos = typeof ctx.pos === 'number' ? ctx.pos : null
    if (pos !== null) {
      const node = state.doc.nodeAt(pos)
      if (node && (node.type.name === 'linkMention' || node.type.name === 'linkBookmark')) {
        from = pos
        to = pos + node.nodeSize
      }
    }
  } else if (typeof ctx.from === 'number' && typeof ctx.to === 'number') {
    from = ctx.from
    to = ctx.to
  } else if (ctx.element) {
    const found = findLinkRangeInDoc(ctx.element, url)
    if (found) {
      from = found.from
      to = found.to
    }
  }

  if (from === null || to === null || from < 0 || to > state.doc.content.size) {
    hideLinkPopover()
    return
  }

  // 触发后台抓元信息（若尚未缓存）
  if (targetMode === 'mention' || targetMode === 'bookmark') {
    postToSwift({ type: 'fetchLinkMetadata', url })
  }

  const savedScrollY = getScrollTop()
  let tr = state.tr
  tr.setMeta('preserveScroll', true)

  if (targetMode === 'url') {
    const linkMark = schema.marks.link.create({ href: url })
    const textNode = schema.text(url, [linkMark])
    if (ctx.mode === 'bookmark') {
      const para = schema.nodes.paragraph.create(null, [textNode])
      tr = tr.replaceWith(from, to, para)
    } else {
      tr = tr.replaceWith(from, to, textNode)
    }
  } else if (targetMode === 'mention') {
    const mentionNode = schema.nodes.linkMention.create({
      url,
      title: bestTitle,
    })
    if (ctx.mode === 'bookmark') {
      const para = schema.nodes.paragraph.create(null, [mentionNode])
      tr = tr.replaceWith(from, to, para)
    } else {
      tr = tr.replaceWith(from, to, mentionNode)
    }
  } else if (targetMode === 'bookmark') {
    const bookmarkNode = schema.nodes.linkBookmark.create({
      url,
      title: bestTitle,
    })
    const $from = state.doc.resolve(from)
    const parent = $from.parent
    const isTopLevelParagraph = $from.depth === 1 && parent.type.name === 'paragraph'
    const onlyThisLinkInParent =
      parent.type.name === 'paragraph' &&
      state.doc.textBetween($from.start(), from).trim() === '' &&
      state.doc.textBetween(to, $from.end()).trim() === '' &&
      from === $from.start() &&
      to === $from.end()

    if (isTopLevelParagraph && onlyThisLinkInParent) {
      // 独占顶层整段：直接替换为书签卡片
      tr = tr.replaceWith($from.before(1), $from.after(1), bookmarkNode)
    } else if ($from.depth >= 1) {
      // 查找是否在 taskItem / listItem 中：若是，直接插在当前段落紧下方（留在当前任务项内部，绝不跑去整个列表底部）
      let insertAfterDepth = 1
      for (let d = $from.depth; d >= 1; d--) {
        const ancestor = $from.node(d)
        if (ancestor.type.name === 'paragraph' && d > 1) {
          const container = $from.node(d - 1)
          if (container.type.name === 'taskItem' || container.type.name === 'listItem' || container.type.name === 'blockquote') {
            insertAfterDepth = d
            break
          }
        }
      }
      const insertAfterPos = $from.after(insertAfterDepth)
      tr = tr.delete(from, to)
      const mappedInsertPos = tr.mapping.map(insertAfterPos)
      tr = tr.insert(mappedInsertPos, bookmarkNode)
    }

    // 若书签卡片成为文档最末尾块，自动补一个空段落保证下方始终是正常竖线输入光标（彻底杜绝横线光标）
    if (tr.doc.lastChild && tr.doc.lastChild.type.name === 'linkBookmark') {
      tr = tr.insert(tr.doc.content.size, schema.nodes.paragraph.create())
    }
  }

  // 禁止触发 ProseMirror 自动滚动到原光标位置，原地保持当前阅读视野纹丝不动
  editor.view.dispatch(tr)
  if (Math.abs(getScrollTop() - savedScrollY) > 1) {
    setScrollTop(savedScrollY)
  }
  requestAnimationFrame(() => {
    if (Math.abs(getScrollTop() - savedScrollY) > 1) {
      setScrollTop(savedScrollY)
    }
  })
  hideLinkPopover()
}

let isRenamingInPopover = false

function renameLinkTarget(ctx, newTitle) {
  const cleaned = String(newTitle || '').trim()
  if (!ctx || !cleaned) {
    hideLinkPopover()
    return
  }
  const { state, schema } = editor
  const savedScrollY = getScrollTop()
  let tr = state.tr
  tr.setMeta('preserveScroll', true)

  if (ctx.mode === 'mention' || ctx.mode === 'bookmark') {
    const pos = typeof ctx.pos === 'number' ? ctx.pos : null
    if (pos !== null) {
      const node = state.doc.nodeAt(pos)
      if (node && (node.type.name === 'linkMention' || node.type.name === 'linkBookmark')) {
        tr = tr.setNodeMarkup(pos, undefined, { ...node.attrs, title: cleaned })
        editor.view.dispatch(tr)
      }
    }
  } else {
    let from = typeof ctx.from === 'number' ? ctx.from : null
    let to = typeof ctx.to === 'number' ? ctx.to : null
    if ((from === null || to === null) && ctx.element) {
      const found = findLinkRangeInDoc(ctx.element, ctx.url)
      if (found) {
        from = found.from
        to = found.to
      }
    }
    if (from !== null && to !== null && from >= 0 && to <= state.doc.content.size) {
      const linkMark = schema.marks.link.create({ href: ctx.url })
      const textNode = schema.text(cleaned, [linkMark])
      tr = tr.replaceWith(from, to, textNode)
      editor.view.dispatch(tr)
    }
  }

  if (Math.abs(getScrollTop() - savedScrollY) > 1) {
    setScrollTop(savedScrollY)
  }
  hideLinkPopover()
}

function renderRenameInputInPopover(ctx) {
  clearPopoverTimers()
  isRenamingInPopover = true
  linkPopoverEl.innerHTML = ''

  const cached = getCachedLinkMeta(ctx.url)
  const initialTitle =
    (ctx.title && ctx.title !== ctx.url ? ctx.title : '') ||
    cached?.title ||
    ctx.url

  const input = document.createElement('input')
  input.type = 'text'
  input.className = 'link-popover-rename-input'
  input.value = initialTitle
  input.placeholder = tEditor('输入自定义显示名称…', 'Custom display name…')

  const confirmBtn = document.createElement('button')
  confirmBtn.type = 'button'
  confirmBtn.className = 'link-popover-btn is-active'
  confirmBtn.textContent = tEditor('确定', 'Save')

  const doSave = () => {
    isRenamingInPopover = false
    renameLinkTarget(ctx, input.value)
  }

  input.addEventListener('keydown', (e) => {
    e.stopPropagation()
    if (e.key === 'Enter') {
      e.preventDefault()
      doSave()
    } else if (e.key === 'Escape') {
      e.preventDefault()
      isRenamingInPopover = false
      hideLinkPopover()
    }
  })

  confirmBtn.addEventListener('mousedown', (e) => {
    e.preventDefault()
    e.stopPropagation()
  })
  confirmBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    doSave()
  })

  linkPopoverEl.appendChild(input)
  linkPopoverEl.appendChild(confirmBtn)

  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (rect) {
    positionLinkPopover(rect, false)
  }

  requestAnimationFrame(() => {
    input.focus()
    input.select()
  })
}

function updateWikiLinkTarget(ctx, rawInput) {
  const parsed = parseWikiLinkRaw(rawInput)
  if (!ctx || !parsed.target) {
    hideLinkPopover()
    return
  }
  const { state } = editor
  const pos = typeof ctx.pos === 'number' ? ctx.pos : null
  if (pos !== null) {
    const node = state.doc.nodeAt(pos)
    if (node && node.type.name === 'wikiLink') {
      const savedScrollY = getScrollTop()
      const tr = state.tr.setNodeMarkup(pos, undefined, {
        ...node.attrs,
        target: parsed.target,
        alias: parsed.alias,
      })
      tr.setMeta('preserveScroll', true)
      editor.view.dispatch(tr)
      if (Math.abs(getScrollTop() - savedScrollY) > 1) {
        setScrollTop(savedScrollY)
      }
    }
  }
  hideLinkPopover()
}

function renderWikiLinkEditInPopover(ctx) {
  clearPopoverTimers()
  isRenamingInPopover = true
  linkPopoverEl.innerHTML = ''

  const rawValue = ctx.alias ? `${ctx.target}|${ctx.alias}` : (ctx.target || '')
  const input = document.createElement('input')
  input.type = 'text'
  input.className = 'link-popover-rename-input'
  input.value = rawValue
  input.placeholder = tEditor('笔记名 或 笔记名|显示名', 'Note or Note|Alias')

  const confirmBtn = document.createElement('button')
  confirmBtn.type = 'button'
  confirmBtn.className = 'link-popover-btn is-active'
  confirmBtn.textContent = tEditor('确定', 'Save')

  const doSave = () => {
    isRenamingInPopover = false
    updateWikiLinkTarget(ctx, input.value)
  }

  input.addEventListener('keydown', (e) => {
    e.stopPropagation()
    if (e.key === 'Enter') {
      e.preventDefault()
      doSave()
    } else if (e.key === 'Escape') {
      e.preventDefault()
      isRenamingInPopover = false
      hideLinkPopover()
    }
  })

  confirmBtn.addEventListener('mousedown', (e) => {
    e.preventDefault()
    e.stopPropagation()
  })
  confirmBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    doSave()
  })

  linkPopoverEl.appendChild(input)
  linkPopoverEl.appendChild(confirmBtn)

  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (rect) {
    positionLinkPopover(rect, false)
  }

  requestAnimationFrame(() => {
    input.focus()
    input.select()
  })
}

function renderLinkPopover(ctx, isFromPaste) {
  isRenamingInPopover = false

  if (ctx.mode === 'wikilink') {
    linkPopoverEl.innerHTML = ''

    const openObsidianBtn = document.createElement('button')
    openObsidianBtn.type = 'button'
    openObsidianBtn.className = 'link-popover-btn'
    openObsidianBtn.textContent = tEditor('在 Obsidian 打开', 'Open in Obsidian')
    openObsidianBtn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    openObsidianBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      postToSwift({ type: 'openWikiLink', target: ctx.target, alias: ctx.alias || '', forceObsidian: true })
      hideLinkPopover()
    })
    linkPopoverEl.appendChild(openObsidianBtn)

    const divider = document.createElement('span')
    divider.className = 'link-popover-divider'
    linkPopoverEl.appendChild(divider)

    const editBtn = document.createElement('button')
    editBtn.type = 'button'
    editBtn.className = 'link-popover-icon-btn'
    editBtn.title = tEditor('编辑双链', 'Edit WikiLink')
    editBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M11.4 2.4L13.6 4.6L5.4 12.8L2.5 13.5L3.2 10.6L11.4 2.4Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>`
    editBtn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    editBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      renderWikiLinkEditInPopover(ctx)
    })
    linkPopoverEl.appendChild(editBtn)

    const copyBtn = document.createElement('button')
    copyBtn.type = 'button'
    copyBtn.className = 'link-popover-icon-btn'
    copyBtn.title = tEditor('复制双链', 'Copy WikiLink')
    copyBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="5" y="5" width="8.5" height="8.5" rx="2" stroke="currentColor" stroke-width="1.4"/><path d="M11 5V3.5C11 2.67 10.33 2 9.5 2H3.5C2.67 2 2 2.67 2 3.5V9.5C2 10.33 2.67 11 3.5 11H5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>`
    copyBtn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    copyBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      const rawWiki = ctx.alias ? `[[${ctx.target}|${ctx.alias}]]` : `[[${ctx.target}]]`
      postToSwift({ type: 'copyText', text: rawWiki })
      hideLinkPopover()
    })
    linkPopoverEl.appendChild(copyBtn)
    return
  }

  const modeItems = [
    { key: 'url', label: tEditor('网址', 'URL') },
    { key: 'mention', label: tEditor('提及', 'Mention') },
    { key: 'bookmark', label: tEditor('书签', 'Bookmark') },
  ]

  linkPopoverEl.innerHTML = ''
  if (isFromPaste) {
    const prefix = document.createElement('span')
    prefix.className = 'link-popover-prefix'
    prefix.textContent = tEditor('显示为', 'Paste as')
    linkPopoverEl.appendChild(prefix)
  }

  for (const item of modeItems) {
    const btn = document.createElement('button')
    btn.type = 'button'
    btn.className = `link-popover-btn${ctx.mode === item.key ? ' is-active' : ''}`
    btn.textContent = item.label
    btn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    btn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      convertLinkMode(ctx, item.key)
    })
    linkPopoverEl.appendChild(btn)
  }

  const divider = document.createElement('span')
  divider.className = 'link-popover-divider'
  linkPopoverEl.appendChild(divider)

  // 修改链接显示名称按钮（小铅笔图标）
  const renameBtn = document.createElement('button')
  renameBtn.type = 'button'
  renameBtn.className = 'link-popover-icon-btn'
  renameBtn.title = tEditor('修改名称', 'Rename')
  renameBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M11.4 2.4L13.6 4.6L5.4 12.8L2.5 13.5L3.2 10.6L11.4 2.4Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>`
  renameBtn.addEventListener('mousedown', (e) => {
    e.preventDefault()
    e.stopPropagation()
  })
  renameBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    renderRenameInputInPopover(ctx)
  })
  linkPopoverEl.appendChild(renameBtn)

  const copyBtn = document.createElement('button')
  copyBtn.type = 'button'
  copyBtn.className = 'link-popover-icon-btn'
  copyBtn.title = tEditor('复制网址', 'Copy URL')
  copyBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="5" y="5" width="8.5" height="8.5" rx="2" stroke="currentColor" stroke-width="1.4"/><path d="M11 5V3.5C11 2.67 10.33 2 9.5 2H3.5C2.67 2 2 2.67 2 3.5V9.5C2 10.33 2.67 11 3.5 11H5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>`
  copyBtn.addEventListener('mousedown', (e) => {
    e.preventDefault()
    e.stopPropagation()
  })
  copyBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    postToSwift({ type: 'copyText', text: ctx.url })
    hideLinkPopover()
  })
  linkPopoverEl.appendChild(copyBtn)
}

function positionLinkPopover(anchorRect, preferBelow) {
  linkPopoverEl.classList.remove('hidden')
  const popRect = linkPopoverEl.getBoundingClientRect()
  const vw = window.innerWidth
  const vh = window.innerHeight
  const margin = 12

  let left = anchorRect.left + (anchorRect.right - anchorRect.left) / 2 - popRect.width / 2
  left = Math.max(margin, Math.min(vw - popRect.width - margin, left))

  let top
  if (preferBelow) {
    top = anchorRect.bottom + 8
    if (top + popRect.height > vh - 76) {
      top = anchorRect.top - popRect.height - 8
    }
  } else {
    top = anchorRect.top - popRect.height - 8
    if (top < 10) {
      top = anchorRect.bottom + 8
    }
  }

  linkPopoverEl.style.left = `${Math.round(left)}px`
  linkPopoverEl.style.top = `${Math.round(top)}px`
  requestAnimationFrame(() => {
    linkPopoverEl.classList.add('visible')
  })
}

function showLinkPopoverImmediate(ctx, isFromPaste) {
  clearPopoverTimers()
  activePopoverCtx = ctx
  renderLinkPopover(ctx, isFromPaste)
  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (!rect) return
  positionLinkPopover(rect, isFromPaste)

  if (isFromPaste) {
    popoverAutoDismissTimer = setTimeout(() => {
      hideLinkPopover()
    }, 6000)
  }
}

function scheduleShowLinkPopover(ctx, isFromPaste) {
  if (isRenamingInPopover) return
  clearTimeout(popoverHideTimer)
  clearTimeout(popoverHoverOpenTimer)
  if (activePopoverCtx && activePopoverCtx.element === ctx.element && activePopoverCtx.mode === ctx.mode) {
    return
  }
  popoverHoverOpenTimer = setTimeout(() => {
    if (!isRenamingInPopover) showLinkPopoverImmediate(ctx, isFromPaste)
  }, 150)
}

linkPopoverEl.addEventListener('mouseenter', () => {
  clearTimeout(popoverHideTimer)
  clearTimeout(popoverAutoDismissTimer)
})
linkPopoverEl.addEventListener('mouseleave', () => {
  scheduleHideLinkPopover(200)
})

// MARK: - Notion 风格划词蓝色注释（仅选区浮现添加按钮 + 悬停/点击高亮词查看编辑）

const selectionCommentPillEl = document.createElement('button')
selectionCommentPillEl.type = 'button'
selectionCommentPillEl.id = 'selection-comment-pill'
selectionCommentPillEl.className = 'selection-comment-pill hidden'
document.body.appendChild(selectionCommentPillEl)

const commentPopoverEl = document.createElement('div')
commentPopoverEl.id = 'comment-popover'
commentPopoverEl.className = 'comment-popover hidden'
document.body.appendChild(commentPopoverEl)

let activeCommentCtx = null
let isEditingCommentPopover = false
let commentHoverOpenTimer = null
let commentHideTimer = null
let selectionPillRAF = null
let activeSelectionCommentRange = null

function syncSelectionCommentPillLabel() {
  selectionCommentPillEl.innerHTML = `${COMMENT_ADD_SVG}<span>${tEditor('注释', 'Comment')}</span>`
  selectionCommentPillEl.title = tEditor('为选中文字添加注释 (⌘⇧M)', 'Add comment to selection (⌘⇧M)')
}
syncSelectionCommentPillLabel()

function hideSelectionCommentPill() {
  cancelAnimationFrame(selectionPillRAF)
  activeSelectionCommentRange = null
  selectionCommentPillEl.classList.add('hidden')
  selectionCommentPillEl.classList.remove('visible')
}

function updateSelectionCommentPillNow() {
  if (isLoadingExternal || isEditingCommentPopover || document.body.classList.contains('is-dragging-block')) {
    hideSelectionCommentPill()
    return
  }
  const { state } = editor
  const { selection } = state
  if (!selection || selection.empty || editor.isActive('codeBlock')) {
    hideSelectionCommentPill()
    return
  }
  const selectedText = state.doc.textBetween(selection.from, selection.to, ' ').trim()
  if (!selectedText) {
    hideSelectionCommentPill()
    return
  }

  const domSel = window.getSelection()
  if (!domSel || domSel.rangeCount === 0 || domSel.isCollapsed) {
    hideSelectionCommentPill()
    return
  }
  const range = domSel.getRangeAt(0)
  const rect = range.getBoundingClientRect()
  if (!rect || (rect.width === 0 && rect.height === 0)) {
    hideSelectionCommentPill()
    return
  }

  activeSelectionCommentRange = { from: selection.from, to: selection.to }
  selectionCommentPillEl.classList.remove('hidden')
  const pillRect = selectionCommentPillEl.getBoundingClientRect()
  const vw = window.innerWidth
  const left = Math.max(12, Math.min(vw - pillRect.width - 12, rect.left + rect.width / 2 - pillRect.width / 2))
  let top = rect.top - pillRect.height - 8
  if (top < 54) {
    top = rect.bottom + 8
  }

  selectionCommentPillEl.style.left = `${Math.round(left)}px`
  selectionCommentPillEl.style.top = `${Math.round(top)}px`
  requestAnimationFrame(() => {
    selectionCommentPillEl.classList.add('visible')
  })
}

function scheduleUpdateSelectionCommentPill() {
  cancelAnimationFrame(selectionPillRAF)
  selectionPillRAF = requestAnimationFrame(updateSelectionCommentPillNow)
}

selectionCommentPillEl.addEventListener('mousedown', (e) => {
  e.preventDefault()
  e.stopPropagation()
})

selectionCommentPillEl.addEventListener('click', (e) => {
  e.preventDefault()
  e.stopPropagation()
  if (!activeSelectionCommentRange) return
  const { from, to } = activeSelectionCommentRange
  const existingComment = getCommentMarkAtRange(editor.state.doc, from, to)
  const rect = selectionCommentPillEl.getBoundingClientRect()
  hideSelectionCommentPill()
  openCommentPopoverEditor({
    from,
    to,
    comment: existingComment || '',
    isEdit: Boolean(existingComment),
    rect: { left: rect.left, right: rect.right, top: rect.top, bottom: rect.bottom },
  })
})

function clearCommentTimers() {
  clearTimeout(commentHoverOpenTimer)
  clearTimeout(commentHideTimer)
}

function hideCommentPopover() {
  clearCommentTimers()
  isEditingCommentPopover = false
  activeCommentCtx = null
  commentPopoverEl.classList.add('hidden')
  commentPopoverEl.classList.remove('visible')
}

function scheduleHideCommentPopover(delay = 220) {
  if (isEditingCommentPopover) return
  clearTimeout(commentHoverOpenTimer)
  clearTimeout(commentHideTimer)
  commentHideTimer = setTimeout(() => {
    if (!isEditingCommentPopover) hideCommentPopover()
  }, delay)
}

function positionCommentPopover(anchorRect) {
  commentPopoverEl.classList.remove('hidden')
  const popRect = commentPopoverEl.getBoundingClientRect()
  const vw = window.innerWidth
  const vh = window.innerHeight
  const margin = 12

  let left = anchorRect.left + (anchorRect.right - anchorRect.left) / 2 - popRect.width / 2
  left = Math.max(margin, Math.min(vw - popRect.width - margin, left))

  let top = anchorRect.bottom + 8
  if (top + popRect.height > vh - 72) {
    top = anchorRect.top - popRect.height - 8
  }
  if (top < 54) {
    top = Math.min(vh - popRect.height - 16, Math.max(54, anchorRect.bottom + 8))
  }

  commentPopoverEl.style.left = `${Math.round(left)}px`
  commentPopoverEl.style.top = `${Math.round(top)}px`
  requestAnimationFrame(() => {
    commentPopoverEl.classList.add('visible')
  })
}

function getCommentMarkAtRange(doc, from, to) {
  let found = ''
  doc.nodesBetween(from, to, (node) => {
    if (found || !node.isText) return
    const m = node.marks?.find((mk) => mk.type.name === 'commentMark' && mk.attrs?.comment)
    if (m) found = m.attrs.comment
  })
  return found
}

function findCommentMarkRangeInDoc(spanEl, commentText) {
  const { state, view } = editor
  try {
    const pos = view.posAtDOM(spanEl, 0)
    if (typeof pos === 'number') {
      const $pos = state.doc.resolve(Math.min(Math.max(pos, 0), state.doc.content.size))
      const parentStart = $pos.start()
      const parent = $pos.parent
      let offset = parentStart
      for (let i = 0; i < parent.childCount; i++) {
        const child = parent.child(i)
        const cFrom = offset
        const cTo = offset + child.nodeSize
        const cm = child.marks?.find((m) => m.type.name === 'commentMark' && m.attrs?.comment === commentText)
        if (cm && pos >= cFrom && pos <= cTo) {
          let start = cFrom
          let end = cTo
          let prevIdx = i - 1
          let backOffset = cFrom
          while (prevIdx >= 0) {
            const pChild = parent.child(prevIdx)
            const pCm = pChild.marks?.find((m) => m.type.name === 'commentMark' && m.attrs?.comment === commentText)
            if (!pCm) break
            backOffset -= pChild.nodeSize
            start = backOffset
            prevIdx -= 1
          }
          let nextIdx = i + 1
          let fwdOffset = cTo
          while (nextIdx < parent.childCount) {
            const nChild = parent.child(nextIdx)
            const nCm = nChild.marks?.find((m) => m.type.name === 'commentMark' && m.attrs?.comment === commentText)
            if (!nCm) break
            fwdOffset += nChild.nodeSize
            end = fwdOffset
            nextIdx += 1
          }
          return { from: start, to: end }
        }
        offset = cTo
      }
    }
  } catch {}
  return null
}

function saveCommentChange(ctx, rawText) {
  const cleaned = String(rawText || '')
    .replace(/%%/g, '% %')
    .replace(/\r?\n+/g, ' ')
    .trim()
  const { state, schema } = editor
  const commentMarkType = schema.marks.commentMark
  if (!commentMarkType) {
    hideCommentPopover()
    return
  }

  let from = typeof ctx.from === 'number' ? ctx.from : null
  let to = typeof ctx.to === 'number' ? ctx.to : null
  if ((from === null || to === null) && ctx.element) {
    const found = findCommentMarkRangeInDoc(ctx.element, ctx.comment)
    if (found) {
      from = found.from
      to = found.to
    }
  }
  if (from === null || to === null || from >= to || from < 0 || to > state.doc.content.size) {
    hideCommentPopover()
    return
  }

  const savedScrollY = getScrollTop()
  let tr = state.tr
  tr.setMeta('preserveScroll', true)
  tr = tr.removeMark(from, to, commentMarkType)
  if (cleaned) {
    tr = tr.addMark(from, to, commentMarkType.create({ comment: cleaned }))
  }
  editor.view.dispatch(tr)

  if (Math.abs(getScrollTop() - savedScrollY) > 1) {
    setScrollTop(savedScrollY)
  }
  hideCommentPopover()
  hideSelectionCommentPill()
}

function deleteCommentAt(ctx) {
  saveCommentChange(ctx, '')
}

function renderCommentViewCard(ctx) {
  isEditingCommentPopover = false
  commentPopoverEl.innerHTML = ''

  const header = document.createElement('div')
  header.className = 'comment-popover-header'

  const titleWrap = document.createElement('div')
  titleWrap.className = 'comment-popover-title'
  titleWrap.innerHTML = `${COMMENT_BUBBLE_SVG}<span>${tEditor('注释', 'Comment')}</span>`

  const actions = document.createElement('div')
  actions.className = 'comment-popover-actions'

  const editBtn = document.createElement('button')
  editBtn.type = 'button'
  editBtn.className = 'comment-popover-icon-btn'
  editBtn.title = tEditor('编辑注释', 'Edit comment')
  editBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M11.4 2.4L13.6 4.6L5.4 12.8L2.5 13.5L3.2 10.6L11.4 2.4Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>`
  editBtn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation() })
  editBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    openCommentPopoverEditor({ ...ctx, isEdit: true })
  })

  const deleteBtn = document.createElement('button')
  deleteBtn.type = 'button'
  deleteBtn.className = 'comment-popover-icon-btn is-danger'
  deleteBtn.title = tEditor('删除注释', 'Delete comment')
  deleteBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3.2 4.5H12.8M6.2 4.5V3.1C6.2 2.77 6.47 2.5 6.8 2.5H9.2C9.53 2.5 9.8 2.77 9.8 3.1V4.5M5 4.5L5.5 12.6C5.53 13.1 5.95 13.5 6.45 13.5H9.55C10.05 13.5 10.47 13.1 10.5 12.6L11 4.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>`
  deleteBtn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation() })
  deleteBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    deleteCommentAt(ctx)
  })

  actions.appendChild(editBtn)
  actions.appendChild(deleteBtn)
  header.appendChild(titleWrap)
  header.appendChild(actions)

  const body = document.createElement('div')
  body.className = 'comment-popover-body'
  body.textContent = ctx.comment || ''
  body.title = tEditor('点击编辑', 'Click to edit')
  body.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    openCommentPopoverEditor({ ...ctx, isEdit: true })
  })

  commentPopoverEl.appendChild(header)
  commentPopoverEl.appendChild(body)
}

function renderCommentEditorCard(ctx) {
  clearCommentTimers()
  hideSelectionCommentPill()
  isEditingCommentPopover = true
  commentPopoverEl.innerHTML = ''

  const header = document.createElement('div')
  header.className = 'comment-popover-header'

  const titleWrap = document.createElement('div')
  titleWrap.className = 'comment-popover-title'
  titleWrap.innerHTML = `${COMMENT_BUBBLE_SVG}<span>${ctx.isEdit ? tEditor('编辑注释', 'Edit Comment') : tEditor('添加注释', 'Add Comment')}</span>`
  header.appendChild(titleWrap)

  const textarea = document.createElement('textarea')
  textarea.className = 'comment-popover-textarea'
  textarea.rows = 2
  textarea.value = ctx.comment || ''
  textarea.placeholder = tEditor('输入注释内容（写入 Obsidian ==文字==%% 注释 %%）…', 'Write a comment (saved as ==text==%% comment %%)…')

  const autoResize = () => {
    textarea.style.height = 'auto'
    textarea.style.height = `${Math.min(140, Math.max(54, textarea.scrollHeight))}px`
  }
  textarea.addEventListener('input', autoResize)

  const footer = document.createElement('div')
  footer.className = 'comment-popover-footer'

  if (ctx.isEdit) {
    const deleteBtn = document.createElement('button')
    deleteBtn.type = 'button'
    deleteBtn.className = 'comment-popover-text-btn is-danger'
    deleteBtn.textContent = tEditor('删除', 'Delete')
    deleteBtn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation() })
    deleteBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      deleteCommentAt(ctx)
    })
    footer.appendChild(deleteBtn)
  } else {
    const hint = document.createElement('span')
    hint.className = 'comment-popover-hint'
    hint.textContent = tEditor('Enter 保存', 'Enter to save')
    footer.appendChild(hint)
  }

  const rightBtns = document.createElement('div')
  rightBtns.className = 'comment-popover-footer-right'

  const cancelBtn = document.createElement('button')
  cancelBtn.type = 'button'
  cancelBtn.className = 'comment-popover-text-btn'
  cancelBtn.textContent = tEditor('取消', 'Cancel')
  cancelBtn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation() })
  cancelBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    hideCommentPopover()
  })

  const saveBtn = document.createElement('button')
  saveBtn.type = 'button'
  saveBtn.className = 'comment-popover-primary-btn'
  saveBtn.textContent = tEditor('保存', 'Save')
  saveBtn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation() })
  saveBtn.addEventListener('click', (e) => {
    e.preventDefault()
    e.stopPropagation()
    saveCommentChange(ctx, textarea.value)
  })

  rightBtns.appendChild(cancelBtn)
  rightBtns.appendChild(saveBtn)
  footer.appendChild(rightBtns)

  textarea.addEventListener('keydown', (e) => {
    e.stopPropagation()
    if (e.key === 'Escape') {
      e.preventDefault()
      hideCommentPopover()
    } else if (e.key === 'Enter' && (!e.shiftKey || e.metaKey || e.ctrlKey)) {
      e.preventDefault()
      saveCommentChange(ctx, textarea.value)
    }
  })

  commentPopoverEl.appendChild(header)
  commentPopoverEl.appendChild(textarea)
  commentPopoverEl.appendChild(footer)

  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (rect) {
    positionCommentPopover(rect)
  }

  requestAnimationFrame(() => {
    autoResize()
    textarea.focus()
    textarea.setSelectionRange(textarea.value.length, textarea.value.length)
  })
}

function scheduleShowCommentPopover(ctx) {
  if (isEditingCommentPopover) return
  hideLinkPopover()
  clearTimeout(commentHideTimer)
  clearTimeout(commentHoverOpenTimer)
  if (activeCommentCtx && activeCommentCtx.element === ctx.element && !isEditingCommentPopover) {
    return
  }
  commentHoverOpenTimer = setTimeout(() => {
    if (isEditingCommentPopover) return
    activeCommentCtx = ctx
    renderCommentViewCard(ctx)
    const rect = ctx.rect || ctx.element?.getBoundingClientRect()
    if (rect) positionCommentPopover(rect)
  }, 130)
}

function openCommentPopoverEditor(ctx) {
  hideLinkPopover()
  activeCommentCtx = ctx
  renderCommentEditorCard(ctx)
}

function triggerCommentForCurrentLine() {
  const { state, view } = editor
  const { selection } = state

  // 1. 若已框选文字，直接给选中文字添加/编辑注释
  if (!selection.empty) {
    const existing = getCommentMarkAtRange(state.doc, selection.from, selection.to)
    const coords = view.coordsAtPos(selection.from)
    openCommentPopoverEditor({
      from: selection.from,
      to: selection.to,
      comment: existing || '',
      isEdit: Boolean(existing),
      rect: { left: coords.left, right: coords.right, top: coords.top, bottom: coords.bottom },
    })
    return
  }

  // 2. 光标未选区时，若位于已有注释词内则编辑它，否则自动注释当前整行
  const { $from } = selection
  for (let d = $from.depth; d >= 1; d--) {
    const node = $from.node(d)
    if (node.type.name === 'paragraph' || node.type.name === 'heading') {
      const start = $from.start(d)
      let end = $from.end(d)
      const parentText = node.textContent || ''
      const doneMatch = parentText.match(/\s*✅\s*\d{4}-\d{2}-\d{2}\s*$/)
      if (doneMatch) {
        end = Math.max(start, end - doneMatch[0].length)
      }
      if (end <= start) return
      const existing = getCommentMarkAtRange(state.doc, start, end)
      const coords = view.coordsAtPos(Math.min($from.pos, state.doc.content.size))
      openCommentPopoverEditor({
        from: start,
        to: end,
        comment: existing || '',
        isEdit: Boolean(existing),
        rect: { left: coords.left, right: coords.right, top: coords.top, bottom: coords.bottom },
      })
      return
    }
  }
}

commentPopoverEl.addEventListener('mouseenter', () => {
  clearTimeout(commentHideTimer)
})
commentPopoverEl.addEventListener('mouseleave', () => {
  scheduleHideCommentPopover(220)
})

// 监听普通链接 <a>、提及、书签的悬停，丝滑唤出模式切换浮条
const editorRootEl = document.getElementById('editor-root')

editorRootEl?.addEventListener('mouseover', (e) => {
  const rawTarget = e.target
  const el = rawTarget instanceof Element ? rawTarget : rawTarget?.parentElement
  const anchor = el?.closest?.('a')
  if (anchor && anchor.closest('.ProseMirror')) {
    const href = anchor.getAttribute('href') || anchor.href
    if (href) {
      scheduleShowLinkPopover(
        {
          mode: 'url',
          url: href,
          title: anchor.textContent || '',
          element: anchor,
        },
        false
      )
    }
    return
  }

  const commentSpan = el?.closest?.('.notion-comment-mark')
  if (commentSpan && commentSpan.closest('.ProseMirror')) {
    const comment = commentSpan.getAttribute('data-comment') || ''
    if (comment) {
      const found = findCommentMarkRangeInDoc(commentSpan, comment)
      scheduleShowCommentPopover({
        from: found?.from,
        to: found?.to,
        comment,
        element: commentSpan,
      })
    }
  }
})

editorRootEl?.addEventListener('mouseout', (e) => {
  const rawTarget = e.target
  const el = rawTarget instanceof Element ? rawTarget : rawTarget?.parentElement
  const commentSpan = el?.closest?.('.notion-comment-mark')
  if (commentSpan) {
    const related = e.relatedTarget
    if (!(related instanceof Element && (commentSpan.contains(related) || commentPopoverEl.contains(related)))) {
      scheduleHideCommentPopover(240)
    }
  }
  const interactive = el?.closest?.('a, .notion-link-mention, .notion-bookmark-card, .obsidian-wiki-link')
  if (!interactive) return
  const related = e.relatedTarget
  if (related instanceof Element && (interactive.contains(related) || linkPopoverEl.contains(related))) {
    return
  }
  scheduleHideLinkPopover(240)
})

editorRootEl?.addEventListener('mouseup', () => {
  scheduleUpdateSelectionCommentPill()
})

const onViewportScroll = () => {
  if (activePopoverCtx) hideLinkPopover()
  if (activeCommentCtx && !isEditingCommentPopover) hideCommentPopover()
  hideSelectionCommentPill()
  updateScrollEdgeFades()
}
scrollViewportEl?.addEventListener('scroll', onViewportScroll, { passive: true })
window.addEventListener('scroll', onViewportScroll, { passive: true })
window.addEventListener('resize', updateScrollEdgeFades, { passive: true })
requestAnimationFrame(updateScrollEdgeFades)

// 复选框点击时立即同步写回
document.addEventListener('change', (e) => {
  if (e.target instanceof HTMLInputElement && e.target.type === 'checkbox') {
    setTimeout(() => {
      if (isLoadingExternal) return
      clearTimeout(saveTimer)
      const md = docToMarkdown(editor.state.doc)
      lastEmittedMarkdown = md
      postToSwift({ type: 'contentChanged', markdown: md })
    }, 20)
  }
})

// 阻止浏览器默认拖放文件整页跳转（由原生 Swift 层精准接管图片与 .md 拖入）
window.addEventListener('dragover', (e) => {
  e.preventDefault()
})
window.addEventListener('drop', (e) => {
  e.preventDefault()
})

// 快捷键支持 + 按键时自动收起粘贴浮条并确保光标滚入视野
document.addEventListener('keydown', (e) => {
  if (activePopoverCtx) {
    if (e.key === 'Escape') {
      e.preventDefault()
      hideLinkPopover()
      return
    }
    if (!e.metaKey && !e.ctrlKey && !e.altKey && e.key.length === 1) {
      hideLinkPopover()
    }
  }

  // 仅当键盘输入、回车、方向键或删除键触发时才开启边缘自动跟随滚动
  if (
    !e.metaKey &&
    !e.ctrlKey &&
    (e.key === 'Enter' ||
      e.key === 'ArrowDown' ||
      e.key === 'ArrowUp' ||
      e.key === 'ArrowLeft' ||
      e.key === 'ArrowRight' ||
      e.key === 'PageDown' ||
      e.key === 'PageUp' ||
      e.key === 'Backspace' ||
      e.key === 'Delete' ||
      e.key.length === 1)
  ) {
    lastKeyboardScrollIntentAt = Date.now()
    if (e.key === 'Enter' || e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'PageDown' || e.key === 'PageUp') {
      ensureCaretVisible(editor)
    }
  }

  const meta = e.metaKey
  const alt = e.altKey
  const shift = e.shiftKey

  if (meta && alt && !shift) {
    if (e.code === 'Digit1') { e.preventDefault(); editor.chain().focus().toggleHeading({ level: 1 }).run(); return }
    if (e.code === 'Digit2') { e.preventDefault(); editor.chain().focus().toggleHeading({ level: 2 }).run(); return }
    if (e.code === 'Digit3') { e.preventDefault(); editor.chain().focus().toggleHeading({ level: 3 }).run(); return }
    if (e.code === 'Digit0') { e.preventDefault(); editor.chain().focus().setParagraph().run(); return }
  }
  if (meta && shift && !alt) {
    if (e.code === 'KeyM') { e.preventDefault(); triggerCommentForCurrentLine(); return }
    if (e.code === 'KeyL') { e.preventDefault(); editor.chain().focus().toggleTaskList().run(); return }
    if (e.code === 'KeyX') { e.preventDefault(); editor.chain().focus().toggleStrike().run(); return }
    if (e.code === 'Digit8') { e.preventDefault(); editor.chain().focus().toggleBulletList().run(); return }
    if (e.code === 'Digit7') { e.preventDefault(); editor.chain().focus().toggleOrderedList().run(); return }
  }
  if (meta && !alt && !shift && e.code === 'KeyK') {
    e.preventDefault()
    postToSwift({ type: 'toggleCommandPalette' })
  }
})

const headerRowEl = document.getElementById('note-header-row')
const headerTitleEl = document.getElementById('note-header-title')
const headerFoldBtnEl = document.getElementById('note-header-fold-btn')
let isPageFolded = false
let currentNoteTitle = ''

// 可靠拦截普通链接左键单击（兼容聚焦/失焦、任务项内部、Text 节点；拖动选区或按住 Option 时允许编辑不跳转）
let linkMouseDownPos = null
editorRootEl?.addEventListener('mousedown', (e) => {
  if (activePopoverCtx && !(e.target instanceof Element && linkPopoverEl.contains(e.target))) {
    hideLinkPopover()
  }
  if (activeCommentCtx && !(e.target instanceof Element && commentPopoverEl.contains(e.target))) {
    hideCommentPopover()
  }
  if (e.button === 0) {
    linkMouseDownPos = { x: e.clientX, y: e.clientY }
  } else {
    linkMouseDownPos = null
  }
}, true)

editorRootEl?.addEventListener('click', (e) => {
  if (e.button !== 0 || e.altKey || e.shiftKey) return
  if (linkMouseDownPos) {
    const dx = Math.abs(e.clientX - linkMouseDownPos.x)
    const dy = Math.abs(e.clientY - linkMouseDownPos.y)
    if (dx > 5 || dy > 5) return
  }
  const sel = window.getSelection()
  if (sel && !sel.isCollapsed && sel.toString().length > 0) return
  const rawTarget = e.target
  const el = rawTarget instanceof Element ? rawTarget : rawTarget?.parentElement
  const anchor = el?.closest?.('a')
  const href = anchor?.getAttribute('href') || anchor?.href
  if (anchor && href) {
    e.preventDefault()
    e.stopPropagation()
    postToSwift({ type: 'openLink', url: href })
    return
  }

  const commentSpan = el?.closest?.('.notion-comment-mark')
  if (commentSpan && commentSpan.closest('.ProseMirror')) {
    const comment = commentSpan.getAttribute('data-comment') || ''
    if (comment) {
      const found = findCommentMarkRangeInDoc(commentSpan, comment)
      openCommentPopoverEditor({
        from: found?.from,
        to: found?.to,
        comment,
        isEdit: true,
        element: commentSpan,
      })
    }
  }
}, true)

function setPageFolded(folded) {
  const wasFolded = isPageFolded
  isPageFolded = Boolean(folded)
  headerRowEl?.classList.toggle('is-folded', isPageFolded)
  editorRootEl?.classList.toggle('page-folded-hidden', isPageFolded)
  if (wasFolded && !isPageFolded && editorRootEl) {
    editorRootEl.classList.remove('page-unfolding')
    void editorRootEl.offsetWidth
    editorRootEl.classList.add('page-unfolding')
  }
}

headerFoldBtnEl?.addEventListener('click', (e) => {
  e.preventDefault()
  e.stopPropagation()
  setPageFolded(!isPageFolded)
})

function docStartsWithH1(doc) {
  if (!doc) return false
  for (let i = 0; i < doc.childCount; i++) {
    const child = doc.child(i)
    if (child.type.name === 'heading') {
      return child.attrs.level === 1
    }
    if (child.type.name === 'paragraph' && child.textContent.trim() === '' && child.childCount === 0) {
      continue
    }
    return false
  }
  return false
}

function syncHeaderTitleFromDoc(doc, resetFold) {
  if (!headerRowEl || !headerTitleEl) return
  if (resetFold) {
    setPageFolded(false)
  }
  if (!currentNoteTitle || docStartsWithH1(doc)) {
    if (isPageFolded) setPageFolded(false)
    headerTitleEl.textContent = ''
    headerRowEl.classList.add('hidden')
  } else {
    headerTitleEl.textContent = currentNoteTitle
    headerRowEl.classList.remove('hidden')
  }
}

window.ObsidianEditor = {
  loadMarkdown(markdown, noteTitle) {
    isLoadingExternal = true
    window.__obsidianExternalLoading = true
    clearTimeout(saveTimer)
    hideLinkPopover()
    hideCommentPopover()
    hideSelectionCommentPill()
    try {
      currentNoteTitle = noteTitle || ''
      const html = markdownToHtml(markdown || '')
      editorRootEl?.classList.add('note-entering')
      editor.commands.setContent(html, false)
      syncHeaderTitleFromDoc(editor.state.doc, true)
      // 若文档最末尾是书签卡片或图片，静默补一个空段，避免末尾点击出现横线光标
      if (editor.state.doc.lastChild && editor.state.doc.lastChild.type.name === 'linkBookmark') {
        const endTr = editor.state.tr.insert(editor.state.doc.content.size, editor.schema.nodes.paragraph.create())
        endTr.setMeta('preserveScroll', true)
        editor.view.dispatch(endTr)
      }
      requestAnimationFrame(() => {
        editorRootEl?.classList.remove('note-entering')
        setScrollTop(0)
        updateScrollEdgeFades()
      })
      lastEmittedMarkdown = docToMarkdown(editor.state.doc)
      postToSwift({ type: 'selectionState', state: getSelectionState(editor) })
      postToSwift({ type: 'statsChanged', ...computeTextStats(editor) })
    } finally {
      setTimeout(() => {
        isLoadingExternal = false
        window.__obsidianExternalLoading = false
      }, 40)
    }
  },

  receiveLinkMetadata(meta) {
    if (!meta) return
    deliverLinkMeta(meta)
  },

  setFontScale(scale) {
    const val = Number(scale) || 1
    document.documentElement.style.setProperty('--font-scale', String(val))
    requestAnimationFrame(updateScrollEdgeFades)
  },

  setHideCompletedTasks(hidden) {
    document.body.classList.toggle('hide-completed-tasks', Boolean(hidden))
    requestAnimationFrame(updateScrollEdgeFades)
  },

  autoSpaceCJK() {
    const { state } = editor
    const replacements = []
    const urlPattern = /https?:\/\/[^\s]+/gi

    const addSpacing = (text) => {
      const protectedTokens = []
      const masked = text.replace(urlPattern, (m) => {
        const key = `\uE000URL${protectedTokens.length}\uE001`
        protectedTokens.push(m)
        return key
      })
      let result = masked
        .replace(/([\u4e00-\u9fff])([A-Za-z0-9])/g, '$1 $2')
        .replace(/([A-Za-z0-9])([\u4e00-\u9fff])/g, '$1 $2')
      result = result.replace(/\uE000URL(\d+)\uE001/g, (_, idx) => protectedTokens[Number(idx)] || '')
      return result
    }

    state.doc.descendants((node, pos) => {
      if (node.type.name === 'codeBlock') return false
      if (!node.isText || !node.text) return
      const hasSkipMark = node.marks?.some((m) => m.type.name === 'code' || m.type.name === 'link')
      if (hasSkipMark) return
      const next = addSpacing(node.text)
      if (next !== node.text) {
        replacements.push({ from: pos, to: pos + node.text.length, text: next })
      }
    })

    if (replacements.length === 0) return false
    const tr = state.tr
    for (let i = replacements.length - 1; i >= 0; i--) {
      const item = replacements[i]
      tr.insertText(item.text, item.from, item.to)
    }
    editor.view.dispatch(tr)
    editor.commands.focus()
    return true
  },

  setLocale(lang) {
    window.__obsidianLocale = String(lang || '').toLowerCase().startsWith('zh') ? 'zh' : 'en'
    document.documentElement.lang = window.__obsidianLocale === 'zh' ? 'zh-CN' : 'en'
    if (headerFoldBtnEl) {
      headerFoldBtnEl.title = tEditor('折叠 / 展开全部内容', 'Collapse / expand all content')
    }
    document.querySelectorAll('.raycast-image-hint').forEach((el) => {
      el.textContent = tEditor('双击以快速查看', 'Double-click for Quick Look')
    })
    document.querySelectorAll('.heading-fold-btn').forEach((el) => {
      if (el !== headerFoldBtnEl) {
        el.title = tEditor('折叠 / 展开标题内容', 'Collapse / expand section')
      }
    })
    document.querySelectorAll('.raycast-code-copy-btn').forEach((el) => {
      el.title = tEditor('复制代码', 'Copy code')
    })
    document.querySelectorAll('.block-drag-handle').forEach((el) => {
      const label = tEditor('拖动以移动位置', 'Drag to move')
      el.title = label
      el.setAttribute('aria-label', label)
    })
    syncSelectionCommentPillLabel()
    refreshCodeBlockLocaleLabels()
    const tr = editor.view.state.tr
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
  },

  getMarkdown() {
    return docToMarkdown(editor.state.doc)
  },

  focus(position) {
    if (position === 'end') {
      editor.commands.focus('end')
    } else {
      editor.commands.focus()
    }
  },

  execCommand(cmd, value) {
    const chain = editor.chain().focus()
    switch (cmd) {
      case 'paragraph':
        chain.setParagraph().run()
        break
      case 'heading':
        chain.toggleHeading({ level: Number(value) || 1 }).run()
        break
      case 'bold':
        chain.toggleBold().run()
        break
      case 'italic':
        chain.toggleItalic().run()
        break
      case 'strike':
        chain.toggleStrike().run()
        break
      case 'underline':
        chain.toggleUnderline().run()
        break
      case 'code':
        chain.toggleCode().run()
        break
      case 'codeBlock':
        chain.toggleCodeBlock().run()
        break
      case 'blockquote':
        chain.toggleBlockquote().run()
        break
      case 'taskList':
        chain.toggleTaskList().run()
        break
      case 'bulletList':
        chain.toggleBulletList().run()
        break
      case 'orderedList':
        chain.toggleOrderedList().run()
        break
      case 'link':
        if (value) {
          const href = String(value)
          if (editor.state.selection.empty && !editor.isActive('link')) {
            const linkMark = editor.schema.marks.link.create({ href })
            const textNode = editor.schema.text(href, [linkMark])
            const tr = editor.state.tr.replaceSelectionWith(textNode, false)
            editor.view.dispatch(tr)
            editor.commands.focus()
          } else {
            chain.extendMarkRange('link').setLink({ href }).run()
          }
        } else {
          chain.extendMarkRange('link').unsetLink().run()
        }
        break
      case 'image':
        if (value) {
          chain.setImage({ src: String(value) }).run()
        }
        break
      case 'hr':
        chain.setHorizontalRule().run()
        break
      case 'autoSpace':
        window.ObsidianEditor.autoSpaceCJK()
        break
      case 'undo':
        chain.undo().run()
        break
      case 'redo':
        chain.redo().run()
        break
    }
  },
}

postToSwift({ type: 'ready' })
