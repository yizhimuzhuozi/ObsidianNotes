<p align="right"><b>简体中文</b> · <a href="./README_EN.md">English</a></p>

<div align="center">

<img src="assets/icon.png" alt="Obsidian Notes" width="76" />

<h1>Obsidian Notes</h1>

<p><b>给 Mac 用的本地悬浮笔记本与待办工具，直接读写你的 Obsidian <code>.md</code> 文件。</b></p>

<p><img src="https://img.shields.io/badge/macOS-14%2B-18181B?style=flat&logo=apple&logoColor=white" alt="macOS 14+" /> <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-3F3F46?style=flat" alt="Apple Silicon & Intel" /> <img src="https://img.shields.io/badge/Version-v0.8.5-6E56CF?style=flat" alt="v0.8.5" /> <img src="https://img.shields.io/badge/License-MIT-52525B?style=flat" alt="MIT" /></p>

<p align="center">
  <a href="https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest"><img src="assets/download-banner-zh.png" alt="下载 macOS 版 Obsidian Notes Universal" width="420" /></a>
</p>

<br />

<p>
  <img src="assets/preview-main.png" alt="浅色模式：原生 Liquid Glass 悬浮笔记本与待办" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-dark.png" alt="深色模式：原生 Liquid Glass 悬浮笔记本与待办" width="46%" />
</p>

</div>

> [!IMPORTANT]
> **首次打开提示「已损坏」或「无法验证开发者」？**  
> 个人免费开源小工具，没有买苹果开发者证书公证，被系统拦截属于正常现象。把 `ObsidianNotes.app` 拖进「应用程序」后，在终端跑下面这一行命令去掉隔离属性，再双击就能打开：
>
> ```bash
> xattr -cr /Applications/ObsidianNotes.app
> ```

---

## 为什么做这个工具？

我自己用过不下 10 款笔记和待办软件，印象笔记、Notion、系统备忘录、Obsidian 来回换过好几次。每次花一堆时间把数据倒来倒去、搭好一套复杂系统，结果过不了多久就懒得打开，又开始换别的软件，一直循环。

为了打破这个轮回，我让 AI 帮我写了这个 App——既想要 Raycast Notes 那样按一下快捷键就浮在屏幕边上的轻便界面，又想把所有笔记和任务老老实实留在本地的 Obsidian 里统一管理：

- **它是一个随手笔记本**：逛网页看到有用的资料、图片、链接、代码片段，或者突然冒出个想法，不用切去打开 Obsidian 找目录。按一下快捷键弹出来直接记，支持完整 Markdown 格式，写完隐藏，内容已经存在你的 Obsidian 文件夹里了。
- **也是挂在桌面的待办清单**：每天早上写下 4、5 件具体的事钉在屏幕边上，干活时余光随时能扫到，做完的和不想干的随手勾掉或删掉。

---

## 核心功能

### 1. 原生 Liquid Glass 笔记本 · 完整 Markdown 与拖拽排序
所见即所得编辑，所有内容实时写回本地 `.md` 原文件，不建私有库、不上云；全套浮层升级为 macOS 原生 Liquid Glass 材质（macOS 26+ 原生 `.glassEffect`，macOS 14–15 高透实时毛玻璃）：
- **完整 Markdown 排版**：支持 H1–H3 标题、加粗、斜体、下划线、删除线、引用块、无序/有序列表、Markdown 表格、行内代码与带语言高亮的代码块，底部悬浮格式条一键点选；支持 `Allo` 英文字体与 `PingFang SC` 中文精准字重对齐，以及 `⌘K` 一键「中英文自动加空格」。
- **行级 6 点拖拽排序**：鼠标悬停任意待办项、列表项、段落、标题、代码块、图片或书签卡片左侧即浮现 6 点手柄，支持自由拖拽排序、列表自动合并/拆分与折叠标题整组移动。
- **随手贴图与原地重命名**：截完图直接 `⌘V` 粘贴或拖入图片，自动归档至同级附件目录（默认 `Attachments`），支持拖拽调宽与双击 Quick Look 看大图；直接点击顶部大标题即可原地重命名 `.md` 文件并自动同步全库双链。
- **标题悬停折叠 & 无损同步**：鼠标移到 H1–H3 左侧浮现小三角折叠章节（不动原文）；YAML Frontmatter、`[[双链]]`、`^blockId` 与 `#标签` 全部无损保留，Obsidian 内修改实时热重载。

### 2. Notion 风格 `/` 斜杠命令 & `@` 全库双链跳转
- **行内斜杠命令菜单（`/` 或 `⌘/`）**：输入 `/` 或按 `⌘/` 呼出原生 Liquid Glass 菜单，支持中英文实时过滤，快速转换块格式、插入表格 / 图片 / 今日日期 / 分割线，以及复制/删除当前行。
- **全库 Obsidian 双链与锚点跳转（`@` / `[[` / `⌘L`）**：随时检索整个 Obsidian Vault 中的 `.md` 笔记，并支持二级下钻选择目标笔记的 `#标题` 或 `^内容行`（块级引用）；支持**划词建双链**、左键单击平滑定位、`⌥+点击` 拆窗打开以及 `⌘[` / `⌘]` 后退前进导航，行尾 `^blockId` 在编辑区内完全隐身、写回磁盘无损保留。

<p align="center">
  <img src="assets/preview-slash.png" alt="Notion 风格 / 斜杠命令菜单" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-wikilink.png" alt="全库 Obsidian 双链搜索与锚点选择菜单" width="46%" />
</p>

### 3. Notion 风格划词注释 & 链接简化卡片
- **划词蓝色注释（`⇧⌘M`）**：选中文字后自动浮现 Liquid Glass 迷你浮条（注释 / 建双链），悬停蓝色高亮文字查看注释气泡、点击即可编辑或删除；底层无损写入 Obsidian 原生 `==文字==%% 注释 %%` 语法，在 Obsidian 中直接高亮互通。
- **链接三种样式一键切换**：鼠标移到任意网址上弹出 Liquid Glass 切换条，在 `网址`、`提及`（行内 `[图标] 标题`）与 `书签`（带标题、简介与封面的卡片）之间一键切换，支持原地自定义短名字；左键直接打开网页，按住 `Option` 点击进入文字编辑。

<p align="center">
  <img src="assets/preview-comment.png" alt="Notion 风格划词蓝色注释浮窗" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-link-menu.png" alt="链接悬停 Liquid Glass 切换条：网址、提及、书签与改名" width="46%" />
</p>

### 4. 多状态待办、定时日历提醒 & 顶部任务/笔记日历
- **5 种圆形任务状态（Obsidian 标准语法）**：支持未完成 `[ ]`、进行中 `[/]`、重要 `[!]`、已完成 `[x]` 与已取消 `[-]`，勾掉完成时原 `.md` 文件自动写入 `✅ YYYY-MM-DD` 并在界面简化为悬挂小绿点，也可在 `⌘K` 一键隐藏已完成任务。
- **定时任务日期/时间弹窗 & 到点主动提醒**：通过 `/` 菜单或单击行尾日历图标呼出原生 Liquid Glass 日期与时间选择浮层（支持快捷日期胶囊与精确时间预设）；行尾日历小图标按紧迫度自动变色，到点在屏幕右上角弹出原生 Liquid Glass 主动提醒卡片。
- **顶部任务 & 当日笔记改动日历**：点击窗口顶栏居中标题展开 Liquid Glass 月历，以橙 / 蓝 / 绿三色圆点汇总每日**笔记**、**新增/到期**与**完成**任务；支持展开每篇笔记的当天逐行改动明细，点击任意任务或改动行自动展开折叠并平滑定位到精确行。

<p align="center">
  <img src="assets/preview-due-picker.png" alt="定时任务原生 Liquid Glass 日期与时间选择弹窗" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-calendar.png" alt="顶部任务、当日笔记与逐行改动 Liquid Glass 日历" width="46%" />
</p>

### 5. `⌘F` 液态玻璃查找、多窗分身与原生命令面板
- **页内查找替换与全文检索**：按 `⌘F` 呼出悬浮液态玻璃查找栏（支持实时计数、双色高亮与展开替换）；按 `⌘P` 支持跨笔记正文全文搜索与上下文关键词高亮。
- **菜单栏常驻 & 自由缩放**：仅常驻顶部菜单栏，默认按 `⌥N` 弹出并置顶、再按隐藏；支持四边/四角丝滑缩放以及底部外悬 `Auto-size` 胶囊一键自适应文档高度。
- **多窗口拆分与命令面板**：按 `⇧⌘N` 拆成独立浮窗，重命名与双链自动跨窗同步；`⌘K` 集成新建今日笔记、重命名、隐藏已完成任务、中英文自动加空格、胶囊分段调字号、切外观与免重启切换 **简体中文 / English**；支持折叠列表、上下滚动渐隐与 macOS 15.2+ Apple Intelligence 写作工具。

<p align="center">
  <img src="assets/preview-find.png" alt="⌘F 页内悬浮液态玻璃查找栏" width="48%" />
</p>

<p align="center">
  <img src="assets/preview-command.png" alt="⌘K 原生 Liquid Glass 命令面板" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-notes.png" alt="⌘P 笔记浏览列表与全文搜索" width="46%" />
</p>

---

## 下载与安装

| 项目 | 说明 |
| :--- | :--- |
| **适用机型** | **所有 Apple Silicon（M1–M5）和 Intel Mac**（Universal 通用包） |
| **系统版本** | **macOS 14.0 (Sonoma) 及以上** |
| **界面语言** | 自动跟随系统切换 **简体中文 / English**，也可在 `⌘K` 或菜单栏右键随时切换 |

### 直接安装（推荐）
1. 前往 [Releases 页面](https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest) 下载 `ObsidianNotes-v0.8.5-macOS-Universal.dmg` 并双击打开。
2. 在弹出的安装窗口中，把左侧的 `ObsidianNotes.app` 拖进右侧的「应用程序（Applications）」文件夹。
3. 首次打开若提示无法验证开发者，在终端运行一次 `xattr -cr /Applications/ObsidianNotes.app`。
4. 启动后跟着 **3 步首次引导** 选好你的 Obsidian 文件夹、钉上常用笔记就能直接用（以后随时可在 `⌘K` 或菜单栏右键重新打开引导）。

<p align="center">
  <img src="assets/preview-onboarding.png" alt="首次启动 3 步引导界面" width="46%" />
</p>

### 从源码自己编译
仓库里已经带了打包好的离线编辑器资源，**不需要装 Node.js**，只要 Mac 装了 Xcode Command Line Tools 就能直接编：

```bash
xcode-select --install

git clone https://github.com/yizhimuzhuozi/ObsidianNotes.git
cd ObsidianNotes

# 编译当前本机架构
./scripts/build_app.sh

# 或者编译 Apple Silicon + Intel 通用包
./scripts/build_app.sh --universal
```

编译完成后会在项目根目录生成 `ObsidianNotes.app`，拖进「应用程序」即可。如果要修改 `editor/` 里的前端编辑器源码（基于 TipTap / ProseMirror），装好 Node.js 18+ 后先在 `editor/` 下执行 `npm install`，再跑 `./scripts/build_app.sh`。

---

## 常用快捷键

| 快捷键 | 作用 |
| :--- | :--- |
| `⌥ N`（可自定义） | 全局呼出（置顶）/ 隐藏窗口 |
| `⌘ K` | 打开命令面板 |
| `⌘ P` | 搜索笔记（支持标题与正文全文检索） |
| `⌘ F` | 打开页内悬浮液态玻璃查找与替换栏 |
| `⌘ N` | 在默认目录一键新建今日日期笔记 |
| `⌘ O` | 固定更多已有的 `.md` 笔记 |
| `⇧ ⌘ P` | 切换当前窗口是否置顶 |
| `⇧ ⌘ N` | 把当前笔记拆到一个独立新浮窗里 |
| `⇧ ⌘ O` | 直接在 Obsidian 里打开当前笔记 |
| `⌥ ⌘ R` | 在访达（Finder）里定位当前 `.md` 原文件 |
| `⇧ ⌘ L` | 插入 / 切换待办 `- [ ]` |
| `⇧ ⌘ M` | 为选中文字或当前行添加 / 编辑划词注释 |
| `⌘ /` 或输入 `/` | 呼出 Notion 风格行内斜杠命令菜单 |
| `⌘ L` 或输入 `@` / `[[` | 呼出全库双链搜索菜单（支持 `#标题` / `^内容行` 与划词建双链） |
| `⌘ [` / `⌘ ]` | 在双链跳转历史中后退 / 前进 |
| `⌥ ⌘ 1 / 2 / 3` | 一级 / 二级 / 三级标题 |
| `⌘ W` | 隐藏窗口到后台 |

---

## 更新日志（v0.8.5）

> 完整历史记录见 [CHANGELOG.md](./CHANGELOG.md)

### 新增功能
- **多状态圆形任务复选框**：原生支持 `[ ]` 未完成、`[/]` 进行中、`[!]` 重要、`[x]` 已完成、`[-]` 已取消 5 种 Obsidian 标准任务状态。
- **定时任务日期/时间选择弹窗 & 到点主动提醒**：支持 `/` 菜单或点击行尾日历图标呼出原生 Liquid Glass 日期时间浮层；行尾日历图标按紧迫度变色，到点自动在屏幕右上角弹出提醒卡片。
- **`⌘F` 页内液态玻璃查找替换栏 & `⌘P` 正文全文搜索**：页内支持实时计数、双色高亮与替换；`⌘P` 支持跨笔记正文关键词检索与上下文片段高亮。
- **顶部日历逐行改动展开**：日历中可展开每篇笔记当天的逐行新增与修改条目，点击精准跳转原行。
- **Notion 风格折叠列表 + 窗口四边缩放 & 底部 `Auto-size` 胶囊**：缩进列表支持折叠动画与本地状态记忆；无边框浮窗支持四边/四角缩放与底边外悬 `Auto-size` 一键自适应文档高度。

### Bug 修复与优化
- 重构液态玻璃悬浮卡片纯外扩散双层投影，彻底避免内部灰暗污染玻璃通透感。
- 优化编辑器滚动意图保护与 Markdown 智能粘贴识别，提升日常编辑稳定性。

---

## 更新计划

目前仍在持续高频更新中。如果你遇到了 Bug 或者有想要的小功能，欢迎直接提 [Issue](https://github.com/yizhimuzhuozi/ObsidianNotes/issues)：

### 已完成
- [x] 链接简化 & 链接卡片（类似 Notion）
- [x] 折叠后的三角默认隐藏，悬停才显示
- [x] 修复回车和方向键到页面底端不自动跟随滚动的问题
- [x] 一键隐藏已完成的任务
- [x] 支持拖拽调整任务与内容顺序
- [x] 尝试引入 Allo 等英文字体，支持中英文混排自动加空格
- [x] 划词 / 选段添加注释（悬停或点击高亮文字查看编辑，兼容 Obsidian `==文字==%% 注释 %%`）
- [x] 已完成任务支持隐藏行尾 `✅ 日期`，改为和日历同款小绿点（鼠标移上去才显示日期）
- [x] 输入 `@` / `[[` 或 `⌘L` 快速插入全库双链与锚点跳转
- [x] 输入 `/` 或 `⌘/` 呼出类似 Notion 的斜杠命令菜单
- [x] 全量原生 Liquid Glass 液态玻璃视觉效果升级
- [x] 添加类似 Notion 的可折叠列表与丝滑折叠动画
- [x] 多状态圆形任务复选框、定时任务日期弹窗与到点提醒
- [x] `⌘F` 页内液态玻璃查找栏与 `⌘P` 笔记正文全文检索

### 计划中
- [ ] 重做一套更精致的 App 图标
- [ ] 在设置里支持每天自动新建日期 Markdown

### 以后再说
- [ ] Mac 桌面小组件
- [ ] iOS 桌面小组件

---

## 开源协议

[MIT License](./LICENSE)
