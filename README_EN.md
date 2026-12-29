<p align="right"><a href="./README.md">简体中文</a> · <b>English</b></p>

<div align="center">

<img src="assets/icon.png" alt="Obsidian Notes" width="76" />

<h1>Obsidian Notes</h1>

<p><b>A floating local Markdown notebook &amp; to-do window for macOS that reads and writes your Obsidian <code>.md</code> files directly.</b></p>

<p><img src="https://img.shields.io/badge/macOS-14%2B-18181B?style=flat&logo=apple&logoColor=white" alt="macOS 14+" /> <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-3F3F46?style=flat" alt="Apple Silicon & Intel" /> <img src="https://img.shields.io/badge/Version-v0.8.1-6E56CF?style=flat" alt="v0.8.1" /> <img src="https://img.shields.io/badge/License-MIT-52525B?style=flat" alt="MIT" /></p>

<p>
  <a href="https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/btn-download-en-dark.svg" /><img src="assets/btn-download-en-light.svg" alt="Download macOS v0.8.1 Universal" height="42" /></picture></a>&nbsp;&nbsp;<a href="https://github.com/yizhimuzhuozi/ObsidianNotes/releases"><picture><source media="(prefers-color-scheme: dark)" srcset="assets/btn-releases-en-dark.svg" /><img src="assets/btn-releases-en-light.svg" alt="All Releases" height="42" /></picture></a>
</p>

<br />

<p>
  <img src="assets/preview-notebook.png" alt="Full Markdown Notebook: Images, Quotes, Link Mentions, and Code Blocks" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-dark.png" alt="Dark Mode Task List and Bookmark Cards" width="46%" />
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

### 1. Full Markdown Notebook (Text, Images, Code & Links)
WYSIWYG editing directly on top of your local `.md` files—no proprietary database, no cloud lock-in:
- **Rich Markdown Support**: Headings (H1–H3), bold, italic, underline, strikethrough, blockquotes, bullet/numbered lists, inline code, and syntax-highlighted code blocks, plus a collapsible bottom formatting bar.
- **Instant Image Pasting & Quick Look**: Paste screenshots (`⌘V`) or drag images straight into a note. Images are saved automatically to your local attachment folder (`Attachments` by default), resizable by dragging edges, and previewable via double-click Quick Look.
- **Hover Heading Folding**: Hover left of any heading to collapse sections visually without changing your Markdown file (collapsed arrows stay hidden until hovered).
- **Obsidian-Safe Sync**: YAML frontmatter, `[[wikilinks]]`, and `#tags` remain intact; edits made inside Obsidian refresh automatically in the floating window.

<p align="center">
  <img src="assets/preview-notebook.png" alt="Light Mode Markdown Notebook" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-notebook-dark.png" alt="Dark Mode Markdown Notebook" width="46%" />
</p>

### 2. Notion-Style Link Mentions & Bookmark Cards
Hover over any URL in your note to bring up the inline switcher:
- **Three Display Modes**: Switch between raw **URL**, compact inline **Mention** (`[favicon] Title`, aligned cleanly inside paragraphs and task rows), and **Bookmark Card** (preview card with title, description, domain, and thumbnail).
- **Inline Renaming**: Click the pencil icon to give any link a cleaner short name—saved back as standard Markdown.
- **One-Click Open**: Left-click opens the link in your default browser; hold `Option` + click to edit the link text.

<p align="center">
  <img src="assets/preview-link-menu.png" alt="Link Hover Toolbar" width="46%" />
</p>

### 3. Two-Way Task Sync & Header Task Calendar
- **Obsidian Tasks Compatible**: Checking `- [ ]` writes `✅ YYYY-MM-DD` automatically to your `.md` file; unchecking removes it.
- **Header Task Calendar**: Click the note title at the top center to open a compact monthly calendar tracking **added**, **due**, and **completed** tasks. Clean blue/green dots keep the view uncluttered; click any date to show count badges and jump directly to each task's source note.

<p align="center">
  <img src="assets/preview-main.png" alt="Task List View" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-calendar.png" alt="Header Task Calendar" width="46%" />
</p>

### 4. Global Hotkey, Multi-Window & Command Palette
- **Menu Bar App**: Stays out of your Dock. Press `⌥N` to pop up always-on-top, press again to hide without quitting.
- **Detachable Windows**: Press `⇧⌘N` to open any note in its own floating window (e.g., today's tasks on one side, scratchpad on the other).
- **Command Palette & Switcher**: Press `⌘K` to create today's note, open in Obsidian, scale fonts (`100% / 120% / 150%`), switch appearance, or toggle **English / 简体中文** live without restarting. Press `⌘P` to search pinned notes.
- **Everyday Polish**: Auto-scrolls smoothly when pressing Enter or arrow keys near the bottom toolbar; supports Apple Intelligence Writing Tools on macOS 15.2+.

<p align="center">
  <img src="assets/preview-command.png" alt="Command Palette" width="46%" />
  &nbsp;&nbsp;
  <img src="assets/preview-notes.png" alt="Pinned Notes Switcher" width="46%" />
</p>

---

## Installation

| Item | Requirement |
| :--- | :--- |
| **Mac Models** | **Apple Silicon (M1–M5) & Intel Mac** (Universal binary) |
| **macOS Version** | **macOS 14.0 (Sonoma) or later** |
| **Language** | Follows system language (**English / 简体中文**), switchable live via `⌘K` or menu bar |

### Download Prebuilt App (Recommended)
1. Download `ObsidianNotes-v0.8.1-macOS-Universal.dmg` from [Releases](https://github.com/yizhimuzhuozi/ObsidianNotes/releases/latest) and open it.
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
| `⌘ P` | Search & switch pinned notes |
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

## What's New in v0.8.1

> Full release history: [CHANGELOG.md](./CHANGELOG.md)

### New Features
- **Notion-Style `/` & `⌘/` Slash Command Menu**: Type `/` or press `⌘/` to open a native Liquid Glass menu for converting blocks, inserting tables/images/dates/dividers, and running line actions (comment, duplicate, delete).
- **Vault-Wide Obsidian Wikilinks, Anchor Jumps & History**: Type `@`, `[[`, or press `⌘L` to search notes across your Obsidian vault and drill into `#headings` or `^blocks`; link selected text directly, `Option+Click` to open in a detached window, navigate with `⌘[` / `⌘]`, manage links on hover, and keep trailing `^blockId` markers invisible yet lossless on disk.
- **Inline Note Renaming with Vault-Wide Link Sync**: Edit the note header title directly (or via `⌘K`) to rename the `.md` file without losing cursor focus, automatically updating `[[wikilinks]]` and relative Markdown links across your vault and syncing open windows.
- **Native Liquid Glass Popovers Across the App**: Upgraded all 6 in-editor popovers plus the command palette, note switcher, calendar, sheets, and updater overlay to native SwiftUI Liquid Glass (`macOS 26+` `.glassEffect` with translucent blur fallback on `macOS 14–15`).
- **Precise Task Jump from Calendar**: Clicking a task in the header calendar opens its source note, unfolds enclosing headings, scrolls smoothly to the exact task row, and highlights it briefly.

### Bug Fixes & Improvements
- Fixed cursor visibility/height glitches around completed task green dots by rendering them as non-editable widgets, with single-key `Backspace`/`Delete` removal and caret boundary protection.
- Auto-healed legacy `^blockId` tokens previously misplaced inside trailing hyperlinks.
- Fixed multi-window desync after renaming notes or rewriting vault-wide links.
- Refined onboarding card hierarchy and shortcut hints for a cleaner visual look.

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

### Planned
- [ ] Redesigned custom App icon
- [ ] Setting to auto-create daily dated Markdown notes
- [ ] Notion-style inline toggle blocks

### Someday
- [ ] macOS Desktop Widget
- [ ] iOS Home Screen Widget

---

## License

[MIT License](./LICENSE)
