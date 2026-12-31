<p align="right"><a href="./README.md">简体中文</a> · <b>English</b></p>

<div align="center">

<img src="assets/icon.png" alt="Obsidian Notes" width="76" />

<h1>Obsidian Notes</h1>

<p><b>A floating local Markdown notebook &amp; to-do window for macOS that reads and writes your Obsidian <code>.md</code> files directly.</b></p>

<p><img src="https://img.shields.io/badge/macOS-14%2B-18181B?style=flat&logo=apple&logoColor=white" alt="macOS 14+" /> <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-3F3F46?style=flat" alt="Apple Silicon & Intel" /> <img src="https://img.shields.io/badge/Version-v0.8.5-6E56CF?style=flat" alt="v0.8.5" /> <img src="https://img.shields.io/badge/License-MIT-52525B?style=flat" alt="MIT" /></p>

<p>
  <a href="https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/btn-download-en-dark.svg" /><img src="assets/btn-download-en-light.svg" alt="Download macOS v0.8.5 Universal" height="42" /></picture></a>&nbsp;&nbsp;<a href="https://github.com/yizhimuzhuozi/ObsidianNotes/releases"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/btn-releases-en-dark.svg" /><img src="assets/btn-releases-en-light.svg" alt="All Releases" height="42" /></picture></a>
</p>

<br />

<p>
  <img src="assets/preview-main.png" alt="Light Mode: Native Liquid Glass Floating Notebook & To-Do" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-dark.png" alt="Dark Mode: Native Liquid Glass Floating Notebook & To-Do" width="46%" />
</p>

</div>

> [!IMPORTANT]
> **Seeing "App is damaged" or "Unidentified Developer" on first launch?**  
> This is a free open-source personal tool without a paid Apple Developer notarization certificate. After dragging `ObsidianNotes.app` to `Applications`, run this once in Terminal:
>
> ```bash
> xattr -cr /Applications/ObsidianNotes.app
> ```

---

## Why I Built This

I have switched across more than 10 note-taking and task apps—Evernote, Notion, Apple Notes, Obsidian, and back again. Every time I spent hours migrating notes and setting up a complex workflow, it grew too heavy to open and the cycle started over.

To break that loop, I built **Obsidian Notes**: the clean, instant floating window of Raycast Notes paired directly with local Markdown files inside your Obsidian vault.

- **A real floating notebook**: Clip web snippets, paste screenshots, save links, or drop in code blocks without opening the full Obsidian app. Full Markdown formatting is rendered live and written straight to your Obsidian folder.
- **A visible desktop to-do list**: Keep today's 4–5 key tasks pinned beside your active window so you actually see them, check them off, or delete what no longer matters.

---

## Features

### 1. Native Liquid Glass Notebook · Full Markdown & Drag Reordering
WYSIWYG editing directly on top of your local `.md` files—no proprietary database, no cloud lock-in, paired with native macOS Liquid Glass popovers (`macOS 26+` `.glassEffect` with translucent blur fallback on `macOS 14–15`):
- **Rich Markdown & Typography**: Headings (H1–H3), bold, italic, underline, strikethrough, blockquotes, bullet/numbered lists, Markdown tables, inline code, and syntax-highlighted code blocks, plus a floating formatting bar. Includes `Allo` + `PingFang SC` weight matching and one-click CJK–Latin auto-spacing in `⌘K`.
- **6-Dot Drag-and-Drop Reordering**: Hover the left edge of any task, list item, paragraph, heading, code block, image, or bookmark card to drag and reorder—with smart list merging/splitting and moving folded heading groups together.
- **Instant Image Pasting & Inline Rename**: Paste screenshots (`⌘V`) or drag images straight into a note (saved to `Attachments`, resizable, Quick Look on double-click). Click the header title to rename the `.md` file inline and auto-update links across your Obsidian vault.
- **Obsidian-Safe Sync**: Hover-to-fold headings without mutating Markdown; YAML frontmatter, `[[wikilinks]]`, `^blockId`, and `#tags` remain 100% lossless with live reload.

### 2. Notion-Style `/` Slash Commands & `@` Vault-Wide Wikilinks
- **Inline Slash Menu (`/` or `⌘/`)**: Open a native Liquid Glass menu to convert block types, insert tables/images/today's date/dividers, or duplicate/delete the current line with instant filtering.
- **Vault-Wide Wikilinks & Anchor Jumps (`@`, `[[`, or `⌘L`)**: Search every `.md` note in your Obsidian vault and drill into `#headings` or `^blocks`. Link selected text directly, left-click to jump smoothly, `Option+Click` to open in a separate window, navigate with `⌘[` / `⌘]`, and keep trailing `^blockId` markers invisible yet lossless on disk.

<p align="center">
  <img src="assets/preview-slash.png" alt="Notion-Style Slash Command Menu" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-wikilink.png" alt="Vault-Wide Obsidian Wikilink Search Menu" width="46%" />
</p>

### 3. Notion-Style Inline Comments & Link Bookmark Cards
- **Inline Selection Comments (`⇧⌘M`)**: Highlight text to reveal a floating Liquid Glass pill (Comment / Wikilink); hover or click highlighted text to view, edit, or delete comments—stored natively as Obsidian `==text==%% comment %%`.
- **Three Link Display Modes**: Hover any URL to switch between raw **URL**, compact inline **Mention** (`[favicon] Title`), and **Bookmark Card** (title, description, domain, and thumbnail), with inline renaming. Left-click opens in your browser; `Option+Click` edits link text.

<p align="center">
  <img src="assets/preview-comment.png" alt="Notion-Style Inline Comment Popover" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-link-menu.png" alt="Native Liquid Glass Link Mode Switcher" width="46%" />
</p>

### 4. Multi-State Tasks, Due-Date Picker & Header Calendar
- **5 Circular Task States (Obsidian Standard)**: Supports todo `[ ]`, in-progress `[/]`, important `[!]`, done `[x]`, and canceled `[-]`. Completed tasks write `✅ YYYY-MM-DD` while rendering a clean trailing green dot, and can be hidden anytime via `⌘K`.
- **Liquid Glass Due-Date Picker & Active Reminders**: Trigger the native Liquid Glass date/time picker via `/` or clicking any trailing calendar icon (with quick date pills and time presets). Trailing calendar icons color-code urgency and trigger native top-right Liquid Glass reminders on schedule.
- **Header Task & Daily Note Change Calendar**: Click the centered header title for a monthly Liquid Glass calendar with orange (notes), blue (added/due), and green (completed) dots—expand per-note line changes and jump directly to any task or edited line.

<p align="center">
  <img src="assets/preview-due-picker.png" alt="Native Liquid Glass Due-Date and Time Picker" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-calendar.png" alt="Header Task, Daily Note and Line-Change Calendar" width="46%" />
</p>

### 5. `⌘F` Liquid Glass Find, Multi-Window & Command Palette
- **In-Note Find & Full-Text Note Search**: Press `⌘F` for a floating Liquid Glass find/replace bar with live match counters and dual-tone highlights; press `⌘P` for full-text search across note titles and body content with highlighted snippets.
- **Menu Bar App & Auto-Size Pill**: Stays out of your Dock (`⌥N` to show/hide). Supports smooth 4-edge/4-corner resizing plus a bottom hover `Auto-size` pill to fit document height in one click.
- **Detachable Windows & Command Palette**: `⇧⌘N` detaches any note with cross-window sync; `⌘K` controls daily notes, renaming, hiding completed tasks, CJK auto-spacing, font scaling, appearance, and live **English / 简体中文** switching—plus foldable lists and Apple Intelligence Writing Tools on macOS 15.2+.

<p align="center">
  <img src="assets/preview-find.png" alt="In-Note Floating Liquid Glass Find Bar" width="48%" />
</p>

<p align="center">
  <img src="assets/preview-command.png" alt="Native Liquid Glass Command Palette" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-notes.png" alt="Pinned & Folder Notes Full-Text Switcher" width="46%" />
</p>

---

## Installation

| Item | Requirement |
| :--- | :--- |
| **Mac Models** | **Apple Silicon (M1–M5) & Intel Mac** (Universal binary) |
| **macOS Version** | **macOS 14.0 (Sonoma) or later** |
| **Language** | Follows system language (**English / 简体中文**), switchable live via `⌘K` or menu bar |

### Download Prebuilt App (Recommended)
1. Download `ObsidianNotes-v0.8.5-macOS-Universal.dmg` from [Releases](https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest) and open it.
2. Drag `ObsidianNotes.app` into `Applications`.
3. If macOS blocks first launch, run `xattr -cr /Applications/ObsidianNotes.app` in Terminal.
4. Complete the 3-step onboarding flow to choose your Obsidian folder and pin your notes.

<p align="center">
  <img src="assets/preview-onboarding.png" alt="3-Step Onboarding" width="46%" />
</p>

### Build from Source
Prebuilt offline editor assets are bundled—**Node.js is not required**, only Xcode Command Line Tools:

```bash
xcode-select --install

git clone https://github.com/yizhimuzhuozi/ObsidianNotes.git
cd ObsidianNotes

# Build for current architecture
./scripts/build_app.sh

# Or build Universal binary (Apple Silicon + Intel)
./scripts/build_app.sh --universal
```

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌥ N` (customizable) | Global show (always-on-top) / hide |
| `⌘ K` | Command palette |
| `⌘ P` | Search notes (titles & full-text body search) |
| `⌘ F` | Floating Liquid Glass find & replace bar |
| `⌘ N` | Create today's dated `.md` note |
| `⌘ O` | Pin existing `.md` notes |
| `⇧ ⌘ P` | Toggle always-on-top |
| `⇧ ⌘ N` | Open current note in a separate floating window |
| `⇧ ⌘ O` | Open current note in Obsidian |
| `⌥ ⌘ R` | Reveal current `.md` file in Finder |
| `⇧ ⌘ L` | Toggle task checkbox `- [ ]` |
| `⇧ ⌘ M` | Add / edit inline comment on selection or current line |
| `⌘ /` or type `/` | Open Notion-style slash command menu |
| `⌘ L` or type `@` / `[[` | Search vault notes & insert wikilinks (`#heading` / `^block`, or link selected text) |
| `⌘ [` / `⌘ ]` | Navigate back / forward across wikilink jumps |
| `⌥ ⌘ 1 / 2 / 3` | Heading 1 / 2 / 3 |
| `⌘ W` | Hide window |

---

## What's New in v0.8.5

> Full release history: [CHANGELOG.md](./CHANGELOG.md)

### New Features
- **5-State Circular Task Checkboxes**: Native Obsidian syntax support for todo `[ ]`, in-progress `[/]`, important `[!]`, done `[x]`, and canceled `[-]`.
- **Liquid Glass Due-Date Picker & Active Reminders**: Pick dates and exact times from `/` or any trailing calendar icon; color-coded urgency icons and top-right native Liquid Glass reminders when due.
- **`⌘F` Liquid Glass Find & Replace + `⌘P` Full-Text Search**: In-note floating find/replace bar with live counters and dual highlights, plus full-text body search with snippet highlights in `⌘P`.
- **Daily Line-Change Drilldown in Calendar**: Expand per-note daily additions and edits inside the calendar and jump directly to the edited line.
- **Foldable Lists + Smooth Window Resizing & `Auto-size` Pill**: Persistent Notion-style foldable indented lists with smooth animations, 4-edge/4-corner window resizing, and a bottom hover `Auto-size` pill.

### Bug Fixes & Improvements
- Rebuilt floating glass card shadows with outer-only dual-layer compositing to preserve crystal-clear Liquid Glass translucency.
- Improved user scroll-intent protection and smart Markdown paste detection.

---

## Roadmap

Active updates are underway. Bug reports and feature ideas are welcome in [Issues](https://github.com/yizhimuzhuozi/ObsidianNotes/issues):

### Done
- [x] Notion-style link mentions & bookmark cards
- [x] Auto-hide collapsed heading arrows until hovered
- [x] Auto-scroll when pressing Enter or arrow keys at the bottom edge
- [x] One-click toggle to hide completed tasks
- [x] Drag-and-drop reordering for tasks and blocks
- [x] Allo font matching & automatic CJK-Latin spacing
- [x] Text selection comments (hover/click to view & edit, stored as Obsidian `==text==%% comment %%`)
- [x] Compact green dot for completed tasks (hide inline `✅ date` until hovered)
- [x] `@` / `[[` / `⌘L` trigger for vault-wide wikilinks & anchor jumps
- [x] `/` / `⌘/` Notion-style slash command menu
- [x] Native Liquid Glass visual polish across all menus & popovers
- [x] Notion-style foldable lists with smooth collapse animations
- [x] 5-state circular task checkboxes, due-date picker & active reminders
- [x] `⌘F` Liquid Glass find bar & `⌘P` full-text body search

### Planned
- [ ] Redesigned custom App icon
- [ ] Setting to auto-create daily dated Markdown notes

### Someday
- [ ] macOS Desktop Widget
- [ ] iOS Home Screen Widget

---

## License

[MIT License](./LICENSE)
