<p align="right"><b>简体中文</b> · <a href="./README_EN.md">English</a></p>

<div align="center">

<img src="assets/icon.png" alt="Obsidian Notes" width="76" />

<h1>Obsidian Notes</h1>

<p><b>给 Mac 用的本地悬浮笔记本与待办工具，直接读写你的 Obsidian <code>.md</code> 文件。</b></p>

<p><img src="https://img.shields.io/badge/macOS-14%2B-18181B?style=flat&logo=apple&logoColor=white" alt="macOS 14+" /> <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-3F3F46?style=flat" alt="Apple Silicon & Intel" /> <img src="https://img.shields.io/badge/Version-v0.8.1-6E56CF?style=flat" alt="v0.8.1" /> <img src="https://img.shields.io/badge/License-MIT-52525B?style=flat" alt="MIT" /></p>

<p align="center">
  <a href="https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest"><img src="assets/download-banner-zh.png" alt="下载 macOS 版 Obsidian Notes Universal" width="420" /></a>
</p>

<br />

<p>
  <img src="assets/preview-notebook.png" alt="完整 Markdown 笔记本：图片、引用、链接提及与代码块" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-dark.png" alt="深色模式待办清单与书签卡片" width="46%" />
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

### 1. 完整的 Markdown 笔记本（文字、图片、代码、链接全支持）
所见即所得编辑，所有内容实时写回你本地的 `.md` 原文件，不建私有库、不上云：
- **完整 Markdown 排版**：支持 H1/H2/H3 标题、加粗、斜体、下划线、删除线、引用块、无序/有序列表、行内代码与带语言高亮的代码块，底部悬浮格式条也可以直接点选。
- **随手贴图与管理**：截完图直接 `⌘V` 粘贴，或者把网页/本地图片拖进窗口，会自动存进笔记同级的附件文件夹（默认 `Attachments`，可在设置里改名），拖图片左右边缘能调大小，双击直接用系统快速查看（Quick Look）看大图。
- **标题悬停折叠**：鼠标移到页面标题或 H1/H2/H3 左边会出现小三角，点一下把下面内容收起来（折叠后小三角默认隐藏，移上去才显示）。只改显示，不动 Markdown 原文。
- **原样保留 Obsidian 格式**：文件头部的 YAML 属性、`[[双链]]`、`#标签` 都会原样保留；在 Obsidian 里修改保存，浮窗也会同步刷新。

<p align="center">
  <img src="assets/preview-notebook.png" alt="浅色模式：完整 Markdown 笔记本" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-notebook-dark.png" alt="深色模式：完整 Markdown 笔记本" width="46%" />
</p>

### 2. 链接简化（提及）与书签卡片（类似 Notion）
从网上存进来的网址不用再堆一长串难看的字符，鼠标移到任意链接上会弹出切换浮条：
- **三种样式一键切换**：`网址`（原始链接）、`提及`（行内 `[网站图标] 标题`，和文字或待办排在同一行）、`书签`（带网站标题、简介、域名和封面的独立卡片）。
- **自定义修改名字**：点浮条里的铅笔图标，原地就能把长标题改成自己顺手的短名字，回车按标准 Markdown 写回原 `.md` 文件。
- **左键直接打开**：平时左键单击直接用默认浏览器打开网页；如果想把光标放进去编辑链接文字，按住 `Option` 再点。

<p align="center">
  <img src="assets/preview-link-menu.png" alt="链接悬停切换条：网址、提及、书签卡片与自定义改名" width="46%" />
</p>

### 3. 桌面待办同步与顶部任务日历
- **双向同步 + 自动记完成日期**：勾掉 `- [ ]` 任务时，Obsidian 原文件同步打勾并自动在行尾写入 `✅ YYYY-MM-DD`（兼容 **Obsidian Tasks** 插件）；取消勾选会自动删掉。
- **顶部任务日历**：点击窗口最上方正中间的笔记名字，会展开一个小日历，自动统计已固定笔记和日记目录里每天**新增**、**到期**和**完成**的任务。平时只留蓝绿小圆点，点中某一天会在格子左上/右上弹出具体数字，点下面任务能直接跳回对应笔记。

<p align="center">
  <img src="assets/preview-main.png" alt="桌面待办清单视图" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-calendar.png" alt="点击顶部标题展开任务日历" width="46%" />
</p>

### 4. 一键呼出、多窗分身与命令面板
- **菜单栏常驻**：平时只在顶部菜单栏，不占 Dock 位置。默认按 `⌥N` 弹出并置顶，再按一下直接隐藏，不会退出软件。
- **多窗口拆分**：按 `⇧⌘N` 可以把任意笔记拆成独立浮窗（比如左边挂今日待办，右边开随手记事本），互不干扰。
- **命令面板与快速切换**：`⌘K` 新建今日笔记、在 Obsidian 中打开、调字号（`100% / 120% / 150%`）、改快捷键、切深浅色、免重启切换 **简体中文 / English**；`⌘P` 搜索并切换已固定的笔记。
- **其他细节**：回车和方向键到达窗口底端自动跟随滚动；在 macOS 15.2 及以上系统，选中文字可直接呼出系统自带的 Apple 写作工具。

<p align="center">
  <img src="assets/preview-command.png" alt="⌘K 命令面板" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-notes.png" alt="⌘P 固定笔记列表与拆窗" width="46%" />
</p>

---

## 下载与安装

| 项目 | 说明 |
| :--- | :--- |
| **适用机型** | **所有 Apple Silicon（M1–M5）和 Intel Mac**（Universal 通用包） |
| **系统版本** | **macOS 14.0 (Sonoma) 及以上** |
| **界面语言** | 自动跟随系统切换 **简体中文 / English**，也可在 `⌘K` 或菜单栏右键随时切换 |

### 直接安装（推荐）
1. 前往 [Releases 页面](https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest) 下载 `ObsidianNotes-v0.8.1-macOS-Universal.dmg` 并双击打开。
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
| `⌘ P` | 搜索并切换已固定的笔记 |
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

## 更新日志（v0.8.1）

> 完整历史记录见 [CHANGELOG.md](./CHANGELOG.md)

### 新增功能
- **Notion 风格 `/` 与 `⌘/` 行内斜杠命令菜单**：输入 `/` 或按 `⌘/` 呼出原生 Liquid Glass 菜单，支持转换格式、插入表格/图片/日期/分割线及当前行操作。
- **全库 Obsidian 双链插入、锚点跳转与历史导航**：输入 `@`、`[[` 或按 `⌘L` 检索全库笔记并支持 `#标题` / `^内容行` 精准定位；支持划词建双链、`⌥+点击` 拆窗打开、`⌘[`/`⌘]` 后退前进，以及双链悬停管理与 `^blockId` 隐身无损存储。
- **原地重命名笔记 + 全库双链自动同步**：点击编辑区顶部大标题或通过 `⌘K` 即可原地重命名当前 `.md` 文件，自动更新整个 Obsidian 仓库内的 `[[WikiLinks]]` 与相对链接并同步多窗口。
- **全量原生 Liquid Glass 浮层升级**：编辑器内全部 6 大交互浮层及命令面板、笔记列表、日历、弹卡全面升级为原生 SwiftUI Liquid Glass 材质（macOS 26+ 原生 `.glassEffect`，macOS 14–15 高透毛玻璃）。
- **日历点击任务精准滚动定位**：从顶部日历点击任意任务自动跳至源笔记、展开折叠标题并平滑滚动高亮该任务行。

### Bug 修复与优化
- 修复已完成任务行尾小绿点处光标消失/高度异常的问题，并支持 `Backspace` / `Delete` 一键整段删除完成日期。
- 修复旧版行尾 `^blockId` 误插入到超链接内部的历史兼容问题，支持自动自愈。
- 修复多窗口下笔记重命名与双链更新不同步的问题。
- 优化首次引导页卡片视觉层次与快捷键提示排版。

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

### 计划中
- [ ] 重做一套更精致的 App 图标
- [ ] 在设置里支持每天自动新建日期 Markdown
- [ ] 添加类似 Notion 的小折叠块（Toggle）

### 以后再说
- [ ] Mac 桌面小组件
- [ ] iOS 桌面小组件

---

## 开源协议

[MIT License](./LICENSE)
