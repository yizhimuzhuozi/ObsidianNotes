import { Extension, InputRule, Mark, Node, mergeAttributes, wrappingInputRule } from '@tiptap/core'
import Heading from '@tiptap/extension-heading'
import Image from '@tiptap/extension-image'
import CodeBlockLowlight from '@tiptap/extension-code-block-lowlight'
import TaskItem from '@tiptap/extension-task-item'
import { Plugin, PluginKey, TextSelection } from '@tiptap/pm/state'
import { Decoration, DecorationSet } from '@tiptap/pm/view'
import { common, createLowlight } from 'lowlight'

export const lowlight = createLowlight(common)

function isZhLocale() {
  const loc = (window.__obsidianLocale || navigator.language || '').toLowerCase()
  return loc.startsWith('zh')
}

export function tEditor(zh, en) {
  return isZhLocale() ? zh : en
}

export const CODE_LANGUAGES = [
  { value: '', labelZh: '自动', labelEn: 'Auto' },
  { value: 'swift', label: 'Swift' },
  { value: 'javascript', label: 'JavaScript' },
  { value: 'typescript', label: 'TypeScript' },
  { value: 'python', label: 'Python' },
  { value: 'bash', label: 'Bash' },
  { value: 'json', label: 'JSON' },
  { value: 'html', label: 'HTML' },
  { value: 'css', label: 'CSS' },
  { value: 'sql', label: 'SQL' },
  { value: 'go', label: 'Go' },
  { value: 'rust', label: 'Rust' },
  { value: 'yaml', label: 'YAML' },
  { value: 'markdown', label: 'Markdown' },
  { value: 'plaintext', labelZh: '纯文本', labelEn: 'Plain Text' },
]

function langItemLabel(item) {
  if (!item) return tEditor('自动', 'Auto')
  if (item.label) return item.label
  return isZhLocale() ? item.labelZh : item.labelEn
}

export function refreshCodeBlockLocaleLabels() {
  document.querySelectorAll('.raycast-code-lang-wrap').forEach((wrap) => {
    const select = wrap.querySelector('.raycast-code-lang-select')
    const labelSpan = wrap.querySelector('.raycast-code-lang-label')
    if (!select) return
    select.setAttribute('aria-label', tEditor('代码语言', 'Language'))
    Array.from(select.options).forEach((opt) => {
      const matched = CODE_LANGUAGES.find((item) => item.value === opt.value)
      if (matched) {
        opt.textContent = langItemLabel(matched)
      }
    })
    if (labelSpan) {
      const matched = CODE_LANGUAGES.find((item) => item.value === select.value)
      labelSpan.textContent = matched ? langItemLabel(matched) : (select.value || tEditor('自动', 'Auto'))
    }
  })
}

/**
 * 1. Emoji 视觉替换扩展 + Obsidian Tasks 勾选自动增删完成日期 (` ✅ YYYY-MM-DD`)：
 *    - 勾选任务时自动在末尾追加 ` ✅ YYYY-MM-DD`；取消勾选时自动移除
 *    - 渲染层将 `✅` 视觉替换为 Obsidian 同款极简小圆角方框白对勾图标（原 .md 文件仍保留 ✅ 字符）
 */
function formatTodayISO() {
  const now = new Date()
  const y = now.getFullYear()
  const m = String(now.getMonth() + 1).padStart(2, '0')
  const d = String(now.getDate()).padStart(2, '0')
  return `${y}-${m}-${d}`
}

export const EmojiSoftener = Extension.create({
  name: 'emojiSoftener',

  addProseMirrorPlugins() {
    const decoKey = new PluginKey('emojiSoftener')
    const dateKey = new PluginKey('obsidianTaskDoneDate')

    function computeDueUrgency(dateStr, timeStr) {
      const today = formatTodayISO()
      if (!dateStr) return 'future'
      if (dateStr < today) return 'overdue'
      if (dateStr === today) {
        if (timeStr && /^\d{2}:\d{2}$/.test(timeStr)) {
          const now = new Date()
          const nowHHMM = `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`
          if (timeStr < nowHHMM) return 'overdue'
        }
        return 'today'
      }
      return 'future'
    }

    function findHiddenMetaDateRanges(doc) {
      const ranges = []
      doc.descendants((node, pos) => {
        if (!node.isText || !node.text) return
        const doneRegex = /(\s*)✅\s*(\d{4}-\d{2}-\d{2})/g
        let match
        while ((match = doneRegex.exec(node.text)) !== null) {
          ranges.push({
            kind: 'done',
            from: pos + match.index,
            to: pos + match.index + match[0].length,
            dateStr: match[2],
            timeStr: '',
          })
        }
        const dueRegex = /(\s*)(?:📅|⏳)\s*(\d{4}-\d{2}-\d{2})(?:\s+(\d{2}:\d{2}))?/g
        while ((match = dueRegex.exec(node.text)) !== null) {
          ranges.push({
            kind: 'due',
            from: pos + match.index,
            to: pos + match.index + match[0].length,
            dateStr: match[2],
            timeStr: match[3] || '',
          })
        }
      })
      return ranges
    }

    function createDoneDotWidget(dateStr) {
      const dot = document.createElement('span')
      dot.className = 'obsidian-done-dot'
      dot.setAttribute('data-done-date', dateStr)
      // 放入零宽不换行连接符（Word Joiner），彻底杜绝小绿点独自掉到下一行开头
      dot.textContent = '\u2060'
      return dot
    }

    function createDueIconWidget(dateStr, timeStr, rangeFrom, rangeTo, isAtStart) {
      const urgency = computeDueUrgency(dateStr, timeStr)
      const badge = document.createElement('span')
      badge.className = `obsidian-due-icon is-${urgency}${timeStr ? ' has-time' : ''}${isAtStart ? ' is-at-start' : ''}`
      badge.setAttribute('data-due-date', dateStr)
      badge.setAttribute('data-due-time', timeStr || '')
      badge.setAttribute('data-due-urgency', urgency)
      badge.setAttribute('data-due-from', String(rangeFrom))
      badge.setAttribute('data-due-to', String(rangeTo))
      badge.setAttribute('role', 'button')
      badge.textContent = '\u2060'
      return badge
    }

    function buildDecorations(doc) {
      const decos = []
      doc.descendants((node, pos) => {
        if (!node.isText || !node.text) return
        const doneRegex = /(\s*)✅(?:\s*(\d{4}-\d{2}-\d{2}))?/g
        let match
        while ((match = doneRegex.exec(node.text)) !== null) {
          const from = pos + match.index
          const to = from + match[0].length
          const dateStr = match[2]
          if (dateStr) {
            // 隐藏底层 ` ✅ YYYY-MM-DD` 文本，并在末尾挂载独立的非编辑小绿点 widget，
            // 让 ProseMirror/WebKit 在小绿点后方正常插入分隔符并渲染完整高度的跳动输入指针
            decos.push(
              Decoration.inline(from, to, {
                class: 'obsidian-done-source',
              })
            )
            decos.push(
              Decoration.widget(to, () => createDoneDotWidget(dateStr), {
                side: -1,
                key: `done-dot-${dateStr}`,
              })
            )
          } else {
            const emojiFrom = from + (match[1] ? match[1].length : 0)
            decos.push(
              Decoration.inline(emojiFrom, to, {
                class: 'obsidian-done-emoji',
              })
            )
          }
        }

        const dueRegex = /(\s*)(?:📅|⏳)\s*(\d{4}-\d{2}-\d{2})(?:\s+(\d{2}:\d{2}))?/g
        while ((match = dueRegex.exec(node.text)) !== null) {
          const from = pos + match.index
          const to = from + match[0].length
          const dateStr = match[2]
          const timeStr = match[3] || ''
          const urgency = computeDueUrgency(dateStr, timeStr)
          // 检测该定时图标是否位于所在段落最开头（前侧无任何可见文字）
          let isAtStart = false
          try {
            const $from = doc.resolve(from)
            const beforeText = $from.parent.textBetween(0, $from.parentOffset, '\uFFFC', '\uFFFC')
            isAtStart = beforeText.trim().length === 0
          } catch {}
          decos.push(
            Decoration.inline(from, to, {
              class: 'obsidian-due-source',
            })
          )
          decos.push(
            Decoration.widget(to, () => createDueIconWidget(dateStr, timeStr, from, to, isAtStart), {
              side: -1,
              key: `due-icon-${dateStr}-${timeStr}-${urgency}-${isAtStart ? 's' : 'e'}-${from}`,
            })
          )
        }
      })
      return DecorationSet.create(doc, decos)
    }

    return [
      new Plugin({
        key: decoKey,
        state: {
          init(_, { doc }) {
            return buildDecorations(doc)
          },
          apply(tr, old) {
            return tr.docChanged || tr.getMeta('refreshDueUrgency') ? buildDecorations(tr.doc) : old
          },
        },
        props: {
          decorations(state) {
            return this.getState(state)
          },
          handleTextInput(view, from, to, text) {
            // 若新建空定时任务时段落里只有 ` 📅 YYYY-MM-DD` 且输入落到了它后面，自动把输入插到定时标签之前，
            // 让任务文字自然居左对齐，日历小图标永远优雅跟随在文字末尾
            if (from !== to || !text) return false
            const { doc } = view.state
            const ranges = findHiddenMetaDateRanges(doc)
            const dueAtStart = ranges.find((r) => r.kind === 'due' && r.to === from)
            if (!dueAtStart) return false
            try {
              const $start = doc.resolve(dueAtStart.from)
              const beforeText = $start.parent.textBetween(0, $start.parentOffset, '\uFFFC', '\uFFFC')
              if (beforeText.trim().length > 0) return false
              const rawTag = doc.textBetween(dueAtStart.from, dueAtStart.to, '', '').trim()
              const tr = view.state.tr.replaceWith(
                dueAtStart.from,
                dueAtStart.to,
                view.state.schema.text(`${text} ${rawTag}`)
              )
              tr.setSelection(TextSelection.create(tr.doc, dueAtStart.from + text.length))
              view.dispatch(tr)
              return true
            } catch {
              return false
            }
          },
          handleKeyDown(view, event) {
            if (event.metaKey || event.ctrlKey || event.altKey) return false
            if (event.key !== 'Backspace' && event.key !== 'Delete') return false
            const { selection, doc } = view.state
            if (!selection.empty) return false

            const pos = selection.from
            const ranges = findHiddenMetaDateRanges(doc)
            const hit =
              event.key === 'Backspace'
                ? ranges.find((r) => r.to === pos)
                : ranges.find((r) => r.from === pos)
            if (!hit) return false

            event.preventDefault()
            view.dispatch(view.state.tr.delete(hit.from, hit.to))
            return true
          },
        },
        appendTransaction(transactions, oldState, newState) {
          const { selection, doc } = newState
          if (!selection.empty) return null
          const pos = selection.head

          // 中文输入法（IME）兜底：新建空定时任务后若拼音直接上屏到行首 `📅 ...` 右侧，自动把日历标签挪回文字末尾
          if (
            !window.__obsidianExternalLoading &&
            transactions.some((t) => t.docChanged && !t.getMeta('history$'))
          ) {
            try {
              const $head = doc.resolve(pos)
              const parent = $head.parent
              if (parent.type.name === 'paragraph') {
                const paraText = parent.textContent || ''
                const m = paraText.match(/^\s*((?:📅|⏳)\s*\d{4}-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?)(\S[\s\S]*)$/)
                if (m) {
                  const oldHead = oldState.selection.head
                  const $old = oldState.doc.resolve(Math.min(oldHead, oldState.doc.content.size))
                  const oldParaText = ($old.parent.textContent || '').trim()
                  if (/^(?:📅|⏳)\s*\d{4}-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?$/.test(oldParaText)) {
                    const paraContentStart = $head.start()
                    const paraContentEnd = $head.end()
                    const tag = m[1].trim()
                    const body = m[2].replace(/^\s+/, '')
                    if (body.length > 0) {
                      const tr = newState.tr.replaceWith(
                        paraContentStart,
                        paraContentEnd,
                        newState.schema.text(`${body} ${tag}`)
                      )
                      tr.setSelection(TextSelection.create(tr.doc, paraContentStart + body.length))
                      return tr
                    }
                  }
                }
              }
            } catch {}
          }

          const ranges = findHiddenMetaDateRanges(doc)
          const inside = ranges.find((r) => pos > r.from && pos < r.to)
          if (!inside) return null

          let mappedOldHead = oldState.selection.head
          for (const t of transactions) {
            mappedOldHead = t.mapping.map(mappedOldHead)
          }
          const targetPos = mappedOldHead >= inside.to ? inside.from : inside.to
          return newState.tr.setSelection(TextSelection.create(doc, targetPos))
        },
      }),
      new Plugin({
        key: dateKey,
        appendTransaction(transactions, oldState, newState) {
          if (window.__obsidianExternalLoading) return null
          const docChanged = transactions.some((tr) => tr.docChanged)
          if (!docChanged) return null

          // 仅响应真正修改了 taskItem checked 属性的事务步，彻底避免删除/移动上方任务导致位置错配误触发
          const changedPositions = new Set()
          for (const t of transactions) {
            if (!t.docChanged) continue
            if (t.getMeta('history$')) continue
            for (let sIdx = 0; sIdx < t.steps.length; sIdx++) {
              const step = t.steps[sIdx]
              const json = step.toJSON?.()
              if (!json) continue
              const isTaskAttrStep =
                (json.stepType === 'attr' && json.attr === 'checked') ||
                (json.stepType === 'replaceAround' && json.slice?.content?.[0]?.type === 'taskItem')
              if (!isTaskAttrStep) continue
              const stepPos = typeof json.pos === 'number' ? json.pos : (typeof json.from === 'number' ? json.from : null)
              if (stepPos === null) continue
              const beforeDoc = t.docs[sIdx]
              const afterDoc = sIdx + 1 < t.docs.length ? t.docs[sIdx + 1] : t.doc
              const beforeNode = beforeDoc?.nodeAt(stepPos)
              const afterNode = afterDoc?.nodeAt(stepPos)
              if (
                beforeNode?.type?.name === 'taskItem' &&
                afterNode?.type?.name === 'taskItem' &&
                Boolean(beforeNode.attrs.checked) !== Boolean(afterNode.attrs.checked)
              ) {
                let mappedPos = stepPos
                for (let m = sIdx + 1; m < t.mapping.maps.length; m++) {
                  mappedPos = t.mapping.maps[m].map(mappedPos)
                }
                changedPositions.add(mappedPos)
              }
            }
          }

          if (changedPositions.size === 0) return null

          const changedItems = Array.from(changedPositions)
            .sort((a, b) => a - b)
            .map((pos) => {
              const node = pos >= 0 && pos < newState.doc.content.size ? newState.doc.nodeAt(pos) : null
              return node && node.type.name === 'taskItem'
                ? { pos, node, checked: Boolean(node.attrs.checked) }
                : null
            })
            .filter(Boolean)

          if (changedItems.length === 0) return null

          const tr = newState.tr
          let modified = false

          // 从后往前修改，避免位置偏移
          for (let i = changedItems.length - 1; i >= 0; i--) {
            const { pos, node, checked } = changedItems[i]
            const firstChild = node.firstChild
            if (!firstChild || firstChild.type.name !== 'paragraph') continue

            const paraStart = pos + 1 // paragraph 节点起始
            const paraContentStart = paraStart + 1
            const paraContentEnd = paraStart + firstChild.nodeSize - 1
            const paraText = firstChild.textContent || ''
            const doneRegex = /\s*✅\s*\d{4}-\d{2}-\d{2}\s*$/

            if (checked) {
              // 勾选完成：若尚未包含完成日期，自动在段落末尾追加纯文本 ` ✅ YYYY-MM-DD`（不继承链接/粗体等 mark）
              if (!doneRegex.test(paraText) && paraText.trim().length > 0) {
                const suffix = ` ✅ ${formatTodayISO()}`
                tr.insert(paraContentEnd, newState.schema.text(suffix))
                modified = true
              }
            } else {
              // 取消勾选：若末尾包含 ` ✅ YYYY-MM-DD`，自动移除
              const match = paraText.match(doneRegex)
              if (match) {
                const removeLen = match[0].length
                const deleteFrom = Math.max(paraContentStart, paraContentEnd - removeLen)
                if (deleteFrom < paraContentEnd) {
                  tr.delete(deleteFrom, paraContentEnd)
                  modified = true
                }
              }
            }
          }

          return modified ? tr : null
        },
      }),
    ]
  },
})

/**
 * 将相对图片路径转为 WKWebView 自定义协议 URL，便于加载 Obsidian 仓库中的本地图片
 */
export function resolveImageDisplaySrc(rawSrc) {
  if (!rawSrc) return ''
  if (/^(https?:|data:|blob:|obsidian-asset:)/i.test(rawSrc)) {
    return rawSrc
  }
  const encoded = encodeURIComponent(rawSrc)
  return `obsidian-asset://local?path=${encoded}`
}

/**
 * 2. Raycast/Notion 风格图片节点：窗口自适应百分比缩放 + 对齐布局浮条 + 双击快速查看 + Tab/Shift-Tab 列表嵌套
 */
export function createRaycastImage(optionsOrQuickLook) {
  const opts =
    typeof optionsOrQuickLook === 'function'
      ? { onQuickLook: optionsOrQuickLook }
      : (optionsOrQuickLook || {})
  const { onQuickLook, onHoverNode } = opts

  return Image.extend({
    addAttributes() {
      return {
        ...this.parent?.(),
        width: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-width') || el.style.width || null,
          renderHTML: (attrs) => (attrs.width ? { 'data-width': attrs.width } : {}),
        },
        pxWidth: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-px-width') || null,
          renderHTML: (attrs) => (attrs.pxWidth ? { 'data-px-width': String(attrs.pxWidth) } : {}),
        },
        align: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-align') || null,
          renderHTML: (attrs) => (attrs.align ? { 'data-align': attrs.align } : {}),
        },
      }
    },

    addKeyboardShortcuts() {
      return {
        Tab: () => {
          const { state } = this.editor
          const { selection, doc } = state
          if (!selection.node || selection.node.type.name !== 'image') return false
          const pos = selection.from
          const $pos = doc.resolve(pos)
          // 顶层图片紧跟在列表后面：缩进成为上一列表最后一个列表项的子级
          if ($pos.depth === 0 && $pos.index(0) > 0) {
            const prevIndex = $pos.index(0) - 1
            const prevNode = doc.child(prevIndex)
            if (prevNode && LIST_CONTAINER_TYPES.has(prevNode.type.name) && prevNode.childCount > 0) {
              const lastItem = prevNode.lastChild
              const listEndPos = pos
              const lastItemEndPos = listEndPos - 1
              const insertAt = lastItemEndPos - 1
              const imageNode = selection.node
              const tr = state.tr
              tr.delete(pos, pos + imageNode.nodeSize)
              tr.insert(insertAt, imageNode)
              tr.setMeta('preserveScroll', true)
              this.editor.view.dispatch(tr)
              return true
            }
          }
          return false
        },
        'Shift-Tab': () => {
          const { state } = this.editor
          const { selection, doc } = state
          if (!selection.node || selection.node.type.name !== 'image') return false
          const pos = selection.from
          const $pos = doc.resolve(pos)
          // 列表项内的图片：移出到所在顶层列表之后（或在中间时拆分列表）
          let listItemDepth = -1
          for (let d = $pos.depth; d >= 1; d--) {
            const n = $pos.node(d)
            if (n.type.name === 'listItem' || n.type.name === 'taskItem') {
              listItemDepth = d
              break
            }
          }
          if (listItemDepth < 1) return false
          const topListPos = $pos.before(1)
          const topList = $pos.node(1)
          if (!topList || !LIST_CONTAINER_TYPES.has(topList.type.name)) return false
          const imageNode = selection.node
          const itemPos = $pos.before(listItemDepth)
          const itemNode = $pos.node(listItemDepth)
          const tr = state.tr
          tr.setMeta('preserveScroll', true)
          return insertTopLevelNodesNearListItem(
            this.editor.view,
            tr,
            [imageNode],
            pos,
            pos + imageNode.nodeSize,
            itemPos,
            itemNode,
            'after'
          )
        },
      }
    },

    addNodeView() {
      return ({ node, getPos, editor }) => {
        const wrapper = document.createElement('figure')
        wrapper.className = 'raycast-image-wrapper'
        wrapper.contentEditable = 'false'
        wrapper.__pmGetPos = getPos

        const box = document.createElement('div')
        box.className = 'raycast-image-box'

        const img = document.createElement('img')
        img.src = resolveImageDisplaySrc(node.attrs.src)
        img.alt = node.attrs.alt || ''
        img.draggable = false

        const leftHandle = document.createElement('div')
        leftHandle.className = 'raycast-resize-handle left'
        const rightHandle = document.createElement('div')
        rightHandle.className = 'raycast-resize-handle right'

        box.appendChild(img)
        box.appendChild(leftHandle)
        box.appendChild(rightHandle)
        wrapper.appendChild(box)

        let currentNode = node

        const isInsideListItem = () => Boolean(wrapper.closest('li'))

        const getEffectiveAlign = (targetNode) => {
          const explicit = targetNode.attrs.align
          if (explicit === 'left' || explicit === 'center' || explicit === 'right' || explicit === 'full') {
            return explicit
          }
          if (!targetNode.attrs.width) {
            return 'full'
          }
          return isInsideListItem() ? 'left' : 'center'
        }

        const applyLayoutAttrs = (targetNode) => {
          const align = targetNode.attrs.align || ''
          if (align) {
            wrapper.setAttribute('data-align', align)
          } else {
            wrapper.removeAttribute('data-align')
          }

          if (align === 'full') {
            box.style.width = '100%'
          } else if (targetNode.attrs.width) {
            box.style.width = targetNode.attrs.width
          } else {
            box.style.removeProperty('width')
          }
        }

        applyLayoutAttrs(node)

        const notifyHoverPopover = () => {
          if (typeof onHoverNode !== 'function') return
          if (wrapper.classList.contains('is-resizing')) return
          const pos = typeof getPos === 'function' ? getPos() : null
          if (typeof pos !== 'number') return
          onHoverNode({
            mode: 'image',
            align: getEffectiveAlign(currentNode),
            pos,
            element: box,
          })
        }

        box.addEventListener('mouseenter', () => {
          notifyHoverPopover()
        })

        // 双击快速查看（调用 macOS Quick Look）
        box.addEventListener('dblclick', (e) => {
          e.preventDefault()
          e.stopPropagation()
          if (typeof onQuickLook === 'function') {
            onQuickLook(currentNode.attrs.src)
          }
        })

        // 单击选中该图片节点（按 Backspace/Delete 即可删除）
        box.addEventListener('click', (e) => {
          if (e.target === leftHandle || e.target === rightHandle) return
          const pos = typeof getPos === 'function' ? getPos() : null
          if (typeof pos === 'number') {
            editor.commands.setNodeSelection(pos)
          }
        })

        // 左右手柄平滑拖拽调整宽度：始终保存相对容器的百分比宽度，确保窗口缩放时等比自适应
        function setupDrag(handle, direction) {
          handle.addEventListener('mousedown', (e) => {
            e.preventDefault()
            e.stopPropagation()
            const startX = e.clientX
            const startWidth = box.getBoundingClientRect().width
            const maxWidth = wrapper.getBoundingClientRect().width || 380
            const effectiveAlign = getEffectiveAlign(currentNode)
            const multiplier = effectiveAlign === 'center' ? 2 : 1
            wrapper.classList.add('is-resizing')

            let latestPct = Math.max(15, Math.min(100, Math.round((startWidth / maxWidth) * 100)))
            let latestPx = Math.round(startWidth)

            const onMouseMove = (moveEvent) => {
              const delta = (moveEvent.clientX - startX) * direction * multiplier
              const nextWidth = Math.max(Math.min(110, maxWidth), Math.min(maxWidth, startWidth + delta))
              latestPx = Math.round(nextWidth)
              latestPct = Math.max(15, Math.min(100, Math.round((nextWidth / maxWidth) * 100)))
              box.style.width = `${latestPct}%`
            }

            const onMouseUp = () => {
              document.removeEventListener('mousemove', onMouseMove)
              document.removeEventListener('mouseup', onMouseUp)
              wrapper.classList.remove('is-resizing')
              const pos = typeof getPos === 'function' ? getPos() : null
              if (typeof pos === 'number') {
                const nextAlign =
                  latestPct >= 100
                    ? 'full'
                    : (!currentNode.attrs.align || currentNode.attrs.align === 'full')
                      ? (isInsideListItem() ? 'left' : 'center')
                      : currentNode.attrs.align
                const tr = editor.view.state.tr.setNodeMarkup(pos, undefined, {
                  ...currentNode.attrs,
                  width: latestPct >= 100 ? null : `${latestPct}%`,
                  pxWidth: latestPct >= 100 ? null : String(latestPx),
                  align: nextAlign,
                })
                tr.setMeta('preserveScroll', true)
                editor.view.dispatch(tr)
              }
            }

            document.addEventListener('mousemove', onMouseMove)
            document.addEventListener('mouseup', onMouseUp)
          })
        }

        setupDrag(leftHandle, -1)
        setupDrag(rightHandle, 1)

        return {
          dom: wrapper,
          update(updatedNode) {
            if (updatedNode.type.name !== 'image') return false
            currentNode = updatedNode
            const nextSrc = resolveImageDisplaySrc(updatedNode.attrs.src)
            if (img.src !== nextSrc) {
              img.src = nextSrc
            }
            img.alt = updatedNode.attrs.alt || ''
            applyLayoutAttrs(updatedNode)
            return true
          },
          selectNode() {
            wrapper.classList.add('is-selected')
          },
          deselectNode() {
            wrapper.classList.remove('is-selected')
          },
        }
      }
    },
  })
}

/**
 * 3. Raycast 同款代码块：支持自动语法识别高亮 + 右上角「自动 ⌄」语言选择器 + 一键复制
 */
export function createRaycastCodeBlock(onCopyText) {
  return CodeBlockLowlight.configure({
    lowlight,
    defaultLanguage: null,
  }).extend({
    addNodeView() {
      return ({ node, getPos, editor }) => {
        const container = document.createElement('div')
        container.className = 'raycast-codeblock'

        // 右上角悬浮工具条（自动 ⌄ + 复制）
        const toolbar = document.createElement('div')
        toolbar.className = 'raycast-codeblock-toolbar'
        toolbar.contentEditable = 'false'

        const selectWrap = document.createElement('div')
        selectWrap.className = 'raycast-code-lang-wrap'

        const labelSpan = document.createElement('span')
        labelSpan.className = 'raycast-code-lang-label'

        const chevron = document.createElement('span')
        chevron.className = 'raycast-code-lang-chevron'
        chevron.innerHTML = `<svg width="10" height="10" viewBox="0 0 12 12" fill="none"><path d="M3 4.5L6 7.5L9 4.5" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>`

        const select = document.createElement('select')
        select.className = 'raycast-code-lang-select'
        select.setAttribute('aria-label', tEditor('代码语言', 'Language'))
        for (const item of CODE_LANGUAGES) {
          const opt = document.createElement('option')
          opt.value = item.value
          opt.textContent = langItemLabel(item)
          select.appendChild(opt)
        }
        select.value = node.attrs.language || ''
        const syncLabel = () => {
          const matched = CODE_LANGUAGES.find((item) => item.value === select.value)
          labelSpan.textContent = matched ? langItemLabel(matched) : (select.value || tEditor('自动', 'Auto'))
        }
        syncLabel()

        selectWrap.appendChild(labelSpan)
        selectWrap.appendChild(chevron)
        selectWrap.appendChild(select)

        const copyBtn = document.createElement('button')
        copyBtn.type = 'button'
        copyBtn.className = 'raycast-code-copy-btn'
        copyBtn.title = tEditor('复制代码', 'Copy code')
        const copyIconSvg = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none"><rect x="5" y="5" width="8.5" height="8.5" rx="2" stroke="currentColor" stroke-width="1.4"/><path d="M11 5V3.5C11 2.67 10.33 2 9.5 2H3.5C2.67 2 2 2.67 2 3.5V9.5C2 10.33 2.67 11 3.5 11H5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg>`
        const checkIconSvg = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none"><path d="M3.5 8.5L6.5 11.5L12.5 4.8" stroke="#1872f0" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/></svg>`
        copyBtn.innerHTML = copyIconSvg

        toolbar.appendChild(selectWrap)
        toolbar.appendChild(copyBtn)

        const pre = document.createElement('pre')
        const code = document.createElement('code')
        pre.appendChild(code)

        container.appendChild(toolbar)
        container.appendChild(pre)

        let currentNode = node

        select.addEventListener('change', () => {
          syncLabel()
          const lang = select.value || null
          const pos = typeof getPos === 'function' ? getPos() : null
          if (typeof pos === 'number') {
            editor.view.dispatch(
              editor.view.state.tr.setNodeMarkup(pos, undefined, {
                ...currentNode.attrs,
                language: lang,
              })
            )
          }
        })

        let copyResetTimer = null
        copyBtn.addEventListener('click', (e) => {
          e.preventDefault()
          e.stopPropagation()
          const text = currentNode.textContent || ''
          if (typeof onCopyText === 'function') {
            onCopyText(text)
          } else {
            navigator.clipboard?.writeText(text).catch(() => {})
          }
          copyBtn.innerHTML = checkIconSvg
          clearTimeout(copyResetTimer)
          copyResetTimer = setTimeout(() => {
            copyBtn.innerHTML = copyIconSvg
          }, 1200)
        })

        return {
          dom: container,
          contentDOM: code,
          update(updatedNode) {
            if (updatedNode.type.name !== 'codeBlock') return false
            currentNode = updatedNode
            const nextLang = updatedNode.attrs.language || ''
            if (select.value !== nextLang) {
              // 若是不在预设列表里的自定义语言，动态补一个选项
              if (nextLang && !Array.from(select.options).some((o) => o.value === nextLang)) {
                const opt = document.createElement('option')
                opt.value = nextLang
                opt.textContent = nextLang
                select.appendChild(opt)
              }
              select.value = nextLang
              syncLabel()
            }
            return true
          },
        }
      }
    },
  })
}

/**
 * 通用平滑折叠 / 展开动画工具（纯 Web Animations API，绝不修改任何 DOM class/style attribute）：
 * - 因为不触碰 DOM 属性，100% 不会触发 ProseMirror DOMObserver 销毁重建
 * - 所有 overflow: hidden / 图标旋转 class 均由 ProseMirror Decoration 合法下发
 */
const activeFoldAnimSessions = new WeakMap()
const MAX_FOLD_ANIMATED_BLOCKS = 24
const FOLD_OUT_DURATION = 190
const FOLD_OUT_OPACITY_DURATION = 125
const FOLD_IN_DURATION = 250
const FOLD_IN_OPACITY_DURATION = 175
const FOLD_OUT_EASING = 'cubic-bezier(0.32, 0.72, 0, 1)'
const FOLD_IN_EASING = 'cubic-bezier(0.16, 1, 0.3, 1)'

export function cancelFoldAnimationFor(ownerKey) {
  if (!ownerKey) return
  const session = activeFoldAnimSessions.get(ownerKey)
  if (!session) return
  session.cancelled = true
  clearTimeout(session.fallbackTimer)
  for (const anim of session.anims) {
    try {
      anim.cancel()
    } catch {}
  }
  activeFoldAnimSessions.delete(ownerKey)
}

export function animateElementsFold(ownerKey, elements, onCommit) {
  cancelFoldAnimationFor(ownerKey)
  const visibleEls = (elements || []).filter((el) => {
    if (!el || !el.isConnected) return false
    const cs = window.getComputedStyle(el)
    if (cs.display === 'none') return false
    return el.getBoundingClientRect().height > 0.5
  })

  if (visibleEls.length === 0 || typeof Element.prototype.animate !== 'function') {
    onCommit?.()
    return
  }

  const animatedEls = visibleEls.slice(0, MAX_FOLD_ANIMATED_BLOCKS)
  const session = { cancelled: false, anims: [], fallbackTimer: null }
  activeFoldAnimSessions.set(ownerKey, session)

  const snapshots = animatedEls.map((el) => {
    const rect = el.getBoundingClientRect()
    const cs = window.getComputedStyle(el)
    return {
      el,
      height: rect.height,
      marginTop: cs.marginTop,
      marginBottom: cs.marginBottom,
      paddingTop: cs.paddingTop,
      paddingBottom: cs.paddingBottom,
    }
  })

  const promises = []
  for (const snap of snapshots) {
    // 1. 几何高度平滑收拢（零文字挤压：透明度会先一步淡出）
    const geomAnim = snap.el.animate(
      [
        {
          height: `${snap.height}px`,
          marginTop: snap.marginTop,
          marginBottom: snap.marginBottom,
          paddingTop: snap.paddingTop,
          paddingBottom: snap.paddingBottom,
          transform: 'translateY(0)',
        },
        {
          height: '0px',
          marginTop: '0px',
          marginBottom: '0px',
          paddingTop: '0px',
          paddingBottom: '0px',
          transform: 'translateY(-4px)',
        },
      ],
      {
        duration: FOLD_OUT_DURATION,
        easing: FOLD_OUT_EASING,
        fill: 'forwards',
      }
    )
    // 2. 透明度略快一步淡出，避免裁剪到半截文字的廉价感
    const opacityAnim = snap.el.animate(
      [{ opacity: 1 }, { opacity: 0 }],
      {
        duration: FOLD_OUT_OPACITY_DURATION,
        easing: 'ease-out',
        fill: 'forwards',
      }
    )
    session.anims.push(geomAnim, opacityAnim)
    promises.push(geomAnim.finished.catch(() => {}))
  }

  let finished = false
  const finalize = () => {
    if (finished || session.cancelled) return
    finished = true
    clearTimeout(session.fallbackTimer)
    if (activeFoldAnimSessions.get(ownerKey) === session) {
      activeFoldAnimSessions.delete(ownerKey)
    }
    onCommit?.()
    for (const anim of session.anims) {
      try {
        anim.cancel()
      } catch {}
    }
  }

  Promise.all(promises).then(finalize)
  session.fallbackTimer = setTimeout(finalize, FOLD_OUT_DURATION + 70)
}

export function animateElementsUnfold(ownerKey, elements, onDone) {
  cancelFoldAnimationFor(ownerKey)
  const visibleEls = (elements || []).filter((el) => {
    if (!el || !el.isConnected) return false
    const cs = window.getComputedStyle(el)
    if (cs.display === 'none') return false
    return el.getBoundingClientRect().height > 0.5
  })

  if (visibleEls.length === 0 || typeof Element.prototype.animate !== 'function') {
    onDone?.()
    return
  }

  const animatedEls = visibleEls.slice(0, MAX_FOLD_ANIMATED_BLOCKS)
  const session = { cancelled: false, anims: [], fallbackTimer: null }
  activeFoldAnimSessions.set(ownerKey, session)

  const snapshots = animatedEls.map((el) => {
    const rect = el.getBoundingClientRect()
    const cs = window.getComputedStyle(el)
    return {
      el,
      height: rect.height,
      marginTop: cs.marginTop,
      marginBottom: cs.marginBottom,
      paddingTop: cs.paddingTop,
      paddingBottom: cs.paddingBottom,
    }
  })

  const promises = []
  for (const snap of snapshots) {
    // 1. 高度与轻位移使用 Apple 快启慢收曲线平滑舒展
    const geomAnim = snap.el.animate(
      [
        {
          height: '0px',
          marginTop: '0px',
          marginBottom: '0px',
          paddingTop: '0px',
          paddingBottom: '0px',
          transform: 'translateY(-6px)',
        },
        {
          height: `${snap.height}px`,
          marginTop: snap.marginTop,
          marginBottom: snap.marginBottom,
          paddingTop: snap.paddingTop,
          paddingBottom: snap.paddingBottom,
          transform: 'translateY(0)',
        },
      ],
      {
        duration: FOLD_IN_DURATION,
        easing: FOLD_IN_EASING,
      }
    )
    // 2. 透明度略快一步透亮，呈现轻盈舒展的果味手感
    const opacityAnim = snap.el.animate(
      [{ opacity: 0 }, { opacity: 1 }],
      {
        duration: FOLD_IN_OPACITY_DURATION,
        easing: 'ease-out',
      }
    )
    session.anims.push(geomAnim, opacityAnim)
    promises.push(geomAnim.finished.catch(() => {}))
  }

  let finished = false
  const cleanup = () => {
    if (finished || session.cancelled) return
    finished = true
    clearTimeout(session.fallbackTimer)
    if (activeFoldAnimSessions.get(ownerKey) === session) {
      activeFoldAnimSessions.delete(ownerKey)
    }
    for (const anim of session.anims) {
      try {
        anim.cancel()
      } catch {}
    }
    onDone?.()
  }

  Promise.all(promises).then(cleanup)
  session.fallbackTimer = setTimeout(cleanup, FOLD_IN_DURATION + 70)
}

export function animatePageFadeFold(ownerKey, el, collapsing, onDone) {
  cancelFoldAnimationFor(ownerKey)
  if (!el || !el.isConnected || typeof Element.prototype.animate !== 'function') {
    onDone?.()
    return
  }

  const session = { cancelled: false, anims: [], fallbackTimer: null }
  activeFoldAnimSessions.set(ownerKey, session)
  const duration = collapsing ? FOLD_OUT_DURATION : FOLD_IN_DURATION
  const anim = el.animate(
    collapsing
      ? [
          { opacity: 1, transform: 'translateY(0) scale(1)' },
          { opacity: 0, transform: 'translateY(-8px) scale(0.985)' },
        ]
      : [
          { opacity: 0, transform: 'translateY(-8px) scale(0.985)' },
          { opacity: 1, transform: 'translateY(0) scale(1)' },
        ],
    {
      duration,
      easing: collapsing ? FOLD_OUT_EASING : FOLD_IN_EASING,
      fill: collapsing ? 'forwards' : 'none',
    }
  )
  session.anims.push(anim)

  let finished = false
  const finalize = () => {
    if (finished || session.cancelled) return
    finished = true
    clearTimeout(session.fallbackTimer)
    if (activeFoldAnimSessions.get(ownerKey) === session) {
      activeFoldAnimSessions.delete(ownerKey)
    }
    onDone?.()
    if (collapsing) {
      try {
        anim.cancel()
      } catch {}
    }
  }

  anim.finished.catch(() => {}).then(finalize)
  session.fallbackTimer = setTimeout(finalize, duration + 60)
}

function collectHeadingSectionSiblings(headingWrapperEl, headingLevel) {
  const result = []
  let sibling = headingWrapperEl?.nextElementSibling
  while (sibling) {
    if (sibling.classList.contains('foldable-heading-row')) {
      const m = sibling.className.match(/\blevel-(\d)\b/)
      const sibLevel = m ? Number(m[1]) : 1
      if (sibLevel <= headingLevel) break
    }
    if (!sibling.classList.contains('folded-block-hidden')) {
      result.push(sibling)
    }
    sibling = sibling.nextElementSibling
  }
  return result
}

/**
 * 4. 可折叠 H1 / H2 / H3 标题扩展：
 *    - 标题左侧显示小三角（展开 ▾ / 收起圆角方底 ▸）
 *    - 单击平滑折叠/展开该标题下方直到下一个同级/更高级标题之间的全部内容，不污染原 .md 文件
 */
const headingFoldKey = new PluginKey('headingFold')

export const FoldableHeading = Heading.configure({
  levels: [1, 2, 3, 4],
}).extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      folded: {
        default: false,
        parseHTML: () => false,
        renderHTML: () => ({}),
      },
    }
  },

  addKeyboardShortcuts() {
    return {
      Enter: () => {
        const { state } = this.editor
        const { selection } = state
        const $from = selection.$from
        if ($from.parent.type.name === 'heading' && $from.parent.attrs.folded) {
          const headingPos = $from.before($from.depth)
          const tr = state.tr.setNodeMarkup(headingPos, undefined, {
            ...$from.parent.attrs,
            folded: false,
          })
          tr.setMeta('headingFoldOnly', true)
          this.editor.view.dispatch(tr)
        }
        // 返回 false 让默认回车逻辑继续执行，此时标题已展开，新段落不会落入隐藏区
        return false
      },
    }
  },

  addNodeView() {
    return ({ node, getPos, editor }) => {
      const level = node.attrs.level || 1
      const wrapper = document.createElement('div')
      wrapper.className = `foldable-heading-row level-${level}`

      let toggleBtn = null
      if (level <= 3) {
        toggleBtn = document.createElement('button')
        toggleBtn.type = 'button'
        toggleBtn.className = 'heading-fold-btn'
        toggleBtn.contentEditable = 'false'
        toggleBtn.title = tEditor('折叠 / 展开标题内容', 'Collapse / expand section')
        toggleBtn.innerHTML = `<svg width="11" height="11" viewBox="0 0 12 12" fill="currentColor"><path d="M2 3.2L10 3.2L6 9.2Z"/></svg>`
        toggleBtn.addEventListener('mousedown', (e) => {
          e.preventDefault()
          e.stopPropagation()
        })
        toggleBtn.addEventListener('click', (e) => {
          e.preventDefault()
          e.stopPropagation()
          const pos = typeof getPos === 'function' ? getPos() : null
          if (typeof pos !== 'number') return

          const pluginState = headingFoldKey.getState(editor.view.state)
          const isCollapsing = Boolean(pluginState?.collapsing?.has(pos))
          const isVisuallyFolded = Boolean(currentNode.attrs.folded) || isCollapsing
          const nextFolded = !isVisuallyFolded

          if (nextFolded) {
            const siblingsToHide = collectHeadingSectionSiblings(wrapper, level)
            if (siblingsToHide.length === 0) {
              const tr = editor.view.state.tr.setNodeMarkup(pos, undefined, {
                ...currentNode.attrs,
                folded: true,
              })
              tr.setMeta('headingFoldOnly', true)
              tr.setMeta('preserveScroll', true)
              editor.view.dispatch(tr)
              return
            }

            // 先由 ProseMirror 合法下发 is-collapsing 与 fold-animating（绝不手动改 DOM class）
            const startTr = editor.view.state.tr
            startTr.setMeta(headingFoldKey, { type: 'startCollapse', pos })
            startTr.setMeta('headingFoldOnly', true)
            startTr.setMeta('preserveScroll', true)
            editor.view.dispatch(startTr)

            animateElementsFold(wrapper, siblingsToHide, () => {
              const livePos = typeof getPos === 'function' ? getPos() : pos
              if (typeof livePos !== 'number') return
              const liveNode = editor.view.state.doc.nodeAt(livePos)
              if (!liveNode || liveNode.type.name !== 'heading') return
              const commitTr = editor.view.state.tr.setNodeMarkup(livePos, undefined, {
                ...liveNode.attrs,
                folded: true,
              })
              commitTr.setMeta(headingFoldKey, { type: 'clearAnim', pos: livePos })
              commitTr.setMeta('headingFoldOnly', true)
              commitTr.setMeta('preserveScroll', true)
              editor.view.dispatch(commitTr)
            })
          } else {
            cancelFoldAnimationFor(wrapper)
            const livePos = typeof getPos === 'function' ? getPos() : pos
            if (typeof livePos !== 'number') return
            const liveNode = editor.view.state.doc.nodeAt(livePos)
            if (!liveNode || liveNode.type.name !== 'heading') return

            let expandTr = editor.view.state.tr
            if (liveNode.attrs.folded) {
              expandTr = expandTr.setNodeMarkup(livePos, undefined, {
                ...liveNode.attrs,
                folded: false,
              })
            }
            expandTr.setMeta(headingFoldKey, { type: 'startExpand', pos: livePos })
            expandTr.setMeta('headingFoldOnly', true)
            expandTr.setMeta('preserveScroll', true)
            editor.view.dispatch(expandTr)

            const siblingsToShow = collectHeadingSectionSiblings(wrapper, level)
            animateElementsUnfold(wrapper, siblingsToShow, () => {
              const donePos = typeof getPos === 'function' ? getPos() : livePos
              if (typeof donePos !== 'number') return
              const doneTr = editor.view.state.tr
              doneTr.setMeta(headingFoldKey, { type: 'clearAnim', pos: donePos })
              doneTr.setMeta('headingFoldOnly', true)
              doneTr.setMeta('preserveScroll', true)
              editor.view.dispatch(doneTr)
            })
          }
        })
        wrapper.appendChild(toggleBtn)
      }

      const headingEl = document.createElement(`h${level}`)
      headingEl.className = 'foldable-heading-text'
      wrapper.appendChild(headingEl)

      let currentNode = node
      const syncFoldedUI = (folded) => {
        wrapper.classList.toggle('is-folded', Boolean(folded))
      }
      syncFoldedUI(node.attrs.folded)

      return {
        dom: wrapper,
        contentDOM: headingEl,
        update(updatedNode) {
          if (updatedNode.type.name !== 'heading') return false
          if (updatedNode.attrs.level !== level) return false
          currentNode = updatedNode
          syncFoldedUI(updatedNode.attrs.folded)
          return true
        },
      }
    }
  },

  addProseMirrorPlugins() {
    function buildFoldDecorations(doc, collapsingSet, expandingSet) {
      const decos = []
      let hiddenUntilLevel = null
      let animUntilLevel = null

      doc.forEach((child, offset) => {
        if (child.type.name === 'heading') {
          const lvl = child.attrs.level || 1
          if (hiddenUntilLevel !== null && lvl <= hiddenUntilLevel) {
            hiddenUntilLevel = null
          }
          if (animUntilLevel !== null && lvl <= animUntilLevel) {
            animUntilLevel = null
          }
          if (hiddenUntilLevel !== null) {
            decos.push(
              Decoration.node(offset, offset + child.nodeSize, {
                class: 'folded-block-hidden',
              })
            )
          } else {
            if (animUntilLevel !== null) {
              decos.push(
                Decoration.node(offset, offset + child.nodeSize, {
                  class: 'fold-animating',
                })
              )
            }
            if (child.attrs.folded && lvl <= 3) {
              hiddenUntilLevel = lvl
            } else if (lvl <= 3 && collapsingSet.has(offset)) {
              decos.push(
                Decoration.node(offset, offset + child.nodeSize, {
                  class: 'is-collapsing',
                })
              )
              animUntilLevel = lvl
            } else if (lvl <= 3 && expandingSet.has(offset)) {
              animUntilLevel = lvl
            }
          }
        } else if (hiddenUntilLevel !== null) {
          decos.push(
            Decoration.node(offset, offset + child.nodeSize, {
              class: 'folded-block-hidden',
            })
          )
        } else if (animUntilLevel !== null) {
          decos.push(
            Decoration.node(offset, offset + child.nodeSize, {
              class: 'fold-animating',
            })
          )
        }
      })

      return DecorationSet.create(doc, decos)
    }

    function mapPosSet(set, mapping) {
      if (!set || set.size === 0) return new Set()
      const next = new Set()
      for (const p of set) {
        const mapped = mapping.map(p, 1)
        if (mapped >= 0) next.add(mapped)
      }
      return next
    }

    return [
      new Plugin({
        key: headingFoldKey,
        state: {
          init(_, { doc }) {
            const collapsing = new Set()
            const expanding = new Set()
            return {
              collapsing,
              expanding,
              decorations: buildFoldDecorations(doc, collapsing, expanding),
            }
          },
          apply(tr, pluginState) {
            const meta = tr.getMeta(headingFoldKey)
            let collapsing = tr.docChanged ? mapPosSet(pluginState.collapsing, tr.mapping) : pluginState.collapsing
            let expanding = tr.docChanged ? mapPosSet(pluginState.expanding, tr.mapping) : pluginState.expanding
            let changed = tr.docChanged || Boolean(tr.getMeta('headingFoldOnly'))

            if (meta) {
              collapsing = new Set(collapsing)
              expanding = new Set(expanding)
              if (meta.type === 'startCollapse' && typeof meta.pos === 'number') {
                expanding.delete(meta.pos)
                collapsing.add(meta.pos)
                changed = true
              } else if (meta.type === 'startExpand' && typeof meta.pos === 'number') {
                collapsing.delete(meta.pos)
                expanding.add(meta.pos)
                changed = true
              } else if (meta.type === 'clearAnim' && typeof meta.pos === 'number') {
                collapsing.delete(meta.pos)
                expanding.delete(meta.pos)
                changed = true
              }
            }

            if (!changed) return pluginState
            return {
              collapsing,
              expanding,
              decorations: buildFoldDecorations(tr.doc, collapsing, expanding),
            }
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

// MARK: - 5. 网页元信息总线 + Notion 风格「提及（Mention）」与「书签卡片（Bookmark）」节点

const linkMetaCache = new Map()
const linkMetaListeners = new Map()
const requestedMetaUrls = new Set()

const GLOBE_ICON_SVG = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none"><circle cx="8" cy="8" r="6.2" stroke="currentColor" stroke-width="1.3"/><ellipse cx="8" cy="8" rx="3" ry="6.2" stroke="currentColor" stroke-width="1.2"/><path d="M2.2 6h11.6M2.2 10h11.6" stroke="currentColor" stroke-width="1.15"/></svg>`

export function normalizeUrlKey(raw) {
  const s = String(raw || '').trim()
  if (!s) return ''
  return s.includes('://') ? s : `https://${s}`
}

export function extractDomainName(rawUrl) {
  try {
    const u = new URL(normalizeUrlKey(rawUrl))
    return u.hostname.replace(/^www\./i, '')
  } catch {
    return String(rawUrl || '')
  }
}

export function getCachedLinkMeta(rawUrl) {
  return linkMetaCache.get(normalizeUrlKey(rawUrl)) || null
}

export function deliverLinkMeta(meta) {
  if (!meta || (!meta.url && !meta.requestUrl)) return
  const keys = new Set()
  if (meta.url) keys.add(normalizeUrlKey(meta.url))
  if (meta.requestUrl) keys.add(normalizeUrlKey(meta.requestUrl))
  for (const key of keys) {
    linkMetaCache.set(key, meta)
    const set = linkMetaListeners.get(key)
    if (set) {
      set.forEach((cb) => {
        try {
          cb(meta)
        } catch {}
      })
    }
  }
}

function subscribeLinkMeta(rawUrl, cb) {
  const key = normalizeUrlKey(rawUrl)
  if (!key) return () => {}
  if (!linkMetaListeners.has(key)) {
    linkMetaListeners.set(key, new Set())
  }
  linkMetaListeners.get(key).add(cb)
  const existing = linkMetaCache.get(key)
  if (existing) {
    cb(existing)
  }
  return () => {
    const set = linkMetaListeners.get(key)
    if (set) {
      set.delete(cb)
      if (set.size === 0) linkMetaListeners.delete(key)
    }
  }
}

function requestMetaOnce(rawUrl, onRequestMeta) {
  const key = normalizeUrlKey(rawUrl)
  if (!key || linkMetaCache.has(key) || requestedMetaUrls.has(key)) return
  requestedMetaUrls.add(key)
  if (typeof onRequestMeta === 'function') {
    onRequestMeta(key)
  }
}

function isUrlLikeTitle(title, url) {
  const t = String(title || '').trim()
  if (!t) return true
  if (t === url || normalizeUrlKey(t) === normalizeUrlKey(url)) return true
  return /^https?:\/\//i.test(t)
}

function renderFaviconEl(container, faviconDataUrl) {
  container.innerHTML = ''
  if (faviconDataUrl) {
    const img = document.createElement('img')
    img.src = faviconDataUrl
    img.alt = ''
    img.draggable = false
    img.onerror = () => {
      container.innerHTML = GLOBE_ICON_SVG
    }
    container.appendChild(img)
  } else {
    container.innerHTML = GLOBE_ICON_SVG
  }
}

/**
 * 行内提及节点（精简 Notion Mention 风格）：[网站图标] [精简可自定义标题]
 * - 去掉冗长域名占位，限制合理宽度自动省略，保证在待办任务项中与复选框和前后文字稳稳对齐在同一行
 */
export function createLinkMention({ onOpenLink, onRequestMeta, onHoverNode }) {
  return Node.create({
    name: 'linkMention',
    group: 'inline',
    inline: true,
    atom: true,
    selectable: true,

    addAttributes() {
      return {
        url: {
          default: '',
          parseHTML: (el) => el.getAttribute('data-url') || '',
          renderHTML: (attrs) => ({ 'data-url': attrs.url }),
        },
        title: {
          default: '',
          parseHTML: (el) => el.getAttribute('data-title') || '',
          renderHTML: (attrs) => ({ 'data-title': attrs.title }),
        },
      }
    },

    parseHTML() {
      return [{ tag: 'span[data-type="link-mention"]' }]
    },

    renderHTML({ HTMLAttributes }) {
      return ['span', { 'data-type': 'link-mention', ...HTMLAttributes }]
    },

    addNodeView() {
      return ({ node, getPos, editor }) => {
        const dom = document.createElement('span')
        dom.className = 'notion-link-mention'
        dom.contentEditable = 'false'

        const iconWrap = document.createElement('span')
        iconWrap.className = 'notion-mention-icon'

        const titleEl = document.createElement('span')
        titleEl.className = 'notion-mention-title'

        dom.appendChild(iconWrap)
        dom.appendChild(titleEl)

        let currentNode = node
        let unsubscribe = null

        const syncRender = (meta) => {
          const url = currentNode.attrs.url || ''
          const cached = meta || getCachedLinkMeta(url)
          let title = (!isUrlLikeTitle(currentNode.attrs.title, url) ? currentNode.attrs.title : '')
            || cached?.title
            || extractDomainName(url)
            || url
          if (/^https?:\/\/(?:www\.|mobile\.)?(?:x|twitter)\.com(?:\/|$)/i.test(url || '') && String(title || '').trim().toLowerCase() === 'x') {
            title = 'Twitter'
          }

          renderFaviconEl(iconWrap, cached?.faviconDataUrl)
          titleEl.textContent = title
          dom.title = `${title}\n${url}`

          // 若节点原本没有真实网页标题（不是用户自定义名称），抓到后静默回填以便写入标准 Markdown
          if (cached?.title && isUrlLikeTitle(currentNode.attrs.title, url)) {
            const pos = typeof getPos === 'function' ? getPos() : null
            if (typeof pos === 'number' && !editor.isDestroyed) {
              setTimeout(() => {
                if (editor.isDestroyed) return
                const live = editor.state.doc.nodeAt(pos)
                if (live && live.type.name === 'linkMention' && live.attrs.url === url && isUrlLikeTitle(live.attrs.title, url)) {
                  const tr = editor.state.tr.setNodeMarkup(pos, undefined, {
                    ...live.attrs,
                    title: cached.title,
                  })
                  tr.setMeta('preserveScroll', true)
                  editor.view.dispatch(tr)
                }
              }, 0)
            }
          }
        }

        const bindMeta = (url) => {
          if (unsubscribe) unsubscribe()
          unsubscribe = subscribeLinkMeta(url, (m) => syncRender(m))
          syncRender(getCachedLinkMeta(url))
          requestMetaOnce(url, onRequestMeta)
        }

        bindMeta(node.attrs.url)

        dom.addEventListener('click', (e) => {
          if (e.button !== 0 || e.altKey) return
          e.preventDefault()
          e.stopPropagation()
          if (currentNode.attrs.url && typeof onOpenLink === 'function') {
            onOpenLink(currentNode.attrs.url)
          }
        })

        dom.addEventListener('mouseenter', (e) => {
          if (typeof onHoverNode === 'function') {
            const pos = typeof getPos === 'function' ? getPos() : null
            onHoverNode({
              mode: 'mention',
              url: currentNode.attrs.url,
              title: currentNode.attrs.title,
              pos,
              element: dom,
              pointerX: e.clientX,
              pointerY: e.clientY,
            })
          }
        })

        return {
          dom,
          update(updatedNode) {
            if (updatedNode.type.name !== 'linkMention') return false
            const urlChanged = updatedNode.attrs.url !== currentNode.attrs.url
            currentNode = updatedNode
            if (urlChanged) {
              bindMeta(updatedNode.attrs.url)
            } else {
              syncRender(getCachedLinkMeta(updatedNode.attrs.url))
            }
            return true
          },
          selectNode() {
            dom.classList.add('is-selected')
          },
          deselectNode() {
            dom.classList.remove('is-selected')
          },
          destroy() {
            if (unsubscribe) unsubscribe()
          },
        }
      }
    },
  })
}

/**
 * 块级书签卡片节点（Notion Bookmark 风格，1:1 对齐图 1）：左侧封面图 + 右侧图标/标题/摘要/URL
 */
export function createLinkBookmark({ onOpenLink, onRequestMeta, onHoverNode }) {
  return Node.create({
    name: 'linkBookmark',
    group: 'block',
    atom: true,
    selectable: true,
    draggable: true,

    addAttributes() {
      return {
        url: {
          default: '',
          parseHTML: (el) => el.getAttribute('data-url') || '',
          renderHTML: (attrs) => ({ 'data-url': attrs.url }),
        },
        title: {
          default: '',
          parseHTML: (el) => el.getAttribute('data-title') || '',
          renderHTML: (attrs) => ({ 'data-title': attrs.title }),
        },
      }
    },

    parseHTML() {
      return [{ tag: 'div[data-type="link-bookmark"]' }]
    },

    renderHTML({ HTMLAttributes }) {
      return ['div', { 'data-type': 'link-bookmark', ...HTMLAttributes }]
    },

    addKeyboardShortcuts() {
      return {
        Enter: () => {
          const { state } = this.editor
          const { selection } = state
          if (selection?.node?.type?.name === 'linkBookmark') {
            const after = selection.to
            const tr = state.tr.insert(after, state.schema.nodes.paragraph.create())
            tr.setSelection(TextSelection.near(tr.doc.resolve(after + 1)))
            this.editor.view.dispatch(tr)
            return true
          }
          return false
        },
      }
    },

    addNodeView() {
      return ({ node, getPos, editor }) => {
        const card = document.createElement('div')
        card.className = 'notion-bookmark-card'
        card.contentEditable = 'false'

        const coverWrap = document.createElement('div')
        coverWrap.className = 'notion-bookmark-cover hidden'
        const coverImg = document.createElement('img')
        coverImg.alt = ''
        coverImg.draggable = false
        coverWrap.appendChild(coverImg)

        const body = document.createElement('div')
        body.className = 'notion-bookmark-body'

        const iconWrap = document.createElement('div')
        iconWrap.className = 'notion-bookmark-icon'

        const titleEl = document.createElement('div')
        titleEl.className = 'notion-bookmark-title'

        const descEl = document.createElement('div')
        descEl.className = 'notion-bookmark-desc'

        const urlEl = document.createElement('div')
        urlEl.className = 'notion-bookmark-url'

        body.appendChild(iconWrap)
        body.appendChild(titleEl)
        body.appendChild(descEl)
        body.appendChild(urlEl)

        card.appendChild(coverWrap)
        card.appendChild(body)

        coverImg.onload = () => {
          if (coverImg.naturalWidth > 20 && coverImg.naturalHeight > 20) {
            coverWrap.classList.remove('hidden')
          } else {
            coverWrap.classList.add('hidden')
          }
        }
        coverImg.onerror = () => {
          coverWrap.classList.add('hidden')
        }

        let currentNode = node
        let unsubscribe = null

        const syncRender = (meta) => {
          const url = currentNode.attrs.url || ''
          const cached = meta || getCachedLinkMeta(url)
          let title = (!isUrlLikeTitle(currentNode.attrs.title, url) ? currentNode.attrs.title : '')
            || cached?.title
            || extractDomainName(url)
            || url
          if (/^https?:\/\/(?:www\.|mobile\.)?(?:x|twitter)\.com(?:\/|$)/i.test(url || '') && String(title || '').trim().toLowerCase() === 'x') {
            title = 'Twitter'
          }
          const desc = cached?.description || ''

          renderFaviconEl(iconWrap, cached?.faviconDataUrl)
          titleEl.textContent = title
          if (desc) {
            descEl.textContent = desc
            descEl.style.display = ''
          } else {
            descEl.textContent = ''
            descEl.style.display = 'none'
          }
          urlEl.textContent = url

          if (cached?.imageUrl) {
            if (coverImg.src !== cached.imageUrl) {
              coverWrap.classList.add('hidden')
              coverImg.src = cached.imageUrl
            }
          } else {
            coverWrap.classList.add('hidden')
            coverImg.removeAttribute('src')
          }

          if (cached?.title && isUrlLikeTitle(currentNode.attrs.title, url)) {
            const pos = typeof getPos === 'function' ? getPos() : null
            if (typeof pos === 'number' && !editor.isDestroyed) {
              setTimeout(() => {
                if (editor.isDestroyed) return
                const live = editor.state.doc.nodeAt(pos)
                if (live && live.type.name === 'linkBookmark' && live.attrs.url === url && isUrlLikeTitle(live.attrs.title, url)) {
                  const tr = editor.state.tr.setNodeMarkup(pos, undefined, {
                    ...live.attrs,
                    title: cached.title,
                  })
                  tr.setMeta('preserveScroll', true)
                  editor.view.dispatch(tr)
                }
              }, 0)
            }
          }
        }

        const bindMeta = (url) => {
          if (unsubscribe) unsubscribe()
          unsubscribe = subscribeLinkMeta(url, (m) => syncRender(m))
          syncRender(getCachedLinkMeta(url))
          requestMetaOnce(url, onRequestMeta)
        }

        bindMeta(node.attrs.url)

        card.addEventListener('click', (e) => {
          if (e.button !== 0 || e.altKey) return
          e.preventDefault()
          e.stopPropagation()
          if (currentNode.attrs.url && typeof onOpenLink === 'function') {
            onOpenLink(currentNode.attrs.url)
          }
        })

        card.addEventListener('mouseenter', (e) => {
          if (typeof onHoverNode === 'function') {
            const pos = typeof getPos === 'function' ? getPos() : null
            onHoverNode({
              mode: 'bookmark',
              url: currentNode.attrs.url,
              title: currentNode.attrs.title,
              pos,
              element: card,
              pointerX: e.clientX,
              pointerY: e.clientY,
            })
          }
        })

        return {
          dom: card,
          update(updatedNode) {
            if (updatedNode.type.name !== 'linkBookmark') return false
            const urlChanged = updatedNode.attrs.url !== currentNode.attrs.url
            currentNode = updatedNode
            if (urlChanged) {
              bindMeta(updatedNode.attrs.url)
            } else {
              syncRender(getCachedLinkMeta(updatedNode.attrs.url))
            }
            return true
          },
          selectNode() {
            card.classList.add('is-selected')
          },
          deselectNode() {
            card.classList.remove('is-selected')
          },
          destroy() {
            if (unsubscribe) unsubscribe()
          },
        }
      }
    },
  })
}

// MARK: - 6. 轻量原生 GFM Markdown 表格扩展（无损解析、编辑并写回标准 Obsidian 表格）

function parseCellAlign(el) {
  const styleAlign = (el.style?.textAlign || '').toLowerCase()
  const attrAlign = (el.getAttribute('align') || '').toLowerCase()
  const val = styleAlign || attrAlign
  if (val === 'left' || val === 'center' || val === 'right') return val
  return null
}

export const SimpleTable = Node.create({
  name: 'table',
  group: 'block',
  content: 'tableRow+',
  isolating: true,

  parseHTML() {
    return [{ tag: 'table' }]
  },

  renderHTML() {
    return ['div', { class: 'obsidian-table-wrap' }, ['table', ['tbody', 0]]]
  },

  addKeyboardShortcuts() {
    return {
      'Mod-Enter': () => {
        const { state } = this.editor
        const { selection } = state
        const $from = selection.$from
        for (let d = $from.depth; d > 0; d--) {
          if ($from.node(d).type.name === 'table') {
            const afterTable = $from.after(d)
            const tr = state.tr.insert(afterTable, state.schema.nodes.paragraph.create())
            tr.setSelection(TextSelection.near(tr.doc.resolve(afterTable + 1)))
            this.editor.view.dispatch(tr)
            return true
          }
        }
        return false
      },
    }
  },
})

export const SimpleTableRow = Node.create({
  name: 'tableRow',
  content: '(tableHeader | tableCell)+',

  parseHTML() {
    return [{ tag: 'tr' }]
  },

  renderHTML() {
    return ['tr', 0]
  },
})

export const SimpleTableHeader = Node.create({
  name: 'tableHeader',
  content: 'inline*',
  isolating: true,

  addAttributes() {
    return {
      align: {
        default: null,
        parseHTML: parseCellAlign,
        renderHTML: (attrs) => (attrs.align ? { style: `text-align: ${attrs.align}` } : {}),
      },
    }
  },

  parseHTML() {
    return [{ tag: 'th' }]
  },

  renderHTML({ HTMLAttributes }) {
    return ['th', HTMLAttributes, 0]
  },
})

export const SimpleTableCell = Node.create({
  name: 'tableCell',
  content: 'inline*',
  isolating: true,

  addAttributes() {
    return {
      align: {
        default: null,
        parseHTML: parseCellAlign,
        renderHTML: (attrs) => (attrs.align ? { style: `text-align: ${attrs.align}` } : {}),
      },
    }
  },

  parseHTML() {
    return [{ tag: 'td' }]
  },

  renderHTML({ HTMLAttributes }) {
    return ['td', HTMLAttributes, 0]
  },
})

// MARK: - 7. Obsidian 原生双链节点 (`[[目标]]` / `[[目标|别名]]` / `[[目标#标题]]`)

export function formatWikiLinkDisplay(target, alias) {
  const cleanAlias = String(alias || '').trim()
  if (cleanAlias) return cleanAlias

  const raw = String(target || '').trim()
  if (!raw) return ''

  const hashIdx = raw.indexOf('#')
  const pathPart = hashIdx === -1 ? raw : raw.slice(0, hashIdx)
  const headingPart = hashIdx === -1 ? '' : raw.slice(hashIdx + 1).trim()
  const baseName = pathPart
    .split('/')
    .pop()
    ?.replace(/\.(md|markdown)$/i, '')
    .trim() || ''

  if (baseName && headingPart) {
    return `${baseName} › ${headingPart}`
  }
  if (!baseName && headingPart) {
    return `#${headingPart}`
  }
  return baseName || raw
}

export function parseWikiLinkRaw(rawInput) {
  const cleaned = String(rawInput || '')
    .trim()
    .replace(/^\[\[/, '')
    .replace(/\]\]$/, '')
    .trim()
  if (!cleaned) return { target: '', alias: '' }
  const pipeIdx = cleaned.indexOf('|')
  if (pipeIdx !== -1) {
    return {
      target: cleaned.slice(0, pipeIdx).replace(/\\$/, '').trim(),
      alias: cleaned.slice(pipeIdx + 1).trim(),
    }
  }
  return { target: cleaned, alias: '' }
}

const WIKI_LINK_ICON_SVG = `<svg width="12.5" height="12.5" viewBox="0 0 16 16" fill="none"><path d="M4.2 2.4H9.4L12.6 5.6V13.2C12.6 13.75 12.15 14.2 11.6 14.2H4.2C3.65 14.2 3.2 13.75 3.2 13.2V3.4C3.2 2.85 3.65 2.4 4.2 2.4Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/><path d="M9.2 2.5V5.8H12.5" stroke="currentColor" stroke-width="1.25" stroke-linejoin="round"/></svg>`

export function createWikiLink({ onOpenWikiLink, onHoverNode }) {
  return Node.create({
    name: 'wikiLink',
    group: 'inline',
    inline: true,
    atom: true,
    selectable: true,

    addAttributes() {
      return {
        target: {
          default: '',
          parseHTML: (el) => el.getAttribute('data-target') || '',
          renderHTML: (attrs) => ({ 'data-target': attrs.target }),
        },
        alias: {
          default: '',
          parseHTML: (el) => el.getAttribute('data-alias') || '',
          renderHTML: (attrs) => ({ 'data-alias': attrs.alias }),
        },
      }
    },

    parseHTML() {
      return [{ tag: 'span[data-type="wiki-link"]' }]
    },

    renderHTML({ HTMLAttributes }) {
      return ['span', { 'data-type': 'wiki-link', ...HTMLAttributes }]
    },

    renderText({ node }) {
      return formatWikiLinkDisplay(node.attrs.target, node.attrs.alias)
    },

    addInputRules() {
      return [
        new InputRule({
          find: /(^|[^!])\[\[([^\]\n]+)\]\]$/,
          handler: ({ state, range, match }) => {
            const $from = state.doc.resolve(range.from)
            if ($from.parent.type.name === 'codeBlock') return null
            if ($from.marks().some((m) => m.type.name === 'code')) return null

            const parsed = parseWikiLinkRaw(match[2])
            if (!parsed.target) return null

            const prefixLen = match[1] ? match[1].length : 0
            const replaceFrom = range.from + prefixLen
            const node = this.type.create({
              target: parsed.target,
              alias: parsed.alias,
            })
            state.tr.replaceWith(replaceFrom, range.to, node)
          },
        }),
      ]
    },

    addNodeView() {
      return ({ node, getPos }) => {
        const dom = document.createElement('span')
        dom.className = 'obsidian-wiki-link'
        dom.contentEditable = 'false'

        const labelEl = document.createElement('span')
        labelEl.className = 'obsidian-wiki-label'

        dom.appendChild(labelEl)

        let currentNode = node

        const syncRender = () => {
          const target = currentNode.attrs.target || ''
          const alias = currentNode.attrs.alias || ''
          const display = formatWikiLinkDisplay(target, alias)
          labelEl.textContent = display || target
          dom.title = alias ? `${display}\n[[${target}]]` : `[[${target}]]`
        }

        syncRender()

        dom.addEventListener('click', (e) => {
          if (e.button !== 0) return
          e.preventDefault()
          e.stopPropagation()
          if (currentNode.attrs.target && typeof onOpenWikiLink === 'function') {
            onOpenWikiLink(currentNode.attrs.target, currentNode.attrs.alias || '', false, Boolean(e.altKey))
          }
        })

        dom.addEventListener('mouseenter', (e) => {
          if (typeof onHoverNode === 'function') {
            const pos = typeof getPos === 'function' ? getPos() : null
            onHoverNode({
              mode: 'wikilink',
              target: currentNode.attrs.target || '',
              alias: currentNode.attrs.alias || '',
              pos,
              element: dom,
              pointerX: e.clientX,
              pointerY: e.clientY,
            })
          }
        })

        return {
          dom,
          update(updatedNode) {
            if (updatedNode.type.name !== 'wikiLink') return false
            currentNode = updatedNode
            syncRender()
            return true
          },
          selectNode() {
            dom.classList.add('is-selected')
          },
          deselectNode() {
            dom.classList.remove('is-selected')
          },
        }
      }
    },
  })
}

// MARK: - 7. Raycast Notes 同款行级拖拽排序手柄（支持待办项/列表项/普通块/折叠标题整组移动）

const DRAGGABLE_BLOCK_TYPES = new Set([
  'paragraph',
  'heading',
  'blockquote',
  'codeBlock',
  'image',
  'linkBookmark',
  'horizontalRule',
  'table',
  'taskItem',
  'listItem',
])

const LIST_CONTAINER_TYPES = new Set(['taskList', 'bulletList', 'orderedList'])

const DRAG_HANDLE_SVG = `<svg width="12" height="16" viewBox="0 0 12 16" fill="currentColor" aria-hidden="true">
  <circle cx="3.6" cy="3.2" r="1.45"/>
  <circle cx="8.4" cy="3.2" r="1.45"/>
  <circle cx="3.6" cy="8" r="1.45"/>
  <circle cx="8.4" cy="8" r="1.45"/>
  <circle cx="3.6" cy="12.8" r="1.45"/>
  <circle cx="8.4" cy="12.8" r="1.45"/>
</svg>`

/**
 * 计算某个顶层标题折叠状态下所包含的全部连续节点范围 [from, to]
 */
function getFoldedHeadingGroup(doc, pos, node) {
  if (!node || node.type.name !== 'heading') return null
  const level = node.attrs.level || 1
  if (!node.attrs.folded || level > 3) return null

  const $pos = doc.resolve(pos)
  if ($pos.depth !== 0) return null

  const nodes = [node]
  let endPos = pos + node.nodeSize
  let idx = $pos.index(0) + 1

  while (idx < doc.childCount) {
    const next = doc.child(idx)
    if (next.type.name === 'heading' && (next.attrs.level || 1) <= level) {
      break
    }
    nodes.push(next)
    endPos += next.nodeSize
    idx += 1
  }

  return { from: pos, to: endPos, nodes }
}

/**
 * 向上/向下合并文档顶层相邻的同类列表，避免移动列表项后出现多余的空行或断裂列表
 */
function mergeAdjacentTopLevelLists(tr) {
  let merged = true
  while (merged) {
    merged = false
    const doc = tr.doc
    let offset = 0
    for (let i = 0; i < doc.childCount - 1; i++) {
      const curr = doc.child(i)
      const next = doc.child(i + 1)
      const joinPos = offset + curr.nodeSize
      if (
        LIST_CONTAINER_TYPES.has(curr.type.name) &&
        curr.type.name === next.type.name &&
        tr.doc.resolve(joinPos).depth === 0
      ) {
        try {
          tr.join(joinPos)
          merged = true
          break
        } catch {
          // 无法 join 时跳过
        }
      }
      offset = joinPos
    }
  }
}

/**
 * 从 ProseMirror DOM 节点反查对应的可拖拽文档节点与起始位置
 */
function resolveDraggableNodeFromDOM(view, dom) {
  if (!view || !dom) return null
  const { doc } = view.state

  // 优先使用原子节点 NodeView 挂载的精确 getPos，避免 posAtDOM 对 contentEditable=false 节点偏移误判成父级 li
  if (typeof dom.__pmGetPos === 'function') {
    try {
      const exactPos = dom.__pmGetPos()
      if (typeof exactPos === 'number' && exactPos >= 0 && exactPos < doc.content.size) {
        const exactNode = doc.nodeAt(exactPos)
        if (exactNode && DRAGGABLE_BLOCK_TYPES.has(exactNode.type.name)) {
          return { pos: exactPos, node: exactNode }
        }
      }
    } catch {}
  }

  let rawPos
  try {
    rawPos = view.posAtDOM(dom, 0)
  } catch {
    return null
  }
  if (typeof rawPos !== 'number' || rawPos < 0 || rawPos > doc.content.size) return null

  const directNode = doc.nodeAt(rawPos)
  if (directNode && DRAGGABLE_BLOCK_TYPES.has(directNode.type.name)) {
    const nodeDom = view.nodeDOM(rawPos)
    if (nodeDom === dom || (nodeDom instanceof Element && nodeDom.contains(dom))) {
      return { pos: rawPos, node: directNode }
    }
  }

  const $pos = doc.resolve(rawPos)
  for (let d = $pos.depth; d >= 1; d--) {
    const ancestor = $pos.node(d)
    if (!DRAGGABLE_BLOCK_TYPES.has(ancestor.type.name)) continue
    const beforePos = $pos.before(d)
    const nodeDom = view.nodeDOM(beforePos)
    if (nodeDom === dom) {
      return { pos: beforePos, node: ancestor }
    }
  }

  for (let d = $pos.depth; d >= 1; d--) {
    const ancestor = $pos.node(d)
    if (DRAGGABLE_BLOCK_TYPES.has(ancestor.type.name)) {
      return { pos: $pos.before(d), node: ancestor }
    }
  }
  return null
}

/**
 * 收集编辑器中所有当前可见的可拖拽块 DOM 及其位置信息
 */
function collectVisibleDraggableBlocks(view) {
  const pmEl = view.dom
  if (!pmEl) return []

  const results = []
  const seenDom = new Set()

  const walk = (container) => {
    const children = container.children
    for (let i = 0; i < children.length; i++) {
      const el = children[i]
      if (!(el instanceof HTMLElement)) continue
      if (el.classList.contains('folded-block-hidden')) continue
      const style = window.getComputedStyle(el)
      if (style.display === 'none' || style.visibility === 'hidden') continue

      const tag = el.tagName
      if (tag === 'UL' || tag === 'OL') {
        // 列表容器本身不作为行手柄，递归进入每个 li
        walk(el)
        continue
      }

      if (tag === 'LI') {
        if (!seenDom.has(el)) {
          const rect = el.getBoundingClientRect()
          if (rect.height > 0) {
            seenDom.add(el)
            results.push({ dom: el, rect, isListItem: true })
          }
        }
        // 递归扫描 li 内部的直接子级图片与嵌套子列表
        const subChildren = el.querySelectorAll(
          ':scope > .raycast-image-wrapper, :scope > div > .raycast-image-wrapper, :scope > ul, :scope > ol, :scope > div > ul, :scope > div > ol'
        )
        for (let j = 0; j < subChildren.length; j++) {
          const sub = subChildren[j]
          if (!(sub instanceof HTMLElement)) continue
          const subStyle = window.getComputedStyle(sub)
          if (subStyle.display === 'none' || subStyle.visibility === 'hidden') continue
          if (sub.classList.contains('raycast-image-wrapper')) {
            if (!seenDom.has(sub)) {
              const subRect = sub.getBoundingClientRect()
              if (subRect.height > 0) {
                seenDom.add(sub)
                results.push({ dom: sub, rect: subRect, isListItem: false })
              }
            }
          } else {
            walk(sub)
          }
        }
        continue
      }

      if (!seenDom.has(el)) {
        const rect = el.getBoundingClientRect()
        if (rect.height > 0) {
          seenDom.add(el)
          results.push({ dom: el, rect, isListItem: false })
        }
      }
    }
  }

  walk(pmEl)
  return results
}

/**
 * 根据鼠标位置查找命中的最内层可见可拖拽块
 */
function findHoveredBlockElement(view, clientX, clientY) {
  const pmEl = view.dom
  if (!pmEl) return null
  const pmRect = pmEl.getBoundingClientRect()
  if (clientY < pmRect.top - 8 || clientY > pmRect.bottom + 8) return null
  if (clientX < pmRect.left - 36 || clientX > pmRect.right + 12) return null

  const candidates = collectVisibleDraggableBlocks(view)
  if (candidates.length === 0) return null

  // 1. 优先找垂直区间直接包含 clientY 的最内层块（如嵌套子列表项优先于父列表项）
  let matched = null
  let smallestHeight = Infinity
  for (let i = 0; i < candidates.length; i++) {
    const item = candidates[i]
    if (clientY >= item.rect.top - 2 && clientY <= item.rect.bottom + 2) {
      // 若是嵌套结构，优先面积/高度更小（更内层）的元素
      if (item.rect.height <= smallestHeight) {
        smallestHeight = item.rect.height
        matched = item.dom
      }
    }
  }
  if (matched) return matched

  // 2. 若鼠标刚好在行间距中，吸附到垂直距离 16px 内最近的一行
  let nearest = null
  let minDist = 16
  for (let i = 0; i < candidates.length; i++) {
    const item = candidates[i]
    const dist = clientY < item.rect.top ? item.rect.top - clientY : clientY - item.rect.bottom
    if (dist < minDist) {
      minDist = dist
      nearest = item.dom
    }
  }
  return nearest
}

/**
 * 计算手柄应垂直对齐的首行中线 Y 坐标（视口坐标）
 */
function computeHandleAnchorCenterY(dom) {
  const rect = dom.getBoundingClientRect()
  if (dom.tagName === 'LI') {
    const label = dom.querySelector(':scope > label')
    if (label) {
      const lr = label.getBoundingClientRect()
      if (lr.height > 0) return lr.top + lr.height / 2
    }
    const firstP = dom.querySelector(':scope > div > p, :scope > p')
    if (firstP) {
      const pr = firstP.getBoundingClientRect()
      const lh = parseFloat(window.getComputedStyle(firstP).lineHeight) || 24
      return pr.top + Math.min(pr.height, lh) / 2
    }
  }
  if (dom.classList.contains('foldable-heading-row')) {
    const h = dom.querySelector('h1, h2, h3, h4')
    if (h) {
      const hr = h.getBoundingClientRect()
      return hr.top + hr.height / 2
    }
  }
  if (dom.classList.contains('raycast-image-wrapper')) {
    const box = dom.querySelector('.raycast-image-box')
    const boxRect = box ? box.getBoundingClientRect() : rect
    return boxRect.height <= 40 ? boxRect.top + boxRect.height / 2 : boxRect.top + 18
  }
  if (
    dom.classList.contains('raycast-codeblock') ||
    dom.classList.contains('notion-bookmark-card') ||
    dom.classList.contains('obsidian-table-wrap')
  ) {
    return rect.height <= 40 ? rect.top + rect.height / 2 : rect.top + 18
  }
  const lh = parseFloat(window.getComputedStyle(dom).lineHeight) || 24
  return rect.top + Math.min(rect.height, lh) / 2
}

/**
 * 执行节点移动事务（支持列表项重排、跨块移动、顶层块插入列表拆分、折叠标题整组移动）
 */
function executeBlockMove(view, sourceInfo, targetInfo) {
  const { state } = view
  const { doc, schema } = state

  const { pos: sourcePos, node: sourceNode } = sourceInfo
  const { pos: targetPos, node: targetNode, placement } = targetInfo

  const foldedGroup = getFoldedHeadingGroup(doc, sourcePos, sourceNode)
  const sourceFrom = foldedGroup ? foldedGroup.from : sourcePos
  const sourceTo = foldedGroup ? foldedGroup.to : sourcePos + sourceNode.nodeSize
  const sourceNodes = foldedGroup ? foldedGroup.nodes : [sourceNode]

  // 禁止将块拖放到自身或自身子内容中
  if (targetPos >= sourceFrom && targetPos < sourceTo) return false

  const $source = doc.resolve(sourcePos)
  const sourceIsListItem = sourceNode.type.name === 'taskItem' || sourceNode.type.name === 'listItem'
  const sourceParentList = sourceIsListItem && $source.depth >= 1 ? $source.node($source.depth) : null
  const sourceParentListPos = sourceIsListItem && $source.depth >= 1 ? $source.before($source.depth) : null

  // 计算源删除区间：若源项是所在列表的唯一子项，连同该空壳列表一并移除
  let deleteFrom = sourceFrom
  let deleteTo = sourceTo
  if (sourceIsListItem && sourceParentList && sourceParentList.childCount === 1 && sourceParentListPos !== null) {
    deleteFrom = sourceParentListPos
    deleteTo = sourceParentListPos + sourceParentList.nodeSize
  }

  // 解析目标实际插入位置与插入内容
  const $target = doc.resolve(targetPos)
  const targetIsListItem = targetNode.type.name === 'taskItem' || targetNode.type.name === 'listItem'

  // 若目标是折叠标题且落在其下方，则落点顺延至整个折叠分组末尾，避免塞入隐藏区
  const targetFoldedGroup = placement === 'after' ? getFoldedHeadingGroup(doc, targetPos, targetNode) : null
  const effectiveTargetEnd = targetFoldedGroup ? targetFoldedGroup.to : targetPos + targetNode.nodeSize

  let tr = state.tr
  tr.setMeta('preserveScroll', true)

  // 情况 1：源是列表项（taskItem / listItem）
  if (sourceIsListItem && sourceParentList) {
    if (targetIsListItem) {
      const targetParentList = $target.node($target.depth)
      const sameListType = targetParentList && targetParentList.type.name === sourceParentList.type.name

      if (sameListType) {
        const insertPos = placement === 'before' ? targetPos : targetPos + targetNode.nodeSize
        if (insertPos >= deleteFrom && insertPos <= deleteTo) return false
        if (insertPos > deleteTo) {
          tr.insert(insertPos, sourceNode)
          tr.delete(deleteFrom, deleteTo)
        } else {
          tr.delete(deleteFrom, deleteTo)
          tr.insert(insertPos, sourceNode)
        }
        mergeAdjacentTopLevelLists(tr)
        view.dispatch(tr)
        return true
      }

      // 异构列表（如 taskItem 拖到 bulletList 的项旁）：落到对应顶层列表外或拆分顶层列表
      const wrappedList = sourceParentList.type.create(null, [sourceNode])
      return insertTopLevelNodesNearListItem(view, tr, [wrappedList], deleteFrom, deleteTo, targetPos, targetNode, placement)
    }

    // 目标是顶层非列表块：用原列表容器包裹后插在顶层
    const wrappedList = sourceParentList.type.create(null, [sourceNode])
    const insertPos = placement === 'before' ? targetPos : effectiveTargetEnd
    if (insertPos >= deleteFrom && insertPos <= deleteTo) return false
    if (insertPos > deleteTo) {
      tr.insert(insertPos, wrappedList)
      tr.delete(deleteFrom, deleteTo)
    } else {
      tr.delete(deleteFrom, deleteTo)
      tr.insert(insertPos, wrappedList)
    }
    mergeAdjacentTopLevelLists(tr)
    view.dispatch(tr)
    return true
  }

  // 情况 2：源是顶层块（或嵌套在列表项内的图片块、或折叠标题整组）
  if (targetIsListItem) {
    // 拖动图片到列表项下方且处于缩进区：直接嵌套成为该列表项的子级（类似 Notion）
    if (targetInfo.nestIntoListItem && sourceNode.type.name === 'image') {
      // 插入位置：紧跟在该列表项第一个段落（及已有子级图片）之后、子列表之前
      let insertPos = targetPos + 1
      for (let i = 0; i < targetNode.childCount; i++) {
        const child = targetNode.child(i)
        if (LIST_CONTAINER_TYPES.has(child.type.name)) break
        insertPos += child.nodeSize
      }
      if (insertPos >= deleteFrom && insertPos <= deleteTo) return false
      if (insertPos > deleteTo) {
        tr.insert(insertPos, sourceNodes)
        tr.delete(deleteFrom, deleteTo)
      } else {
        tr.delete(deleteFrom, deleteTo)
        tr.insert(insertPos, sourceNodes)
      }
      mergeAdjacentTopLevelLists(tr)
      view.dispatch(tr)
      return true
    }
    return insertTopLevelNodesNearListItem(view, tr, sourceNodes, deleteFrom, deleteTo, targetPos, targetNode, placement)
  }

  // 目标是嵌套在列表项内的子级图片，且源也是图片：同级重排
  if (targetNode.type.name === 'image' && $target.depth >= 2 && sourceNode.type.name === 'image') {
    const insertPos = placement === 'before' ? targetPos : targetPos + targetNode.nodeSize
    if (insertPos >= deleteFrom && insertPos <= deleteTo) return false
    if (insertPos > deleteTo) {
      tr.insert(insertPos, sourceNodes)
      tr.delete(deleteFrom, deleteTo)
    } else {
      tr.delete(deleteFrom, deleteTo)
      tr.insert(insertPos, sourceNodes)
    }
    mergeAdjacentTopLevelLists(tr)
    view.dispatch(tr)
    return true
  }

  // 顶层块 -> 顶层块
  const insertPos = placement === 'before' ? targetPos : effectiveTargetEnd
  if (insertPos >= deleteFrom && insertPos <= deleteTo) return false

  if (insertPos > deleteTo) {
    tr.insert(insertPos, sourceNodes)
    tr.delete(deleteFrom, deleteTo)
  } else {
    tr.delete(deleteFrom, deleteTo)
    tr.insert(insertPos, sourceNodes)
  }
  mergeAdjacentTopLevelLists(tr)
  view.dispatch(tr)
  return true
}

/**
 * 将顶层块节点数组插入到某个列表项的上方/下方（必要时智能拆分顶层列表）
 */
function insertTopLevelNodesNearListItem(view, tr, nodesToInsert, deleteFrom, deleteTo, targetPos, targetNode, placement) {
  const { doc } = view.state
  const $target = doc.resolve(targetPos)
  if ($target.depth < 1) return false

  const topListPos = $target.before(1)
  const topList = $target.node(1)
  if (!topList || !LIST_CONTAINER_TYPES.has(topList.type.name)) return false

  // 找到目标项在顶层列表中的直接子项索引（兼容嵌套子列表）
  const topItemIndex = $target.index(1)
  const splitIndex = placement === 'before' ? topItemIndex : topItemIndex + 1

  if (splitIndex <= 0) {
    const insertPos = topListPos
    if (insertPos >= deleteFrom && insertPos <= deleteTo) return false
    if (insertPos > deleteTo) {
      tr.insert(insertPos, nodesToInsert)
      tr.delete(deleteFrom, deleteTo)
    } else {
      tr.delete(deleteFrom, deleteTo)
      tr.insert(insertPos, nodesToInsert)
    }
    mergeAdjacentTopLevelLists(tr)
    view.dispatch(tr)
    return true
  }

  if (splitIndex >= topList.childCount) {
    const insertPos = topListPos + topList.nodeSize
    if (insertPos >= deleteFrom && insertPos <= deleteTo) return false
    if (insertPos > deleteTo) {
      tr.insert(insertPos, nodesToInsert)
      tr.delete(deleteFrom, deleteTo)
    } else {
      tr.delete(deleteFrom, deleteTo)
      tr.insert(insertPos, nodesToInsert)
    }
    mergeAdjacentTopLevelLists(tr)
    view.dispatch(tr)
    return true
  }

  // 在列表中间拆分：上段列表 + 插入节点 + 下段列表
  const beforeItems = []
  const afterItems = []
  for (let i = 0; i < topList.childCount; i++) {
    if (i < splitIndex) beforeItems.push(topList.child(i))
    else afterItems.push(topList.child(i))
  }
  const replacement = [
    topList.type.create(topList.attrs, beforeItems),
    ...nodesToInsert,
    topList.type.create(topList.attrs, afterItems),
  ]

  const topListEnd = topListPos + topList.nodeSize
  if (topListPos > deleteTo) {
    tr.replaceWith(topListPos, topListEnd, replacement)
    tr.delete(deleteFrom, deleteTo)
  } else if (topListEnd <= deleteFrom) {
    tr.delete(deleteFrom, deleteTo)
    tr.replaceWith(topListPos, topListEnd, replacement)
  } else {
    // 源本身就在当前这个顶层列表内（例如把异构嵌套项拖出来），先删源再映射重算
    tr.delete(deleteFrom, deleteTo)
    const mappedTopStart = tr.mapping.map(topListPos)
    const mappedTopEnd = tr.mapping.map(topListEnd)
    tr.insert(mappedTopEnd, nodesToInsert)
  }
  mergeAdjacentTopLevelLists(tr)
  view.dispatch(tr)
  return true
}

export const BlockDragHandle = Extension.create({
  name: 'blockDragHandle',

  addProseMirrorPlugins() {
    const dragKey = new PluginKey('blockDragHandle')

    return [
      new Plugin({
        key: dragKey,
        view(editorView) {
          const scrollViewport = document.getElementById('scroll-viewport') || document.body

          // 1. 单例悬浮 6 点拖拽手柄（默认隐藏，悬停行时浮现）
          const handleEl = document.createElement('button')
          handleEl.type = 'button'
          handleEl.className = 'block-drag-handle'
          handleEl.setAttribute('aria-label', tEditor('拖动以移动位置', 'Drag to move'))
          handleEl.title = tEditor('拖动以移动位置', 'Drag to move')
          handleEl.innerHTML = DRAG_HANDLE_SVG
          scrollViewport.appendChild(handleEl)

          // 2. 蓝色水平落点指示线
          const indicatorEl = document.createElement('div')
          indicatorEl.className = 'block-drop-indicator'
          scrollViewport.appendChild(indicatorEl)

          // 3. 跟随鼠标的精简毛玻璃预览浮层
          const ghostEl = document.createElement('div')
          ghostEl.className = 'block-drag-ghost'
          document.body.appendChild(ghostEl)

          let hoveredDom = null
          let hideTimer = null
          let isDragging = false
          let dragState = null
          let autoScrollRAF = null
          let lastPointerY = 0

          const clearHideTimer = () => {
            if (hideTimer) {
              clearTimeout(hideTimer)
              hideTimer = null
            }
          }

          const hideHandle = () => {
            clearHideTimer()
            if (isDragging) return
            hoveredDom = null
            handleEl.classList.remove('is-visible', 'is-compact')
          }

          const scheduleHideHandle = (delay = 140) => {
            clearHideTimer()
            hideTimer = setTimeout(() => {
              if (!isDragging) hideHandle()
            }, delay)
          }

          const positionHandleForDom = (dom) => {
            if (!dom || !dom.isConnected) {
              hideHandle()
              return
            }
            const vpRect = scrollViewport.getBoundingClientRect()
            const rect = dom.getBoundingClientRect()
            if (rect.height <= 0) {
              hideHandle()
              return
            }

            // 检查是否是带折叠三角的 H1-H3 标题行
            const isFoldableHeading =
              dom.classList.contains('foldable-heading-row') &&
              (dom.classList.contains('level-1') ||
                dom.classList.contains('level-2') ||
                dom.classList.contains('level-3'))

            handleEl.classList.toggle('is-compact', isFoldableHeading)

            const centerY = computeHandleAnchorCenterY(dom)
            const handleHeight = 22
            const top = centerY - vpRect.top + scrollViewport.scrollTop - handleHeight / 2

            const isOrderedListItem =
              dom.tagName === 'LI' && dom.parentElement?.tagName === 'OL'
            const anchorLeft = isOrderedListItem
              ? dom.parentElement.getBoundingClientRect().left
              : rect.left
            const leftOffset = isFoldableHeading ? 24 : 21
            const rawLeft = anchorLeft - vpRect.left - leftOffset
            const left = Math.max(1, rawLeft)

            handleEl.style.top = `${Math.round(top)}px`
            handleEl.style.left = `${Math.round(left)}px`
            handleEl.classList.add('is-visible')
          }

          const stopAutoScroll = () => {
            if (autoScrollRAF) {
              cancelAnimationFrame(autoScrollRAF)
              autoScrollRAF = null
            }
          }

          const updateDropTarget = (clientX, clientY) => {
            if (!dragState) return
            const candidates = collectVisibleDraggableBlocks(editorView)
            if (candidates.length === 0) {
              dragState.target = null
              indicatorEl.classList.remove('is-visible')
              return
            }

            // 找出鼠标 Y 最匹配的落点（上方或下方）
            let best = null
            let bestDist = Infinity

            for (let i = 0; i < candidates.length; i++) {
              const c = candidates[i]
              const resolved = resolveDraggableNodeFromDOM(editorView, c.dom)
              if (!resolved) continue
              // 排除自身及自身子内容
              if (resolved.pos >= dragState.sourceFrom && resolved.pos < dragState.sourceTo) continue

              const midY = c.rect.top + c.rect.height / 2
              const placement = clientY < midY ? 'before' : 'after'
              const edgeY = placement === 'before' ? c.rect.top : c.rect.bottom
              const dist = Math.abs(clientY - edgeY)

              // 如果鼠标刚好在当前块范围内，给予更优先权重；列表内子级块（如子级图片）优先于外层 li
              const isNestedChild = !c.isListItem && Boolean(c.dom.closest('li'))
              let insideBonus = 1
              if (clientY >= c.rect.top - 4 && clientY <= c.rect.bottom + 4) {
                insideBonus = isNestedChild ? 0.22 : 0.45
              }
              const score = dist * insideBonus

              if (score < bestDist) {
                bestDist = score
                best = {
                  dom: c.dom,
                  rect: c.rect,
                  pos: resolved.pos,
                  node: resolved.node,
                  placement,
                }
              }
            }

            if (!best) {
              dragState.target = null
              indicatorEl.classList.remove('is-visible')
              return
            }

            const targetIsListItem =
              best.node && (best.node.type.name === 'listItem' || best.node.type.name === 'taskItem')
            const canNestImage =
              dragState.sourceNode?.type?.name === 'image' &&
              targetIsListItem &&
              best.placement === 'after' &&
              clientX >= best.rect.left + 20
            best.nestIntoListItem = canNestImage

            dragState.target = best
            const vpRect = scrollViewport.getBoundingClientRect()
            // 若目标是列表项且准备嵌套为子级，蓝线落在列表项最后一个非子列表内容（段落/图片）的底部并向右缩进
            let rawLineY = best.placement === 'before' ? best.rect.top - 2 : best.rect.bottom + 2
            if (canNestImage) {
              const container = best.dom.querySelector(':scope > div') || best.dom
              const contentChildren = Array.from(container.children).filter(
                (el) => el.tagName !== 'UL' && el.tagName !== 'OL' && !el.classList.contains('list-fold-btn')
              )
              const lastContent = contentChildren[contentChildren.length - 1]
              if (lastContent) {
                const lr = lastContent.getBoundingClientRect()
                if (lr.height > 0) rawLineY = lr.bottom + 2
              }
            }
            const lineY = rawLineY - vpRect.top + scrollViewport.scrollTop
            const indentShift = canNestImage ? 24 : 0
            const bestIsOrderedListItem =
              best.dom.tagName === 'LI' && best.dom.parentElement?.tagName === 'OL'
            const bestAnchorLeft = bestIsOrderedListItem
              ? best.dom.parentElement.getBoundingClientRect().left
              : best.rect.left
            const bestAnchorWidth = bestIsOrderedListItem
              ? best.rect.right - bestAnchorLeft
              : best.rect.width
            const lineLeft = Math.max(20, bestAnchorLeft - vpRect.left + indentShift)
            const lineWidth = Math.max(60, Math.min(vpRect.width - lineLeft - 20, bestAnchorWidth - indentShift))

            indicatorEl.style.top = `${Math.round(lineY)}px`
            indicatorEl.style.left = `${Math.round(lineLeft)}px`
            indicatorEl.style.width = `${Math.round(lineWidth)}px`
            indicatorEl.classList.add('is-visible')
          }

          const tickAutoScroll = () => {
            if (!isDragging) {
              stopAutoScroll()
              return
            }
            const vpRect = scrollViewport.getBoundingClientRect()
            const topZone = vpRect.top + 68
            const bottomZone = vpRect.bottom - 88
            let delta = 0
            if (lastPointerY < topZone) {
              delta = -Math.max(4, Math.round((topZone - lastPointerY) * 0.22))
            } else if (lastPointerY > bottomZone) {
              delta = Math.max(4, Math.round((lastPointerY - bottomZone) * 0.22))
            }
            if (delta !== 0) {
              scrollViewport.scrollTop += delta
              updateDropTarget(dragState?.lastX || 0, lastPointerY)
            }
            autoScrollRAF = requestAnimationFrame(tickAutoScroll)
          }

          const cleanupDrag = () => {
            stopAutoScroll()
            if (dragState?.sourceDom) {
              dragState.sourceDom.classList.remove('is-drag-source')
            }
            document.body.classList.remove('is-dragging-block')
            handleEl.classList.remove('is-dragging')
            indicatorEl.classList.remove('is-visible')
            ghostEl.classList.remove('is-visible')
            ghostEl.textContent = ''
            isDragging = false
            dragState = null
            window.removeEventListener('mousemove', onDragMove, true)
            window.removeEventListener('mouseup', onDragEnd, true)
            window.removeEventListener('keydown', onDragKeyDown, true)
          }

          const onDragKeyDown = (e) => {
            if (e.key === 'Escape') {
              e.preventDefault()
              e.stopPropagation()
              cleanupDrag()
              hideHandle()
            }
          }

          const onDragMove = (e) => {
            if (!dragState) return
            dragState.lastX = e.clientX
            lastPointerY = e.clientY

            if (!isDragging) {
              const dx = e.clientX - dragState.startX
              const dy = e.clientY - dragState.startY
              if (Math.hypot(dx, dy) < 4) return

              isDragging = true
              document.body.classList.add('is-dragging-block')
              handleEl.classList.add('is-dragging')
              dragState.sourceDom.classList.add('is-drag-source')

              // 构建精简预览条文本
              const rawText = (dragState.sourceNode.textContent || '').replace(/\s+/g, ' ').trim()
              const foldedCount = dragState.foldedCount || 0
              let previewLabel = rawText
              if (!previewLabel) {
                if (dragState.sourceNode.type.name === 'image') previewLabel = tEditor('图片', 'Image')
                else if (dragState.sourceNode.type.name === 'linkBookmark') previewLabel = dragState.sourceNode.attrs.title || tEditor('网页书签', 'Bookmark')
                else if (dragState.sourceNode.type.name === 'codeBlock') previewLabel = tEditor('代码块', 'Code Block')
                else if (dragState.sourceNode.type.name === 'horizontalRule') previewLabel = tEditor('分割线', 'Divider')
                else previewLabel = tEditor('空行', 'Empty line')
              }
              if (previewLabel.length > 36) previewLabel = `${previewLabel.slice(0, 36)}…`
              if (foldedCount > 0) {
                previewLabel += tEditor(` (+${foldedCount} 项)`, ` (+${foldedCount})`)
              }
              ghostEl.textContent = previewLabel
              ghostEl.classList.add('is-visible')
              tickAutoScroll()
            }

            e.preventDefault()
            ghostEl.style.transform = `translate3d(${Math.round(e.clientX + 14)}px, ${Math.round(e.clientY - 14)}px, 0)`
            updateDropTarget(e.clientX, e.clientY)
          }

          const onDragEnd = (e) => {
            if (!dragState) return
            const wasDragging = isDragging
            const snapshot = dragState
            cleanupDrag()

            if (!wasDragging) {
              // 轻点手柄（未拖动）：选中当前块/行
              try {
                const { state } = editorView
                const tr = state.tr
                const $from = state.doc.resolve(Math.min(snapshot.sourcePos + 1, state.doc.content.size))
                const $to = state.doc.resolve(Math.max(snapshot.sourcePos + 1, snapshot.sourceTo - 1))
                tr.setSelection(TextSelection.create(state.doc, $from.pos, $to.pos))
                editorView.dispatch(tr)
                editorView.focus()
              } catch {}
              return
            }

            if (snapshot.target) {
              try {
                executeBlockMove(
                  editorView,
                  { pos: snapshot.sourcePos, node: snapshot.sourceNode },
                  snapshot.target
                )
              } catch (err) {
                console.warn('Block drag move failed:', err)
              }
            }
            hideHandle()
          }

          handleEl.addEventListener('mouseenter', () => {
            clearHideTimer()
          })

          handleEl.addEventListener('mouseleave', () => {
            if (!isDragging) scheduleHideHandle(140)
          })

          handleEl.addEventListener('mousedown', (e) => {
            if (e.button !== 0 || !hoveredDom) return
            e.preventDefault()
            e.stopPropagation()

            const resolved = resolveDraggableNodeFromDOM(editorView, hoveredDom)
            if (!resolved) return

            const foldedGroup = getFoldedHeadingGroup(editorView.state.doc, resolved.pos, resolved.node)
            const sourceFrom = foldedGroup ? foldedGroup.from : resolved.pos
            const sourceTo = foldedGroup ? foldedGroup.to : resolved.pos + resolved.node.nodeSize

            dragState = {
              sourceDom: hoveredDom,
              sourcePos: resolved.pos,
              sourceNode: resolved.node,
              sourceFrom,
              sourceTo,
              foldedCount: foldedGroup ? Math.max(0, foldedGroup.nodes.length - 1) : 0,
              startX: e.clientX,
              startY: e.clientY,
              lastX: e.clientX,
              target: null,
            }
            lastPointerY = e.clientY

            window.addEventListener('mousemove', onDragMove, true)
            window.addEventListener('mouseup', onDragEnd, true)
            window.addEventListener('keydown', onDragKeyDown, true)
          })

          const onViewportMouseMove = (e) => {
            if (isDragging) return
            const target = e.target
            if (target instanceof Element && handleEl.contains(target)) {
              clearHideTimer()
              return
            }
            // 鼠标悬停在链接弹窗或命令菜单上时隐藏手柄，避免干扰
            if (target instanceof Element && target.closest('.link-mode-popover, .slash-command-menu, .wiki-mention-menu, .comment-popover')) {
              scheduleHideHandle(100)
              return
            }
            const found = findHoveredBlockElement(editorView, e.clientX, e.clientY)
            if (found) {
              clearHideTimer()
              hoveredDom = found
              positionHandleForDom(found)
            } else {
              scheduleHideHandle(140)
            }
          }

          const onViewportMouseLeave = () => {
            if (!isDragging) scheduleHideHandle(120)
          }

          const onViewportScroll = () => {
            if (!isDragging) hideHandle()
          }

          const onKeyDownHide = (e) => {
            if (!isDragging && !e.metaKey && !e.ctrlKey && !e.altKey) {
              hideHandle()
            }
          }

          scrollViewport.addEventListener('mousemove', onViewportMouseMove, { passive: true })
          scrollViewport.addEventListener('mouseleave', onViewportMouseLeave, { passive: true })
          scrollViewport.addEventListener('scroll', onViewportScroll, { passive: true })
          editorView.dom.addEventListener('keydown', onKeyDownHide, { passive: true })

          return {
            update() {
              if (!isDragging && hoveredDom) {
                if (!hoveredDom.isConnected) {
                  hideHandle()
                } else {
                  positionHandleForDom(hoveredDom)
                }
              }
            },
            destroy() {
              cleanupDrag()
              clearHideTimer()
              scrollViewport.removeEventListener('mousemove', onViewportMouseMove)
              scrollViewport.removeEventListener('mouseleave', onViewportMouseLeave)
              scrollViewport.removeEventListener('scroll', onViewportScroll)
              editorView.dom.removeEventListener('keydown', onKeyDownHide)
              handleEl.remove()
              indicatorEl.remove()
              ghostEl.remove()
            },
          }
        },
      }),
    ]
  },
})

// MARK: - 8. Notion 风格划词蓝色注释（Mark 形式，底层存储为 Obsidian 原生 ==文字==%% 注释 %%）

export const COMMENT_BUBBLE_SVG = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true">
  <path d="M3.2 2.5H12.8C13.74 2.5 14.5 3.26 14.5 4.2V9.8C14.5 10.74 13.74 11.5 12.8 11.5H6.8L3.7 13.8C3.37 14.05 2.9 13.81 2.9 13.4V11.5H3.2C2.26 11.5 1.5 10.74 1.5 9.8V4.2C1.5 3.26 2.26 2.5 3.2 2.5Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/>
  <path d="M5.2 5.9H10.8M5.2 8.4H8.6" stroke="currentColor" stroke-width="1.25" stroke-linecap="round"/>
</svg>`

export const COMMENT_ADD_SVG = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true">
  <path d="M3.2 2.5H12.8C13.74 2.5 14.5 3.26 14.5 4.2V9.8C14.5 10.74 13.74 11.5 12.8 11.5H6.8L3.7 13.8C3.37 14.05 2.9 13.81 2.9 13.4V11.5H3.2C2.26 11.5 1.5 10.74 1.5 9.8V4.2C1.5 3.26 2.26 2.5 3.2 2.5Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/>
  <path d="M8 5.1V8.9M6.1 7H9.9" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/>
</svg>`

export const WIKI_LINK_ACTION_SVG = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" aria-hidden="true">
  <path d="M6.4 9.6L9.6 6.4" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/>
  <path d="M8.8 10.6L7.3 12.1C6.14 13.26 4.26 13.26 3.1 12.1C1.94 10.94 1.94 9.06 3.1 7.9L4.6 6.4" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/>
  <path d="M7.2 5.4L8.7 3.9C9.86 2.74 11.74 2.74 12.9 3.9C14.06 5.06 14.06 6.94 12.9 8.1L11.4 9.6" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/>
</svg>`

export const CommentMark = Mark.create({
  name: 'commentMark',
  inclusive: false,
  excludes: '',

  addAttributes() {
    return {
      comment: {
        default: '',
        parseHTML: (el) => el.getAttribute('data-comment') || '',
        renderHTML: (attrs) => (attrs.comment ? { 'data-comment': attrs.comment } : {}),
      },
    }
  },

  parseHTML() {
    return [{ tag: 'span[data-comment]' }]
  },

  renderHTML({ HTMLAttributes }) {
    return ['span', { class: 'notion-comment-mark', ...HTMLAttributes }, 0]
  },
})

// MARK: - 9. `/` 与 `⌘/` 单行命令菜单键盘拦截插件（高优先级接管方向键 / 回车 / Tab / Esc）

export function createSlashCommandKeyHandler(onKeyDown) {
  return Extension.create({
    name: 'slashCommandKeyHandler',
    priority: 1000,

    addProseMirrorPlugins() {
      return [
        new Plugin({
          key: new PluginKey('slashCommandKeyHandler'),
          props: {
            handleKeyDown(view, event) {
              if (event.isComposing || event.keyCode === 229) return false
              return Boolean(onKeyDown(view, event))
            },
          },
        }),
      ]
    },
  })
}

// MARK: - 10. Obsidian 原生行尾 `^blockId` 隐藏无损属性插件（界面完全不可见，磁盘保留原生 ^blockId）

export const ObsidianBlockId = Extension.create({
  name: 'obsidianBlockId',

  addGlobalAttributes() {
    return [
      {
        types: ['paragraph', 'heading'],
        attributes: {
          blockId: {
            default: '',
            keepOnSplit: false,
            parseHTML: (element) => element.getAttribute('data-block-id') || '',
            renderHTML: (attributes) =>
              attributes.blockId ? { 'data-block-id': attributes.blockId } : {},
          },
        },
      },
    ]
  },
})

// MARK: - 11. Notion 风格折叠列表（标准 Markdown 缩进列表 + 本地记忆折叠态）

const FOLDED_LIST_STORAGE_KEY = 'obsidianNotes.foldedListItems.v1'
const foldableListPluginKey = new PluginKey('foldableList')

function readAllFoldedListMap() {
  try {
    const raw = window.localStorage?.getItem(FOLDED_LIST_STORAGE_KEY)
    if (!raw) return {}
    const parsed = JSON.parse(raw)
    return parsed && typeof parsed === 'object' ? parsed : {}
  } catch {
    return {}
  }
}

function readFoldedSetForNote(noteKey) {
  if (!noteKey) return new Set()
  const map = readAllFoldedListMap()
  const list = map[noteKey]
  return new Set(Array.isArray(list) ? list : [])
}

function writeFoldedSetForNote(noteKey, foldedSet) {
  if (!noteKey) return
  try {
    const map = readAllFoldedListMap()
    const items = Array.from(foldedSet).slice(0, 200)
    if (items.length > 0) {
      map[noteKey] = items
    } else {
      delete map[noteKey]
    }
    window.localStorage?.setItem(FOLDED_LIST_STORAGE_KEY, JSON.stringify(map))
  } catch {}
}

function buildFoldableListDecorations(doc, foldedSet, collapsingSet, expandingSet) {
  const decorations = []
  const seenCounts = new Map()

  doc.descendants((node, pos) => {
    if (node.type.name !== 'listItem' || node.childCount <= 1) return

    const rawTitle = (node.firstChild?.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 120)
    const occ = seenCounts.get(rawTitle) || 0
    seenCounts.set(rawTitle, occ + 1)
    const itemKey = `${rawTitle}::${occ}`
    const isFolded = foldedSet.has(itemKey)
    const isCollapsing = !isFolded && collapsingSet?.has(itemKey)
    const isExpanding = !isFolded && !isCollapsing && expandingSet?.has(itemKey)

    const classes = ['has-foldable-children']
    if (isFolded) classes.push('is-folded')
    else if (isCollapsing) classes.push('is-collapsing')
    else if (isExpanding) classes.push('is-expanding')

    decorations.push(
      Decoration.node(pos, pos + node.nodeSize, {
        class: classes.join(' '),
      })
    )

    decorations.push(
      Decoration.widget(
        pos + 1,
        (view) => {
          const btn = document.createElement('button')
          btn.type = 'button'
          btn.className = 'list-fold-btn'
          btn.contentEditable = 'false'
          btn.setAttribute('aria-label', isFolded ? tEditor('展开列表', 'Expand list') : tEditor('折叠列表', 'Collapse list'))
          btn.innerHTML = `<svg width="9" height="9" viewBox="0 0 10 10" fill="none"><path d="M1.8 3.1C1.45 2.65 1.77 2 2.34 2H7.66C8.23 2 8.55 2.65 8.2 3.1L5.54 7.35C5.27 7.72 4.73 7.72 4.46 7.35L1.8 3.1Z" fill="currentColor"/></svg>`
          btn.addEventListener('mousedown', (e) => {
            e.preventDefault()
            e.stopPropagation()
            const li = btn.closest('li.has-foldable-children')
            const getFoldableChildren = (listItemEl) => {
              if (!listItemEl) return []
              const firstP = Array.from(listItemEl.children).find((el) => el.tagName === 'P')
              return Array.from(listItemEl.children).filter(
                (el) => !el.classList.contains('list-fold-btn') && el !== firstP
              )
            }
            const dispatchListMeta = (payload) => {
              const tr = view.state.tr
              tr.setMeta(foldableListPluginKey, payload)
              tr.setMeta('listFoldOnly', true)
              tr.setMeta('preserveScroll', true)
              view.dispatch(tr)
            }

            if (!li) {
              dispatchListMeta({ type: 'toggle', key: itemKey })
              return
            }

            const pluginState = foldableListPluginKey.getState(view.state)
            const currentlyFolded = Boolean(pluginState?.foldedSet?.has(itemKey) || pluginState?.collapsingSet?.has(itemKey))

            if (!currentlyFolded) {
              // 1. 先由 ProseMirror 合法下发 is-collapsing（三角立刻旋转、子项 overflow: hidden，绝不触发 DOMObserver）
              dispatchListMeta({ type: 'startCollapse', key: itemKey })
              const childrenToHide = getFoldableChildren(li)
              animateElementsFold(li, childrenToHide, () => {
                dispatchListMeta({ type: 'finishCollapse', key: itemKey })
              })
            } else {
              cancelFoldAnimationFor(li)
              // 1. 立刻展开并合法挂上 is-expanding
              dispatchListMeta({ type: 'startExpand', key: itemKey })
              const childrenToShow = getFoldableChildren(li)
              animateElementsUnfold(li, childrenToShow, () => {
                dispatchListMeta({ type: 'clearAnim', key: itemKey })
              })
            }
          })
          return btn
        },
        {
          side: -1,
          ignoreSelection: true,
          key: `list-fold-${itemKey}`,
        }
      )
    )
  })

  return DecorationSet.create(doc, decorations)
}

export function setFoldableListNoteKey(editor, noteKey, initialKeys = null) {
  if (!editor || editor.isDestroyed) return
  const tr = editor.state.tr
  tr.setMeta(foldableListPluginKey, {
    type: 'loadNote',
    noteKey: String(noteKey || ''),
    initialKeys: Array.isArray(initialKeys) ? initialKeys : null,
  })
  tr.setMeta('listFoldOnly', true)
  tr.setMeta('preserveScroll', true)
  editor.view.dispatch(tr)
}

export function getFoldedListKeys(editor) {
  if (!editor || editor.isDestroyed) return []
  const pluginState = foldableListPluginKey.getState(editor.state)
  if (!pluginState || !pluginState.foldedSet) return []
  return Array.from(pluginState.foldedSet).slice(0, 200)
}

export function unfoldListItemsContainingPos(editor, targetPos) {
  if (!editor || editor.isDestroyed) return false
  const { state } = editor
  const pluginState = foldableListPluginKey.getState(state)
  if (!pluginState || !pluginState.foldedSet || pluginState.foldedSet.size === 0) return false

  const seenCounts = new Map()
  const keysToUnfold = []
  state.doc.descendants((node, pos) => {
    if (node.type.name !== 'listItem' || node.childCount <= 1) return
    const rawTitle = (node.firstChild?.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 120)
    const occ = seenCounts.get(rawTitle) || 0
    seenCounts.set(rawTitle, occ + 1)
    const itemKey = `${rawTitle}::${occ}`
    if (pluginState.foldedSet.has(itemKey) && targetPos >= pos && targetPos <= pos + node.nodeSize) {
      keysToUnfold.push(itemKey)
    }
  })

  if (keysToUnfold.length === 0) return false
  const tr = state.tr
  tr.setMeta(foldableListPluginKey, { type: 'unfoldKeys', keys: keysToUnfold })
  tr.setMeta('listFoldOnly', true)
  tr.setMeta('preserveScroll', true)
  editor.view.dispatch(tr)
  return true
}

export const FoldableList = Extension.create({
  name: 'foldableList',

  addProseMirrorPlugins() {
    return [
      new Plugin({
        key: foldableListPluginKey,
        state: {
          init(_config, state) {
            const noteKey = ''
            const foldedSet = new Set()
            const collapsingSet = new Set()
            const expandingSet = new Set()
            return {
              noteKey,
              foldedSet,
              collapsingSet,
              expandingSet,
              decorations: buildFoldableListDecorations(state.doc, foldedSet, collapsingSet, expandingSet),
            }
          },
          apply(tr, pluginState, _oldState, newState) {
            const meta = tr.getMeta(foldableListPluginKey)
            let { noteKey, foldedSet, collapsingSet, expandingSet } = pluginState
            let changed = tr.docChanged

            if (meta?.type === 'loadNote') {
              noteKey = meta.noteKey || ''
              if (Array.isArray(meta.initialKeys)) {
                foldedSet = new Set(meta.initialKeys.filter((k) => typeof k === 'string' && k.length > 0))
              } else {
                foldedSet = readFoldedSetForNote(noteKey)
              }
              collapsingSet = new Set()
              expandingSet = new Set()
              changed = true
            } else if (meta?.type === 'toggle' && meta.key) {
              const next = new Set(foldedSet)
              if (next.has(meta.key)) next.delete(meta.key)
              else next.add(meta.key)
              foldedSet = next
              collapsingSet = new Set(collapsingSet)
              collapsingSet.delete(meta.key)
              expandingSet = new Set(expandingSet)
              expandingSet.delete(meta.key)
              writeFoldedSetForNote(noteKey, foldedSet)
              changed = true
            } else if (meta?.type === 'startCollapse' && meta.key) {
              collapsingSet = new Set(collapsingSet)
              collapsingSet.add(meta.key)
              expandingSet = new Set(expandingSet)
              expandingSet.delete(meta.key)
              changed = true
            } else if (meta?.type === 'finishCollapse' && meta.key) {
              const next = new Set(foldedSet)
              next.add(meta.key)
              foldedSet = next
              collapsingSet = new Set(collapsingSet)
              collapsingSet.delete(meta.key)
              expandingSet = new Set(expandingSet)
              expandingSet.delete(meta.key)
              writeFoldedSetForNote(noteKey, foldedSet)
              changed = true
            } else if (meta?.type === 'startExpand' && meta.key) {
              const next = new Set(foldedSet)
              next.delete(meta.key)
              foldedSet = next
              collapsingSet = new Set(collapsingSet)
              collapsingSet.delete(meta.key)
              expandingSet = new Set(expandingSet)
              expandingSet.add(meta.key)
              writeFoldedSetForNote(noteKey, foldedSet)
              changed = true
            } else if (meta?.type === 'clearAnim' && meta.key) {
              if (collapsingSet.has(meta.key) || expandingSet.has(meta.key)) {
                collapsingSet = new Set(collapsingSet)
                collapsingSet.delete(meta.key)
                expandingSet = new Set(expandingSet)
                expandingSet.delete(meta.key)
                changed = true
              }
            } else if (meta?.type === 'unfoldKeys' && Array.isArray(meta.keys) && meta.keys.length > 0) {
              const next = new Set(foldedSet)
              let removed = false
              for (const k of meta.keys) {
                if (next.delete(k)) removed = true
              }
              if (removed) {
                foldedSet = next
                writeFoldedSetForNote(noteKey, foldedSet)
                changed = true
              }
            }

            if (!changed) return pluginState
            return {
              noteKey,
              foldedSet,
              collapsingSet,
              expandingSet,
              decorations: buildFoldableListDecorations(newState.doc, foldedSet, collapsingSet, expandingSet),
            }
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

// MARK: - 11. 多状态圆形任务复选框（Obsidian 标准语法：[ ] / [/] / [!] / [x] / [-]）
// - 普通左键单击：直接完成 ⇄ 待办（保留 ✅ YYYY-MM-DD 自动记录）
// - 按住 ⌥ (Option) + 左键单击：静默循环切换 待办 → 进行中(蓝) → 紧急重要(红) → 已取消(灰) → 待办

const VALID_TASK_STATUSES = new Set(['todo', 'in_progress', 'urgent', 'done', 'cancelled'])
const TASK_ALT_CYCLE = ['todo', 'in_progress', 'urgent', 'cancelled']

const TASK_STATUS_META = {
  todo: {
    zh: '待办',
    en: 'Todo',
    svg: `<svg viewBox="0 0 20 20" fill="none" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="var(--task-bg)" stroke="currentColor" stroke-width="1.85"/></svg>`,
  },
  in_progress: {
    zh: '进行中',
    en: 'In Progress',
    svg: `<svg viewBox="0 0 20 20" fill="none" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="var(--task-bg)" stroke="currentColor" stroke-width="1.85"/><path d="M10 10V4.8A5.2 5.2 0 1 1 4.8 10Z" fill="currentColor"/></svg>`,
  },
  urgent: {
    zh: '紧急重要',
    en: 'Urgent',
    svg: `<svg viewBox="0 0 20 20" fill="none" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="var(--task-bg)" stroke="currentColor" stroke-width="1.85"/><path d="M10 6V10.6" stroke="currentColor" stroke-width="2.1" stroke-linecap="round"/><circle cx="10" cy="13.8" r="1.15" fill="currentColor"/></svg>`,
  },
  done: {
    zh: '已完成',
    en: 'Done',
    svg: `<svg viewBox="0 0 20 20" fill="none" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="var(--task-bg)" stroke="currentColor" stroke-width="1.85"/><path d="M6.4 10.3L8.8 12.7L13.8 7.5" stroke="currentColor" stroke-width="2.05" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
  },
  cancelled: {
    zh: '已取消',
    en: 'Cancelled',
    svg: `<svg viewBox="0 0 20 20" fill="none" aria-hidden="true"><circle cx="10" cy="10" r="8" fill="var(--task-bg)" stroke="currentColor" stroke-width="1.85"/><path d="M6.5 10H13.5" stroke="currentColor" stroke-width="2.0" stroke-linecap="round"/></svg>`,
  },
}

function normalizeTaskStatus(attrs) {
  const raw = attrs?.status
  if (raw && VALID_TASK_STATUSES.has(raw)) {
    return raw
  }
  return attrs?.checked ? 'done' : 'todo'
}

function buildTaskStatusTooltip(status) {
  const meta = TASK_STATUS_META[status] || TASK_STATUS_META.todo
  const label = isZhLocale() ? meta.zh : meta.en
  if (status === 'done') {
    return tEditor(
      `当前：${label} · 点击恢复待办 · ⌥+点击切换状态`,
      `Status: ${label} · Click to reopen · ⌥+Click to cycle status`
    )
  }
  return tEditor(
    `当前：${label} · 点击完成 · ⌥+点击切换状态`,
    `Status: ${label} · Click to complete · ⌥+Click to cycle status`
  )
}

export function refreshTaskStatusLocaleLabels() {
  document.querySelectorAll('.task-status-btn[data-status]').forEach((btn) => {
    const status = btn.getAttribute('data-status') || 'todo'
    const tip = buildTaskStatusTooltip(status)
    btn.title = tip
    btn.setAttribute('aria-label', tip)
  })
}

const taskInputRegex = /^\s*(\[([ xX\/!-])?\])\s$/

export const ObsidianTaskItem = TaskItem.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      status: {
        default: 'todo',
        keepOnSplit: false,
        parseHTML: (element) => {
          const raw = element.getAttribute('data-status')
          if (raw && VALID_TASK_STATUSES.has(raw)) return raw
          const dataChecked = element.getAttribute('data-checked')
          return dataChecked === '' || dataChecked === 'true' ? 'done' : 'todo'
        },
        renderHTML: (attributes) => ({
          'data-status': normalizeTaskStatus(attributes),
        }),
      },
    }
  },

  renderHTML({ node, HTMLAttributes }) {
    const status = normalizeTaskStatus(node.attrs)
    const checked = status === 'done'
    return [
      'li',
      mergeAttributes(this.options.HTMLAttributes, HTMLAttributes, {
        'data-type': this.name,
        'data-checked': checked ? 'true' : 'false',
        'data-status': status,
      }),
      [
        'label',
        [
          'button',
          {
            type: 'button',
            class: 'task-status-btn',
            'data-status': status,
          },
        ],
      ],
      ['div', 0],
    ]
  },

  addInputRules() {
    return [
      wrappingInputRule({
        find: taskInputRegex,
        type: this.type,
        getAttributes: (match) => {
          const flag = (match[2] || ' ').toLowerCase()
          const map = {
            ' ': 'todo',
            x: 'done',
            '/': 'in_progress',
            '!': 'urgent',
            '-': 'cancelled',
          }
          const status = map[flag] || 'todo'
          return {
            checked: status === 'done',
            status,
          }
        },
      }),
    ]
  },

  addNodeView() {
    return ({ node, HTMLAttributes, getPos, editor }) => {
      const listItem = document.createElement('li')
      const checkboxWrapper = document.createElement('label')
      const statusBtn = document.createElement('button')
      const content = document.createElement('div')

      checkboxWrapper.contentEditable = 'false'
      statusBtn.type = 'button'
      statusBtn.className = 'task-status-btn'
      statusBtn.setAttribute('role', 'checkbox')

      let currentNode = node
      let popTimer = null

      const syncVisual = (targetNode, animate = false) => {
        const status = normalizeTaskStatus(targetNode.attrs)
        const checked = status === 'done'
        const meta = TASK_STATUS_META[status] || TASK_STATUS_META.todo
        const tip = buildTaskStatusTooltip(status)

        listItem.dataset.type = this.name
        listItem.dataset.checked = checked ? 'true' : 'false'
        listItem.dataset.status = status

        statusBtn.dataset.status = status
        statusBtn.setAttribute('aria-checked', checked ? 'true' : 'false')
        statusBtn.title = tip
        statusBtn.setAttribute('aria-label', tip)
        if (statusBtn.dataset.renderedStatus !== status) {
          statusBtn.dataset.renderedStatus = status
          statusBtn.innerHTML = meta.svg
          if (animate) {
            statusBtn.classList.remove('is-popping')
            void statusBtn.offsetWidth
            statusBtn.classList.add('is-popping')
            clearTimeout(popTimer)
            popTimer = setTimeout(() => statusBtn.classList.remove('is-popping'), 240)
          }
        }
      }

      statusBtn.addEventListener('mousedown', (event) => {
        event.preventDefault()
      })

      statusBtn.addEventListener('click', (event) => {
        event.preventDefault()
        event.stopPropagation()
        if (!editor.isEditable || typeof getPos !== 'function') return

        const pos = getPos()
        if (typeof pos !== 'number') return
        const liveNode = editor.state.doc.nodeAt(pos)
        if (!liveNode || liveNode.type.name !== this.name) return

        const currentStatus = normalizeTaskStatus(liveNode.attrs)
        let nextStatus = 'done'

        if (event.altKey) {
          // ⌥ + 左键单击：静默循环切换 待办 → 进行中(蓝) → 紧急重要(红) → 已取消(灰) → 待办
          // 若当前为已完成，直接切入「进行中」
          if (currentStatus === 'done') {
            nextStatus = 'in_progress'
          } else {
            const idx = TASK_ALT_CYCLE.indexOf(currentStatus)
            nextStatus = TASK_ALT_CYCLE[(idx + 1) % TASK_ALT_CYCLE.length]
          }
        } else {
          // 默认普通左键单击：直接完成 ⇄ 恢复待办
          nextStatus = currentStatus === 'done' ? 'todo' : 'done'
        }

        const nextChecked = nextStatus === 'done'
        const tr = editor.state.tr
        tr.setNodeAttribute(pos, 'status', nextStatus)
        if (Boolean(liveNode.attrs.checked) !== nextChecked) {
          tr.setNodeAttribute(pos, 'checked', nextChecked)
        }
        tr.setMeta('preserveScroll', true)
        editor.view.dispatch(tr)
      })

      Object.entries(this.options.HTMLAttributes).forEach(([key, value]) => {
        listItem.setAttribute(key, value)
      })
      Object.entries(HTMLAttributes).forEach(([key, value]) => {
        listItem.setAttribute(key, value)
      })

      syncVisual(node, false)
      checkboxWrapper.append(statusBtn)
      listItem.append(checkboxWrapper, content)

      return {
        dom: listItem,
        contentDOM: content,
        update: (updatedNode) => {
          if (updatedNode.type !== this.type) return false
          const prevStatus = normalizeTaskStatus(currentNode.attrs)
          const nextStatus = normalizeTaskStatus(updatedNode.attrs)
          currentNode = updatedNode
          syncVisual(updatedNode, prevStatus !== nextStatus)
          return true
        },
        destroy: () => {
          clearTimeout(popTimer)
        },
      }
    }
  },
})
