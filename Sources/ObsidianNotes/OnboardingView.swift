import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class OnboardingState: ObservableObject {
    @Published var step: Int = 0
    @Published var isRecordingHotkey: Bool = false
    @Published var isDropTargeted: Bool = false
}

/// 首次启动 3 步极简引导界面（直接嵌入 26pt 磨砂玻璃主浮窗，跟随系统语言自动中英双语）
struct OnboardingView: View {
    @ObservedObject var store: PinnedNotesStore
    @ObservedObject var state: OnboardingState
    let onCloseWindow: () -> Void
    let onMinimizeWindow: () -> Void
    let onZoomWindow: () -> Void
    let onComplete: () -> Void

    private let totalSteps = 3

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ZStack {
                if state.step == 0 {
                    welcomeStep
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 16)),
                            removal: .opacity.combined(with: .offset(x: -16))
                        ))
                } else if state.step == 1 {
                    obsidianSetupStep
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 16)),
                            removal: .opacity.combined(with: .offset(x: -16))
                        ))
                } else {
                    preferencesStep
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 16)),
                            removal: .opacity.combined(with: .offset(x: -16))
                        ))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.28, dampingFraction: 0.88), value: state.step)

            bottomNavigationBar
        }
        .overlay {
            if state.isDropTargeted {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(Color.accentColor.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $state.isDropTargeted) { providers in
            handleMarkdownDrop(providers: providers)
        }
    }

    // MARK: - 顶栏（拖拽区 + 交通灯 + 三步胶囊进度 + 跳过）

    private var topBar: some View {
        ZStack {
            WindowDragArea()
                .padding(.top, 4)

            HStack {
                WindowTrafficLights(
                    isWindowFocused: true,
                    onClose: onCloseWindow,
                    onMinimize: onMinimizeWindow,
                    onZoom: onZoomWindow
                )
                .padding(.leading, 18)

                Spacer()
            }

            // 居中柔和进度胶囊
            HStack(spacing: 6) {
                ForEach(0..<totalSteps, id: \.self) { idx in
                    Capsule()
                        .fill(idx == state.step ? Color.accentColor : Color.primary.opacity(idx < state.step ? 0.34 : 0.14))
                        .frame(width: idx == state.step ? 20 : 6, height: 6)
                        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: state.step)
                }
            }

            HStack {
                Spacer()
                Button {
                    finishOnboarding(createIfEmpty: false)
                } label: {
                    Text(L10n.t("跳过", "Skip"))
                        .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 14)
            }
        }
        .frame(height: 52)
    }

    // MARK: - Step 1: 欢迎页

    private var welcomeStep: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)

            // 应用真实图标
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 70, height: 70)
                    .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
                    .padding(.bottom, 14)
            }

            Text("Obsidian Notes")
                .font(.custom("PingFang SC", size: 24).weight(.semibold))
                .foregroundStyle(.primary)

            Text(L10n.t(
                "轻盈悬浮在桌面上的 Obsidian 双向同步笔记",
                "Lightweight floating notes synced live with Obsidian"
            ))
            .font(.custom("PingFang SC", size: 13.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.top, 5)
            .padding(.horizontal, 28)

            VStack(spacing: 10) {
                OnboardingFeatureRow(
                    symbol: "arrow.triangle.2.circlepath",
                    tint: Color(red: 0.10, green: 0.48, blue: 0.96),
                    title: L10n.t("本地 Markdown 实时双向同步", "Live Two-Way Markdown Sync"),
                    subtitle: L10n.t("直接读写你的 Obsidian .md 文件，不额外建库", "Reads & writes your local .md files directly")
                )

                OnboardingFeatureRow(
                    symbol: "macwindow.on.rectangle",
                    tint: Color(red: 0.56, green: 0.34, blue: 0.94),
                    title: L10n.t("快捷键一键呼出与置顶", "Instant Global Hotkey & Float"),
                    subtitle: L10n.t("按一下置顶弹出，再按一下隐藏，不打断思路", "Press once to pop up on top, again to hide")
                )

                OnboardingFeatureRow(
                    symbol: "calendar.badge.checkmark",
                    tint: Color(red: 0.14, green: 0.70, blue: 0.42),
                    title: L10n.t("待办自动记日期 + 每日日历", "Auto Done-Date & Task Calendar"),
                    subtitle: L10n.t("勾选自动写入 ✅ 日期，点顶栏标题看每日统计", "Checks append ✅ date; tap title for daily stats")
                )
            }
            .padding(.top, 24)
            .padding(.horizontal, 24)

            Spacer(minLength: 12)
        }
    }

    // MARK: - Step 2: 连接 Obsidian 目录与常用笔记

    private var obsidianSetupStep: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("连接你的 Obsidian", "Connect Your Obsidian"))
                        .font(.custom("PingFang SC", size: 21).weight(.semibold))
                        .foregroundStyle(.primary)

                    Text(L10n.t(
                        "告诉它把新建笔记存到哪，也可以顺手钉上几篇常用任务页。",
                        "Pick where daily notes are saved, and optionally pin a few .md files."
                    ))
                    .font(.custom("PingFang SC", size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)

                // 卡片 1：默认保存目录
                OnboardingSectionCard {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 7) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 13.5))
                                .foregroundStyle(Color.accentColor)
                            Text(L10n.t("新建笔记保存目录", "Daily Notes Folder"))
                                .font(.custom("PingFang SC", size: 13.5).weight(.semibold))
                            Spacer()
                            Button {
                                store.pickNewNoteDirectory()
                            } label: {
                                Text(L10n.t("选择文件夹…", "Choose…"))
                                    .font(.custom("PingFang SC", size: 12).weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule().fill(Color.accentColor.opacity(0.11))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        Text(store.displayNewNoteDirectoryPath)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary.opacity(0.78))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.045))
                            )

                        Text(L10n.t(
                            "按 ⌘N 会在此目录创建今日日期笔记，任务日历也会自动扫描这里。",
                            "⌘N creates today's dated note here, and the calendar scans it automatically."
                        ))
                        .font(.custom("PingFang SC", size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                }

                // 卡片 2：固定已有笔记（可选）
                OnboardingSectionCard {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 7) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color(red: 0.90, green: 0.52, blue: 0.12))
                            Text(L10n.t("固定常用笔记（可选）", "Pin Existing Notes (Optional)"))
                                .font(.custom("PingFang SC", size: 13.5).weight(.semibold))
                            Spacer()
                            Button {
                                store.pickMarkdownFiles { _ in }
                            } label: {
                                Text(L10n.t("选择 .md…", "Pick .md…"))
                                    .font(.custom("PingFang SC", size: 12).weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule().fill(Color.accentColor.opacity(0.11))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        if store.notes.isEmpty {
                            Text(L10n.t(
                                "可多选 Obsidian 里的任务页（如 TODO.md），或直接拖入 .md 文件；暂不选也没关系，稍后会自动创建今日笔记。",
                                "Pick or drag .md files here (e.g. TODO.md). Or leave empty to start with today's note."
                            ))
                            .font(.custom("PingFang SC", size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            VStack(spacing: 5) {
                                ForEach(store.notes.prefix(4)) { note in
                                    HStack(spacing: 7) {
                                        Image(systemName: "doc.text")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                        Text(note.displayTitle)
                                            .font(.custom("PingFang SC", size: 12.5).weight(.medium))
                                            .lineLimit(1)
                                        Text(note.folderHint)
                                            .font(.custom("PingFang SC", size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Button {
                                            store.remove(note)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(.secondary.opacity(0.7))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.primary.opacity(0.045))
                                    )
                                }
                                if store.notes.count > 4 {
                                    Text(L10n.t("等共 \(store.notes.count) 篇笔记", "and \(store.notes.count - 4) more notes"))
                                        .font(.custom("PingFang SC", size: 11))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.leading, 4)
                                }
                            }
                        }
                    }
                }

                // 卡片 3：图片附件目录名
                OnboardingSectionCard {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("图片附件子目录名", "Attachments Subfolder"))
                                .font(.custom("PingFang SC", size: 13).weight(.semibold))
                            Text(L10n.t("粘贴截图会自动存到笔记同级的此文件夹", "Pasted/dropped images save here beside the note"))
                                .font(.custom("PingFang SC", size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        TextField("Attachments", text: $store.attachmentFolderName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, design: .monospaced))
                            .multilineTextAlignment(.trailing)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .frame(width: 116)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
                            )
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        }
    }

    // MARK: - Step 3: 快捷键与习惯设置

    private var preferencesStep: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("调到最顺手的状态", "Make It Yours"))
                        .font(.custom("PingFang SC", size: 21).weight(.semibold))
                        .foregroundStyle(.primary)

                    Text(L10n.t(
                        "以后随时可以按 ⌘K 打开命令面板重新修改。",
                        "You can change any of these anytime from the ⌘K command palette."
                    ))
                    .font(.custom("PingFang SC", size: 13))
                    .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                // 全局快捷键 + 字体大小
                OnboardingSectionCard {
                    VStack(spacing: 13) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("全局呼出快捷键", "Global Show / Hide Hotkey"))
                                    .font(.custom("PingFang SC", size: 13.5).weight(.semibold))
                                Text(L10n.t("在任何软件里按一下弹出置顶，再按隐藏", "Press once to float on top, again to hide"))
                                    .font(.custom("PingFang SC", size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            HotkeyRecorderButton(
                                config: $store.hotkeyConfig,
                                isRecording: $state.isRecordingHotkey
                            )
                        }

                        Divider().opacity(0.42)

                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("编辑区字体大小", "Editor Font Size"))
                                    .font(.custom("PingFang SC", size: 13.5).weight(.semibold))
                                Text(L10n.t("支持一键放大，阅读更轻松", "Scale text smoothly for comfortable reading"))
                                    .font(.custom("PingFang SC", size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("", selection: $store.fontScale) {
                                ForEach(AppFontScale.allCases) { scale in
                                    Text(scale.label).tag(scale)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 152)
                            .controlSize(.small)
                        }
                    }
                }

                // 3 条高频操作速查
                OnboardingSectionCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t("几个超实用的小技巧", "Quick Tips"))
                            .font(.custom("PingFang SC", size: 12.5).weight(.semibold))
                            .foregroundStyle(.secondary)

                        OnboardingTipRow(
                            icon: "calendar",
                            text: L10n.t("点击顶栏居中标题，展开任务日历", "Click the top title for task calendar"),
                            keys: [L10n.t("顶栏标题", "Title")]
                        )

                        OnboardingTipRow(
                            icon: "command",
                            text: L10n.t("打开快捷命令与全部设置", "Open command palette & settings"),
                            keys: ["⌘", "K"]
                        )

                        OnboardingTipRow(
                            icon: "square.on.square",
                            text: L10n.t("快速搜索并切换已固定笔记", "Browse & switch pinned notes"),
                            keys: ["⌘", "P"]
                        )

                        OnboardingTipRow(
                            icon: "checkmark.circle",
                            text: L10n.t("一键插入待办任务清单", "Insert a task checklist item"),
                            keys: ["⇧", "⌘", "L"]
                        )

                        OnboardingTipRow(
                            icon: "arrowtriangle.down.fill",
                            text: L10n.t("悬停标题左侧小三角，折叠内容", "Hover left of headings to collapse"),
                            keys: ["▾"]
                        )
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        }
    }

    // MARK: - 底部导航按钮

    private var bottomNavigationBar: some View {
        HStack(spacing: 10) {
            if state.step > 0 {
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        state.step -= 1
                    }
                } label: {
                    Text(L10n.t("上一步", "Back"))
                        .font(.custom("PingFang SC", size: 13.5).weight(.medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(height: 38)
                        .padding(.horizontal, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                if state.step < totalSteps - 1 {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        state.step += 1
                    }
                } else {
                    finishOnboarding(createIfEmpty: true)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(primaryButtonTitle)
                        .font(.custom("PingFang SC", size: 14).weight(.semibold))
                    if state.step < totalSteps - 1 {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor)
                )
                .shadow(color: Color.accentColor.opacity(0.26), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    private var primaryButtonTitle: String {
        switch state.step {
        case 0: return L10n.t("开始配置", "Get Started")
        case 1: return L10n.t("下一步", "Continue")
        default: return L10n.t("开始使用", "Start Using")
        }
    }

    private func finishOnboarding(createIfEmpty: Bool) {
        if createIfEmpty && store.notes.isEmpty && store.scanDirectoryNotes().isEmpty {
            _ = store.createTodayDatedNote()
        }
        withAnimation(.easeInOut(duration: 0.22)) {
            store.hasCompletedOnboarding = true
        }
        onComplete()
    }

    private func handleMarkdownDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    guard let fileURL = url else { return }
                    Task { @MainActor in
                        let ext = fileURL.pathExtension.lowercased()
                        if ext == "md" || ext == "markdown" {
                            _ = store.addFiles(urls: [fileURL])
                        }
                    }
                }
            }
        }
        return accepted
    }
}

// MARK: - 引导页轻量视觉组件

private struct OnboardingSectionCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.raycastTopCapsuleFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

private struct OnboardingFeatureRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.13))
                    .frame(width: 34, height: 34)
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.custom("PingFang SC", size: 13.5).weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.custom("PingFang SC", size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.raycastTopCapsuleFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
        )
    }
}

private struct OnboardingTipRow: View {
    let icon: String
    let text: String
    let keys: [String]

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .center)

            Text(text)
                .font(.custom("PingFang SC", size: 12.5))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)

            Spacer(minLength: 6)

            ShortcutKeycaps(keys: keys)
        }
    }
}
