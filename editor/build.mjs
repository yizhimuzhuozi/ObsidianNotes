import * as esbuild from 'esbuild'
import fs from 'node:fs'
import path from 'node:path'

const outDir = path.resolve('../Sources/ObsidianNotes/Resources')
fs.mkdirSync(outDir, { recursive: true })

const result = await esbuild.build({
  entryPoints: ['src/main.js'],
  bundle: true,
  minify: true,
  format: 'iife',
  target: ['safari17'],
  write: false,
  outdir: 'dist',
  loader: { '.css': 'css' },
})

let jsCode = ''
let cssCode = ''
for (const file of result.outputFiles) {
  if (file.path.endsWith('.js')) jsCode = file.text
  if (file.path.endsWith('.css')) cssCode = file.text
}

const html = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <style>${cssCode}</style>
</head>
<body>
  <div id="scroll-viewport">
    <div id="note-header-row" class="foldable-heading-row level-1 hidden">
      <button id="note-header-fold-btn" type="button" class="heading-fold-btn" title="折叠 / 展开全部内容">
        <svg width="11" height="11" viewBox="0 0 12 12" fill="currentColor"><path d="M2 3.2L10 3.2L6 9.2Z"/></svg>
      </button>
      <div id="note-header-title" contenteditable="plaintext-only" spellcheck="false" role="textbox" aria-label="笔记标题"></div>
      <div id="note-header-error" class="note-header-error hidden"></div>
    </div>
    <div id="editor-root"></div>
  </div>
  <script>${jsCode}</script>
</body>
</html>
`

fs.writeFileSync(path.join(outDir, 'editor.html'), html, 'utf8')
console.log(`Built editor.html (${(html.length / 1024).toFixed(1)} KB) -> ${outDir}`)
