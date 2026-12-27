# ObsidianNotes — 项目开发指南（Agent 自动上下文）

> 本文件位于项目根目录，Antigravity 打开本项目时会自动加载。所有修改请优先遵守以下架构约定与避坑铁律。

## 1. 项目概览
- **定位**：轻量原生 macOS 悬浮笔记与待办应用（Swift/AppKit/SwiftUI + 离线 TipTap/ProseMirror 富文本编辑器），直接双向读写本地 Obsidian `.md` 文件。
- **目标平台**：macOS 14.0 (Sonoma)+，Universal（Apple Silicon `arm64` + Intel `x86_64`），`LSUIElement = true`（仅菜单栏常驻，不占 Dock）。
- **当前版本**：`v0.6.8`（Bundle ID：`com.local.ObsidianNotes`，**切勿修改 Bundle ID**，否则老用户 `UserDefaults` 配置会丢失）。
- **界面语言**：简体中文 / English 双语实时切换（跟随系统，也可在 `⌘K` 命令面板或菜单栏右键免重启切换），核心实现见 `Sources/ObsidianNotes/L10n.swift`。

## 2. 目录与模块职责

### Swift 原生层（`Sources/ObsidianNotes/`）
- `AppDelegate.swift`：单实例防重保护、菜单栏图标与右键菜单、全局快捷键显隐（按一下弹出置顶，再按一下淡出隐藏）、多窗口拆分、`--snapshot` / `--onboarding` / `--lang` / `--preview-file` 调试入口。
- `NoteWindow.swift`：`.borderless` + `.resizable` 26pt 超椭圆大圆角浮窗、顶层窗口快捷键（`performKeyEquivalent`）、点红点/`⌘W` 仅隐藏不退出。
- `NoteView.swift`：主界面、`WindowDragArea` 原生顶栏拖拽、`⌘K` 命令面板、`⌘P` 浏览笔记（已置顶 / 已固定 / 所选文件夹全部 `.md`）、顶部标题触发的极简任务统计日历、底部无白底磨砂格式工具栏。
- `OnboardingView.swift`：首次启动 3 步引导页（欢迎 → 选择默认目录/固定笔记/附件子目录名 → 快捷键/字号/速查），在 `⌘K` 与菜单栏右键可随时重开。
- `WebEditorView.swift`：`WKWebView` 桥接、`obsidian-asset://` 本地图加载协议、拦截 `.md` 与图片拖入、`lastLoadedContent` 持久化与挂载/销毁重置 `isReady` 防白屏。
- `NoteSession.swift`：单窗口会话、图片粘贴/拖入归档至自定义附件子目录、Quick Look（`/usr/bin/qlmanage -p`）、智能读取 `~/Library/Application Support/obsidian/obsidian.json` 精准跳转 Obsidian Vault。
- `FileSyncManager.swift`：无损保留 YAML Frontmatter、`DispatchSource` 监听外部/iCloud 原子保存热重载。
- `CalendarTaskStats.swift`：扫描固定笔记与默认目录 `.md` 的完成（`✅ YYYY-MM-DD`）、新增、未完成到期（`📅/⏳`）；`LocalTaskActivityLog` 就地更新打字草稿并按磁盘真实任务去重清理。
- `LinkMetadataService.swift`：原生 `URLSession` 异步抓取网页标题、站点名、摘要、favicon（转 Base64）与封面图，缓存至 `~/Library/Caches/ObsidianNotes/link-metadata-v1.json`。
- `PinnedNotesStore.swift`：固定笔记列表、默认目录、附件目录名、字号（100%/120%/150%）、外观、语言、快捷键、引导状态持久化与文件夹递归扫描。
- `HotkeyManager.swift`：Carbon `RegisterEventHotKey` 全局热键（无需辅助功能权限）。
- `Models.swift` / `L10n.swift`：数据模型与双语辅助函数 `L10n.t(zh, en)`。

### 前端富文本编辑器（`editor/` → 打包到 `Sources/ObsidianNotes/Resources/editor.html`）
- `editor/src/markdown.js`：`markdown-it` + 自定义 TaskList 解析 + ProseMirror-to-Markdown 无损序列化；支持图片宽度 `![|宽度](路径)` / `![[图片|宽度]]`；标准 Markdown 扩展链接 `[标题](url "mention")` 与 `[标题](url "bookmark")`。
- `editor/src/extensions.js`：
  - `EmojiSoftener`：视觉替换 `✅` 为极简圆角方框白对勾 SVG，勾选自动增删 ` ✅ YYYY-MM-DD`；
  - `FoldableHeading`：H1–H3 左侧悬停折叠三角（展开态与折叠态平时均默认隐藏，悬停标题行浮现）；
  - `createRaycastImage`：图片居中、拖拽缩放手柄、双击 Quick Look；
  - `createRaycastCodeBlock`：lowlight 语法高亮 + 语言选择 + 一键复制；
  - `createLinkMention` / `createLinkBookmark`：Notion 风格精简行内提及与左侧封面图大书签卡片。
- `editor/src/main.js`：编辑器初始化、光标边缘跟随滚动（仅限键盘输入后 `260ms` 内触发，防鼠标切链接时跳底）、链接左键单击打开（`Option+Click` 可编辑）、悬停/粘贴网址模式切换浮条（网址/提及/书签/重命名/复制）。
- `editor/src/style.css`：全局统一 `PingFang SC` 字体、高透玻璃配色、任务项排版、双层隐藏滚动条。
- `editor/build.mjs`：esbuild 打包生成单文件 `Sources/ObsidianNotes/Resources/editor.html`。

## 3. 避坑铁律（修改代码前必读）
1. **禁止在 SwiftUI 视图中使用 `@State` 宏**：本机使用 CommandLineTools（无 `SwiftUIMacros` 插件），统一使用 `@StateObject` + `LocalState<T>` 容器，保持零依赖极速编译。
2. **Swift 6 并发安全**：在 `deinit` 访问非隔离资源（如 `NSEvent` monitor）需显式标记 `nonisolated(unsafe)`。
3. **Apple Intelligence 写作工具**：`WKWebViewConfiguration.writingToolsBehavior` 必须保持 `if #available(macOS 15.2, *) { config.writingToolsBehavior = .limited }`，切勿改为 `.complete`（会与 ProseMirror 冲突导致左侧蓝标消失）。
4. **ProseMirror / TipTap 快捷键安全**：`addKeyboardShortcuts()` 中取选区必须是 `const { state } = this.editor; const { selection } = state`（`this.editor.selection` 不存在，误写会抛异常炸掉回车换行）。
5. **WebKit 原子节点与光标**：行内提及 `.notion-link-mention` 外层使用 `display: inline` 且限宽省略，避免在任务项内掉行错位或光标偏移；`gapcursor` 保持关闭（`gapcursor: false`），文档末尾为书签卡片时自动补空段避免出现横线光标。
6. **开源隐私红线**：严禁在源码、默认路径或注释中写死任何个人绝对路径或私有 Vault 路径。
7. **本机私人历史上下文**：若本机存在 `.local-context/conversation-context.md`（已加入 `.gitignore`），在需要追溯详细需求背景与历史交互决策时可优先阅读它。

## 4. 构建、视觉自检与发版命令

```bash
# 1. 日常快速编译并自动同步到 /Applications/ObsidianNotes.app
pkill -9 -x ObsidianNotes || true
./scripts/build_app.sh

# 2. 编译 Apple Silicon + Intel 双架构 Universal 包
./scripts/build_app.sh --universal

# 3. 离线自拍视觉验收（生成 1_main / 2_heading / 3_commands / 4_notes / 5_calendar）
/Applications/ObsidianNotes.app/Contents/MacOS/ObsidianNotes --snapshot /tmp/obnotes_snap
# 测试引导页或英文界面：追加 --onboarding 或 --lang en

# 4. 制作拖拽安装 DMG 镜像
./scripts/make_dmg.sh ./ObsidianNotes.app <版本号> ./Release/ObsidianNotes-v<版本号>-macOS-Universal.dmg
```

> 若修改了 `editor/src/*`，需先确保已执行 `cd editor && npm install`，再运行 `./scripts/build_app.sh` 自动重新打包 `editor.html`。
