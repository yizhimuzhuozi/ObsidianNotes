import { Extension, InputRule, Mark, Node } from '@tiptap/core'
import Heading from '@tiptap/extension-heading'
import Image from '@tiptap/extension-image'
import CodeBlockLowlight from '@tiptap/extension-code-block-lowlight'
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

    function findDoneDateRanges(doc) {
      const ranges = []
      doc.descendants((node, pos) => {
        if (!node.isText || !node.text) return
        const regex = /(\s*)✅\s*(\d{4}-\d{2}-\d{2})/g
        let match
        while ((match = regex.exec(node.text)) !== null) {
          ranges.push({
            from: pos + match.index,
            to: pos + match.index + match[0].length,
            dateStr: match[2],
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

    function buildDecorations(doc) {
      const decos = []
      doc.descendants((node, pos) => {
        if (!node.isText || !node.text) return
        const regex = /(\s*)✅(?:\s*(\d{4}-\d{2}-\d{2}))?/g
        let match
        while ((match = regex.exec(node.text)) !== null) {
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
            return tr.docChanged ? buildDecorations(tr.doc) : old
          },
        },
        props: {
          decorations(state) {
            return this.getState(state)
          },
          handleKeyDown(view, event) {
            if (event.metaKey || event.ctrlKey || event.altKey) return false
            if (event.key !== 'Backspace' && event.key !== 'Delete') return false
            const { selection, doc } = view.state
            if (!selection.empty) return false

            const pos = selection.from
            const ranges = findDoneDateRanges(doc)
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
          const ranges = findDoneDateRanges(doc)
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
 * 2. Raycast 同款可拖拽缩放 + 双击快速查看图片节点
 */
export function createRaycastImage(onQuickLook) {
  return Image.extend({
    addAttributes() {
      return {
        ...this.parent?.(),
        width: {
          default: null,
          parseHTML: (el) => el.getAttribute('data-width') || el.style.width || null,
          renderHTML: (attrs) => (attrs.width ? { 'data-width': attrs.width } : {}),
        },
      }
    },

    addNodeView() {
      return ({ node, getPos, editor }) => {
        const wrapper = document.createElement('figure')
        wrapper.className = 'raycast-image-wrapper'
        wrapper.contentEditable = 'false'

        const hint = document.createElement('div')
        hint.className = 'raycast-image-hint'
        hint.textContent = tEditor('双击以快速查看', 'Double-click for Quick Look')

        const box = document.createElement('div')
        box.className = 'raycast-image-box'
        if (node.attrs.width) {
          box.style.width = node.attrs.width
        }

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
        wrapper.appendChild(hint)
        wrapper.appendChild(box)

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

        let currentNode = node

        // 左右手柄平滑拖拽调整宽度
        function setupDrag(handle, direction) {
          handle.addEventListener('mousedown', (e) => {
            e.preventDefault()
            e.stopPropagation()
            const startX = e.clientX
            const startWidth = box.getBoundingClientRect().width
            const maxWidth = wrapper.getBoundingClientRect().width || 380
            wrapper.classList.add('is-resizing')

            const onMouseMove = (moveEvent) => {
              const delta = (moveEvent.clientX - startX) * direction * 2
              const nextWidth = Math.max(110, Math.min(maxWidth, startWidth + delta))
              box.style.width = `${Math.round(nextWidth)}px`
            }

            const onMouseUp = () => {
              document.removeEventListener('mousemove', onMouseMove)
              document.removeEventListener('mouseup', onMouseUp)
              wrapper.classList.remove('is-resizing')
              const finalWidth = box.style.width
              const pos = typeof getPos === 'function' ? getPos() : null
              if (typeof pos === 'number' && finalWidth) {
                editor.view.dispatch(
                  editor.view.state.tr.setNodeMarkup(pos, undefined, {
                    ...currentNode.attrs,
                    width: finalWidth,
                  })
                )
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
            if (updatedNode.attrs.width) {
              box.style.width = updatedNode.attrs.width
            } else {
              box.style.removeProperty('width')
            }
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
 * 4. 可折叠 H1 / H2 / H3 标题扩展：
 *    - 标题左侧显示小三角（展开 ▾ / 收起圆角方底 ▸）
 *    - 单击隐藏该标题下方直到下一个同级/更高级标题之间的全部内容，不污染原 .md 文件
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
          if (typeof pos === 'number') {
            const nextFolded = !currentNode.attrs.folded
            const tr = editor.view.state.tr.setNodeMarkup(pos, undefined, {
              ...currentNode.attrs,
              folded: nextFolded,
            })
            tr.setMeta('headingFoldOnly', true)
            editor.view.dispatch(tr)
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
    function buildFoldDecorations(doc) {
      const decos = []
      let hiddenUntilLevel = null

      doc.forEach((child, offset) => {
        if (child.type.name === 'heading') {
          const lvl = child.attrs.level || 1
          if (hiddenUntilLevel !== null && lvl <= hiddenUntilLevel) {
            hiddenUntilLevel = null
          }
          if (hiddenUntilLevel !== null) {
            decos.push(
              Decoration.node(offset, offset + child.nodeSize, {
                class: 'folded-block-hidden',
              })
            )
          } else if (child.attrs.folded && lvl <= 3) {
            hiddenUntilLevel = lvl
          }
        } else if (hiddenUntilLevel !== null) {
          decos.push(
            Decoration.node(offset, offset + child.nodeSize, {
              class: 'folded-block-hidden',
            })
          )
        }
      })

      return DecorationSet.create(doc, decos)
    }

      return [
        new Plugin({
          key: headingFoldKey,
          state: {
            init(_, { doc }) {
              return buildFoldDecorations(doc)
            },
            apply(tr, old) {
              return tr.docChanged || tr.getMeta('headingFoldOnly')
                ? buildFoldDecorations(tr.doc)
                : old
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
          const title = (!isUrlLikeTitle(currentNode.attrs.title, url) ? currentNode.attrs.title : '')
            || cached?.title
            || extractDomainName(url)
            || url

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
          const title = (!isUrlLikeTitle(currentNode.attrs.title, url) ? currentNode.attrs.title : '')
            || cached?.title
            || extractDomainName(url)
            || url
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
        // 递归扫描 li 内部的嵌套子列表
        const subLists = el.querySelectorAll(':scope > ul, :scope > ol, :scope > div > ul, :scope > div > ol')
        for (let j = 0; j < subLists.length; j++) {
          walk(subLists[j])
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
  if (
    dom.classList.contains('raycast-image-wrapper') ||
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

  // 情况 2：源是顶层块（或折叠标题整组）
  if (targetIsListItem) {
    return insertTopLevelNodesNearListItem(view, tr, sourceNodes, deleteFrom, deleteTo, targetPos, targetNode, placement)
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

            const leftOffset = isFoldableHeading ? 24 : 21
            const rawLeft = rect.left - vpRect.left - leftOffset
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

              // 如果鼠标刚好在当前块范围内，给予更优先权重（嵌套子项同样精确）
              const insideBonus = clientY >= c.rect.top && clientY <= c.rect.bottom ? 0.45 : 1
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

            dragState.target = best
            const vpRect = scrollViewport.getBoundingClientRect()
            const lineY =
              (best.placement === 'before' ? best.rect.top - 2 : best.rect.bottom + 2) -
              vpRect.top +
              scrollViewport.scrollTop
            const lineLeft = Math.max(20, best.rect.left - vpRect.left)
            const lineWidth = Math.max(60, Math.min(vpRect.width - lineLeft - 20, best.rect.width))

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
