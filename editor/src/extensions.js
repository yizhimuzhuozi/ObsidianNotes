import { Extension, InputRule, Node } from '@tiptap/core'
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

    function buildDecorations(doc) {
      const decos = []
      doc.descendants((node, pos) => {
        if (!node.isText || !node.text) return
        const regex = /✅/g
        let match
        while ((match = regex.exec(node.text)) !== null) {
          const from = pos + match.index
          const to = from + match[0].length
          decos.push(
            Decoration.inline(from, to, {
              class: 'obsidian-done-emoji',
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
            return tr.docChanged ? buildDecorations(tr.doc) : old
          },
        },
        props: {
          decorations(state) {
            return this.getState(state)
          },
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
              // 勾选完成：若尚未包含完成日期，自动在段落末尾追加 ` ✅ YYYY-MM-DD`
              if (!doneRegex.test(paraText) && paraText.trim().length > 0) {
                const suffix = ` ✅ ${formatTodayISO()}`
                tr.insertText(suffix, paraContentEnd)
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

        dom.addEventListener('mouseenter', () => {
          if (typeof onHoverNode === 'function') {
            const pos = typeof getPos === 'function' ? getPos() : null
            onHoverNode({
              mode: 'mention',
              url: currentNode.attrs.url,
              title: currentNode.attrs.title,
              pos,
              element: dom,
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

        card.addEventListener('mouseenter', () => {
          if (typeof onHoverNode === 'function') {
            const pos = typeof getPos === 'function' ? getPos() : null
            onHoverNode({
              mode: 'bookmark',
              url: currentNode.attrs.url,
              title: currentNode.attrs.title,
              pos,
              element: card,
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

        const iconEl = document.createElement('span')
        iconEl.className = 'obsidian-wiki-icon'
        iconEl.innerHTML = WIKI_LINK_ICON_SVG

        const labelEl = document.createElement('span')
        labelEl.className = 'obsidian-wiki-label'

        dom.appendChild(iconEl)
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
          if (e.button !== 0 || e.altKey) return
          e.preventDefault()
          e.stopPropagation()
          if (currentNode.attrs.target && typeof onOpenWikiLink === 'function') {
            onOpenWikiLink(currentNode.attrs.target, currentNode.attrs.alias || '', false)
          }
        })

        dom.addEventListener('mouseenter', () => {
          if (typeof onHoverNode === 'function') {
            const pos = typeof getPos === 'function' ? getPos() : null
            onHoverNode({
              mode: 'wikilink',
              target: currentNode.attrs.target || '',
              alias: currentNode.attrs.alias || '',
              pos,
              element: dom,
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
