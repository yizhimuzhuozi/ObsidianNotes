import './style.css'
import { Editor, Extension } from '@tiptap/core'
import { Plugin, PluginKey, TextSelection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import StarterKit from '@tiptap/starter-kit'
import TaskList from '@tiptap/extension-task-list'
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
  createSlashCommandKeyHandler,
  ObsidianBlockId,
  ObsidianTaskItem,
  FoldableList,
  setFoldableListNoteKey,
  getFoldedListKeys,
  unfoldListItemsContainingPos,
  animatePageFadeFold,
  cancelFoldAnimationFor,
  COMMENT_BUBBLE_SVG,
  COMMENT_ADD_SVG,
  WIKI_LINK_ACTION_SVG,
  formatWikiLinkDisplay,
  parseWikiLinkRaw,
  deliverLinkMeta,
  getCachedLinkMeta,
  normalizeUrlKey,
  refreshCodeBlockLocaleLabels,
  refreshTaskStatusLocaleLabels,
  tEditor,
} from './extensions.js'

window.__obsidianLocale = (navigator.language || '').toLowerCase().startsWith('zh') ? 'zh' : 'en'
document.documentElement.lang = window.__obsidianLocale === 'zh' ? 'zh-CN' : 'en'

let isLoadingExternal = false
let saveTimer = null
let lastEmittedMarkdown = ''
let isEditingHeaderTitle = false
let headerTitleComposing = false

const slashMenuState = {
  open: false,
  mode: 'slash', // 'slash' | 'shortcut'
  query: '',
  selectedIndex: 0,
  slashRange: null, // { from, to } 仅 slash 模式有效
  savedSelection: null, // { from, to } 仅 shortcut 模式有效
  dismissedSlashPos: null,
  filteredItems: [],
}

const wikiMentionState = {
  open: false,
  mode: 'mention', // 'mention' | 'selection'
  stage: 'note',   // 'note' | 'heading' | 'block'
  mentionRange: null, // { from, to }
  selectionRange: null, // { from, to, alias }
  anchorRect: null, // 记住触发位置，异步数据到达撑高菜单时自动重定位防遮挡
  noteQuery: '',
  targetQuery: '',
  selectedNote: null, // { path, title, linkTarget, isCurrent }
  restoreNotePath: null, // 按 ← 返回笔记列表时自动恢复之前高亮的那篇笔记
  items: [],
  lastNotesCache: [],
  selectedIndex: 0,
  dismissedAtPos: null,
  reqId: 0,
  pendingBlockInsert: null,
}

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

const RaycastImage = createRaycastImage({
  onQuickLook: (rawSrc) => postToSwift({ type: 'quickLookImage', src: rawSrc }),
  onHoverNode: (info) => scheduleShowLinkPopover(info, false),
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
  onOpenWikiLink: (target, alias, forceObsidian, openInNewWindow) =>
    postToSwift({
      type: 'openWikiLink',
      target,
      alias,
      forceObsidian: Boolean(forceObsidian),
      openInNewWindow: Boolean(openInNewWindow),
    }),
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
let lastUserScrollIntentAt = 0
let isProgrammaticCaretScroll = false

function cancelPendingCaretScroll() {
  cancelAnimationFrame(caretScrollRAF)
  caretScrollRAF = null
}

function markUserScrollIntent() {
  lastUserScrollIntentAt = Date.now()
  lastKeyboardScrollIntentAt = 0
  cancelPendingCaretScroll()
}

function shouldAllowAutoScrollToCaret() {
  if (isLoadingExternal) return false
  const now = Date.now()
  if (now - lastUserScrollIntentAt <= 400) return false
  return now - lastKeyboardScrollIntentAt <= 260
}

/**
 * 光标边缘平滑跟随滚动：
 * 仅在用户通过键盘（回车、方向键、打字）移动光标后的短暂窗口内触发，
 * 并在用户主动滚动（触控板/滚轮）时立即取消，避免把视口拉回底部光标位置。
 */
let caretScrollRAF = null
function ensureCaretVisible(ed) {
  if (!ed || !ed.isFocused || !shouldAllowAutoScrollToCaret()) return
  cancelPendingCaretScroll()
  caretScrollRAF = requestAnimationFrame(() => {
    caretScrollRAF = null
    if (!ed || !ed.isFocused || !shouldAllowAutoScrollToCaret()) return
    try {
      const sel = ed.state.selection
      if (!sel || !ed.view) return
      const coords = ed.view.coordsAtPos(sel.head)
      if (!coords) return
      const bottomSafeMargin = 96 // 避开底部悬浮玻璃工具栏与渐隐区
      const topSafeMargin = 78 // 避开顶部悬浮标题栏与渐隐区
      const vh = window.innerHeight
      let delta = 0
      if (coords.bottom > vh - bottomSafeMargin) {
        delta = coords.bottom - (vh - bottomSafeMargin) + 14
      } else if (coords.top < topSafeMargin) {
        delta = coords.top - topSafeMargin - 14
      }
      if (delta !== 0) {
        isProgrammaticCaretScroll = true
        scrollByY(delta)
        requestAnimationFrame(() => {
          isProgrammaticCaretScroll = false
        })
      }
    } catch {}
  })
}

function isStandaloneUrl(text) {
  const trimmed = String(text || '').trim()
  if (!trimmed || /\s/.test(trimmed)) return false
  return /^https?:\/\/[^\s<>"{}|\\^`[\]]+$/i.test(trimmed)
}

function looksLikeMarkdown(text) {
  const s = String(text || '')
  if (!s.trim()) return false
  // 块级 Markdown 特征（任意一行命中即视为 Markdown 粘贴）
  if (/(^|\n)\s{0,3}#{1,6}\s+\S/.test(s)) return true
  if (/(^|\n)\s*[-*+]\s+\[[ xX\/!-]\](\s|$)/.test(s)) return true
  if (/(^|\n)\s*[-*+]\s+\S/.test(s)) return true
  if (/(^|\n)\s*\d+\.\s+\S/.test(s)) return true
  if (/(^|\n)\s*>\s+\S/.test(s)) return true
  if (/(^|\n)\s*```/.test(s)) return true
  if (/(^|\n)\s*---\s*(\n|$)/.test(s)) return true
  // 行内 Markdown 特征：链接/书签/提及/图片/粗体/删除线/双链
  if (/\[[^\]]+\]\([^)\s]+(?:\s+"[^"]*")?\)/.test(s)) return true
  if (/\[\[[^\]\n]+\]\]/.test(s)) return true
  if (/!\[[^\]]*\]\([^)]+\)/.test(s)) return true
  if (/\*\*[^*\n]+\*\*/.test(s)) return true
  if (/~~[^~\n]+~~/.test(s)) return true
  return false
}

const SlashCommandKeyHandler = createSlashCommandKeyHandler((_view, event) => {
  if (handleWikiMentionEditorKeyDown(event)) return true
  return handleSlashMenuEditorKeyDown(event)
})

const calendarJumpHighlightKey = new PluginKey('calendarJumpHighlight')
const searchHighlightKey = new PluginKey('searchHighlight')

function collectSearchMatches(doc, rawQuery) {
  const query = String(rawQuery || '')
  if (!query) return []
  const lowerQuery = query.toLowerCase()
  const hideCompleted = document.body.classList.contains('hide-completed-tasks')
  const matches = []

  doc.descendants((node, pos) => {
    if (
      hideCompleted &&
      node.type.name === 'taskItem' &&
      (Boolean(node.attrs.checked) || node.attrs.status === 'cancelled')
    ) {
      return false
    }
    if (!node.isTextblock) return

    const chars = []
    const positions = []

    node.descendants((child, childOffset) => {
      const childAbsPos = pos + 1 + childOffset
      if (child.isText && child.text) {
        const text = child.text
        // 跳过 EmojiSoftener 视觉隐藏的完成日期与定时日期，避免出现看不见的幽灵匹配
        const hiddenRanges = []
        const metaDateRegex = /(\s*)(?:✅\s*\d{4}-\d{2}-\d{2}|(?:📅|⏳)\s*\d{4}-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?)/g
        let m
        while ((m = metaDateRegex.exec(text)) !== null) {
          hiddenRanges.push([m.index, m.index + m[0].length])
        }
        let hIdx = 0
        for (let i = 0; i < text.length; i++) {
          while (hIdx < hiddenRanges.length && i >= hiddenRanges[hIdx][1]) {
            hIdx += 1
          }
          if (hIdx < hiddenRanges.length && i >= hiddenRanges[hIdx][0] && i < hiddenRanges[hIdx][1]) {
            continue
          }
          chars.push(text[i])
          positions.push(childAbsPos + i)
        }
      } else if (child.isInline) {
        // 用不可匹配哨兵隔开行内原子节点，防止左右文字错误拼接匹配
        chars.push('\uFFFC')
        positions.push(-1)
      }
    })

    if (chars.length === 0) return
    const lowerBlock = chars.join('').toLowerCase()
    let cursor = 0
    while (cursor <= lowerBlock.length - lowerQuery.length) {
      const idx = lowerBlock.indexOf(lowerQuery, cursor)
      if (idx === -1) break
      const from = positions[idx]
      const endPos = positions[idx + lowerQuery.length - 1]
      if (from >= 0 && endPos >= 0) {
        matches.push({ from, to: endPos + 1 })
      }
      cursor = idx + lowerQuery.length
    }
    return false
  })

  return matches
}

function buildSearchDecorations(doc, matches, activeIndex) {
  if (!matches || matches.length === 0) return DecorationSet.empty
  const decos = []
  for (let i = 0; i < matches.length; i++) {
    const m = matches[i]
    if (m.from < 0 || m.to > doc.content.size || m.from >= m.to) continue
    decos.push(
      Decoration.inline(m.from, m.to, {
        class: i === activeIndex ? 'search-match search-match-active' : 'search-match',
      })
    )
  }
  return DecorationSet.create(doc, decos)
}

let lastPostedFindStateKey = ''
function notifySwiftFindState(pluginState) {
  const total = pluginState?.matches?.length || 0
  const current = total > 0 && pluginState.activeIndex >= 0 ? pluginState.activeIndex : -1
  const key = `${total}:${current}`
  if (key === lastPostedFindStateKey) return
  lastPostedFindStateKey = key
  postToSwift({ type: 'findStateChanged', total, current })
}

let searchScrollRAF = null
function scrollToActiveSearchMatch(match, smooth = true) {
  if (!match || !editor || editor.isDestroyed) return
  if (isPageFolded) {
    setPageFolded(false)
  }
  unfoldHeadingsContainingPos(match.from)
  unfoldListItemsContainingPos(editor, match.from)

  cancelAnimationFrame(searchScrollRAF)
  searchScrollRAF = requestAnimationFrame(() => {
    searchScrollRAF = null
    if (!editor || editor.isDestroyed) return
    let rect = null
    const activeEl = editor.view?.dom?.querySelector('.search-match-active')
    if (activeEl) {
      const r = activeEl.getBoundingClientRect()
      if (r && (r.width > 0 || r.height > 0)) {
        rect = { top: r.top, bottom: r.bottom }
      }
    }
    if (!rect) {
      try {
        const coords = editor.view.coordsAtPos(match.from)
        if (coords) {
          rect = { top: coords.top, bottom: coords.bottom }
        }
      } catch {}
    }
    if (!rect) return

    const vh = window.innerHeight
    const topSafe = 138
    const bottomSafe = 96
    if (rect.top >= topSafe && rect.bottom <= vh - bottomSafe) {
      return
    }
    const desiredTop = Math.max(142, Math.round(vh * 0.34))
    const nextTop = Math.max(0, getScrollTop() + rect.top - desiredTop)
    if (scrollViewportEl) {
      scrollViewportEl.scrollTo({ top: nextTop, behavior: smooth ? 'smooth' : 'auto' })
    } else {
      window.scrollTo({ top: nextTop, behavior: smooth ? 'smooth' : 'auto' })
    }
    requestAnimationFrame(updateScrollEdgeFades)
  })
}

const SearchHighlight = Extension.create({
  name: 'searchHighlight',
  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: searchHighlightKey,
        state: {
          init() {
            return {
              query: '',
              matches: [],
              activeIndex: -1,
              decorations: DecorationSet.empty,
            }
          },
          apply(tr, prev, _oldState, newState) {
            const meta = tr.getMeta(searchHighlightKey)
            if (meta) {
              if (meta.type === 'clear') {
                return {
                  query: '',
                  matches: [],
                  activeIndex: -1,
                  decorations: DecorationSet.empty,
                }
              }
              if (meta.type === 'setQuery') {
                const nextQuery = String(meta.query || '')
                if (!nextQuery) {
                  return {
                    query: '',
                    matches: [],
                    activeIndex: -1,
                    decorations: DecorationSet.empty,
                  }
                }
                const matches = collectSearchMatches(newState.doc, nextQuery)
                const activeIndex = matches.length > 0 ? 0 : -1
                return {
                  query: nextQuery,
                  matches,
                  activeIndex,
                  decorations: buildSearchDecorations(newState.doc, matches, activeIndex),
                }
              }
              if (meta.type === 'step') {
                if (!prev.query || prev.matches.length === 0) return prev
                const count = prev.matches.length
                const delta = meta.delta >= 0 ? 1 : -1
                const nextIndex = (prev.activeIndex + delta + count) % count
                return {
                  ...prev,
                  activeIndex: nextIndex,
                  decorations: buildSearchDecorations(newState.doc, prev.matches, nextIndex),
                }
              }
              if (meta.type === 'refresh') {
                if (!prev.query) return prev
                const matches = collectSearchMatches(newState.doc, prev.query)
                const preferred = typeof meta.preferredIndex === 'number' ? meta.preferredIndex : prev.activeIndex
                const activeIndex = matches.length > 0
                  ? Math.max(0, Math.min(preferred < 0 ? 0 : preferred, matches.length - 1))
                  : -1
                return {
                  query: prev.query,
                  matches,
                  activeIndex,
                  decorations: buildSearchDecorations(newState.doc, matches, activeIndex),
                }
              }
            }

            if (tr.docChanged && prev.query) {
              const matches = collectSearchMatches(newState.doc, prev.query)
              const prevIdx = prev.activeIndex < 0 ? 0 : prev.activeIndex
              const activeIndex = matches.length > 0 ? Math.min(prevIdx, matches.length - 1) : -1
              return {
                query: prev.query,
                matches,
                activeIndex,
                decorations: buildSearchDecorations(newState.doc, matches, activeIndex),
              }
            }

            return prev
          },
        },
        props: {
          decorations(state) {
            return this.getState(state)?.decorations || DecorationSet.empty
          },
        },
      }),
    ]
  },
})

const CalendarJumpHighlight = Extension.create({
  name: 'calendarJumpHighlight',
  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: calendarJumpHighlightKey,
        state: {
          init() {
            return DecorationSet.empty
          },
          apply(tr, old) {
            const meta = tr.getMeta(calendarJumpHighlightKey)
            if (meta === null) return DecorationSet.empty
            if (meta && typeof meta.from === 'number' && typeof meta.to === 'number') {
              return DecorationSet.create(tr.doc, [
                Decoration.node(meta.from, meta.to, { class: 'calendar-jump-highlight' }),
              ])
            }
            return tr.docChanged ? old.map(tr.mapping, tr.doc) : old
          },
        },
        props: {
          decorations(state) {
            return this.getState(state)
          },
        },
      }),
    ]
  },
})

const editor = new Editor({
  element: document.getElementById('editor-root'),
  extensions: [
    SlashCommandKeyHandler,
    CalendarJumpHighlight,
    SearchHighlight,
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
    ObsidianTaskItem.configure({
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
    ObsidianBlockId,
    FoldableList,
    BlockDragHandle,
  ],
  content: '<p></p>',
  autofocus: false,
  onUpdate({ editor, transaction }) {
    if (isLoadingExternal || transaction?.getMeta('headingFoldOnly') || transaction?.getMeta('listFoldOnly')) return
    // 检测是否通过键盘 Backspace / 剪切删除了包含 #^blockId 的双链，自动清理无人引用的孤立 blockId
    if (transaction?.docChanged && transaction.before) {
      handleRemovedWikiLinksInTransaction(transaction.before, editor.state.doc)
    }
    syncHeaderTitleFromDoc(editor.state.doc, false)
    postToSwift({ type: 'statsChanged', ...computeTextStats(editor) })
    if (!transaction?.getMeta('preserveScroll')) {
      ensureCaretVisible(editor)
    }
    updateSlashMenuFromEditor()
    updateWikiMentionFromEditor()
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
    if (slashMenuState.open && slashMenuState.mode === 'slash') {
      updateSlashMenuFromEditor()
    }
    if (wikiMentionState.open && wikiMentionState.mode === 'mention') {
      updateWikiMentionFromEditor()
    }
    requestAnimationFrame(updateScrollEdgeFades)
  },
  onTransaction({ editor, transaction }) {
    postToSwift({ type: 'selectionState', state: getSelectionState(editor) })
    const findState = searchHighlightKey.getState(editor.state)
    if (findState) {
      notifySwiftFindState(findState)
    }
    if (
      !isLoadingExternal &&
      !window.__obsidianExternalLoading &&
      (transaction?.getMeta('headingFoldOnly') || transaction?.getMeta('listFoldOnly'))
    ) {
      scheduleEmitFoldStateToSwift()
    }
  },
  editorProps: {
    scrollThreshold: { top: 76, bottom: 96, left: 0, right: 0 },
    scrollMargin: { top: 76, bottom: 96, left: 0, right: 0 },
    // 统一由 ensureCaretVisible 控制键盘输入时的光标跟随，
    // 彻底阻止 ProseMirror 在 DOM 同步、IME 提交或用户滚动期间把页面强行拉回光标位置。
    handleScrollToSelection: () => true,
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

      // 粘贴 Markdown 文本：在代码块外直接实时解析渲染，无需切换文档
      // 必须关闭 insertContent 默认的 preserveWhitespace: 'full'，否则 HTML 标签间的换行会变成多余空行
      if (!editor.isActive('codeBlock') && plain && looksLikeMarkdown(plain)) {
        event.preventDefault()
        const html = markdownToHtml(plain)
        editor.chain().focus().insertContent(html, {
          parseOptions: { preserveWhitespace: false },
        }).run()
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
let activePopoverTargetEl = null
let popoverHideTimer = null
let popoverHoverOpenTimer = null
let popoverAutoDismissTimer = null
let isNativeLinkPopoverHovered = false
let linkPopoverSessionToken = 0
let activeLinkRenameKind = 'link'

function serializeAnchorRect(rect) {
  if (!rect) return { left: 0, right: 0, top: 0, bottom: 0 }
  return {
    left: Number(rect.left) || 0,
    right: Number(rect.right) || 0,
    top: Number(rect.top) || 0,
    bottom: Number(rect.bottom) || 0,
  }
}

function clearPopoverTimers() {
  clearTimeout(popoverHideTimer)
  clearTimeout(popoverHoverOpenTimer)
  clearTimeout(popoverAutoDismissTimer)
}

function setActivePopoverTargetEl(el) {
  if (activePopoverTargetEl && activePopoverTargetEl !== el) {
    activePopoverTargetEl.classList.remove('is-popover-target')
  }
  activePopoverTargetEl = el instanceof Element ? el : null
  if (activePopoverTargetEl) {
    activePopoverTargetEl.classList.add('is-popover-target')
  }
}

function hideLinkPopover() {
  clearPopoverTimers()
  isRenamingInPopover = false
  isNativeLinkPopoverHovered = false
  activePopoverCtx = null
  setActivePopoverTargetEl(null)
  linkPopoverEl.classList.add('hidden')
  linkPopoverEl.classList.remove('visible')
  postToSwift({ type: 'linkPopover', visible: false })
}

function scheduleHideLinkPopover(delay = 220) {
  if (isRenamingInPopover || isNativeLinkPopoverHovered) return
  clearTimeout(popoverHoverOpenTimer)
  clearTimeout(popoverHideTimer)
  popoverHideTimer = setTimeout(() => {
    if (!isRenamingInPopover && !isNativeLinkPopoverHovered) hideLinkPopover()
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
  // 兜底：若 DOM 节点已更新导致 posAtDOM 未命中，则在文档中匹配同 href 链接段
  let fallback = null
  let foundRange = null
  state.doc.descendants((node, pos) => {
    if (foundRange) return false
    if (!node.isText) return
    const lm = node.marks?.find((m) => m.type.name === 'link' && m.attrs.href === url)
    if (lm) {
      foundRange = { from: pos, to: pos + node.nodeSize, text: node.text || '' }
      return false
    }
  })
  return foundRange || fallback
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
    const isRangeWhitespaceOnly = (doc, start, end) => {
      if (end <= start) return true
      let empty = true
      doc.nodesBetween(start, end, (node) => {
        if (!empty) return false
        if (!node.isText && node.isInline) {
          empty = false
        }
      })
      return empty && doc.textBetween(start, end).trim() === ''
    }
    const $from = state.doc.resolve(from)
    const parent = $from.parent
    const isTopLevelParagraph = $from.depth === 1 && parent.type.name === 'paragraph'
    const onlyThisLinkInParent =
      parent.type.name === 'paragraph' &&
      isRangeWhitespaceOnly(state.doc, $from.start(), from) &&
      isRangeWhitespaceOnly(state.doc, to, $from.end())

    const paraDepth = $from.depth
    const containerNode = paraDepth >= 2 ? $from.node(paraDepth - 1) : null
    const isDirectInBlockquote = containerNode?.type?.name === 'blockquote'
    const isDirectInListItem =
      containerNode &&
      (containerNode.type.name === 'listItem' || containerNode.type.name === 'taskItem')

    if (isTopLevelParagraph && onlyThisLinkInParent) {
      // 独占顶层整段：直接替换为书签卡片
      tr = tr.replaceWith($from.before(1), $from.after(1), bookmarkNode)
    } else if (isDirectInBlockquote && onlyThisLinkInParent) {
      // 引用块内独占整段：直接替换为书签卡片（blockquote 支持 block+）
      tr = tr.replaceWith($from.before(paraDepth), $from.after(paraDepth), bookmarkNode)
    } else if (isDirectInListItem && onlyThisLinkInParent && containerNode.childCount === 1 && paraDepth >= 3) {
      // 列表项内独占整个列表项：移除空列表项，把书签直接放到原位，避免留下孤零零的空圆点行 `• |`
      const itemDepth = paraDepth - 1
      const listDepth = itemDepth - 1
      const listNode = $from.node(listDepth)
      const itemIndex = $from.index(listDepth)
      const itemFrom = $from.before(itemDepth)
      const itemTo = $from.after(itemDepth)
      const listFrom = $from.before(listDepth)
      const listTo = $from.after(listDepth)

      if (listNode.childCount === 1) {
        // 当前列表只有这一项（含嵌套子列表场景）：直接用书签卡片替换整个列表
        tr = tr.replaceWith(listFrom, listTo, bookmarkNode)
      } else if (itemIndex === 0) {
        // 列表第一项：删掉该项并在列表前插入书签
        tr = tr.delete(itemFrom, itemTo)
        tr = tr.insert(tr.mapping.map(listFrom), bookmarkNode)
      } else if (itemIndex === listNode.childCount - 1) {
        // 列表最后一项：删掉该项并在列表后插入书签
        tr = tr.delete(itemFrom, itemTo)
        tr = tr.insert(tr.mapping.map(listTo), bookmarkNode)
      } else {
        // 列表中间项：原地拆分为 [前半列表, 书签卡片, 后半列表]
        const beforeItems = []
        const afterItems = []
        listNode.forEach((child, _offset, idx) => {
          if (idx < itemIndex) beforeItems.push(child)
          else if (idx > itemIndex) afterItems.push(child)
        })
        const beforeList = listNode.type.create(listNode.attrs, beforeItems)
        const afterAttrs =
          listNode.type.name === 'orderedList'
            ? { ...listNode.attrs, start: (listNode.attrs.start || 1) + beforeItems.length }
            : listNode.attrs
        const afterList = listNode.type.create(afterAttrs, afterItems)
        tr = tr.replaceWith(listFrom, listTo, [beforeList, bookmarkNode, afterList])
      }
    } else if ($from.depth >= 1) {
      // 查找是否在 taskItem / listItem / blockquote 中：若是，直接插在当前段落紧下方（留在当前项内部，绝不跑去整个列表底部）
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
  activeLinkRenameKind = 'link'
  linkPopoverSessionToken += 1

  const cached = getCachedLinkMeta(ctx.url)
  const initialTitle =
    (ctx.title && ctx.title !== ctx.url ? ctx.title : '') ||
    cached?.title ||
    ctx.url

  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (!rect) return
  postToSwift({
    type: 'linkPopover',
    visible: true,
    kind: 'rename',
    renameKind: 'link',
    renameInitialValue: initialTitle,
    renamePlaceholder: tEditor('输入自定义显示名称…', 'Custom display name…'),
    anchor: serializeAnchorRect(rect),
    preferBelow: false,
    sessionToken: linkPopoverSessionToken,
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
  activeLinkRenameKind = 'wikiTarget'
  linkPopoverSessionToken += 1

  const rawValue = ctx.alias ? `${ctx.target}|${ctx.alias}` : (ctx.target || '')
  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (!rect) return
  postToSwift({
    type: 'linkPopover',
    visible: true,
    kind: 'rename',
    renameKind: 'wikiTarget',
    renameInitialValue: rawValue,
    renamePlaceholder: tEditor('笔记名 或 笔记名|显示名', 'Note or Note|Alias'),
    anchor: serializeAnchorRect(rect),
    preferBelow: false,
    sessionToken: linkPopoverSessionToken,
  })
}

function extractBlockIdRefsFromDoc(doc) {
  const refs = []
  doc.descendants((node) => {
    if (node.type.name !== 'wikiLink') return
    const target = String(node.attrs?.target || '').trim()
    const match = target.match(/^(.*?)#\^([A-Za-z0-9-]+)$/)
    if (match) {
      refs.push({
        notePrefix: match[1].trim(),
        blockId: match[2].trim(),
      })
    }
  })
  return refs
}

function cleanupLocalOrphanBlockId(blockId) {
  const cleanId = String(blockId || '').trim()
  if (!cleanId) return
  const { state } = editor
  const lowerId = cleanId.toLowerCase()

  // 若当前文档内仍有其他双链引用此 blockId，保留它
  const remainingRefs = extractBlockIdRefsFromDoc(state.doc)
  const stillUsedLocally = remainingRefs.some((r) => {
    if (r.blockId.toLowerCase() !== lowerId) return false
    return !r.notePrefix || r.notePrefix.toLowerCase() === currentNoteTitle.toLowerCase()
  })
  if (stillUsedLocally) return

  let tr = state.tr
  let changed = false
  const tailRegex = new RegExp(`\\s*\\^${cleanId.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*$`, 'i')

  state.doc.descendants((node, pos) => {
    if (node.type.name !== 'paragraph' && node.type.name !== 'heading') return
    if (node.attrs?.blockId && String(node.attrs.blockId).toLowerCase() === lowerId) {
      tr = tr.setNodeMarkup(pos, undefined, { ...node.attrs, blockId: '' })
      changed = true
    }
    // 兼容清理旧版可能残留在行尾文本（甚至被误插进链接末尾）的 ^blockId
    const lastChild = node.lastChild
    if (lastChild && lastChild.isText && lastChild.text && tailRegex.test(lastChild.text)) {
      const m = lastChild.text.match(tailRegex)
      if (m) {
        const endPos = pos + 1 + node.content.size
        const delFrom = tr.mapping.map(endPos - m[0].length)
        const delTo = tr.mapping.map(endPos)
        if (delTo > delFrom) {
          tr = tr.delete(delFrom, delTo)
          changed = true
        }
      }
    }
  })

  if (changed) {
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
  }
}

function handleRemovedWikiLinksInTransaction(beforeDoc, afterDoc) {
  const beforeRefs = extractBlockIdRefsFromDoc(beforeDoc)
  if (beforeRefs.length === 0) return
  const afterRefs = extractBlockIdRefsFromDoc(afterDoc)

  const afterKeyCounts = new Map()
  for (const r of afterRefs) {
    const key = `${r.notePrefix.toLowerCase()}||${r.blockId.toLowerCase()}`
    afterKeyCounts.set(key, (afterKeyCounts.get(key) || 0) + 1)
  }

  const seenRemoved = new Set()
  for (const r of beforeRefs) {
    const key = `${r.notePrefix.toLowerCase()}||${r.blockId.toLowerCase()}`
    if ((afterKeyCounts.get(key) || 0) > 0 || seenRemoved.has(key)) continue
    seenRemoved.add(key)

    const isCurrentNote = !r.notePrefix || r.notePrefix.toLowerCase() === currentNoteTitle.toLowerCase()
    if (isCurrentNote) {
      queueMicrotask(() => cleanupLocalOrphanBlockId(r.blockId))
    } else {
      const latestMd = docToMarkdown(afterDoc)
      postToSwift({
        type: 'cleanupOrphanBlockId',
        targetNote: r.notePrefix,
        blockId: r.blockId,
        markdown: latestMd,
      })
    }
  }
}

function unlinkWikiLinkNode(ctx) {
  if (!ctx) {
    hideLinkPopover()
    return
  }
  const { state, schema } = editor
  const pos = typeof ctx.pos === 'number' ? ctx.pos : null
  if (pos !== null) {
    const node = state.doc.nodeAt(pos)
    if (node && node.type.name === 'wikiLink') {
      const savedScrollY = getScrollTop()
      const plainText = formatWikiLinkDisplay(node.attrs.target, node.attrs.alias) || node.attrs.target || ''
      let tr = state.tr
      if (plainText) {
        tr = tr.replaceWith(pos, pos + node.nodeSize, schema.text(plainText))
      } else {
        tr = tr.delete(pos, pos + node.nodeSize)
      }
      tr.setMeta('preserveScroll', true)
      editor.view.dispatch(tr)
      if (Math.abs(getScrollTop() - savedScrollY) > 1) {
        setScrollTop(savedScrollY)
      }
    }
  }
  hideLinkPopover()
}

function deleteWikiLinkNode(ctx) {
  if (!ctx) {
    hideLinkPopover()
    return
  }
  const { state } = editor
  const pos = typeof ctx.pos === 'number' ? ctx.pos : null
  if (pos !== null) {
    const node = state.doc.nodeAt(pos)
    if (node && node.type.name === 'wikiLink') {
      const savedScrollY = getScrollTop()
      const tr = state.tr.delete(pos, pos + node.nodeSize)
      tr.setMeta('preserveScroll', true)
      editor.view.dispatch(tr)
      if (Math.abs(getScrollTop() - savedScrollY) > 1) {
        setScrollTop(savedScrollY)
      }
    }
  }
  hideLinkPopover()
}

function updateWikiLinkAlias(ctx, newAlias) {
  if (!ctx) {
    hideLinkPopover()
    return
  }
  const cleanedAlias = String(newAlias || '').trim()
  const { state } = editor
  const pos = typeof ctx.pos === 'number' ? ctx.pos : null
  if (pos !== null) {
    const node = state.doc.nodeAt(pos)
    if (node && node.type.name === 'wikiLink') {
      const savedScrollY = getScrollTop()
      const tr = state.tr.setNodeMarkup(pos, undefined, {
        ...node.attrs,
        alias: cleanedAlias,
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

function renderWikiLinkAliasEditInPopover(ctx) {
  clearPopoverTimers()
  isRenamingInPopover = true
  activeLinkRenameKind = 'wikiAlias'
  linkPopoverSessionToken += 1

  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (!rect) return
  postToSwift({
    type: 'linkPopover',
    visible: true,
    kind: 'rename',
    renameKind: 'wikiAlias',
    renameInitialValue: ctx.alias || '',
    renamePlaceholder: tEditor('自定义显示名（留空恢复默认）', 'Display name (blank for default)'),
    anchor: serializeAnchorRect(rect),
    preferBelow: false,
    sessionToken: linkPopoverSessionToken,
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
      postToSwift({ type: 'openWikiLink', target: ctx.target, alias: ctx.alias || '', forceObsidian: true, openInNewWindow: false })
      hideLinkPopover()
    })
    linkPopoverEl.appendChild(openObsidianBtn)

    const divider = document.createElement('span')
    divider.className = 'link-popover-divider'
    linkPopoverEl.appendChild(divider)

    const renameAliasBtn = document.createElement('button')
    renameAliasBtn.type = 'button'
    renameAliasBtn.className = 'link-popover-icon-btn'
    renameAliasBtn.title = tEditor('修改双链显示名', 'Rename display text')
    renameAliasBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M11.4 2.4L13.6 4.6L5.4 12.8L2.5 13.5L3.2 10.6L11.4 2.4Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>`
    renameAliasBtn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    renameAliasBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      renderWikiLinkAliasEditInPopover(ctx)
    })
    linkPopoverEl.appendChild(renameAliasBtn)

    const editBtn = document.createElement('button')
    editBtn.type = 'button'
    editBtn.className = 'link-popover-icon-btn'
    editBtn.title = tEditor('编辑双链目标', 'Edit WikiLink target')
    editBtn.innerHTML = WIKI_LINK_ACTION_SVG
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

    const unlinkBtn = document.createElement('button')
    unlinkBtn.type = 'button'
    unlinkBtn.className = 'link-popover-icon-btn'
    unlinkBtn.title = tEditor('取消双链（保留文字）', 'Unlink (keep text)')
    unlinkBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M8.8 10.6L7.3 12.1C6.14 13.26 4.26 13.26 3.1 12.1C1.94 10.94 1.94 9.06 3.1 7.9L4.6 6.4" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/><path d="M7.2 5.4L8.7 3.9C9.86 2.74 11.74 2.74 12.9 3.9C14.06 5.06 14.06 6.94 12.9 8.1L11.4 9.6" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/><path d="M2.8 2.8L13.2 13.2" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`
    unlinkBtn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    unlinkBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      unlinkWikiLinkNode(ctx)
    })
    linkPopoverEl.appendChild(unlinkBtn)

    const deleteBtn = document.createElement('button')
    deleteBtn.type = 'button'
    deleteBtn.className = 'link-popover-icon-btn is-danger'
    deleteBtn.title = tEditor('删除双链', 'Delete WikiLink')
    deleteBtn.innerHTML = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3.2 4.5H12.8M6.2 4.5V3.1C6.2 2.77 6.47 2.5 6.8 2.5H9.2C9.53 2.5 9.8 2.77 9.8 3.1V4.5M5 4.5L5.5 12.6C5.53 13.1 5.95 13.5 6.45 13.5H9.55C10.05 13.5 10.47 13.1 10.5 12.6L11 4.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>`
    deleteBtn.addEventListener('mousedown', (e) => {
      e.preventDefault()
      e.stopPropagation()
    })
    deleteBtn.addEventListener('click', (e) => {
      e.preventDefault()
      e.stopPropagation()
      deleteWikiLinkNode(ctx)
    })
    linkPopoverEl.appendChild(deleteBtn)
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

function resolveLinkAnchor(ctx, isFromPaste) {
  if (ctx.rect) {
    return { rect: ctx.rect, preferBelow: Boolean(isFromPaste) }
  }
  const el = ctx.element
  if (!el) return null

  const rects = Array.from(el.getClientRects()).filter((r) => r.width > 0 && r.height > 0)
  if (rects.length <= 1) {
    const single = rects[0] || el.getBoundingClientRect()
    return { rect: single, preferBelow: Boolean(isFromPaste) }
  }

  // 多行折行链接：精准取鼠标指针所在的那一段单行矩形，避免联合大框导致浮条压在上一行其他提及上
  const hasPointer = typeof ctx.pointerX === 'number' && typeof ctx.pointerY === 'number'
  let pickedIdx = 0
  if (hasPointer) {
    let bestDist = Infinity
    for (let i = 0; i < rects.length; i++) {
      const r = rects[i]
      if (
        ctx.pointerX >= r.left - 2 &&
        ctx.pointerX <= r.right + 2 &&
        ctx.pointerY >= r.top - 2 &&
        ctx.pointerY <= r.bottom + 2
      ) {
        pickedIdx = i
        break
      }
      const dx = ctx.pointerX < r.left ? r.left - ctx.pointerX : ctx.pointerX > r.right ? ctx.pointerX - r.right : 0
      const dy = ctx.pointerY < r.top ? r.top - ctx.pointerY : ctx.pointerY > r.bottom ? ctx.pointerY - r.bottom : 0
      const dist = dx * dx + dy * dy
      if (dist < bestDist) {
        bestDist = dist
        pickedIdx = i
      }
    }
  }

  // 若鼠标停在折行链接的第 2 行及之后，优先将浮条贴在下方，避免移向浮条时穿过上一行相邻的提及或链接
  const preferBelow = Boolean(isFromPaste) || pickedIdx > 0
  return { rect: rects[pickedIdx], preferBelow }
}

function positionLinkPopover(anchorRect, preferBelow) {
  linkPopoverEl.classList.remove('hidden')
  const popRect = linkPopoverEl.getBoundingClientRect()
  const vw = window.innerWidth
  const vh = window.innerHeight
  const margin = 12
  const gap = 6

  let left = anchorRect.left + (anchorRect.right - anchorRect.left) / 2 - popRect.width / 2
  left = Math.max(margin, Math.min(vw - popRect.width - margin, left))

  let top
  if (preferBelow) {
    top = anchorRect.bottom + gap
    if (top + popRect.height > vh - 76) {
      top = anchorRect.top - popRect.height - gap
    }
  } else {
    top = anchorRect.top - popRect.height - gap
    if (top < 10) {
      top = anchorRect.bottom + gap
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
  isRenamingInPopover = false
  activePopoverCtx = ctx
  setActivePopoverTargetEl(ctx.element || null)
  const resolved = resolveLinkAnchor(ctx, isFromPaste)
  if (!resolved || !resolved.rect) return

  linkPopoverSessionToken += 1
  const kind =
    ctx.mode === 'wikilink'
      ? 'wikilink'
      : ctx.mode === 'image'
        ? 'image'
        : 'external'
  const activeMode = ctx.mode === 'image' ? (ctx.align || 'center') : (ctx.mode || 'url')
  postToSwift({
    type: 'linkPopover',
    visible: true,
    kind,
    activeMode,
    isFromPaste: Boolean(isFromPaste),
    anchor: serializeAnchorRect(resolved.rect),
    preferBelow: Boolean(resolved.preferBelow),
    sessionToken: linkPopoverSessionToken,
  })

  if (isFromPaste) {
    popoverAutoDismissTimer = setTimeout(() => {
      if (!isNativeLinkPopoverHovered && !isRenamingInPopover) {
        hideLinkPopover()
      }
    }, 6000)
  }
}

function scheduleShowLinkPopover(ctx, isFromPaste) {
  if (isRenamingInPopover) return
  // 若鼠标已在原生浮条内操作当前选中的链接，绝不允许被下方或途径的其他链接抢占
  if (isNativeLinkPopoverHovered) return

  clearTimeout(popoverHideTimer)
  clearTimeout(popoverHoverOpenTimer)
  if (activePopoverCtx && activePopoverCtx.element === ctx.element && activePopoverCtx.mode === ctx.mode) {
    return
  }

  const isSwitchingOpenPopover = Boolean(activePopoverCtx)
  const delay = isSwitchingOpenPopover ? 280 : 320
  popoverHoverOpenTimer = setTimeout(() => {
    if (isRenamingInPopover) return
    if (isNativeLinkPopoverHovered) return
    if (ctx.element && (!ctx.element.isConnected || !ctx.element.matches(':hover'))) return
    showLinkPopoverImmediate(ctx, isFromPaste)
  }, delay)
}

linkPopoverEl.addEventListener('mouseenter', () => {
  clearTimeout(popoverHideTimer)
  clearTimeout(popoverAutoDismissTimer)
  clearTimeout(popoverHoverOpenTimer)
})
linkPopoverEl.addEventListener('mouseleave', () => {
  scheduleHideLinkPopover(220)
})

// MARK: - Notion 风格划词迷你双图标浮条（注释 + 划词建双链）

const selectionCommentPillEl = document.createElement('div')
selectionCommentPillEl.id = 'selection-comment-pill'
selectionCommentPillEl.className = 'selection-comment-pill hidden'

const selectionCommentBtnEl = document.createElement('button')
selectionCommentBtnEl.type = 'button'
selectionCommentBtnEl.className = 'selection-pill-btn'

const selectionPillDividerEl = document.createElement('span')
selectionPillDividerEl.className = 'selection-pill-divider'

const selectionWikiLinkBtnEl = document.createElement('button')
selectionWikiLinkBtnEl.type = 'button'
selectionWikiLinkBtnEl.className = 'selection-pill-btn'

selectionCommentPillEl.appendChild(selectionCommentBtnEl)
selectionCommentPillEl.appendChild(selectionPillDividerEl)
selectionCommentPillEl.appendChild(selectionWikiLinkBtnEl)
document.body.appendChild(selectionCommentPillEl)

const commentPopoverEl = document.createElement('div')
commentPopoverEl.id = 'comment-popover'
commentPopoverEl.className = 'comment-popover hidden'
document.body.appendChild(commentPopoverEl)

let activeCommentCtx = null
let isEditingCommentPopover = false
let isNativeCommentPopoverHovered = false
let commentPopoverSessionToken = 0
let commentHoverOpenTimer = null
let commentHideTimer = null
let selectionPillRAF = null
let selectionPillOpenTimer = null
let isPointerSelecting = false
let activeSelectionCommentRange = null
let activeSelectionAnchorRect = null

const SELECTION_PILL_DELAY_MS = 280
const COMMENT_HOVER_DELAY_MS = 320
const DONE_DATE_HOVER_DELAY_MS = 280
const DONE_DATE_SWITCH_DELAY_MS = 80

function syncSelectionCommentPillLabel() {
  selectionCommentBtnEl.innerHTML = COMMENT_ADD_SVG
  const commentTip = tEditor('为选中文字添加注释 (⌘⇧M)', 'Add comment to selection (⌘⇧M)')
  selectionCommentBtnEl.title = commentTip
  selectionCommentBtnEl.setAttribute('aria-label', commentTip)

  selectionWikiLinkBtnEl.innerHTML = WIKI_LINK_ACTION_SVG
  const linkTip = tEditor('将选中文字设为笔记双链 (⌘L)', 'Link selection to a note or line (⌘L)')
  selectionWikiLinkBtnEl.title = linkTip
  selectionWikiLinkBtnEl.setAttribute('aria-label', linkTip)
}
syncSelectionCommentPillLabel()

function hideSelectionCommentPill() {
  cancelAnimationFrame(selectionPillRAF)
  clearTimeout(selectionPillOpenTimer)
  selectionPillOpenTimer = null
  activeSelectionCommentRange = null
  activeSelectionAnchorRect = null
  selectionCommentPillEl.classList.add('hidden')
  selectionCommentPillEl.classList.remove('visible')
  postToSwift({ type: 'selectionPill', visible: false })
}

function updateSelectionCommentPillNow() {
  if (isLoadingExternal || isEditingCommentPopover || isPointerSelecting || document.body.classList.contains('is-dragging-block')) {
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
  activeSelectionAnchorRect = serializeAnchorRect(rect)
  postToSwift({
    type: 'selectionPill',
    visible: true,
    anchor: activeSelectionAnchorRect,
  })
}

function scheduleUpdateSelectionCommentPill(delayMs = SELECTION_PILL_DELAY_MS) {
  cancelAnimationFrame(selectionPillRAF)
  clearTimeout(selectionPillOpenTimer)
  selectionPillOpenTimer = null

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

  // 鼠标正在拖拽划选期间先不弹出，等松手后再延迟显示
  if (isPointerSelecting) {
    hideSelectionCommentPill()
    return
  }

  const delay = Math.max(0, Number(delayMs) || 0)
  if (delay === 0) {
    selectionPillRAF = requestAnimationFrame(updateSelectionCommentPillNow)
  } else {
    selectionPillOpenTimer = setTimeout(() => {
      selectionPillOpenTimer = null
      selectionPillRAF = requestAnimationFrame(updateSelectionCommentPillNow)
    }, delay)
  }
}

selectionCommentPillEl.addEventListener('mousedown', (e) => {
  e.preventDefault()
  e.stopPropagation()
})

selectionCommentBtnEl.addEventListener('click', (e) => {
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

selectionWikiLinkBtnEl.addEventListener('click', (e) => {
  e.preventDefault()
  e.stopPropagation()
  if (!activeSelectionCommentRange) return
  const { from, to } = activeSelectionCommentRange
  const selectedText = editor.state.doc.textBetween(from, to, ' ').trim()
  if (!selectedText) return
  // 使用划选文字本身的屏幕坐标作为锚点（而非已上偏的悬浮胶囊坐标），确保底部边缘自动向上翻转
  let anchorRect = null
  const domSel = window.getSelection()
  if (domSel && domSel.rangeCount > 0 && !domSel.isCollapsed) {
    const r = domSel.getRangeAt(0).getBoundingClientRect()
    if (r && (r.width > 0 || r.height > 0)) {
      anchorRect = { left: r.left, right: r.right, top: r.top, bottom: r.bottom }
    }
  }
  if (!anchorRect) {
    const r = selectionCommentPillEl.getBoundingClientRect()
    anchorRect = { left: r.left, right: r.right, top: r.top, bottom: r.bottom }
  }
  hideSelectionCommentPill()
  openWikiMentionForSelection({
    from,
    to,
    alias: selectedText,
    rect: anchorRect,
  })
})

function clearCommentTimers() {
  clearTimeout(commentHoverOpenTimer)
  clearTimeout(commentHideTimer)
}

function hideCommentPopover() {
  clearCommentTimers()
  isEditingCommentPopover = false
  isNativeCommentPopoverHovered = false
  activeCommentCtx = null
  commentPopoverEl.classList.add('hidden')
  commentPopoverEl.classList.remove('visible')
  postToSwift({ type: 'commentPopover', visible: false })
}

function scheduleHideCommentPopover(delay = 220) {
  if (isEditingCommentPopover || isNativeCommentPopoverHovered) return
  clearTimeout(commentHoverOpenTimer)
  clearTimeout(commentHideTimer)
  commentHideTimer = setTimeout(() => {
    if (!isEditingCommentPopover && !isNativeCommentPopoverHovered) hideCommentPopover()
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
  commentPopoverSessionToken += 1
  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (!rect) return
  postToSwift({
    type: 'commentPopover',
    visible: true,
    isEditing: false,
    isEditExisting: true,
    comment: ctx.comment || '',
    anchor: serializeAnchorRect(rect),
    sessionToken: commentPopoverSessionToken,
  })
}

function renderCommentEditorCard(ctx) {
  clearCommentTimers()
  hideSelectionCommentPill()
  isEditingCommentPopover = true
  commentPopoverSessionToken += 1
  const rect = ctx.rect || ctx.element?.getBoundingClientRect()
  if (!rect) return
  postToSwift({
    type: 'commentPopover',
    visible: true,
    isEditing: true,
    isEditExisting: Boolean(ctx.isEdit),
    comment: ctx.comment || '',
    anchor: serializeAnchorRect(rect),
    sessionToken: commentPopoverSessionToken,
  })
}

function scheduleShowCommentPopover(ctx) {
  if (isEditingCommentPopover) return
  if (isNativeCommentPopoverHovered) return
  hideLinkPopover()
  clearTimeout(commentHideTimer)
  clearTimeout(commentHoverOpenTimer)
  if (activeCommentCtx && activeCommentCtx.element === ctx.element && !isEditingCommentPopover) {
    return
  }
  commentHoverOpenTimer = setTimeout(() => {
    if (isEditingCommentPopover || isNativeCommentPopoverHovered) return
    if (ctx.element && (!ctx.element.isConnected || !ctx.element.matches(':hover'))) return
    activeCommentCtx = ctx
    renderCommentViewCard(ctx)
  }, COMMENT_HOVER_DELAY_MS)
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
          pointerX: e.clientX,
          pointerY: e.clientY,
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
  const interactive = el?.closest?.('a, .notion-link-mention, .notion-bookmark-card, .obsidian-wiki-link, .raycast-image-box')
  if (!interactive) return
  const related = e.relatedTarget
  if (related instanceof Element && interactive.contains(related)) {
    return
  }
  if (related instanceof Element && linkPopoverEl.contains(related)) {
    // 鼠标已进入浮条，取消途中经过其他链接时可能残留的切换定时器
    clearTimeout(popoverHoverOpenTimer)
    return
  }
  scheduleHideLinkPopover(340)
})

editorRootEl?.addEventListener('mousedown', (e) => {
  if (e.button === 0) {
    isPointerSelecting = true
    hideSelectionCommentPill()
  }
})

window.addEventListener('mouseup', () => {
  if (!isPointerSelecting) return
  isPointerSelecting = false
  scheduleUpdateSelectionCommentPill(SELECTION_PILL_DELAY_MS)
})

let doneDateHoverDot = null
let doneDatePendingDot = null
let doneDateOpenTimer = null
let doneDateHideTimer = null

function getCurrentFontScale() {
  const raw = parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--font-scale'))
  return Number.isFinite(raw) && raw > 0 ? raw : 1
}

function showDoneDateTooltipFor(dotEl) {
  if (!dotEl) return
  const dateStr = dotEl.getAttribute('data-done-date') || ''
  if (!dateStr) return
  clearTimeout(doneDateOpenTimer)
  doneDateOpenTimer = null
  doneDatePendingDot = null
  clearTimeout(doneDateHideTimer)
  doneDateHideTimer = null
  doneDateHoverDot = dotEl
  const rect = dotEl.getBoundingClientRect()
  const scale = getCurrentFontScale()
  const anchorX = rect.left + 9 * scale
  const anchorY = rect.top + rect.height / 2
  postToSwift({
    type: 'doneDateTooltip',
    visible: true,
    date: dateStr,
    x: anchorX,
    y: anchorY,
  })
}

function scheduleShowDoneDateTooltip(dotEl) {
  if (!dotEl) return
  if (dotEl === doneDateHoverDot && !doneDateHideTimer) return
  clearTimeout(doneDateHideTimer)
  doneDateHideTimer = null
  clearTimeout(doneDateOpenTimer)
  doneDatePendingDot = dotEl

  const delay = doneDateHoverDot ? DONE_DATE_SWITCH_DELAY_MS : DONE_DATE_HOVER_DELAY_MS
  doneDateOpenTimer = setTimeout(() => {
    doneDateOpenTimer = null
    if (doneDatePendingDot !== dotEl) return
    if (!dotEl.isConnected || !dotEl.matches(':hover')) {
      doneDatePendingDot = null
      return
    }
    showDoneDateTooltipFor(dotEl)
  }, delay)
}

function hideDoneDateTooltip(immediate = false) {
  clearTimeout(doneDateOpenTimer)
  doneDateOpenTimer = null
  doneDatePendingDot = null
  clearTimeout(doneDateHideTimer)
  doneDateHideTimer = null
  const dismiss = () => {
    if (!doneDateHoverDot && !immediate) return
    doneDateHoverDot = null
    postToSwift({ type: 'doneDateTooltip', visible: false })
  }
  if (immediate) {
    dismiss()
  } else {
    doneDateHideTimer = setTimeout(dismiss, 55)
  }
}

let dueDateHoverIcon = null
let dueDatePendingIcon = null
let dueDateOpenTimer = null
let dueDateHideTimer = null
let activeDuePickerTarget = null // { blockPos, existingFrom, existingTo }

function findDueDateMatchInParagraph(paraNode, paraStartPos) {
  let found = null
  paraNode.descendants((child, childOffset) => {
    if (found || !child.isText || !child.text) return
    const regex = /(\s*)(?:📅|⏳)\s*(\d{4}-\d{2}-\d{2})(?:\s+(\d{2}:\d{2}))?/g
    const m = regex.exec(child.text)
    if (m) {
      const base = paraStartPos + 1 + childOffset
      found = {
        from: base + m.index,
        to: base + m.index + m[0].length,
        date: m[2],
        time: m[3] || '',
      }
    }
  })
  return found
}

function findDoneDateStartInParagraph(paraNode, paraStartPos) {
  let foundPos = null
  paraNode.descendants((child, childOffset) => {
    if (foundPos !== null || !child.isText || !child.text) return
    const m = /(\s*)✅\s*\d{4}-\d{2}-\d{2}/.exec(child.text)
    if (m) {
      foundPos = paraStartPos + 1 + childOffset + m.index
    }
  })
  return foundPos
}

function resolveTargetParagraphForDueDate(preferredPos = null) {
  const { doc, selection } = editor.state
  const probePos = typeof preferredPos === 'number'
    ? Math.min(Math.max(preferredPos, 0), doc.content.size)
    : selection.from
  try {
    const $pos = doc.resolve(probePos)
    for (let d = $pos.depth; d >= 1; d--) {
      const n = $pos.node(d)
      if (n.type.name === 'paragraph') {
        return { node: n, pos: $pos.before(d) }
      }
    }
  } catch {}

  // 兜底：选文档里最后一个未完成任务的第一段，或最后一个段落
  let lastOpenTaskPara = null
  let lastPara = null
  doc.descendants((node, pos) => {
    if (node.type.name === 'taskItem' && !node.attrs.checked && node.attrs.status !== 'cancelled') {
      if (node.firstChild && node.firstChild.type.name === 'paragraph') {
        lastOpenTaskPara = { node: node.firstChild, pos: pos + 1 }
      }
    } else if (node.type.name === 'paragraph') {
      lastPara = { node, pos }
    }
  })
  return lastOpenTaskPara || lastPara
}

function showDueDateTooltipFor(iconEl) {
  if (!iconEl) return
  const dateStr = iconEl.getAttribute('data-due-date') || ''
  if (!dateStr) return
  const timeStr = iconEl.getAttribute('data-due-time') || ''
  const urgency = iconEl.getAttribute('data-due-urgency') || 'future'
  clearTimeout(dueDateOpenTimer)
  dueDateOpenTimer = null
  dueDatePendingIcon = null
  clearTimeout(dueDateHideTimer)
  dueDateHideTimer = null
  dueDateHoverIcon = iconEl
  const rect = iconEl.getBoundingClientRect()
  const scale = getCurrentFontScale()
  const anchorX = rect.left + 12.5 * scale
  const anchorY = rect.top + rect.height / 2
  postToSwift({
    type: 'dueDateTooltip',
    visible: true,
    date: dateStr,
    time: timeStr,
    urgency,
    x: anchorX,
    y: anchorY,
  })
}

function scheduleShowDueDateTooltip(iconEl) {
  if (!iconEl) return
  if (iconEl === dueDateHoverIcon && !dueDateHideTimer) return
  clearTimeout(dueDateHideTimer)
  dueDateHideTimer = null
  clearTimeout(dueDateOpenTimer)
  dueDatePendingIcon = iconEl

  const delay = dueDateHoverIcon ? DONE_DATE_SWITCH_DELAY_MS : DONE_DATE_HOVER_DELAY_MS
  dueDateOpenTimer = setTimeout(() => {
    dueDateOpenTimer = null
    if (dueDatePendingIcon !== iconEl) return
    if (!iconEl.isConnected || !iconEl.matches(':hover')) {
      dueDatePendingIcon = null
      return
    }
    showDueDateTooltipFor(iconEl)
  }, delay)
}

function hideDueDateTooltip(immediate = false) {
  clearTimeout(dueDateOpenTimer)
  dueDateOpenTimer = null
  dueDatePendingIcon = null
  clearTimeout(dueDateHideTimer)
  dueDateHideTimer = null
  const dismiss = () => {
    if (!dueDateHoverIcon && !immediate) return
    dueDateHoverIcon = null
    postToSwift({ type: 'dueDateTooltip', visible: false })
  }
  if (immediate) {
    dismiss()
  } else {
    dueDateHideTimer = setTimeout(dismiss, 55)
  }
}

function openDueDatePickerFor(paraInfo, anchorRect) {
  if (!paraInfo) return
  hideDueDateTooltip(true)
  hideDoneDateTooltip(true)
  const existing = findDueDateMatchInParagraph(paraInfo.node, paraInfo.pos)
  activeDuePickerTarget = {
    blockPos: paraInfo.pos,
    existingFrom: existing ? existing.from : null,
    existingTo: existing ? existing.to : null,
  }
  postToSwift({
    type: 'dueDatePicker',
    visible: true,
    date: existing ? existing.date : '',
    time: existing ? existing.time : '',
    hasExisting: Boolean(existing),
    anchor: anchorRect,
  })
}

function openDueDatePickerForCurrentLine() {
  const target = resolveTargetParagraphForDueDate(editor.state.selection.from)
  if (!target) return
  let rect = { left: 120, right: 140, top: 160, bottom: 184, width: 20, height: 24 }
  try {
    const coords = editor.view.coordsAtPos(editor.state.selection.from)
    if (coords) {
      rect = {
        left: coords.left,
        right: coords.right,
        top: coords.top,
        bottom: coords.bottom,
        width: Math.max(4, coords.right - coords.left),
        height: Math.max(18, coords.bottom - coords.top),
      }
    }
  } catch {}
  openDueDatePickerFor(target, rect)
}

function applyDueDateToTarget(dateStr, timeStr) {
  const cleanDate = String(dateStr || '').trim()
  const cleanTime = String(timeStr || '').trim()
  let targetPara = null
  if (activeDuePickerTarget && typeof activeDuePickerTarget.blockPos === 'number') {
    const node = editor.state.doc.nodeAt(activeDuePickerTarget.blockPos)
    if (node && node.type.name === 'paragraph') {
      targetPara = { node, pos: activeDuePickerTarget.blockPos }
    }
  }
  if (!targetPara) {
    targetPara = resolveTargetParagraphForDueDate(editor.state.selection.from)
  }
  activeDuePickerTarget = null
  if (!targetPara) return

  const existing = findDueDateMatchInParagraph(targetPara.node, targetPara.pos)
  const tr = editor.state.tr
  const hasDate = /^\d{4}-\d{2}-\d{2}$/.test(cleanDate)
  const hasTime = hasDate && /^\d{2}:\d{2}$/.test(cleanTime)
  const replacementText = hasDate ? (hasTime ? ` 📅 ${cleanDate} ${cleanTime}` : ` 📅 ${cleanDate}`) : ''

  if (existing) {
    if (replacementText) {
      tr.replaceWith(existing.from, existing.to, editor.state.schema.text(replacementText))
    } else {
      tr.delete(existing.from, existing.to)
    }
  } else if (replacementText) {
    const doneStart = findDoneDateStartInParagraph(targetPara.node, targetPara.pos)
    const paraEnd = targetPara.pos + targetPara.node.nodeSize - 1
    const insertPos = doneStart !== null ? doneStart : paraEnd
    tr.insert(insertPos, editor.state.schema.text(replacementText))
  } else {
    return
  }

  tr.setMeta('preserveScroll', true)
  editor.view.dispatch(tr)
  editor.commands.focus()
}

function createScheduledTaskInDoc(dateStr, timeStr) {
  const cleanDate = String(dateStr || '').trim()
  if (!/^\d{4}-\d{2}-\d{2}$/.test(cleanDate)) return
  const cleanTime = String(timeStr || '').trim()
  const suffix = /^\d{2}:\d{2}$/.test(cleanTime) ? ` 📅 ${cleanDate} ${cleanTime}` : ` 📅 ${cleanDate}`

  const { state } = editor
  const { schema, doc } = state
  const taskItemType = schema.nodes.taskItem
  const taskListType = schema.nodes.taskList
  const paragraphType = schema.nodes.paragraph
  if (!taskItemType || !taskListType || !paragraphType) return

  const newItem = taskItemType.create(
    { checked: false, status: 'todo' },
    paragraphType.create(null, schema.text(suffix))
  )

  const lastChild = doc.lastChild
  let tr = state.tr
  let cursorPos = 0
  if (lastChild && lastChild.type.name === 'taskList') {
    const insertPos = doc.content.size - 1
    tr.insert(insertPos, newItem)
    // newItem 起始在 insertPos，paragraph 在 insertPos + 1，内容开头在 insertPos + 2
    cursorPos = insertPos + 2
  } else {
    const insertPos = doc.content.size
    const newList = taskListType.create(null, newItem)
    tr.insert(insertPos, newList)
    // newList(+0) -> taskItem(+1) -> paragraph(+2) -> text start(+3)
    cursorPos = insertPos + 3
  }

  try {
    tr.setSelection(TextSelection.create(tr.doc, cursorPos))
  } catch {}
  editor.view.dispatch(tr)
  editor.commands.focus()
  requestAnimationFrame(() => ensureCaretVisible(editor))
}

editorRootEl?.addEventListener('mouseover', (e) => {
  const dot = e.target instanceof Element ? e.target.closest('.obsidian-done-dot') : null
  if (dot && dot !== doneDateHoverDot && dot !== doneDatePendingDot) {
    hideDueDateTooltip(true)
    scheduleShowDoneDateTooltip(dot)
    return
  }
  const dueIcon = e.target instanceof Element ? e.target.closest('.obsidian-due-icon') : null
  if (dueIcon && dueIcon !== dueDateHoverIcon && dueIcon !== dueDatePendingIcon) {
    hideDoneDateTooltip(true)
    scheduleShowDueDateTooltip(dueIcon)
  }
})

editorRootEl?.addEventListener('mouseout', (e) => {
  const leavingDot = e.target instanceof Element ? e.target.closest('.obsidian-done-dot') : null
  if (leavingDot) {
    const nextDot = e.relatedTarget instanceof Element ? e.relatedTarget.closest('.obsidian-done-dot') : null
    if (nextDot !== leavingDot) {
      if (leavingDot === doneDatePendingDot) {
        clearTimeout(doneDateOpenTimer)
        doneDateOpenTimer = null
        doneDatePendingDot = null
      }
      if (nextDot) {
        scheduleShowDoneDateTooltip(nextDot)
      } else if (leavingDot === doneDateHoverDot) {
        hideDoneDateTooltip(false)
      }
    }
    return
  }

  const leavingDue = e.target instanceof Element ? e.target.closest('.obsidian-due-icon') : null
  if (!leavingDue) return
  const nextDue = e.relatedTarget instanceof Element ? e.relatedTarget.closest('.obsidian-due-icon') : null
  if (nextDue === leavingDue) return

  if (leavingDue === dueDatePendingIcon) {
    clearTimeout(dueDateOpenTimer)
    dueDateOpenTimer = null
    dueDatePendingIcon = null
  }
  if (nextDue) {
    scheduleShowDueDateTooltip(nextDue)
  } else if (leavingDue === dueDateHoverIcon) {
    hideDueDateTooltip(false)
  }
})

editorRootEl?.addEventListener('mousedown', (e) => {
  const dueIcon = e.target instanceof Element ? e.target.closest('.obsidian-due-icon') : null
  if (!dueIcon) return
  e.preventDefault()
  e.stopPropagation()
})

editorRootEl?.addEventListener('click', (e) => {
  const dueIcon = e.target instanceof Element ? e.target.closest('.obsidian-due-icon') : null
  if (!dueIcon) return
  e.preventDefault()
  e.stopPropagation()
  const fromRaw = Number(dueIcon.getAttribute('data-due-from'))
  const target = resolveTargetParagraphForDueDate(Number.isFinite(fromRaw) ? fromRaw : null)
  const r = dueIcon.getBoundingClientRect()
  openDueDatePickerFor(target, {
    left: r.left,
    right: r.right,
    top: r.top,
    bottom: r.bottom,
    width: r.width,
    height: r.height,
  })
})

editorRootEl?.addEventListener('pointerdown', () => {
  if (doneDateHoverDot || doneDatePendingDot) hideDoneDateTooltip(true)
  if (dueDateHoverIcon || dueDatePendingIcon) hideDueDateTooltip(true)
})

document.addEventListener('mouseleave', () => {
  if (doneDateHoverDot || doneDatePendingDot) hideDoneDateTooltip(true)
  if (dueDateHoverIcon || dueDatePendingIcon) hideDueDateTooltip(true)
})

window.addEventListener('blur', () => {
  isPointerSelecting = false
  if (doneDateHoverDot || doneDatePendingDot) hideDoneDateTooltip(true)
  if (dueDateHoverIcon || dueDatePendingIcon) hideDueDateTooltip(true)
})

const onViewportScroll = () => {
  if (!isProgrammaticCaretScroll) {
    markUserScrollIntent()
  }
  clearTimeout(popoverHoverOpenTimer)
  clearTimeout(commentHoverOpenTimer)
  if (doneDateHoverDot || doneDatePendingDot) hideDoneDateTooltip(true)
  if (dueDateHoverIcon || dueDatePendingIcon) hideDueDateTooltip(true)
  if (activePopoverCtx) hideLinkPopover()
  if (activeCommentCtx && !isEditingCommentPopover) hideCommentPopover()
  if (slashMenuState.open) closeSlashMenu({ restoreFocus: false })
  if (wikiMentionState.open) closeWikiMentionMenu({ restoreFocus: false })
  hideSelectionCommentPill()
  updateScrollEdgeFades()
}
scrollViewportEl?.addEventListener('wheel', markUserScrollIntent, { passive: true })
scrollViewportEl?.addEventListener('touchmove', markUserScrollIntent, { passive: true })
scrollViewportEl?.addEventListener('scroll', onViewportScroll, { passive: true })
window.addEventListener('wheel', markUserScrollIntent, { passive: true })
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
    lastUserScrollIntentAt = 0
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
    return
  }
  if (meta && !alt && !shift && e.code === 'Slash') {
    e.preventDefault()
    toggleSlashMenuByShortcut()
    return
  }
  if (meta && !alt && !shift && e.code === 'KeyL') {
    e.preventDefault()
    toggleWikiLinkMenuByShortcut()
    return
  }
})

// MARK: - Notion 风格 `/` 与 `⌘/` 单行操作命令菜单（选择后生效，不做实时预览）

const slashMenuEl = document.createElement('div')
slashMenuEl.id = 'slash-command-menu'
slashMenuEl.className = 'slash-command-menu hidden'

const slashSearchWrapEl = document.createElement('div')
slashSearchWrapEl.className = 'slash-search-wrap hidden'
slashSearchWrapEl.innerHTML = `<span class="slash-search-icon"><svg width="13" height="13" viewBox="0 0 16 16" fill="none"><circle cx="7.2" cy="7.2" r="4.6" stroke="currentColor" stroke-width="1.4"/><path d="M10.8 10.8L13.8 13.8" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg></span>`

const slashSearchInputEl = document.createElement('input')
slashSearchInputEl.type = 'text'
slashSearchInputEl.className = 'slash-search-input'
slashSearchWrapEl.appendChild(slashSearchInputEl)

const slashListEl = document.createElement('div')
slashListEl.className = 'slash-list'

slashMenuEl.appendChild(slashSearchWrapEl)
slashMenuEl.appendChild(slashListEl)
document.body.appendChild(slashMenuEl)

function getSlashCommandCatalog() {
  return [
    {
      id: 'paragraph',
      group: 'turnInto',
      icon: 'T',
      label: tEditor('正文', 'Text'),
      hint: '',
      keywords: 'text p paragraph normal body 正文 文本 段落 普通',
    },
    {
      id: 'heading1',
      group: 'turnInto',
      icon: 'H1',
      label: tEditor('一级标题', 'Heading 1'),
      hint: '#',
      keywords: 'h1 heading1 title 标题 一级标题 大标题',
    },
    {
      id: 'heading2',
      group: 'turnInto',
      icon: 'H2',
      label: tEditor('二级标题', 'Heading 2'),
      hint: '##',
      keywords: 'h2 heading2 subtitle 标题 二级标题',
    },
    {
      id: 'heading3',
      group: 'turnInto',
      icon: 'H3',
      label: tEditor('三级标题', 'Heading 3'),
      hint: '###',
      keywords: 'h3 heading3 标题 三级标题 小标题',
    },
    {
      id: 'taskList',
      group: 'turnInto',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="2.2" y="2.2" width="11.6" height="11.6" rx="3" stroke="currentColor" stroke-width="1.35"/><path d="M5.2 8.2L7.2 10.2L11 6" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
      isSvg: true,
      label: tEditor('待办清单', 'To-do List'),
      hint: '[]',
      keywords: 'todo task checkbox check checklist 待办 任务 清单 复选框',
    },
    {
      id: 'bulletList',
      group: 'turnInto',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><circle cx="3.2" cy="4.2" r="1.2" fill="currentColor"/><circle cx="3.2" cy="8" r="1.2" fill="currentColor"/><circle cx="3.2" cy="11.8" r="1.2" fill="currentColor"/><path d="M6.4 4.2H13.5M6.4 8H13.5M6.4 11.8H13.5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('无序列表', 'Bulleted List'),
      hint: '-',
      keywords: 'bullet ul list 无序 列表 项目符号',
    },
    {
      id: 'toggleList',
      group: 'turnInto',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3.2 4.8L6.8 8L3.2 11.2" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/><path d="M8.8 8H13.5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('折叠列表', 'Toggle List'),
      hint: '▸',
      keywords: 'toggle collapse fold list 折叠 折叠列表 收起 展开',
    },
    {
      id: 'orderedList',
      group: 'turnInto',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M2.6 4.8H4.1V2.6L2.7 3.2M2.5 8.8H4.3M2.6 12.6H4.3" stroke="currentColor" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round"/><path d="M6.8 4.2H13.5M6.8 8H13.5M6.8 11.8H13.5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('有序列表', 'Numbered List'),
      hint: '1.',
      keywords: 'ordered ol number numbered 有序 编号 数字 列表',
    },
    {
      id: 'blockquote',
      group: 'turnInto',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3.2 3V13" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><path d="M6.6 5H13.2M6.6 8.2H12.2M6.6 11.4H10.6" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('引用块', 'Quote'),
      hint: '>',
      keywords: 'quote blockquote callout 引用 引述',
    },
    {
      id: 'codeBlock',
      group: 'turnInto',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M5.5 4.5L2.2 8L5.5 11.5M10.5 4.5L13.8 8L10.5 11.5M8.8 3.5L7.2 12.5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
      isSvg: true,
      label: tEditor('代码块', 'Code Block'),
      hint: '```',
      keywords: 'code codeblock snippet 代码 代码块',
    },
    {
      id: 'hr',
      group: 'insert',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M2.2 8H13.8" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('分割线', 'Divider'),
      hint: '---',
      keywords: 'hr divider line separator rule 分割线 分隔线 横线',
    },
    {
      id: 'image',
      group: 'insert',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="2" y="2.8" width="12" height="10.4" rx="2.2" stroke="currentColor" stroke-width="1.35"/><circle cx="5.6" cy="6.2" r="1.1" fill="currentColor"/><path d="M3.2 11.6L6.6 8.4L9.2 10.6L11.2 8.8L13.4 11.2" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
      isSvg: true,
      label: tEditor('插入图片', 'Image'),
      hint: '',
      keywords: 'image img photo picture 插入图片 图片 照片',
    },
    {
      id: 'table',
      group: 'insert',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="2.2" y="2.8" width="11.6" height="10.4" rx="2" stroke="currentColor" stroke-width="1.3"/><path d="M2.2 6.4H13.8M2.2 9.8H13.8M6.4 6.4V13.2M10.2 6.4V13.2" stroke="currentColor" stroke-width="1.15"/></svg>`,
      isSvg: true,
      label: tEditor('插入表格', 'Table'),
      hint: '3×2',
      keywords: 'table grid sheet 表格',
    },
    {
      id: 'dueDate',
      group: 'insert',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="2.2" y="3.2" width="11.6" height="10.4" rx="2.4" stroke="currentColor" stroke-width="1.3"/><path d="M5.2 2V4.2M10.8 2V4.2M2.2 6.4H13.8" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/><circle cx="10.3" cy="9.9" r="1.45" fill="currentColor"/></svg>`,
      isSvg: true,
      label: tEditor('定时 / 截止日期', 'Schedule / Due Date'),
      hint: '📅',
      keywords: 'due deadline schedule remind timer alarm calendar date time 定时 提醒 截止 日期 计划 明天 日历',
    },
    {
      id: 'date',
      group: 'insert',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="2.2" y="3.2" width="11.6" height="10.4" rx="2.2" stroke="currentColor" stroke-width="1.3"/><path d="M5.2 2V4.2M10.8 2V4.2M2.2 6.4H13.8" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('今日日期', "Today's Date"),
      hint: '',
      keywords: 'date today time calendar 日期 今天 时间',
    },
    {
      id: 'comment',
      group: 'line',
      icon: COMMENT_ADD_SVG,
      isSvg: true,
      label: tEditor('添加行注释', 'Add Line Comment'),
      hint: '⌘⇧M',
      keywords: 'comment note annotate 注释 批注 评论',
    },
    {
      id: 'duplicateLine',
      group: 'line',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><rect x="5" y="5" width="8.5" height="8.5" rx="2" stroke="currentColor" stroke-width="1.35"/><path d="M11 5V3.5C11 2.67 10.33 2 9.5 2H3.5C2.67 2 2 2.67 2 3.5V9.5C2 10.33 2.67 11 3.5 11H5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`,
      isSvg: true,
      label: tEditor('复制当前行', 'Duplicate Line'),
      hint: '',
      keywords: 'duplicate copy clone line 复制 克隆 复写 当前行',
    },
    {
      id: 'deleteLine',
      group: 'line',
      icon: `<svg width="13" height="13" viewBox="0 0 16 16" fill="none"><path d="M3.2 4.5H12.8M6.2 4.5V3.1C6.2 2.77 6.47 2.5 6.8 2.5H9.2C9.53 2.5 9.8 2.77 9.8 3.1V4.5M5 4.5L5.5 12.6C5.53 13.1 5.95 13.5 6.45 13.5H9.55C10.05 13.5 10.47 13.1 10.5 12.6L11 4.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
      isSvg: true,
      label: tEditor('删除当前行', 'Delete Line'),
      hint: '',
      danger: true,
      keywords: 'delete remove clear line 删除 移除 清除 当前行',
    },
  ]
}

function getSlashGroupTitle(groupKey) {
  switch (groupKey) {
    case 'turnInto':
      return tEditor('转换为', 'Turn into')
    case 'insert':
      return tEditor('插入', 'Insert')
    case 'line':
      return tEditor('行操作', 'Line actions')
    default:
      return ''
  }
}

function filterSlashCommands(rawQuery) {
  const q = String(rawQuery || '').trim().toLowerCase()
  const all = getSlashCommandCatalog()
  if (!q) return all
  return all.filter((item) => {
    const hay = `${item.label} ${item.keywords} ${item.id}`.toLowerCase()
    return hay.includes(q)
  })
}

let slashAnchorRect = null
let slashSearchSyncToken = 0
let slashSelectionScrollToken = 0

function emitSlashMenuToSwift() {
  if (!slashMenuState.open) {
    postToSwift({ type: 'slashMenu', visible: false })
    return
  }
  const items = slashMenuState.filteredItems || []
  if (slashMenuState.selectedIndex >= items.length) {
    slashMenuState.selectedIndex = 0
  }
  if (slashMenuState.selectedIndex < 0) {
    slashMenuState.selectedIndex = Math.max(0, items.length - 1)
  }

  const mappedItems = items.map((item) => ({
    commandId: String(item.id || ''),
    group: String(item.group || ''),
    groupTitle: getSlashGroupTitle(item.group),
    iconText: item.isSvg ? '' : String(item.icon || ''),
    label: String(item.label || ''),
    hint: String(item.hint || ''),
    isDanger: Boolean(item.danger),
  }))

  postToSwift({
    type: 'slashMenu',
    visible: true,
    mode: slashMenuState.mode,
    showSearchInput: slashMenuState.mode === 'shortcut',
    searchText: slashMenuState.query || '',
    searchSyncToken: slashSearchSyncToken,
    items: mappedItems,
    selectedIndex: slashMenuState.selectedIndex,
    scrollSelectionToken: slashSelectionScrollToken,
    emptyText: tEditor('没有匹配的命令', 'No matching commands'),
    anchor: serializeAnchorRect(slashAnchorRect),
  })
}

function positionSlashMenu(anchorRect) {
  if (anchorRect) {
    slashAnchorRect = anchorRect
  }
  slashMenuEl.classList.add('hidden')
  slashMenuEl.classList.remove('visible')
  emitSlashMenuToSwift()
}

function renderSlashMenuList() {
  const items = filterSlashCommands(slashMenuState.query)
  slashMenuState.filteredItems = items
  if (slashMenuState.selectedIndex >= items.length) {
    slashMenuState.selectedIndex = 0
  }
  if (slashMenuState.selectedIndex < 0) {
    slashMenuState.selectedIndex = Math.max(0, items.length - 1)
  }
  slashMenuEl.classList.add('hidden')
  slashMenuEl.classList.remove('visible')
  emitSlashMenuToSwift()
}

function updateSlashActiveHighlight() {
  emitSlashMenuToSwift()
}

function closeSlashMenu({ restoreFocus = false, markDismissed = false } = {}) {
  if (markDismissed && slashMenuState.mode === 'slash' && slashMenuState.slashRange) {
    slashMenuState.dismissedSlashPos = slashMenuState.slashRange.from
  }
  const savedSel = slashMenuState.savedSelection
  slashMenuState.open = false
  slashMenuState.query = ''
  slashMenuState.selectedIndex = 0
  slashMenuState.slashRange = null
  slashMenuState.savedSelection = null
  slashMenuState.filteredItems = []
  slashAnchorRect = null
  slashSearchInputEl.value = ''
  slashSearchWrapEl.classList.add('hidden')
  slashMenuEl.classList.add('hidden')
  slashMenuEl.classList.remove('visible')
  postToSwift({ type: 'slashMenu', visible: false })
  if (restoreFocus) {
    if (savedSel) {
      const maxPos = editor.state.doc.content.size
      const safeFrom = Math.min(Math.max(savedSel.from, 0), maxPos)
      const safeTo = Math.min(Math.max(savedSel.to, 0), maxPos)
      editor.chain().focus().setTextSelection({ from: safeFrom, to: safeTo }).run()
    } else {
      editor.commands.focus()
    }
  }
}

function detectSlashTrigger() {
  const { state } = editor
  const { selection } = state
  if (!selection || !selection.empty) return null
  if (editor.isActive('codeBlock')) return null

  const { $from } = selection
  const parentName = $from.parent.type.name
  if (parentName !== 'paragraph' && parentName !== 'heading') return null

  const blockStart = $from.start()
  const textBefore = state.doc.textBetween(blockStart, selection.from, '\n', '\0')
  const match = textBefore.match(/(?:^|\s)\/([^\s\/]{0,24})$/)
  if (!match) return null

  const query = match[1] || ''
  const slashFrom = selection.from - query.length - 1
  if (slashFrom < blockStart) return null
  if (state.doc.textBetween(slashFrom, slashFrom + 1, '\n', '\0') !== '/') return null

  return {
    from: slashFrom,
    to: selection.from,
    query,
  }
}

function updateSlashMenuFromEditor() {
  if (isLoadingExternal || isEditingHeaderTitle) {
    if (slashMenuState.open) closeSlashMenu({ restoreFocus: false })
    return
  }
  if (slashMenuState.open && slashMenuState.mode === 'shortcut') {
    return
  }

  const trigger = detectSlashTrigger()
  if (!trigger) {
    slashMenuState.dismissedSlashPos = null
    if (slashMenuState.open) {
      closeSlashMenu({ restoreFocus: false })
    }
    return
  }

  if (slashMenuState.dismissedSlashPos === trigger.from) {
    return
  }

  hideLinkPopover()
  hideSelectionCommentPill()
  if (activeCommentCtx && !isEditingCommentPopover) hideCommentPopover()

  const queryChanged = !slashMenuState.open || slashMenuState.query !== trigger.query
  slashMenuState.open = true
  slashMenuState.mode = 'slash'
  slashMenuState.slashRange = { from: trigger.from, to: trigger.to }
  slashMenuState.savedSelection = null
  slashMenuState.query = trigger.query
  if (queryChanged) {
    slashMenuState.selectedIndex = 0
  }

  slashSearchWrapEl.classList.add('hidden')
  slashMenuState.filteredItems = filterSlashCommands(slashMenuState.query)
  if (slashMenuState.selectedIndex >= slashMenuState.filteredItems.length) {
    slashMenuState.selectedIndex = 0
  }

  try {
    const coords = editor.view.coordsAtPos(trigger.from)
    positionSlashMenu({
      left: coords.left,
      right: coords.right,
      top: coords.top,
      bottom: coords.bottom,
    })
  } catch {
    emitSlashMenuToSwift()
  }
}

function openSlashMenuByShortcut() {
  if (isLoadingExternal || isEditingHeaderTitle) return
  hideLinkPopover()
  hideSelectionCommentPill()
  if (activeCommentCtx && !isEditingCommentPopover) hideCommentPopover()

  const { state, view } = editor
  const { selection } = state
  slashMenuState.open = true
  slashMenuState.mode = 'shortcut'
  slashMenuState.query = ''
  slashMenuState.selectedIndex = 0
  slashMenuState.slashRange = null
  slashMenuState.savedSelection = { from: selection.from, to: selection.to }

  slashSearchInputEl.placeholder = tEditor('筛选当前行操作…', 'Filter line actions…')
  slashSearchInputEl.value = ''
  slashSearchSyncToken += 1
  slashSearchWrapEl.classList.add('hidden')
  slashMenuState.filteredItems = filterSlashCommands('')

  try {
    const pos = Math.min(Math.max(selection.head, 0), state.doc.content.size)
    const coords = view.coordsAtPos(pos)
    positionSlashMenu({
      left: coords.left,
      right: coords.right,
      top: coords.top,
      bottom: coords.bottom,
    })
  } catch {
    positionSlashMenu({ left: 32, right: 32, top: 90, bottom: 112 })
  }
}

function toggleSlashMenuByShortcut() {
  if (slashMenuState.open && slashMenuState.mode === 'shortcut') {
    closeSlashMenu({ restoreFocus: true })
  } else {
    openSlashMenuByShortcut()
  }
}

function findCurrentLineTargetNode(state) {
  const { $from } = state.selection
  // 优先匹配列表项 / 任务项，实现精准单行操作
  for (let d = $from.depth; d >= 1; d--) {
    const node = $from.node(d)
    if (node.type.name === 'taskItem' || node.type.name === 'listItem') {
      return {
        node,
        depth: d,
        from: $from.before(d),
        to: $from.after(d),
        parentListDepth: d - 1,
      }
    }
  }
  // 否则匹配顶层块级节点
  if ($from.depth >= 1) {
    return {
      node: $from.node(1),
      depth: 1,
      from: $from.before(1),
      to: $from.after(1),
      parentListDepth: null,
    }
  }
  return null
}

function liftOutOfListAndBlockquote() {
  if (editor.isActive('taskList')) {
    editor.chain().focus().toggleTaskList().run()
  } else if (editor.isActive('bulletList')) {
    editor.chain().focus().toggleBulletList().run()
  } else if (editor.isActive('orderedList')) {
    editor.chain().focus().toggleOrderedList().run()
  }
  if (editor.isActive('blockquote')) {
    editor.chain().focus().toggleBlockquote().run()
  }
}

function insertSimpleMarkdownTable() {
  const { state, schema } = editor
  const { table, tableRow, tableHeader, tableCell } = schema.nodes
  if (!table || !tableRow || !tableHeader || !tableCell) return

  const headerRow = tableRow.create(null, [
    tableHeader.create(null, schema.text(tEditor('列 1', 'Column 1'))),
    tableHeader.create(null, schema.text(tEditor('列 2', 'Column 2'))),
    tableHeader.create(null, schema.text(tEditor('列 3', 'Column 3'))),
  ])
  const bodyRow = tableRow.create(null, [
    tableCell.create(),
    tableCell.create(),
    tableCell.create(),
  ])
  const tableNode = table.create(null, [headerRow, bodyRow])

  const { $from } = state.selection
  let tr = state.tr
  const isEmptyTopPara =
    $from.depth === 1 &&
    $from.parent.type.name === 'paragraph' &&
    $from.parent.textContent.trim() === ''

  let insertPos
  if (isEmptyTopPara) {
    insertPos = $from.before(1)
    tr = tr.replaceWith($from.before(1), $from.after(1), [tableNode, schema.nodes.paragraph.create()])
  } else {
    insertPos = $from.after(1)
    tr = tr.insert(insertPos, [tableNode, schema.nodes.paragraph.create()])
  }
  editor.view.dispatch(tr)
  editor.commands.focus(Math.min(insertPos + 3, editor.state.doc.content.size))
}

function formatTodayDateString() {
  const now = new Date()
  const y = now.getFullYear()
  const m = String(now.getMonth() + 1).padStart(2, '0')
  const d = String(now.getDate()).padStart(2, '0')
  return `${y}-${m}-${d}`
}

function executeSlashCommand(item) {
  if (!item) return
  const mode = slashMenuState.mode
  const slashRange = slashMenuState.slashRange
  const savedSel = slashMenuState.savedSelection

  closeSlashMenu({ restoreFocus: false })

  // 1. 恢复焦点并清理 `/关键词`（仅输入 `/` 模式）
  if (mode === 'slash' && slashRange) {
    const maxSize = editor.state.doc.content.size
    const from = Math.min(Math.max(slashRange.from, 0), maxSize)
    const to = Math.min(Math.max(slashRange.to, from), maxSize)
    if (to > from) {
      editor.chain().focus().deleteRange({ from, to }).run()
    } else {
      editor.commands.focus()
    }
  } else if (savedSel) {
    const maxSize = editor.state.doc.content.size
    const safeFrom = Math.min(Math.max(savedSel.from, 0), maxSize)
    const safeTo = Math.min(Math.max(savedSel.to, 0), maxSize)
    editor.chain().focus().setTextSelection({ from: safeFrom, to: safeTo }).run()
  } else {
    editor.commands.focus()
  }

  // 2. 确认后执行对应的单行操作命令
  switch (item.id) {
    case 'paragraph':
      liftOutOfListAndBlockquote()
      editor.chain().focus().setParagraph().run()
      break
    case 'heading1':
      liftOutOfListAndBlockquote()
      editor.chain().focus().setHeading({ level: 1 }).run()
      break
    case 'heading2':
      liftOutOfListAndBlockquote()
      editor.chain().focus().setHeading({ level: 2 }).run()
      break
    case 'heading3':
      liftOutOfListAndBlockquote()
      editor.chain().focus().setHeading({ level: 3 }).run()
      break
    case 'taskList':
      if (!editor.isActive('taskList')) {
        editor.chain().focus().toggleTaskList().run()
      }
      break
    case 'bulletList':
      if (!editor.isActive('bulletList')) {
        editor.chain().focus().toggleBulletList().run()
      }
      break
    case 'toggleList': {
      const insertPos = editor.state.selection.from
      editor.chain().focus().insertContent({
        type: 'bulletList',
        content: [
          {
            type: 'listItem',
            content: [
              { type: 'paragraph' },
              {
                type: 'bulletList',
                content: [
                  {
                    type: 'listItem',
                    content: [{ type: 'paragraph' }],
                  },
                ],
              },
            ],
          },
        ],
      }).run()
      try {
        const targetPos = Math.min(insertPos + 2, editor.state.doc.content.size)
        const tr = editor.state.tr.setSelection(TextSelection.near(editor.state.doc.resolve(targetPos)))
        tr.setMeta('preserveScroll', true)
        editor.view.dispatch(tr)
      } catch {}
      break
    }
    case 'orderedList':
      if (!editor.isActive('orderedList')) {
        editor.chain().focus().toggleOrderedList().run()
      }
      break
    case 'blockquote':
      if (!editor.isActive('blockquote')) {
        editor.chain().focus().toggleBlockquote().run()
      }
      break
    case 'codeBlock':
      if (!editor.isActive('codeBlock')) {
        editor.chain().focus().toggleCodeBlock().run()
      }
      break
    case 'hr':
      editor.chain().focus().setHorizontalRule().run()
      break
    case 'image':
      postToSwift({ type: 'pickImage' })
      break
    case 'table':
      insertSimpleMarkdownTable()
      break
    case 'dueDate':
      openDueDatePickerForCurrentLine()
      break
    case 'date':
      editor.chain().focus().insertContent(formatTodayDateString()).run()
      break
    case 'comment':
      triggerCommentForCurrentLine()
      break
    case 'duplicateLine': {
      const { state } = editor
      const target = findCurrentLineTargetNode(state)
      if (!target) break
      const cloned = target.node.type.create(
        { ...target.node.attrs },
        target.node.content,
        target.node.marks
      )
      const tr = state.tr.insert(target.to, cloned)
      editor.view.dispatch(tr)
      const focusPos = Math.min(target.to + 2, editor.state.doc.content.size)
      editor.commands.focus(focusPos)
      break
    }
    case 'deleteLine': {
      const { state, schema } = editor
      const target = findCurrentLineTargetNode(state)
      if (!target) break
      let delFrom = target.from
      let delTo = target.to
      if (target.parentListDepth !== null) {
        const parentList = state.selection.$from.node(target.parentListDepth)
        if (parentList.childCount <= 1) {
          delFrom = state.selection.$from.before(target.parentListDepth)
          delTo = state.selection.$from.after(target.parentListDepth)
        }
      }
      let tr = state.tr.delete(delFrom, delTo)
      if (tr.doc.childCount === 0) {
        tr = tr.insert(0, schema.nodes.paragraph.create())
      }
      editor.view.dispatch(tr)
      const nextPos = Math.min(Math.max(delFrom, 1), editor.state.doc.content.size)
      editor.commands.focus(nextPos)
      break
    }
  }
}

function handleSlashMenuEditorKeyDown(event) {
  if (!slashMenuState.open) return false
  if (slashMenuState.mode !== 'slash') return false

  const count = slashMenuState.filteredItems.length
  if (event.key === 'ArrowDown') {
    event.preventDefault()
    if (count > 0) {
      slashMenuState.selectedIndex = (slashMenuState.selectedIndex + 1) % count
      slashSelectionScrollToken += 1
      updateSlashActiveHighlight()
    }
    return true
  }
  if (event.key === 'ArrowUp') {
    event.preventDefault()
    if (count > 0) {
      slashMenuState.selectedIndex = (slashMenuState.selectedIndex - 1 + count) % count
      slashSelectionScrollToken += 1
      updateSlashActiveHighlight()
    }
    return true
  }
  if (event.key === 'Enter' || event.key === 'Tab') {
    if (count > 0) {
      event.preventDefault()
      executeSlashCommand(slashMenuState.filteredItems[slashMenuState.selectedIndex])
      return true
    }
    closeSlashMenu({ restoreFocus: false })
    return false
  }
  if (event.key === 'Escape') {
    event.preventDefault()
    closeSlashMenu({ restoreFocus: true, markDismissed: true })
    return true
  }
  return false
}

slashSearchInputEl.addEventListener('input', () => {
  slashMenuState.query = slashSearchInputEl.value
  slashMenuState.selectedIndex = 0
  renderSlashMenuList()
})

slashSearchInputEl.addEventListener('keydown', (e) => {
  if (e.isComposing || e.keyCode === 229) return
  const count = slashMenuState.filteredItems.length
  if (e.key === 'ArrowDown') {
    e.preventDefault()
    e.stopPropagation()
    if (count > 0) {
      slashMenuState.selectedIndex = (slashMenuState.selectedIndex + 1) % count
      updateSlashActiveHighlight()
    }
  } else if (e.key === 'ArrowUp') {
    e.preventDefault()
    e.stopPropagation()
    if (count > 0) {
      slashMenuState.selectedIndex = (slashMenuState.selectedIndex - 1 + count) % count
      updateSlashActiveHighlight()
    }
  } else if (e.key === 'Enter' || e.key === 'Tab') {
    e.preventDefault()
    e.stopPropagation()
    if (count > 0) {
      executeSlashCommand(slashMenuState.filteredItems[slashMenuState.selectedIndex])
    } else {
      closeSlashMenu({ restoreFocus: true })
    }
  } else if (e.key === 'Escape') {
    e.preventDefault()
    e.stopPropagation()
    closeSlashMenu({ restoreFocus: true })
  } else if (e.metaKey && !e.altKey && !e.shiftKey && e.code === 'Slash') {
    e.preventDefault()
    e.stopPropagation()
    closeSlashMenu({ restoreFocus: true })
  }
})

document.addEventListener(
  'mousedown',
  (e) => {
    if (slashMenuState.open) {
      const target = e.target
      if (!(target instanceof Element && slashMenuEl.contains(target))) {
        closeSlashMenu({ restoreFocus: false })
      }
    }
    if (wikiMentionState.open) {
      const target = e.target
      if (!(target instanceof Element && wikiMentionMenuEl.contains(target))) {
        closeWikiMentionMenu({ restoreFocus: false })
      }
    }
  },
  true
)

// MARK: - `@` 插入 Obsidian 原生双链与划词建双链（支持全库笔记 / `#标题` / `^内容行`）

const wikiMentionMenuEl = document.createElement('div')
wikiMentionMenuEl.id = 'wiki-mention-menu'
wikiMentionMenuEl.className = 'wiki-mention-menu hidden'

const wikiSearchWrapEl = document.createElement('div')
wikiSearchWrapEl.className = 'wiki-mention-search-wrap hidden'
wikiSearchWrapEl.innerHTML = `<span class="slash-search-icon">${WIKI_LINK_ACTION_SVG}</span>`

const wikiSearchInputEl = document.createElement('input')
wikiSearchInputEl.type = 'text'
wikiSearchInputEl.className = 'wiki-mention-search-input'
wikiSearchWrapEl.appendChild(wikiSearchInputEl)

const wikiContextEl = document.createElement('div')
wikiContextEl.className = 'wiki-mention-context hidden'

const wikiListEl = document.createElement('div')
wikiListEl.className = 'wiki-mention-list'

const wikiGuideEl = document.createElement('div')
wikiGuideEl.className = 'wiki-mention-guide'

wikiMentionMenuEl.appendChild(wikiSearchWrapEl)
wikiMentionMenuEl.appendChild(wikiContextEl)
wikiMentionMenuEl.appendChild(wikiListEl)
wikiMentionMenuEl.appendChild(wikiGuideEl)
document.body.appendChild(wikiMentionMenuEl)

const WIKI_MENU_NOTE_ICON = `<svg width="12" height="12" viewBox="0 0 16 16" fill="none"><path d="M4.2 2.4H9.4L12.6 5.6V13.2C12.6 13.75 12.15 14.2 11.6 14.2H4.2C3.65 14.2 3.2 13.75 3.2 13.2V3.4C3.2 2.85 3.65 2.4 4.2 2.4Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/><path d="M9.2 2.5V5.8H12.5" stroke="currentColor" stroke-width="1.25" stroke-linejoin="round"/></svg>`

let wikiSearchSyncToken = 0
let wikiSelectionScrollToken = 0

function emitWikiMentionMenuToSwift() {
  if (!wikiMentionState.open) {
    postToSwift({ type: 'wikiMentionMenu', visible: false })
    return
  }
  const { stage, items, selectedNote, mode } = wikiMentionState
  if (wikiMentionState.selectedIndex >= items.length) {
    wikiMentionState.selectedIndex = 0
  }
  if (wikiMentionState.selectedIndex < 0) {
    wikiMentionState.selectedIndex = Math.max(0, items.length - 1)
  }

  const noteLabel = selectedNote?.isCurrent || !selectedNote
    ? tEditor('当前笔记', 'Current Note')
    : selectedNote.title
  const suffix = stage === 'heading' ? tEditor(' · # 标题', ' · # Headings') : tEditor(' · ^ 内容行', ' · ^ Blocks')
  const contextTitle = stage === 'note' ? '' : `${noteLabel}${suffix}`

  const emptyText =
    stage === 'heading'
      ? tEditor('未找到匹配的标题', 'No matching headings')
      : stage === 'block'
        ? tEditor('未找到匹配的内容行', 'No matching lines')
        : tEditor('未找到匹配的笔记', 'No matching notes')

  const mappedItems = items.map((item) => {
    if (stage === 'note') {
      return {
        title: String(item.title || ''),
        subtitle: item.isCurrent ? tEditor('当前笔记', 'Current note') : String(item.folder || ''),
        iconKind: 'note',
        badgeText: '',
      }
    }
    if (stage === 'heading') {
      return {
        title: String(item.text || ''),
        subtitle: '',
        iconKind: 'heading',
        badgeText: `H${item.level || 1}`,
      }
    }
    return {
      title: String(item.text || ''),
      subtitle: '',
      iconKind: 'block',
      badgeText: item.level > 0 ? `H${item.level}` : '¶',
    }
  })

  postToSwift({
    type: 'wikiMentionMenu',
    visible: true,
    mode,
    stage,
    showSearchInput: mode === 'selection',
    searchText: wikiSearchInputEl.value || '',
    searchSyncToken: wikiSearchSyncToken,
    contextTitle,
    items: mappedItems,
    selectedIndex: wikiMentionState.selectedIndex,
    scrollSelectionToken: wikiSelectionScrollToken,
    emptyText,
    anchor: serializeAnchorRect(wikiMentionState.anchorRect),
  })
}

function closeWikiMentionMenu({ restoreFocus = false, markDismissed = false } = {}) {
  if (markDismissed && wikiMentionState.mode === 'mention' && wikiMentionState.mentionRange) {
    wikiMentionState.dismissedAtPos = wikiMentionState.mentionRange.from
  }
  const selToRestore = wikiMentionState.selectionRange
  wikiMentionState.open = false
  wikiMentionState.stage = 'note'
  wikiMentionState.mentionRange = null
  wikiMentionState.selectionRange = null
  wikiMentionState.anchorRect = null
  wikiMentionState.selectedNote = null
  wikiMentionState.noteQuery = ''
  wikiMentionState.targetQuery = ''
  wikiMentionState.items = []
  wikiMentionState.selectedIndex = 0
  wikiMentionState.pendingBlockInsert = null
  wikiSearchInputEl.value = ''
  wikiSearchWrapEl.classList.add('hidden')
  wikiContextEl.classList.add('hidden')
  wikiMentionMenuEl.classList.add('hidden')
  wikiMentionMenuEl.classList.remove('visible')
  postToSwift({ type: 'wikiMentionMenu', visible: false })
  if (restoreFocus) {
    if (selToRestore) {
      const maxPos = editor.state.doc.content.size
      editor
        .chain()
        .focus()
        .setTextSelection({
          from: Math.min(Math.max(selToRestore.from, 0), maxPos),
          to: Math.min(Math.max(selToRestore.to, 0), maxPos),
        })
        .run()
    } else {
      editor.commands.focus()
    }
  }
}

function positionWikiMentionMenu(anchorRect) {
  if (anchorRect) {
    wikiMentionState.anchorRect = anchorRect
  }
  wikiMentionMenuEl.classList.add('hidden')
  wikiMentionMenuEl.classList.remove('visible')
  emitWikiMentionMenuToSwift()
}

function cleanCurrentDocBlockText(raw) {
  return String(raw || '')
    .replace(/\s*\^[A-Za-z0-9-]{4,}\s*$/, '')
    .replace(/\s*✅\s*\d{4}-\d{2}-\d{2}\s*$/, '')
    .replace(/\s+/g, ' ')
    .trim()
}

function extractCurrentDocTrailingBlockId(raw) {
  const m = String(raw || '').match(/(?:^|\s)\^([A-Za-z0-9-]{4,})\s*$/)
  return m ? m[1] : ''
}

function makeShortAliasPreview(text, maxLen = 28) {
  const cleaned = String(text || '').trim()
  if (cleaned.length <= maxLen) return cleaned
  return `${cleaned.slice(0, maxLen)}…`
}

function extractCurrentDocTargets(mode, query) {
  const { state } = editor
  const q = String(query || '').trim().toLowerCase()
  const items = []
  const mentionFrom = wikiMentionState.mentionRange?.from ?? -1

  state.doc.descendants((node, pos) => {
    if (node.type.name === 'codeBlock') return false
    if (mode === 'heading') {
      if (node.type.name !== 'heading') return
      const rawText = node.textContent || ''
      const clean = cleanCurrentDocBlockText(rawText)
      if (!clean) return
      if (q && !clean.toLowerCase().includes(q)) return
      items.push({
        kind: 'heading',
        text: clean,
        level: node.attrs.level || 1,
        nodePos: pos,
        nodeEndPos: pos + node.nodeSize - 1,
        existingBlockId: node.attrs?.blockId || extractCurrentDocTrailingBlockId(rawText),
        preview: clean,
        isLocalDoc: true,
      })
      return
    }

    if (node.type.name === 'heading' || node.type.name === 'paragraph') {
      // 跳过正在输入 `@...` 的当前行，避免自己链接自己触发死循环
      if (mentionFrom >= pos && mentionFrom <= pos + node.nodeSize) {
        const withoutTrigger = (node.textContent || '').replace(/@[^\r\n]*$/, '').trim()
        if (!withoutTrigger) return
      }
      const rawText = node.textContent || ''
      const clean = cleanCurrentDocBlockText(rawText)
      if (!clean) return
      if (q && !clean.toLowerCase().includes(q)) return
      items.push({
        kind: 'block',
        text: clean,
        level: node.type.name === 'heading' ? (node.attrs.level || 1) : 0,
        nodePos: pos,
        nodeEndPos: pos + node.nodeSize - 1,
        existingBlockId: node.attrs?.blockId || extractCurrentDocTrailingBlockId(rawText),
        preview: makeShortAliasPreview(clean),
        isLocalDoc: true,
      })
    }
  })

  return items.slice(0, 25)
}

function generateLocalBlockId(doc) {
  const used = new Set()
  doc.descendants((node) => {
    if (node.attrs?.blockId) {
      used.add(String(node.attrs.blockId).toLowerCase())
    }
    if (!node.isTextblock) return
    const id = extractCurrentDocTrailingBlockId(node.textContent || '')
    if (id) used.add(id.toLowerCase())
  })
  const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789'
  for (let attempt = 0; attempt < 32; attempt++) {
    let candidate = ''
    for (let i = 0; i < 6; i++) {
      candidate += alphabet[Math.floor(Math.random() * alphabet.length)]
    }
    if (!used.has(candidate)) return candidate
  }
  return `b${Date.now().toString(36).slice(-5)}`
}

function parseAtExpression(raw) {
  const str = String(raw || '')
  const caretIdx = str.indexOf('^')
  if (caretIdx !== -1) {
    let notePart = str.slice(0, caretIdx)
    if (notePart.endsWith('#')) {
      notePart = notePart.slice(0, -1)
    }
    return {
      stage: 'block',
      notePart: notePart.trim(),
      targetQuery: str.slice(caretIdx + 1),
    }
  }
  const hashIdx = str.indexOf('#')
  if (hashIdx !== -1) {
    return {
      stage: 'heading',
      notePart: str.slice(0, hashIdx).trim(),
      targetQuery: str.slice(hashIdx + 1),
    }
  }
  return {
    stage: 'note',
    notePart: str,
    targetQuery: '',
  }
}

function enterWikiSubStage(subStage, explicitNote = null) {
  // subStage: 'heading' | 'block'
  const sep = subStage === 'heading' ? '#' : '^'
  const activeItem =
    explicitNote ||
    (wikiMentionState.stage === 'note'
      ? wikiMentionState.items[wikiMentionState.selectedIndex] || wikiMentionState.items[0]
      : wikiMentionState.selectedNote)

  if (activeItem) {
    wikiMentionState.selectedNote = activeItem
  }

  const noteTitle = activeItem && !activeItem.isCurrent ? activeItem.title : ''

  if (wikiMentionState.mode === 'mention' && wikiMentionState.mentionRange) {
    const replacement = `@${noteTitle}${sep}`
    const { from, to } = wikiMentionState.mentionRange
    const maxPos = editor.state.doc.content.size
    const safeFrom = Math.min(Math.max(from, 0), maxPos)
    const safeTo = Math.min(Math.max(to, safeFrom), maxPos)
    const tr = editor.state.tr.insertText(replacement, safeFrom, safeTo)
    editor.view.dispatch(tr)
    editor.commands.focus()
    return
  }

  if (wikiMentionState.mode === 'selection') {
    wikiSearchInputEl.value = `${noteTitle}${sep}`
    wikiSearchSyncToken += 1
    handleWikiSearchInputChange()
  }
}

function advanceWikiStageForward() {
  if (!wikiMentionState.open) return false
  if (wikiMentionState.stage === 'note') {
    const activeItem = wikiMentionState.items[wikiMentionState.selectedIndex] || wikiMentionState.items[0]
    if (!activeItem) return false
    enterWikiSubStage('heading', activeItem)
    return true
  }
  if (wikiMentionState.stage === 'heading') {
    enterWikiSubStage('block', wikiMentionState.selectedNote)
    return true
  }
  if (wikiMentionState.stage === 'block') {
    const activeItem = wikiMentionState.items[wikiMentionState.selectedIndex]
    if (!activeItem) return false
    selectWikiMentionItem(activeItem)
    return true
  }
  return false
}

function stepWikiStageBackward() {
  if (!wikiMentionState.open) return false
  if (wikiMentionState.stage === 'block') {
    enterWikiSubStage('heading', wikiMentionState.selectedNote)
    return true
  }
  if (wikiMentionState.stage === 'heading') {
    returnToWikiNoteStage()
    return true
  }
  return false
}

function returnToWikiNoteStage() {
  const prevSelected = wikiMentionState.selectedNote
  wikiMentionState.restoreNotePath = prevSelected ? prevSelected.path : null
  wikiMentionState.selectedNote = null
  if (wikiMentionState.mode === 'mention' && wikiMentionState.mentionRange) {
    const { from, to } = wikiMentionState.mentionRange
    const maxPos = editor.state.doc.content.size
    const safeFrom = Math.min(Math.max(from, 0), maxPos)
    const safeTo = Math.min(Math.max(to, safeFrom), maxPos)
    const tr = editor.state.tr.insertText('@', safeFrom, safeTo)
    editor.view.dispatch(tr)
    editor.commands.focus()
    return
  }
  if (wikiMentionState.mode === 'selection') {
    wikiSearchInputEl.value = ''
    wikiSearchSyncToken += 1
    handleWikiSearchInputChange()
  }
}

function renderWikiMentionMenu() {
  positionWikiMentionMenu()
}

function updateWikiMentionActiveHighlight() {
  emitWikiMentionMenuToSwift()
}

function commitWikiLinkInsertion({ target, alias, range, localBlockAppend, appendTrailingSpace }) {
  const { state, schema } = editor
  const wikiType = schema.nodes.wikiLink
  if (!wikiType || !target || !range) return

  const maxSize = state.doc.content.size
  const safeFrom = Math.min(Math.max(range.from, 0), maxSize)
  const safeTo = Math.min(Math.max(range.to, safeFrom), maxSize)

  let tr = state.tr
  // 若链接的是当前笔记内尚未带 blockId 的某一行，直接写入节点隐藏属性（绝不向正文/链接末尾插入可见文字！）
  if (localBlockAppend && typeof localBlockAppend.nodePos === 'number' && localBlockAppend.blockId) {
    const targetNode = tr.doc.nodeAt(localBlockAppend.nodePos)
    if (targetNode && (targetNode.type.name === 'paragraph' || targetNode.type.name === 'heading')) {
      tr = tr.setNodeMarkup(localBlockAppend.nodePos, undefined, {
        ...targetNode.attrs,
        blockId: localBlockAppend.blockId,
      })
    }
  }

  const mappedFrom = tr.mapping.map(safeFrom)
  const mappedTo = tr.mapping.map(safeTo)
  const wikiNode = wikiType.create({
    target: String(target),
    alias: String(alias || ''),
  })
  tr = tr.replaceWith(mappedFrom, mappedTo, wikiNode)

  // 插入后补一个空格让光标可自然继续输入（仅 @ 触发模式且后方无空格时）
  if (appendTrailingSpace) {
    const afterPos = mappedFrom + wikiNode.nodeSize
    const nextChar = afterPos < tr.doc.content.size ? tr.doc.textBetween(afterPos, Math.min(afterPos + 1, tr.doc.content.size)) : ''
    if (nextChar !== ' ') {
      tr = tr.insertText(' ', afterPos)
    }
    tr = tr.setSelection(TextSelection.near(tr.doc.resolve(Math.min(afterPos + 1, tr.doc.content.size))))
  }

  editor.view.dispatch(tr)
  editor.commands.focus()
}

function selectWikiMentionItem(item) {
  if (!item) return
  const mode = wikiMentionState.mode
  const stage = wikiMentionState.stage
  const range = mode === 'selection' ? wikiMentionState.selectionRange : wikiMentionState.mentionRange
  const fixedAlias = mode === 'selection' ? (wikiMentionState.selectionRange?.alias || '') : ''
  const selectedNote = wikiMentionState.selectedNote
  const appendTrailingSpace = mode === 'mention' || Boolean(wikiMentionState.selectionRange?.appendSpace)

  if (!range) {
    closeWikiMentionMenu({ restoreFocus: true })
    return
  }

  // 1. 选了整篇笔记
  if (stage === 'note') {
    const target = item.linkTarget || item.title
    closeWikiMentionMenu({ restoreFocus: false })
    commitWikiLinkInsertion({
      target,
      alias: fixedAlias,
      range,
      localBlockAppend: null,
      appendTrailingSpace,
    })
    return
  }

  const isLocal = Boolean(item.isLocalDoc || !selectedNote || selectedNote.isCurrent)
  const notePrefix = isLocal ? '' : (selectedNote.linkTarget || selectedNote.title)

  // 2. 选了标题（#标题）
  if (stage === 'heading') {
    const target = `${notePrefix}#${item.text}`
    closeWikiMentionMenu({ restoreFocus: false })
    commitWikiLinkInsertion({
      target,
      alias: fixedAlias,
      range,
      localBlockAppend: null,
      appendTrailingSpace,
    })
    return
  }

  // 3. 选了具体内容行（^blockId）
  if (isLocal) {
    const existingId = item.existingBlockId || ''
    const blockId = existingId || generateLocalBlockId(editor.state.doc)
    const target = `#^${blockId}`
    const alias = fixedAlias || item.preview || item.text
    const localAppend = existingId ? null : { nodePos: item.nodePos, blockId }
    closeWikiMentionMenu({ restoreFocus: false })
    commitWikiLinkInsertion({
      target,
      alias,
      range,
      localBlockAppend: localAppend,
      appendTrailingSpace,
    })
    return
  }

  // 跨笔记内容行：已有 blockId 直接插入，否则请求 Swift 写入/复用原生 ^blockId 后回调插入
  if (item.existingBlockId) {
    const target = `${notePrefix}#^${item.existingBlockId}`
    const alias = fixedAlias || item.preview || item.text
    closeWikiMentionMenu({ restoreFocus: false })
    commitWikiLinkInsertion({
      target,
      alias,
      range,
      localBlockAppend: null,
      appendTrailingSpace,
    })
    return
  }

  wikiMentionState.reqId += 1
  const reqId = wikiMentionState.reqId
  wikiMentionState.pendingBlockInsert = {
    reqId,
    mode,
    notePrefix,
    alias: fixedAlias || item.preview || item.text,
    range: { from: range.from, to: range.to },
    appendTrailingSpace,
  }
  postToSwift({
    type: 'ensureWikiBlockId',
    reqId,
    filePath: selectedNote.path,
    lineIndex: item.lineIndex,
  })
}

function findMatchingNoteInCache(notePart) {
  const q = String(notePart || '').trim().toLowerCase()
  if (!q) return null
  if (wikiMentionState.selectedNote && wikiMentionState.selectedNote.title.toLowerCase() === q) {
    return wikiMentionState.selectedNote
  }
  const pool = wikiMentionState.lastNotesCache || []
  return (
    pool.find((n) => n.title.toLowerCase() === q) ||
    pool.find((n) => n.linkTarget.toLowerCase() === q) ||
    pool.find((n) => n.title.toLowerCase().startsWith(q)) ||
    pool.find((n) => n.title.toLowerCase().includes(q)) ||
    null
  )
}

function queryWikiMentionData(rawExpr, anchorRect) {
  const parsed = parseAtExpression(rawExpr)
  wikiMentionState.stage = parsed.stage
  wikiMentionState.noteQuery = parsed.notePart
  wikiMentionState.targetQuery = parsed.targetQuery
  wikiMentionState.selectedIndex = 0

  if (parsed.stage === 'note') {
    wikiMentionState.selectedNote = null
    wikiMentionState.reqId += 1
    postToSwift({
      type: 'searchWikiNotes',
      reqId: wikiMentionState.reqId,
      query: parsed.notePart,
    })
    if (anchorRect) positionWikiMentionMenu(anchorRect)
    return
  }

  // `#标题` 或 `^内容行`
  if (!parsed.notePart) {
    wikiMentionState.selectedNote = {
      path: '',
      title: currentNoteTitle,
      linkTarget: '',
      isCurrent: true,
    }
    wikiMentionState.items = extractCurrentDocTargets(parsed.stage, parsed.targetQuery)
    renderWikiMentionMenu()
    if (anchorRect) positionWikiMentionMenu(anchorRect)
    return
  }

  const matchedNote = findMatchingNoteInCache(parsed.notePart)
  if (!matchedNote) {
    // 若用户飞快直接盲打 `@笔记名#` 且缓存尚未命中，自动先补查一次笔记再接续查标题/行
    wikiMentionState.selectedNote = null
    wikiMentionState.reqId += 1
    postToSwift({
      type: 'searchWikiNotes',
      reqId: wikiMentionState.reqId,
      query: parsed.notePart,
    })
    if (anchorRect) positionWikiMentionMenu(anchorRect)
    return
  }

  wikiMentionState.selectedNote = matchedNote
  if (matchedNote.isCurrent) {
    wikiMentionState.items = extractCurrentDocTargets(parsed.stage, parsed.targetQuery)
    renderWikiMentionMenu()
    if (anchorRect) positionWikiMentionMenu(anchorRect)
    return
  }

  wikiMentionState.reqId += 1
  postToSwift({
    type: 'listWikiTargets',
    reqId: wikiMentionState.reqId,
    filePath: matchedNote.path,
    mode: parsed.stage,
    query: parsed.targetQuery,
  })
  if (anchorRect) positionWikiMentionMenu(anchorRect)
}

function detectWikiMentionTrigger() {
  const { state } = editor
  const { selection } = state
  if (!selection || !selection.empty) return null
  if (editor.isActive('codeBlock')) return null

  const { $from } = selection
  const parentName = $from.parent.type.name
  if (parentName !== 'paragraph' && parentName !== 'heading') return null

  const blockStart = $from.start()
  const textBefore = state.doc.textBetween(blockStart, selection.from, '\n', '\0')
  const match = textBefore.match(/(?:^|\s)@([^\r\n\0]{0,64})$/)
  if (!match) return null

  const rawExpr = match[1] || ''
  // 若在普通句子里继续打了太多空格且无 #/^，自动避免误弹
  if (!rawExpr.includes('#') && !rawExpr.includes('^') && (rawExpr.match(/\s/g) || []).length > 2) {
    return null
  }

  const atFrom = selection.from - rawExpr.length - 1
  if (atFrom < blockStart) return null
  if (state.doc.textBetween(atFrom, atFrom + 1, '\n', '\0') !== '@') return null

  return {
    from: atFrom,
    to: selection.from,
    rawExpr,
  }
}

function updateWikiMentionFromEditor() {
  if (isLoadingExternal || isEditingHeaderTitle || slashMenuState.open) {
    if (wikiMentionState.open && wikiMentionState.mode === 'mention') {
      closeWikiMentionMenu({ restoreFocus: false })
    }
    return
  }
  if (wikiMentionState.open && wikiMentionState.mode === 'selection') {
    return
  }

  const trigger = detectWikiMentionTrigger()
  if (!trigger) {
    wikiMentionState.dismissedAtPos = null
    if (wikiMentionState.open) {
      closeWikiMentionMenu({ restoreFocus: false })
    }
    return
  }

  if (wikiMentionState.dismissedAtPos === trigger.from) {
    return
  }

  hideLinkPopover()
  hideSelectionCommentPill()
  if (activeCommentCtx && !isEditingCommentPopover) hideCommentPopover()

  wikiMentionState.open = true
  wikiMentionState.mode = 'mention'
  wikiMentionState.mentionRange = { from: trigger.from, to: trigger.to }
  wikiMentionState.selectionRange = null
  wikiSearchWrapEl.classList.add('hidden')

  let rect = null
  try {
    const coords = editor.view.coordsAtPos(trigger.from)
    rect = { left: coords.left, right: coords.right, top: coords.top, bottom: coords.bottom }
  } catch {}
  queryWikiMentionData(trigger.rawExpr, rect)
}

function openWikiMentionForSelection({ from, to, alias, rect, appendSpace = false }) {
  hideLinkPopover()
  hideSelectionCommentPill()
  if (slashMenuState.open) closeSlashMenu({ restoreFocus: false })
  if (activeCommentCtx && !isEditingCommentPopover) hideCommentPopover()

  wikiMentionState.open = true
  wikiMentionState.mode = 'selection'
  wikiMentionState.stage = 'note'
  wikiMentionState.mentionRange = null
  wikiMentionState.selectionRange = { from, to, alias, appendSpace: Boolean(appendSpace) }
  wikiMentionState.selectedNote = null

  wikiSearchInputEl.placeholder = tEditor('搜笔记、#标题 或 ^内容行…', 'Search note, #heading or ^line…')
  wikiSearchInputEl.value = ''
  wikiSearchSyncToken += 1
  wikiSearchWrapEl.classList.add('hidden')

  queryWikiMentionData('', rect)
}

function toggleWikiLinkMenuByShortcut() {
  if (isLoadingExternal || isEditingHeaderTitle) return
  if (wikiMentionState.open && wikiMentionState.mode === 'selection') {
    closeWikiMentionMenu({ restoreFocus: true })
    return
  }
  if (wikiMentionState.open) {
    closeWikiMentionMenu({ restoreFocus: false })
  }

  const { state, view } = editor
  const { selection } = state
  if (editor.isActive('codeBlock')) return

  const selectedText = selection.empty ? '' : state.doc.textBetween(selection.from, selection.to, ' ').trim()
  let anchorRect = null
  if (!selection.empty) {
    const domSel = window.getSelection()
    if (domSel && domSel.rangeCount > 0 && !domSel.isCollapsed) {
      const r = domSel.getRangeAt(0).getBoundingClientRect()
      if (r && (r.width > 0 || r.height > 0)) {
        anchorRect = { left: r.left, right: r.right, top: r.top, bottom: r.bottom }
      }
    }
  }
  if (!anchorRect) {
    try {
      const pos = Math.min(Math.max(selection.head, 0), state.doc.content.size)
      const c = view.coordsAtPos(pos)
      anchorRect = { left: c.left, right: c.right, top: c.top, bottom: c.bottom }
    } catch {
      anchorRect = { left: 32, right: 32, top: 96, bottom: 118 }
    }
  }

  openWikiMentionForSelection({
    from: selection.from,
    to: selection.to,
    alias: selectedText,
    rect: anchorRect,
    appendSpace: selection.empty,
  })
}

function handleWikiSearchInputChange() {
  if (!wikiMentionState.open || wikiMentionState.mode !== 'selection') return
  queryWikiMentionData(wikiSearchInputEl.value, null)
}

wikiSearchInputEl.addEventListener('input', handleWikiSearchInputChange)

wikiSearchInputEl.addEventListener('keydown', (e) => {
  if (e.isComposing || e.keyCode === 229) return
  const count = wikiMentionState.items.length
  const val = wikiSearchInputEl.value
  const caretAtEnd = wikiSearchInputEl.selectionStart === val.length && wikiSearchInputEl.selectionEnd === val.length

  if (e.key === 'ArrowDown') {
    e.preventDefault()
    e.stopPropagation()
    if (count > 0) {
      wikiMentionState.selectedIndex = (wikiMentionState.selectedIndex + 1) % count
      updateWikiMentionActiveHighlight()
    }
  } else if (e.key === 'ArrowUp') {
    e.preventDefault()
    e.stopPropagation()
    if (count > 0) {
      wikiMentionState.selectedIndex = (wikiMentionState.selectedIndex - 1 + count) % count
      updateWikiMentionActiveHighlight()
    }
  } else if (e.key === 'ArrowRight' && caretAtEnd) {
    if (advanceWikiStageForward()) {
      e.preventDefault()
      e.stopPropagation()
    }
  } else if (e.key === 'ArrowLeft' && wikiMentionState.stage !== 'note') {
    // 标题/内容行阶段，若查询词为空或光标位于分隔符右侧时，按 ← 直接返回上一级
    if (!wikiMentionState.targetQuery || wikiSearchInputEl.selectionStart <= val.length - wikiMentionState.targetQuery.length) {
      if (stepWikiStageBackward()) {
        e.preventDefault()
        e.stopPropagation()
      }
    }
  } else if ((e.key === '#' || e.key === '^') && wikiMentionState.stage === 'note' && count > 0) {
    // 关键修复：高亮任意一篇笔记时直接敲 # 或 ^，精准锁定该高亮笔记（而非误入当前笔记）
    const activeItem = wikiMentionState.items[wikiMentionState.selectedIndex] || wikiMentionState.items[0]
    if (activeItem) {
      e.preventDefault()
      e.stopPropagation()
      enterWikiSubStage(e.key === '#' ? 'heading' : 'block', activeItem)
    }
  } else if (e.key === '^' && wikiMentionState.stage === 'heading') {
    e.preventDefault()
    e.stopPropagation()
    enterWikiSubStage('block', wikiMentionState.selectedNote)
  } else if (e.key === 'Enter' || e.key === 'Tab') {
    e.preventDefault()
    e.stopPropagation()
    if (count > 0) {
      selectWikiMentionItem(wikiMentionState.items[wikiMentionState.selectedIndex])
    } else {
      closeWikiMentionMenu({ restoreFocus: true })
    }
  } else if (e.key === 'Escape') {
    e.preventDefault()
    e.stopPropagation()
    closeWikiMentionMenu({ restoreFocus: true })
  } else if (e.metaKey && !e.altKey && !e.shiftKey && e.code === 'KeyL') {
    e.preventDefault()
    e.stopPropagation()
    closeWikiMentionMenu({ restoreFocus: true })
  }
})

function handleWikiMentionEditorKeyDown(event) {
  if (!wikiMentionState.open || wikiMentionState.mode !== 'mention') return false

  const count = wikiMentionState.items.length
  if (event.key === 'ArrowDown') {
    event.preventDefault()
    if (count > 0) {
      wikiMentionState.selectedIndex = (wikiMentionState.selectedIndex + 1) % count
      wikiSelectionScrollToken += 1
      updateWikiMentionActiveHighlight()
    }
    return true
  }
  if (event.key === 'ArrowUp') {
    event.preventDefault()
    if (count > 0) {
      wikiMentionState.selectedIndex = (wikiMentionState.selectedIndex - 1 + count) % count
      wikiSelectionScrollToken += 1
      updateWikiMentionActiveHighlight()
    }
    return true
  }
  if (event.key === 'ArrowRight') {
    if (advanceWikiStageForward()) {
      event.preventDefault()
      return true
    }
    return false
  }
  if (event.key === 'ArrowLeft' && wikiMentionState.stage !== 'note') {
    if (!wikiMentionState.targetQuery) {
      if (stepWikiStageBackward()) {
        event.preventDefault()
        return true
      }
    }
    return false
  }
  if ((event.key === '#' || event.key === '^') && wikiMentionState.stage === 'note' && count > 0) {
    const activeItem = wikiMentionState.items[wikiMentionState.selectedIndex] || wikiMentionState.items[0]
    if (activeItem) {
      event.preventDefault()
      enterWikiSubStage(event.key === '#' ? 'heading' : 'block', activeItem)
      return true
    }
  }
  if (event.key === '^' && wikiMentionState.stage === 'heading') {
    event.preventDefault()
    enterWikiSubStage('block', wikiMentionState.selectedNote)
    return true
  }
  if (event.key === 'Enter' || event.key === 'Tab') {
    if (count > 0) {
      event.preventDefault()
      selectWikiMentionItem(wikiMentionState.items[wikiMentionState.selectedIndex])
      return true
    }
    closeWikiMentionMenu({ restoreFocus: false })
    return false
  }
  if (event.key === 'Escape') {
    event.preventDefault()
    closeWikiMentionMenu({ restoreFocus: true, markDismissed: true })
    return true
  }
  return false
}

const headerRowEl = document.getElementById('note-header-row')
const headerTitleEl = document.getElementById('note-header-title')
const headerErrorEl = document.getElementById('note-header-error')
const headerFoldBtnEl = document.getElementById('note-header-fold-btn')
let isPageFolded = false
let currentNoteTitle = ''
let headerErrorTimer = null

function syncHeaderTitlePlaceholder() {
  if (!headerTitleEl) return
  headerTitleEl.setAttribute('data-placeholder', tEditor('无标题笔记', 'Untitled Note'))
  headerTitleEl.title = tEditor('点击直接修改笔记文件名（同步更新 Obsidian）', 'Click to rename file (syncs with Obsidian)')
}
syncHeaderTitlePlaceholder()

function showHeaderRenameError(message) {
  if (!headerErrorEl) return
  clearTimeout(headerErrorTimer)
  if (!message) {
    headerErrorEl.textContent = ''
    headerErrorEl.classList.add('hidden')
    return
  }
  headerErrorEl.textContent = message
  headerErrorEl.classList.remove('hidden')
  headerErrorTimer = setTimeout(() => {
    headerErrorEl.classList.add('hidden')
  }, 3200)
}

function commitHeaderTitleRename() {
  if (!headerTitleEl) return
  const draft = (headerTitleEl.textContent || '')
    .replace(/\r?\n+/g, ' ')
    .trim()

  if (!draft) {
    headerTitleEl.textContent = currentNoteTitle
    return
  }
  if (draft === currentNoteTitle) {
    headerTitleEl.textContent = currentNoteTitle
    return
  }
  clearTimeout(saveTimer)
  const latestMd = docToMarkdown(editor.state.doc)
  lastEmittedMarkdown = latestMd
  postToSwift({ type: 'renameTitle', title: draft, markdown: latestMd })
}

headerTitleEl?.addEventListener('focus', () => {
  isEditingHeaderTitle = true
  showHeaderRenameError('')
  if (slashMenuState.open) closeSlashMenu({ restoreFocus: false })
})

headerTitleEl?.addEventListener('compositionstart', () => {
  headerTitleComposing = true
})

headerTitleEl?.addEventListener('compositionend', () => {
  headerTitleComposing = false
})

headerTitleEl?.addEventListener('paste', (e) => {
  e.preventDefault()
  const text = (e.clipboardData?.getData('text/plain') || '').replace(/\r?\n+/g, ' ')
  document.execCommand('insertText', false, text)
})

headerTitleEl?.addEventListener('keydown', (e) => {
  if (headerTitleComposing || e.isComposing || e.keyCode === 229) return
  if (e.key === 'Enter') {
    e.preventDefault()
    e.stopPropagation()
    isEditingHeaderTitle = false
    commitHeaderTitleRename()
    headerTitleEl.blur()
    editor.commands.focus('start')
  } else if (e.key === 'Escape') {
    e.preventDefault()
    e.stopPropagation()
    isEditingHeaderTitle = false
    headerTitleEl.textContent = currentNoteTitle
    showHeaderRenameError('')
    headerTitleEl.blur()
    editor.commands.focus()
  } else if (e.key === 'ArrowDown') {
    e.preventDefault()
    e.stopPropagation()
    isEditingHeaderTitle = false
    commitHeaderTitleRename()
    headerTitleEl.blur()
    editor.commands.focus('start')
  }
})

headerTitleEl?.addEventListener('blur', () => {
  if (!isEditingHeaderTitle) return
  isEditingHeaderTitle = false
  commitHeaderTitleRename()
})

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

function collectFoldedHeadingKeys(doc) {
  if (!doc) return []
  const keys = []
  const seenCounts = new Map()
  for (let i = 0; i < doc.childCount; i++) {
    const child = doc.child(i)
    if (child.type.name !== 'heading') continue
    const lvl = child.attrs.level || 1
    if (lvl > 3) continue
    const rawTitle = (child.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 120)
    const countKey = `${lvl}:${rawTitle}`
    const occ = seenCounts.get(countKey) || 0
    seenCounts.set(countKey, occ + 1)
    if (child.attrs.folded) {
      keys.push(`${countKey}::${occ}`)
    }
  }
  return keys.slice(0, 200)
}

function applyFoldedHeadingKeys(ed, keys) {
  if (!ed || ed.isDestroyed || !Array.isArray(keys) || keys.length === 0) return
  const keySet = new Set(keys.filter((k) => typeof k === 'string' && k.length > 0))
  if (keySet.size === 0) return
  const { doc } = ed.state
  const seenCounts = new Map()
  const positionsToFold = []
  let offset = 0
  for (let i = 0; i < doc.childCount; i++) {
    const child = doc.child(i)
    const pos = offset
    offset += child.nodeSize
    if (child.type.name !== 'heading') continue
    const lvl = child.attrs.level || 1
    if (lvl > 3) continue
    const rawTitle = (child.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 120)
    const countKey = `${lvl}:${rawTitle}`
    const occ = seenCounts.get(countKey) || 0
    seenCounts.set(countKey, occ + 1)
    if (keySet.has(`${countKey}::${occ}`) && !child.attrs.folded) {
      positionsToFold.push({ pos, attrs: child.attrs })
    }
  }
  if (positionsToFold.length === 0) return
  const tr = ed.state.tr
  for (const item of positionsToFold) {
    tr.setNodeMarkup(item.pos, undefined, { ...item.attrs, folded: true })
  }
  tr.setMeta('headingFoldOnly', true)
  tr.setMeta('preserveScroll', true)
  ed.view.dispatch(tr)
}

let foldStateEmitTimer = null
function emitFoldStateToSwiftNow() {
  if (isLoadingExternal || window.__obsidianExternalLoading || !editor || editor.isDestroyed) return
  postToSwift({
    type: 'foldStateChanged',
    foldState: {
      pageFolded: Boolean(isPageFolded),
      headings: collectFoldedHeadingKeys(editor.state.doc),
      lists: getFoldedListKeys(editor),
    },
  })
}

function scheduleEmitFoldStateToSwift() {
  clearTimeout(foldStateEmitTimer)
  foldStateEmitTimer = setTimeout(() => {
    foldStateEmitTimer = null
    emitFoldStateToSwiftNow()
  }, 80)
}

function setPageFolded(folded, animate = false, silent = false) {
  const nextFolded = Boolean(folded)
  if (!headerRowEl || !editorRootEl) {
    isPageFolded = nextFolded
    if (!silent) scheduleEmitFoldStateToSwift()
    return
  }

  cancelFoldAnimationFor(headerRowEl)
  const wasFolded = isPageFolded
  isPageFolded = nextFolded
  headerRowEl.classList.toggle('is-folded', isPageFolded)
  if (!silent && wasFolded !== isPageFolded) {
    scheduleEmitFoldStateToSwift()
  }

  if (!animate || wasFolded === isPageFolded) {
    editorRootEl.classList.remove('page-unfolding')
    editorRootEl.classList.toggle('page-folded-hidden', isPageFolded)
    return
  }

  if (isPageFolded) {
    editorRootEl.classList.remove('page-unfolding')
    animatePageFadeFold(headerRowEl, editorRootEl, true, () => {
      if (isPageFolded) {
        editorRootEl.classList.add('page-folded-hidden')
      }
    })
  } else {
    editorRootEl.classList.remove('page-folded-hidden', 'page-unfolding')
    animatePageFadeFold(headerRowEl, editorRootEl, false)
  }
}

headerFoldBtnEl?.addEventListener('click', (e) => {
  e.preventDefault()
  e.stopPropagation()
  setPageFolded(!isPageFolded, true)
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
    if (!isEditingHeaderTitle) {
      headerTitleEl.textContent = ''
    }
    headerRowEl.classList.add('hidden')
  } else {
    if (!isEditingHeaderTitle) {
      headerTitleEl.textContent = currentNoteTitle
    }
    headerRowEl.classList.remove('hidden')
  }
}

let pendingCalendarJump = null
let pendingLineJump = null
let pendingAnchorJump = null
let loadMarkdownScrollRAF = null
let calendarHighlightTimer = null
let anchorDomHighlightTimer = null

function performScrollToAnchor(kind, value) {
  const cleanVal = String(value || '').trim()
  if (!cleanVal) return

  if (isPageFolded) {
    setPageFolded(false)
  }

  let matchedPos = null
  let matchedNodeSize = 0
  const valLower = cleanVal.toLowerCase()

  if (kind === 'heading') {
    let fuzzyPos = null
    let fuzzySize = 0
    editor.state.doc.descendants((node, pos) => {
      if (matchedPos !== null) return false
      if (node.type.name !== 'heading') return
      const headingText = cleanCurrentDocBlockText(node.textContent || '').toLowerCase()
      if (headingText === valLower) {
        matchedPos = pos
        matchedNodeSize = node.nodeSize
        return false
      }
      if (fuzzyPos === null && headingText && (headingText.includes(valLower) || valLower.includes(headingText))) {
        fuzzyPos = pos
        fuzzySize = node.nodeSize
      }
    })
    if (matchedPos === null && fuzzyPos !== null) {
      matchedPos = fuzzyPos
      matchedNodeSize = fuzzySize
    }
  } else if (kind === 'blockId') {
    const idRegex = new RegExp(`(?:^|\\s)\\^${cleanVal.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?:\\s|$)`, 'i')
    editor.state.doc.descendants((node, pos) => {
      if (matchedPos !== null) return false
      if (node.attrs?.blockId && String(node.attrs.blockId).toLowerCase() === valLower) {
        matchedPos = pos
        matchedNodeSize = node.nodeSize
        return false
      }
      if (!node.isTextblock) return
      const text = node.textContent || ''
      if (idRegex.test(text)) {
        matchedPos = pos
        matchedNodeSize = node.nodeSize
        return false
      }
    })
  }

  if (matchedPos === null) return

  unfoldHeadingsContainingPos(matchedPos)

  const liveNode = editor.state.doc.nodeAt(matchedPos)
  const nodeSize = liveNode ? liveNode.nodeSize : matchedNodeSize
  const highlightFrom = matchedPos
  const highlightTo = matchedPos + nodeSize
  const caretPos = Math.min(Math.max(matchedPos + 1, 1), editor.state.doc.content.size)

  try {
    const tr = editor.state.tr.setSelection(
      TextSelection.near(editor.state.doc.resolve(caretPos), 1)
    )
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
  } catch {}
  editor.commands.focus()
  flashCalendarJumpNode(highlightFrom, highlightTo)

  requestAnimationFrame(() => {
    let targetEl = null
    try {
      const domPos = editor.view.domAtPos(caretPos)
      const baseEl = domPos?.node instanceof Element ? domPos.node : domPos?.node?.parentElement
      if (baseEl) {
        targetEl = baseEl.closest('.foldable-heading-row, p, h1, h2, h3, h4, h5, h6, li') || baseEl
      }
    } catch {}

    if (targetEl) {
      clearTimeout(anchorDomHighlightTimer)
      targetEl.classList.remove('anchor-jump-highlight')
      void targetEl.offsetWidth
      targetEl.classList.add('anchor-jump-highlight')
      anchorDomHighlightTimer = setTimeout(() => {
        targetEl?.classList.remove('anchor-jump-highlight')
      }, 1700)
    }

    let rect = targetEl ? targetEl.getBoundingClientRect() : null
    if (!rect || (rect.width === 0 && rect.height === 0)) {
      try {
        const coords = editor.view.coordsAtPos(caretPos)
        if (coords) {
          rect = { top: coords.top, bottom: coords.bottom }
        }
      } catch {}
    }

    if (rect) {
      const desiredTop = Math.max(88, Math.round(window.innerHeight * 0.28))
      const nextTop = Math.max(0, getScrollTop() + rect.top - desiredTop)
      if (scrollViewportEl) {
        scrollViewportEl.scrollTo({ top: nextTop, behavior: 'smooth' })
      } else {
        window.scrollTo({ top: nextTop, behavior: 'smooth' })
      }
      requestAnimationFrame(updateScrollEdgeFades)
    }
  })
}

function normalizeTaskMatchText(raw) {
  return String(raw || '')
    .replace(/\s*✅\s*\d{4}-\d{2}-\d{2}/g, '')
    .replace(/\s*(?:➕|📅|⏳)\s*\d{4}-\d{2}-\d{2}/g, '')
    .replace(/\s*[⏫🔼🔽🔺]\s*/g, ' ')
    .replace(/\[([^\]]+)\]\([^\)]+\)/g, '$1')
    .replace(/==([^=\n]+?)==/g, '$1')
    .replace(/%%[\s\S]+?%%/g, '')
    .replace(/\*\*/g, '')
    .replace(/__/g, '')
    .replace(/~~/g, '')
    .replace(/\s+/g, ' ')
    .trim()
}

function extractTaskParagraphCleanText(paraNode) {
  if (!paraNode) return ''
  let raw = ''
  paraNode.descendants((child) => {
    if (child.isText) {
      raw += child.text || ''
    } else if (child.type.name === 'linkMention') {
      raw += child.attrs.title || child.attrs.url || ''
    } else if (child.type.name === 'wikiLink') {
      raw += child.attrs.alias || child.attrs.target || ''
    }
  })
  return normalizeTaskMatchText(raw)
}

function unfoldHeadingsContainingPos(targetPos) {
  const { state } = editor
  const doc = state.doc
  if (targetPos < 0 || targetPos > doc.content.size) return

  const $target = doc.resolve(Math.min(targetPos + 1, doc.content.size))
  if ($target.depth < 1) return
  const targetTopPos = $target.before(1)

  // 正向模拟 FoldableHeading 的折叠区间，收集所有遮挡 targetTopPos 的已折叠标题
  const toUnfold = []
  let activeFoldLevel = null
  doc.forEach((child, offset) => {
    if (offset > targetTopPos) return
    if (offset === targetTopPos) return
    if (child.type.name === 'heading') {
      const lvl = child.attrs.level || 1
      if (activeFoldLevel !== null && lvl <= activeFoldLevel) {
        activeFoldLevel = null
      }
      if (child.attrs.folded && lvl <= 3) {
        toUnfold.push({ pos: offset, node: child, level: lvl })
        if (activeFoldLevel === null || lvl < activeFoldLevel) {
          activeFoldLevel = lvl
        }
      }
    }
  })

  if (activeFoldLevel === null || toUnfold.length === 0) return

  // 过滤出确实仍在遮挡 targetTopPos 的标题（在它们之后、targetTopPos 之前没有更高级/同级标题打断）
  const tr = state.tr
  let modified = false
  for (const h of toUnfold) {
    let closedBeforeTarget = false
    doc.forEach((child, offset) => {
      if (offset <= h.pos || offset >= targetTopPos) return
      if (child.type.name === 'heading' && (child.attrs.level || 1) <= h.level) {
        closedBeforeTarget = true
      }
    })
    if (!closedBeforeTarget) {
      tr.setNodeMarkup(h.pos, undefined, { ...h.node.attrs, folded: false })
      modified = true
    }
  }
  if (modified) {
    tr.setMeta('headingFoldOnly', true)
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
  }
}

function flashCalendarJumpNode(from, to) {
  if (typeof from !== 'number' || typeof to !== 'number' || from >= to) return
  clearTimeout(calendarHighlightTimer)
  const clearTr = editor.state.tr
  clearTr.setMeta(calendarJumpHighlightKey, null)
  clearTr.setMeta('preserveScroll', true)
  editor.view.dispatch(clearTr)

  requestAnimationFrame(() => {
    if (editor.isDestroyed) return
    if (to > editor.state.doc.content.size) return
    const setTr = editor.state.tr
    setTr.setMeta(calendarJumpHighlightKey, { from, to })
    setTr.setMeta('preserveScroll', true)
    editor.view.dispatch(setTr)

    calendarHighlightTimer = setTimeout(() => {
      if (editor.isDestroyed) return
      const doneTr = editor.state.tr
      doneTr.setMeta(calendarJumpHighlightKey, null)
      doneTr.setMeta('preserveScroll', true)
      editor.view.dispatch(doneTr)
    }, 1500)
  })
}

function performJumpToTask(payload) {
  if (!payload) return
  const targetClean = normalizeTaskMatchText(payload.text || '')
  const targetOrdinal = typeof payload.taskOrdinal === 'number' ? payload.taskOrdinal : null
  const targetCompleted = typeof payload.isCompleted === 'boolean' ? payload.isCompleted : null
  const targetCompletedDate = typeof payload.completedDate === 'string' ? payload.completedDate : null

  if (isPageFolded) {
    setPageFolded(false)
  }

  const candidates = []
  let ordinal = 0
  editor.state.doc.descendants((node, pos) => {
    if (node.type.name !== 'taskItem') return
    const firstPara = node.firstChild && node.firstChild.type.name === 'paragraph' ? node.firstChild : null
    const rawParaText = firstPara ? firstPara.textContent || '' : ''
    const doneMatch = rawParaText.match(/✅\s*(\d{4}-\d{2}-\d{2})/)
    candidates.push({
      pos,
      node,
      firstPara,
      ordinal,
      checked: Boolean(node.attrs.checked),
      completedDate: doneMatch ? doneMatch[1] : null,
      cleanText: extractTaskParagraphCleanText(firstPara),
    })
    ordinal += 1
  })

  if (candidates.length === 0) return

  let pool = []
  if (targetClean) {
    pool = candidates.filter((c) => c.cleanText === targetClean)
    if (pool.length === 0) {
      pool = candidates.filter(
        (c) => c.cleanText && (c.cleanText.includes(targetClean) || targetClean.includes(c.cleanText))
      )
    }
  }
  if (pool.length === 0 && targetOrdinal !== null) {
    const byOrd = candidates.find((c) => c.ordinal === targetOrdinal)
    if (byOrd) pool = [byOrd]
  }
  if (pool.length === 0) return

  pool.sort((a, b) => {
    const score = (c) => {
      let s = 0
      if (targetCompleted !== null && c.checked === targetCompleted) s += 100
      if (targetCompletedDate && c.completedDate === targetCompletedDate) s += 50
      if (targetOrdinal !== null) s -= Math.abs(c.ordinal - targetOrdinal)
      return s
    }
    return score(b) - score(a)
  })

  const matched = pool[0]
  unfoldHeadingsContainingPos(matched.pos)

  const liveNode = editor.state.doc.nodeAt(matched.pos)
  const liveFirstPara = liveNode?.firstChild && liveNode.firstChild.type.name === 'paragraph' ? liveNode.firstChild : null
  const highlightFrom = liveFirstPara ? matched.pos + 1 : matched.pos
  const highlightTo = liveFirstPara
    ? matched.pos + 1 + liveFirstPara.nodeSize
    : matched.pos + (liveNode ? liveNode.nodeSize : 0)
  const caretPos = liveFirstPara
    ? matched.pos + 1 + liveFirstPara.nodeSize - 1
    : Math.min(matched.pos + 1, editor.state.doc.content.size)

  try {
    const tr = editor.state.tr.setSelection(
      TextSelection.near(editor.state.doc.resolve(caretPos), -1)
    )
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
  } catch {}
  editor.commands.focus()
  flashCalendarJumpNode(highlightFrom, highlightTo)

  requestAnimationFrame(() => {
    let targetEl = null
    try {
      const domPos = editor.view.domAtPos(caretPos)
      const baseEl = domPos?.node instanceof Element ? domPos.node : domPos?.node?.parentElement
      if (baseEl) {
        const taskLi = baseEl.closest('ul[data-type="taskList"] > li')
        targetEl = taskLi?.querySelector(':scope > div > p') || baseEl.closest('p') || taskLi
      }
    } catch {}
    let rect = targetEl ? targetEl.getBoundingClientRect() : null
    if (!rect || (rect.width === 0 && rect.height === 0)) {
      try {
        const coords = editor.view.coordsAtPos(caretPos)
        if (coords) {
          rect = { top: coords.top, bottom: coords.bottom, height: coords.bottom - coords.top }
        }
      } catch {}
    }
    if (rect) {
      const desiredTop = Math.max(88, Math.round(window.innerHeight * 0.30))
      const nextTop = Math.max(0, getScrollTop() + rect.top - desiredTop)
      if (scrollViewportEl) {
        scrollViewportEl.scrollTo({ top: nextTop, behavior: 'smooth' })
      } else {
        window.scrollTo({ top: nextTop, behavior: 'smooth' })
      }
      requestAnimationFrame(updateScrollEdgeFades)
    }
  })
}

function normalizeLineMatchText(raw) {
  return String(raw || '')
    .replace(/✅\s*\d{4}-\d{2}-\d{2}/g, '')
    .replace(/(?:➕|📅|⏳)\s*\d{4}-\d{2}-\d{2}/g, '')
    .replace(/[⏫🔼🔽🔺]/g, '')
    .replace(/%%[\s\S]+?%%/g, '')
    .replace(/\s*\^[A-Za-z0-9-]+$/g, '')
    .replace(/\*\*([^\n]+?)\*\*/g, '$1')
    .replace(/__([^\n]+?)__/g, '$1')
    .replace(/~~([^\n]+?)~~/g, '$1')
    .replace(/==([^\n]+?)==/g, '$1')
    .replace(/`([^`\n]+?)`/g, '$1')
    .replace(/\[\[([^\]|]+)\|([^\]]+)\]\]/g, '$2')
    .replace(/\[\[([^\]]+)\]\]/g, '$1')
    .replace(/\[([^\]]+)\]\([^\)]+\)(?=[^\s,.;:!?，。；：！？、）\)\]])/g, '$1 ')
    .replace(/\[([^\]]+)\]\([^\)]+\)/g, '$1')
    .replace(/\s+/g, ' ')
    .trim()
}

function performJumpToLine(payload) {
  if (!payload) return
  const targetClean = normalizeLineMatchText(payload.text || '')
  const targetLower = targetClean.toLowerCase()
  const targetLineIndex = typeof payload.lineIndex === 'number' ? payload.lineIndex : null

  if (isPageFolded) {
    setPageFolded(false)
  }

  const candidates = []
  let blockIndex = 0
  editor.state.doc.descendants((node, pos) => {
    if (!node.isTextblock) return
    if (node.type.name === 'codeBlock') return false
    const cleanText = normalizeLineMatchText(node.textContent || '')
    if (cleanText.length < 1) {
      blockIndex += 1
      return
    }
    candidates.push({
      pos,
      node,
      blockIndex,
      cleanText,
      lower: cleanText.toLowerCase(),
    })
    blockIndex += 1
  })

  if (candidates.length === 0) return

  let matched = null
  if (targetLower) {
    const exactHits = candidates.filter((c) => c.lower === targetLower)
    if (exactHits.length === 1) {
      matched = exactHits[0]
    } else if (exactHits.length > 1) {
      if (targetLineIndex !== null) {
        exactHits.sort((a, b) => Math.abs(a.blockIndex - targetLineIndex) - Math.abs(b.blockIndex - targetLineIndex))
      }
      matched = exactHits[0]
    } else {
      const fuzzyHits = candidates.filter((c) => c.lower.includes(targetLower) || targetLower.includes(c.lower))
      if (fuzzyHits.length > 0) {
        fuzzyHits.sort((a, b) => {
          const lenDiffA = Math.abs(a.lower.length - targetLower.length)
          const lenDiffB = Math.abs(b.lower.length - targetLower.length)
          if (lenDiffA !== lenDiffB) return lenDiffA - lenDiffB
          if (targetLineIndex !== null) {
            return Math.abs(a.blockIndex - targetLineIndex) - Math.abs(b.blockIndex - targetLineIndex)
          }
          return 0
        })
        matched = fuzzyHits[0]
      }
    }
  }

  if (!matched && targetLineIndex !== null) {
    matched = candidates.reduce((best, cur) => {
      if (!best) return cur
      return Math.abs(cur.blockIndex - targetLineIndex) < Math.abs(best.blockIndex - targetLineIndex) ? cur : best
    }, null)
  }

  if (!matched) return

  unfoldHeadingsContainingPos(matched.pos)

  const liveNode = editor.state.doc.nodeAt(matched.pos)
  const nodeSize = liveNode ? liveNode.nodeSize : matched.node.nodeSize
  const highlightFrom = matched.pos
  const highlightTo = matched.pos + nodeSize
  const caretPos = Math.min(Math.max(matched.pos + nodeSize - 1, matched.pos + 1), editor.state.doc.content.size)

  try {
    const tr = editor.state.tr.setSelection(
      TextSelection.near(editor.state.doc.resolve(caretPos), -1)
    )
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
  } catch {}
  editor.commands.focus()
  flashCalendarJumpNode(highlightFrom, highlightTo)

  requestAnimationFrame(() => {
    let targetEl = null
    try {
      const domPos = editor.view.domAtPos(caretPos)
      const baseEl = domPos?.node instanceof Element ? domPos.node : domPos?.node?.parentElement
      if (baseEl) {
        targetEl = baseEl.closest('.foldable-heading-row, p, h1, h2, h3, h4, h5, h6, li, blockquote') || baseEl
      }
    } catch {}
    let rect = targetEl ? targetEl.getBoundingClientRect() : null
    if (!rect || (rect.width === 0 && rect.height === 0)) {
      try {
        const coords = editor.view.coordsAtPos(caretPos)
        if (coords) {
          rect = { top: coords.top, bottom: coords.bottom, height: coords.bottom - coords.top }
        }
      } catch {}
    }
    if (rect) {
      const desiredTop = Math.max(88, Math.round(window.innerHeight * 0.30))
      const nextTop = Math.max(0, getScrollTop() + rect.top - desiredTop)
      if (scrollViewportEl) {
        scrollViewportEl.scrollTo({ top: nextTop, behavior: 'smooth' })
      } else {
        window.scrollTo({ top: nextTop, behavior: 'smooth' })
      }
      requestAnimationFrame(updateScrollEdgeFades)
    }
  })
}

window.ObsidianEditor = {
  loadMarkdown(markdown, noteTitle, anchorKind, anchorValue, foldState) {
    hideDoneDateTooltip(true)
    isLoadingExternal = true
    window.__obsidianExternalLoading = true
    clearTimeout(saveTimer)
    clearTimeout(foldStateEmitTimer)
    cancelAnimationFrame(loadMarkdownScrollRAF)
    loadMarkdownScrollRAF = null
    pendingCalendarJump = null
    pendingLineJump = null
    pendingAnchorJump = anchorKind && anchorValue ? { kind: String(anchorKind), value: String(anchorValue) } : null
    hideLinkPopover()
    hideCommentPopover()
    hideSelectionCommentPill()
    if (slashMenuState.open) closeSlashMenu({ restoreFocus: false })
    if (wikiMentionState.open) closeWikiMentionMenu({ restoreFocus: false })
    showHeaderRenameError('')
    isEditingHeaderTitle = false
    try {
      currentNoteTitle = noteTitle || ''
      const html = markdownToHtml(markdown || '')
      editorRootEl?.classList.add('note-entering')
      editor.commands.setContent(html, false)
      const persisted = foldState && typeof foldState === 'object' ? foldState : null
      const persistedLists = Array.isArray(persisted?.lists) ? persisted.lists : null
      setFoldableListNoteKey(editor, currentNoteTitle, persistedLists)
      if (Array.isArray(persisted?.headings) && persisted.headings.length > 0) {
        applyFoldedHeadingKeys(editor, persisted.headings)
      }
      syncHeaderTitleFromDoc(editor.state.doc, false)
      const shouldFoldPage = Boolean(persisted?.pageFolded) && !headerRowEl?.classList.contains('hidden')
      setPageFolded(shouldFoldPage, false, true)
      // 若文档最末尾是书签卡片或图片，静默补一个空段，避免末尾点击出现横线光标
      if (editor.state.doc.lastChild && editor.state.doc.lastChild.type.name === 'linkBookmark') {
        const endTr = editor.state.tr.insert(editor.state.doc.content.size, editor.schema.nodes.paragraph.create())
        endTr.setMeta('preserveScroll', true)
        editor.view.dispatch(endTr)
      }
      loadMarkdownScrollRAF = requestAnimationFrame(() => {
        loadMarkdownScrollRAF = null
        editorRootEl?.classList.remove('note-entering')
        if (pendingCalendarJump) {
          const jumpPayload = pendingCalendarJump
          pendingCalendarJump = null
          pendingLineJump = null
          pendingAnchorJump = null
          performJumpToTask(jumpPayload)
        } else if (pendingLineJump) {
          const linePayload = pendingLineJump
          pendingLineJump = null
          pendingAnchorJump = null
          performJumpToLine(linePayload)
        } else if (pendingAnchorJump) {
          const anchorPayload = pendingAnchorJump
          pendingAnchorJump = null
          performScrollToAnchor(anchorPayload.kind, anchorPayload.value)
        } else {
          setScrollTop(0)
        }
        updateScrollEdgeFades()
        const existingFind = searchHighlightKey.getState(editor.state)
        if (existingFind && existingFind.query) {
          const refreshTr = editor.state.tr
          refreshTr.setMeta(searchHighlightKey, { type: 'refresh', preferredIndex: 0 })
          refreshTr.setMeta('preserveScroll', true)
          editor.view.dispatch(refreshTr)
          const updated = searchHighlightKey.getState(editor.state)
          notifySwiftFindState(updated)
          if (updated && updated.activeIndex >= 0 && updated.matches[updated.activeIndex]) {
            scrollToActiveSearchMatch(updated.matches[updated.activeIndex], false)
          }
        }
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

  scrollToAnchor(kind, value) {
    if (!kind || !value) return
    if (loadMarkdownScrollRAF !== null) {
      pendingAnchorJump = { kind: String(kind), value: String(value) }
      return
    }
    performScrollToAnchor(String(kind), String(value))
  },

  receiveWikiNotesSearch(reqId, items) {
    if (!wikiMentionState.open) return
    if (reqId !== wikiMentionState.reqId) return
    const list = Array.isArray(items) ? items : []
    wikiMentionState.lastNotesCache = list
    if (wikiMentionState.stage !== 'note') {
      const matched = list[0] || null
      if (!matched) {
        wikiMentionState.items = []
        renderWikiMentionMenu()
        return
      }
      wikiMentionState.selectedNote = matched
      if (matched.isCurrent) {
        wikiMentionState.items = extractCurrentDocTargets(wikiMentionState.stage, wikiMentionState.targetQuery)
        renderWikiMentionMenu()
        return
      }
      wikiMentionState.reqId += 1
      postToSwift({
        type: 'listWikiTargets',
        reqId: wikiMentionState.reqId,
        filePath: matched.path,
        mode: wikiMentionState.stage,
        query: wikiMentionState.targetQuery,
      })
      return
    }
    wikiMentionState.items = list
    let nextIdx = 0
    if (wikiMentionState.restoreNotePath) {
      const foundIdx = list.findIndex((n) => n.path === wikiMentionState.restoreNotePath)
      if (foundIdx >= 0) nextIdx = foundIdx
      wikiMentionState.restoreNotePath = null
    }
    wikiMentionState.selectedIndex = nextIdx
    renderWikiMentionMenu()
    updateWikiMentionActiveHighlight()
  },

  receiveWikiTargets(reqId, filePath, mode, items) {
    if (!wikiMentionState.open || wikiMentionState.stage !== mode) return
    if (reqId !== wikiMentionState.reqId) return
    wikiMentionState.items = Array.isArray(items) ? items : []
    wikiMentionState.selectedIndex = 0
    renderWikiMentionMenu()
  },

  receiveWikiBlockId(reqId, blockId) {
    const pending = wikiMentionState.pendingBlockInsert
    if (!pending || pending.reqId !== reqId) return
    wikiMentionState.pendingBlockInsert = null
    if (!blockId) {
      closeWikiMentionMenu({ restoreFocus: true })
      return
    }
    const target = `${pending.notePrefix}#^${blockId}`
    closeWikiMentionMenu({ restoreFocus: false })
    commitWikiLinkInsertion({
      target,
      alias: pending.alias,
      range: pending.range,
      localBlockAppend: null,
      appendTrailingSpace: Boolean(pending.appendTrailingSpace),
    })
  },

  scrollToTop() {
    pendingCalendarJump = null
    pendingLineJump = null
    if (isPageFolded) {
      setPageFolded(false)
    }
    if (scrollViewportEl) {
      scrollViewportEl.scrollTo({ top: 0, behavior: 'smooth' })
    } else {
      window.scrollTo({ top: 0, behavior: 'smooth' })
    }
    editor.commands.focus('start')
    requestAnimationFrame(updateScrollEdgeFades)
  },

  jumpToTask(payload) {
    if (!payload) return
    pendingLineJump = null
    if (loadMarkdownScrollRAF !== null) {
      pendingCalendarJump = payload
      return
    }
    performJumpToTask(payload)
  },

  jumpToLine(payload) {
    if (!payload) return
    pendingCalendarJump = null
    if (loadMarkdownScrollRAF !== null) {
      pendingLineJump = payload
      return
    }
    performJumpToLine(payload)
  },

  receiveLinkMetadata(meta) {
    if (!meta) return
    deliverLinkMeta(meta)
  },

  setNoteTitle(title) {
    currentNoteTitle = String(title || '')
    if (headerTitleEl && !isEditingHeaderTitle) {
      headerTitleEl.textContent = currentNoteTitle
    }
    syncHeaderTitleFromDoc(editor.state.doc, false)
  },

  notifyRenameResult(success, title, errorMessage) {
    currentNoteTitle = String(title || currentNoteTitle)
    if (headerTitleEl && (!isEditingHeaderTitle || !success)) {
      headerTitleEl.textContent = currentNoteTitle
    }
    if (success) {
      showHeaderRenameError('')
    } else if (errorMessage) {
      showHeaderRenameError(String(errorMessage))
    }
    syncHeaderTitleFromDoc(editor.state.doc, false)
  },

  openSlashMenu() {
    toggleSlashMenuByShortcut()
  },

  openWikiLinkMenu() {
    toggleWikiLinkMenuByShortcut()
  },

  setFontScale(scale) {
    const val = Number(scale) || 1
    document.documentElement.style.setProperty('--font-scale', String(val))
    requestAnimationFrame(() => {
      updateScrollEdgeFades()
      scheduleUpdateCustomCaret(false)
    })
  },

  setHideCompletedTasks(hidden) {
    document.body.classList.toggle('hide-completed-tasks', Boolean(hidden))
    const findState = searchHighlightKey.getState(editor.state)
    if (findState && findState.query) {
      const tr = editor.state.tr
      tr.setMeta(searchHighlightKey, { type: 'refresh' })
      tr.setMeta('preserveScroll', true)
      editor.view.dispatch(tr)
    }
    requestAnimationFrame(updateScrollEdgeFades)
  },

  setFindQuery(query, autoScroll = true) {
    const tr = editor.state.tr
    tr.setMeta(searchHighlightKey, { type: 'setQuery', query: String(query || '') })
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
    const nextState = searchHighlightKey.getState(editor.state)
    notifySwiftFindState(nextState)
    if (autoScroll && nextState && nextState.activeIndex >= 0 && nextState.matches[nextState.activeIndex]) {
      scrollToActiveSearchMatch(nextState.matches[nextState.activeIndex], true)
    }
  },

  findNext() {
    const tr = editor.state.tr
    tr.setMeta(searchHighlightKey, { type: 'step', delta: 1 })
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
    const nextState = searchHighlightKey.getState(editor.state)
    notifySwiftFindState(nextState)
    if (nextState && nextState.activeIndex >= 0 && nextState.matches[nextState.activeIndex]) {
      scrollToActiveSearchMatch(nextState.matches[nextState.activeIndex], true)
    }
  },

  findPrevious() {
    const tr = editor.state.tr
    tr.setMeta(searchHighlightKey, { type: 'step', delta: -1 })
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
    const nextState = searchHighlightKey.getState(editor.state)
    notifySwiftFindState(nextState)
    if (nextState && nextState.activeIndex >= 0 && nextState.matches[nextState.activeIndex]) {
      scrollToActiveSearchMatch(nextState.matches[nextState.activeIndex], true)
    }
  },

  replaceCurrentMatch(replacement) {
    const currentState = searchHighlightKey.getState(editor.state)
    if (!currentState || !currentState.query || currentState.matches.length === 0 || currentState.activeIndex < 0) {
      return false
    }
    const target = currentState.matches[currentState.activeIndex]
    if (!target) return false
    const replaceStr = String(replacement ?? '')
    const prevIdx = currentState.activeIndex
    const tr = editor.state.tr
    tr.insertText(replaceStr, target.from, target.to)
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)

    // 若替换后新文本仍包含旧搜索词，跳过当前项到下一处；否则保持同索引即自然落到下一个匹配
    const afterState = searchHighlightKey.getState(editor.state)
    if (afterState && afterState.matches.length > 0) {
      const nextPreferred = replaceStr.toLowerCase().includes(currentState.query.toLowerCase())
        ? (prevIdx + 1) % afterState.matches.length
        : prevIdx % afterState.matches.length
      const syncTr = editor.state.tr
      syncTr.setMeta(searchHighlightKey, { type: 'refresh', preferredIndex: nextPreferred })
      syncTr.setMeta('preserveScroll', true)
      editor.view.dispatch(syncTr)
      const finalState = searchHighlightKey.getState(editor.state)
      notifySwiftFindState(finalState)
      if (finalState && finalState.activeIndex >= 0 && finalState.matches[finalState.activeIndex]) {
        scrollToActiveSearchMatch(finalState.matches[finalState.activeIndex], true)
      }
    } else {
      notifySwiftFindState(afterState)
    }
    return true
  },

  replaceAllMatches(replacement) {
    const currentState = searchHighlightKey.getState(editor.state)
    if (!currentState || !currentState.query || currentState.matches.length === 0) {
      return 0
    }
    const replaceStr = String(replacement ?? '')
    const count = currentState.matches.length
    const tr = editor.state.tr
    for (let i = count - 1; i >= 0; i--) {
      const m = currentState.matches[i]
      tr.insertText(replaceStr, m.from, m.to)
    }
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
    const afterState = searchHighlightKey.getState(editor.state)
    notifySwiftFindState(afterState)
    return count
  },

  clearFind() {
    lastPostedFindStateKey = '0:-1'
    const tr = editor.state.tr
    tr.setMeta(searchHighlightKey, { type: 'clear' })
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
    postToSwift({ type: 'findStateChanged', total: 0, current: -1 })
  },

  getSelectedTextForFind() {
    const { selection, doc } = editor.state
    if (!selection || selection.empty) return ''
    const selected = doc.textBetween(selection.from, selection.to, '\n', '').trim()
    if (!selected || selected.includes('\n') || selected.length > 120) return ''
    return selected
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
    syncHeaderTitlePlaceholder()
    if (slashMenuState.open) {
      slashSearchInputEl.placeholder = tEditor('筛选当前行操作…', 'Filter line actions…')
      renderSlashMenuList()
    }
    refreshCodeBlockLocaleLabels()
    refreshTaskStatusLocaleLabels()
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

  setNativeLinkPopoverHover(hovering) {
    isNativeLinkPopoverHovered = Boolean(hovering)
    if (isNativeLinkPopoverHovered) {
      clearTimeout(popoverHideTimer)
      clearTimeout(popoverAutoDismissTimer)
      clearTimeout(popoverHoverOpenTimer)
    } else {
      scheduleHideLinkPopover(220)
    }
  },

  performLinkPopoverAction(action, value) {
    const ctx = activePopoverCtx
    if (!ctx) {
      hideLinkPopover()
      return
    }
    switch (action) {
      case 'convertMode':
        convertLinkMode(ctx, String(value || 'url'))
        break
      case 'imageAlign': {
        const nextAlign = String(value || 'center')
        const pos = typeof ctx.pos === 'number' ? ctx.pos : null
        if (pos !== null) {
          const { state } = editor
          const node = state.doc.nodeAt(pos)
          if (node && node.type.name === 'image') {
            const nextAttrs = { ...node.attrs, align: nextAlign }
            if (nextAlign === 'full') {
              nextAttrs.width = null
              nextAttrs.pxWidth = null
            } else if (!node.attrs.width) {
              nextAttrs.width = '72%'
            }
            const tr = state.tr.setNodeMarkup(pos, undefined, nextAttrs)
            tr.setMeta('preserveScroll', true)
            editor.view.dispatch(tr)
            ctx.align = nextAlign
            requestAnimationFrame(() => {
              if (activePopoverCtx === ctx && ctx.element?.isConnected) {
                const nextRect = ctx.element.getBoundingClientRect()
                linkPopoverSessionToken += 1
                postToSwift({
                  type: 'linkPopover',
                  visible: true,
                  kind: 'image',
                  activeMode: nextAlign,
                  isFromPaste: false,
                  anchor: serializeAnchorRect(nextRect),
                  preferBelow: false,
                  sessionToken: linkPopoverSessionToken,
                })
              }
            })
            break
          }
        }
        hideLinkPopover()
        break
      }
      case 'linkStartRename':
        renderRenameInputInPopover(ctx)
        break
      case 'linkCopy':
        postToSwift({ type: 'copyText', text: ctx.url })
        hideLinkPopover()
        break
      case 'wikiOpenObsidian':
        postToSwift({
          type: 'openWikiLink',
          target: ctx.target,
          alias: ctx.alias || '',
          forceObsidian: true,
          openInNewWindow: false,
        })
        hideLinkPopover()
        break
      case 'wikiStartRenameAlias':
        renderWikiLinkAliasEditInPopover(ctx)
        break
      case 'wikiStartEditTarget':
        renderWikiLinkEditInPopover(ctx)
        break
      case 'wikiCopy': {
        const rawWiki = ctx.alias ? `[[${ctx.target}|${ctx.alias}]]` : `[[${ctx.target}]]`
        postToSwift({ type: 'copyText', text: rawWiki })
        hideLinkPopover()
        break
      }
      case 'wikiUnlink':
        unlinkWikiLinkNode(ctx)
        break
      case 'wikiDelete':
        deleteWikiLinkNode(ctx)
        break
      case 'submitRename':
        isRenamingInPopover = false
        if (activeLinkRenameKind === 'wikiAlias') {
          updateWikiLinkAlias(ctx, value)
        } else if (activeLinkRenameKind === 'wikiTarget') {
          updateWikiLinkTarget(ctx, value)
        } else {
          renameLinkTarget(ctx, value)
        }
        break
      case 'cancelRename':
        isRenamingInPopover = false
        hideLinkPopover()
        break
      default:
        break
    }
  },

  triggerSelectionPillAction(action) {
    if (!activeSelectionCommentRange) {
      hideSelectionCommentPill()
      return
    }
    const { from, to } = activeSelectionCommentRange
    let anchorRect = activeSelectionAnchorRect
    const domSel = window.getSelection()
    if (domSel && domSel.rangeCount > 0 && !domSel.isCollapsed) {
      const r = domSel.getRangeAt(0).getBoundingClientRect()
      if (r && (r.width > 0 || r.height > 0)) {
        anchorRect = serializeAnchorRect(r)
      }
    }
    hideSelectionCommentPill()
    if (action === 'comment') {
      const existingComment = getCommentMarkAtRange(editor.state.doc, from, to)
      openCommentPopoverEditor({
        from,
        to,
        comment: existingComment || '',
        isEdit: Boolean(existingComment),
        rect: anchorRect,
      })
    } else if (action === 'wikilink') {
      const selectedText = editor.state.doc.textBetween(from, to, ' ').trim()
      if (!selectedText) return
      openWikiMentionForSelection({
        from,
        to,
        alias: selectedText,
        rect: anchorRect,
      })
    }
  },

  setNativeCommentPopoverHover(hovering) {
    isNativeCommentPopoverHovered = Boolean(hovering)
    if (isNativeCommentPopoverHovered) {
      clearTimeout(commentHideTimer)
    } else {
      scheduleHideCommentPopover(220)
    }
  },

  performCommentPopoverAction(action, text) {
    const ctx = activeCommentCtx
    if (!ctx && action !== 'close') {
      hideCommentPopover()
      return
    }
    switch (action) {
      case 'startEdit':
        openCommentPopoverEditor({ ...ctx, isEdit: true })
        break
      case 'save':
        saveCommentChange(ctx, text)
        break
      case 'delete':
        deleteCommentAt(ctx)
        break
      case 'close':
        hideCommentPopover()
        break
      default:
        break
    }
  },

  updateWikiMentionSearch(text) {
    if (!wikiMentionState.open || wikiMentionState.mode !== 'selection') return
    wikiSearchInputEl.value = String(text || '')
    handleWikiSearchInputChange()
  },

  performWikiMentionAction(action, index) {
    if (!wikiMentionState.open) return
    const count = wikiMentionState.items.length
    switch (action) {
      case 'moveUp':
        if (count > 0) {
          wikiMentionState.selectedIndex = (wikiMentionState.selectedIndex - 1 + count) % count
          wikiSelectionScrollToken += 1
          updateWikiMentionActiveHighlight()
        }
        break
      case 'moveDown':
        if (count > 0) {
          wikiMentionState.selectedIndex = (wikiMentionState.selectedIndex + 1) % count
          wikiSelectionScrollToken += 1
          updateWikiMentionActiveHighlight()
        }
        break
      case 'hoverIndex':
        if (index >= 0 && index < count && wikiMentionState.selectedIndex !== index) {
          wikiMentionState.selectedIndex = index
          updateWikiMentionActiveHighlight()
        }
        break
      case 'selectIndex':
        if (index >= 0 && index < count) {
          selectWikiMentionItem(wikiMentionState.items[index])
        }
        break
      case 'confirmSelected':
        if (count > 0) {
          selectWikiMentionItem(wikiMentionState.items[wikiMentionState.selectedIndex])
        } else {
          closeWikiMentionMenu({ restoreFocus: true })
        }
        break
      case 'advanceForward':
        advanceWikiStageForward()
        break
      case 'stepBackward':
        stepWikiStageBackward()
        break
      case 'enterHeading':
        if (wikiMentionState.stage === 'note' && count > 0) {
          const activeItem = wikiMentionState.items[wikiMentionState.selectedIndex] || wikiMentionState.items[0]
          if (activeItem) enterWikiSubStage('heading', activeItem)
        }
        break
      case 'enterBlock':
        if (wikiMentionState.stage === 'note' && count > 0) {
          const activeItem = wikiMentionState.items[wikiMentionState.selectedIndex] || wikiMentionState.items[0]
          if (activeItem) enterWikiSubStage('block', activeItem)
        } else if (wikiMentionState.stage === 'heading') {
          enterWikiSubStage('block', wikiMentionState.selectedNote)
        }
        break
      case 'returnNotes':
        returnToWikiNoteStage()
        break
      case 'closeRestoreFocus':
        closeWikiMentionMenu({ restoreFocus: true })
        break
      default:
        break
    }
  },

  updateSlashMenuSearch(text) {
    if (!slashMenuState.open || slashMenuState.mode !== 'shortcut') return
    slashMenuState.query = String(text || '')
    slashMenuState.selectedIndex = 0
    slashSelectionScrollToken += 1
    renderSlashMenuList()
  },

  performSlashMenuAction(action, index) {
    if (!slashMenuState.open) return
    const items = slashMenuState.filteredItems || []
    const count = items.length
    switch (action) {
      case 'moveUp':
        if (count > 0) {
          slashMenuState.selectedIndex = (slashMenuState.selectedIndex - 1 + count) % count
          slashSelectionScrollToken += 1
          updateSlashActiveHighlight()
        }
        break
      case 'moveDown':
        if (count > 0) {
          slashMenuState.selectedIndex = (slashMenuState.selectedIndex + 1) % count
          slashSelectionScrollToken += 1
          updateSlashActiveHighlight()
        }
        break
      case 'hoverIndex':
        if (index >= 0 && index < count && slashMenuState.selectedIndex !== index) {
          slashMenuState.selectedIndex = index
          updateSlashActiveHighlight()
        }
        break
      case 'selectIndex':
        if (index >= 0 && index < count) {
          executeSlashCommand(items[index])
        }
        break
      case 'confirmSelected':
        if (count > 0) {
          executeSlashCommand(items[slashMenuState.selectedIndex])
        } else {
          closeSlashMenu({ restoreFocus: true })
        }
        break
      case 'closeRestoreFocus':
        closeSlashMenu({ restoreFocus: true })
        break
      default:
        break
    }
  },

  applyDueDate(dateStr, timeStr) {
    applyDueDateToTarget(dateStr, timeStr)
  },

  createScheduledTask(dateStr, timeStr) {
    createScheduledTaskInDoc(dateStr, timeStr)
  },

  closeDueDatePicker(restoreFocus = true) {
    activeDuePickerTarget = null
    if (restoreFocus) {
      editor.commands.focus()
    }
  },

  refreshDueUrgency() {
    if (!editor || editor.isDestroyed) return
    const tr = editor.state.tr
    tr.setMeta('refreshDueUrgency', true)
    tr.setMeta('preserveScroll', true)
    editor.view.dispatch(tr)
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
          const src = String(value)
          const { state } = editor
          const { $from } = state.selection
          let listItemDepth = -1
          for (let d = $from.depth; d >= 1; d--) {
            const n = $from.node(d)
            if (n.type.name === 'listItem' || n.type.name === 'taskItem') {
              listItemDepth = d
              break
            }
          }
          const imageType = state.schema.nodes.image
          if (listItemDepth >= 1 && imageType) {
            // 在任务/无序/有序列表项内插入图片：直接成为该列表项的子级块，不拆散列表
            const childIndex = $from.index(listItemDepth)
            const listItemStart = $from.start(listItemDepth)
            const listItemNode = $from.node(listItemDepth)
            let insertPos = listItemStart
            for (let i = 0; i <= childIndex && i < listItemNode.childCount; i++) {
              insertPos += listItemNode.child(i).nodeSize
            }
            const imgNode = imageType.create({ src })
            const tr = state.tr.insert(insertPos, imgNode)
            editor.view.dispatch(tr)
            editor.commands.focus()
          } else {
            chain.setImage({ src }).run()
          }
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

// MARK: - 自定义 macOS 风格粗圆角蓝色输入光标（更舒适的字距、精致高度与 2.2px 粗圆角）

const customCaretEl = document.createElement('div')
customCaretEl.id = 'custom-editor-caret'
customCaretEl.setAttribute('aria-hidden', 'true')
editorRootEl?.appendChild(customCaretEl)

let isEditorComposing = false
let customCaretRAF = null
let customCaretBlinkTimer = null
let customCaretLastPos = null

function hideCustomCaret() {
  clearTimeout(customCaretBlinkTimer)
  customCaretEl.classList.remove('is-visible', 'is-solid')
  editor?.view?.dom?.classList.remove('has-custom-caret')
}

function getStyleElementAtCaret(pos) {
  try {
    const domPos = editor.view.domAtPos(pos)
    let el = domPos?.node instanceof Element ? domPos.node : domPos?.node?.parentElement
    while (el && el !== editorRootEl) {
      if (
        el.classList?.contains('obsidian-done-source') ||
        el.classList?.contains('obsidian-done-dot') ||
        el.classList?.contains('obsidian-due-source') ||
        el.classList?.contains('obsidian-due-icon')
      ) {
        el = el.parentElement
        continue
      }
      const fs = parseFloat(window.getComputedStyle(el).fontSize)
      if (Number.isFinite(fs) && fs >= 8) {
        return el
      }
      el = el.parentElement
    }
  } catch {}
  return editor?.view?.dom || document.body
}

function isCaretRightAfterDoneDot(selection) {
  try {
    const { $from } = selection
    const textBefore = $from.parent.textBetween(0, $from.parentOffset, '\uFFFC', '\uFFFC')
    return /(?:✅\s*\d{4}-\d{2}-\d{2}|(?:📅|⏳)\s*\d{4}-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?)$/.test(textBefore)
  } catch {
    return false
  }
}

function updateCustomCaretNow(resetBlink = false) {
  if (!editor || editor.isDestroyed || !editorRootEl) {
    hideCustomCaret()
    return
  }

  const pmDom = editor.view?.dom
  const { selection } = editor.state
  if (
    !pmDom ||
    !editor.isFocused ||
    !document.hasFocus() ||
    isPageFolded ||
    isEditorComposing ||
    document.activeElement !== pmDom ||
    !selection ||
    !selection.empty ||
    selection.node
  ) {
    hideCustomCaret()
    return
  }

  const head = selection.head
  const $from = selection.$from
  const afterDoneDot = isCaretRightAfterDoneDot(selection)

  // 1. 优先读取原生选区 Range 的精确像素框；在空行/小绿点后等返回全 0 场景下回退 coordsAtPos
  let rawRect = null
  const domSel = window.getSelection()
  if (domSel && domSel.rangeCount > 0 && domSel.isCollapsed) {
    try {
      const range = domSel.getRangeAt(0)
      if (pmDom.contains(range.startContainer)) {
        const r = range.getBoundingClientRect()
        if (r && r.height > 4 && (r.left > 0 || r.top > 0)) {
          rawRect = { left: r.left, right: r.right, top: r.top, bottom: r.bottom }
        }
      }
    } catch {}
  }

  if (!rawRect) {
    try {
      const side = head > $from.start() ? -1 : 1
      const c = editor.view.coordsAtPos(head, side)
      if (c && Number.isFinite(c.left) && Number.isFinite(c.top) && c.bottom > c.top) {
        rawRect = { left: c.left, right: c.right, top: c.top, bottom: c.bottom }
      }
    } catch {}
  }

  if (!rawRect) {
    hideCustomCaret()
    return
  }

  const styleEl = getStyleElementAtCaret(head)
  const computed = window.getComputedStyle(styleEl)
  const fontSize = parseFloat(computed.fontSize) || 16.2

  // 精致高度：贴合字形高度（约 1.06x fontSize），避免上下过长顶到上一行字母底部
  const caretHeight = Math.max(12, Math.round(fontSize * 1.06 * 2) / 2)

  // 判断当前是否位于文本块/软折行行首，决定与前字的舒适呼吸间距
  let isAtVisualLineStart = $from.parentOffset === 0
  if (!isAtVisualLineStart) {
    try {
      const blockEl = styleEl.closest('p, h1, h2, h3, h4, pre, td, th, li')
      if (blockEl) {
        const blockRect = blockEl.getBoundingClientRect()
        if (Math.abs(rawRect.left - blockRect.left) < 2) {
          isAtVisualLineStart = true
        }
      }
    } catch {}
  }

  const isAtBlockEnd = $from.parentOffset === $from.parent.content.size
  let xOffset = 0
  if (isAtVisualLineStart) {
    xOffset = 0
  } else if (afterDoneDot) {
    // 小绿点自身右侧已预留 3px 呼吸空间，微调即可
    xOffset = 0.5
  } else if (isAtBlockEnd) {
    // 行尾与前一个字拉开 2px 呼吸感，视觉干净不粘连
    xOffset = 2
  } else {
    // 字间仅微偏 0.5px，既不贴左字也不压右字
    xOffset = 0.5
  }

  const rootRect = editorRootEl.getBoundingClientRect()
  const midY = (rawRect.top + rawRect.bottom) / 2
  const x = Math.round((rawRect.left - rootRect.left + xOffset) * 2) / 2
  const y = Math.round((midY - caretHeight / 2 - rootRect.top) * 2) / 2

  customCaretEl.style.height = `${caretHeight}px`
  customCaretEl.style.transform = `translate3d(${x}px, ${y}px, 0)`

  pmDom.classList.add('has-custom-caret')
  customCaretEl.classList.add('is-visible')

  if (resetBlink || customCaretLastPos !== head) {
    customCaretLastPos = head
    customCaretEl.classList.add('is-solid')
    clearTimeout(customCaretBlinkTimer)
    customCaretBlinkTimer = setTimeout(() => {
      customCaretEl.classList.remove('is-solid')
    }, 480)
  }
}

function scheduleUpdateCustomCaret(resetBlink = false) {
  cancelAnimationFrame(customCaretRAF)
  customCaretRAF = requestAnimationFrame(() => {
    customCaretRAF = null
    updateCustomCaretNow(resetBlink)
  })
}

editor.on('selectionUpdate', () => scheduleUpdateCustomCaret(true))
editor.on('update', () => scheduleUpdateCustomCaret(true))
editor.on('transaction', () => scheduleUpdateCustomCaret(false))
editor.on('focus', () => scheduleUpdateCustomCaret(true))
editor.on('blur', () => hideCustomCaret())

editor.view?.dom?.addEventListener('compositionstart', () => {
  isEditorComposing = true
  hideCustomCaret()
})
editor.view?.dom?.addEventListener('compositionend', () => {
  isEditorComposing = false
  scheduleUpdateCustomCaret(true)
})
editor.view?.dom?.addEventListener('mouseup', () => scheduleUpdateCustomCaret(true))
editor.view?.dom?.addEventListener('keyup', () => scheduleUpdateCustomCaret(true))

document.addEventListener('selectionchange', () => {
  if (editor.isFocused) {
    scheduleUpdateCustomCaret(false)
  }
})
window.addEventListener('focus', () => scheduleUpdateCustomCaret(true))
window.addEventListener('blur', () => hideCustomCaret())
window.addEventListener('resize', () => scheduleUpdateCustomCaret(false))

postToSwift({ type: 'ready' })
