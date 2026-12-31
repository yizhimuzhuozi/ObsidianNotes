import AppKit
import Foundation
import SwiftUI

struct ScheduledTaskReminder: Identifiable, Equatable {
    let id: String
    let task: CalendarTaskItem
    let dueDate: String
    let dueTime: String?
    let isExactTime: Bool

    static func == (lhs: ScheduledTaskReminder, rhs: ScheduledTaskReminder) -> Bool {
        lhs.id == rhs.id
    }
}

/// 定时任务后台巡检与屏幕右上角原生 Liquid Glass 主动弹窗提醒管理器
@MainActor
final class TaskReminderManager: ObservableObject {
    static let shared = TaskReminderManager()

    @Published var activeReminders: [ScheduledTaskReminder] = []

    /// 点击提醒卡片的「查看」时由 AppDelegate 回调定位到主窗口对应笔记任务行
    var onOpenTask: ((CalendarTaskItem) -> Void)?

    private var timer: Timer?
    private var panelController: TaskReminderPanelController?
    private let deliveredKey = "ObsidianNotes.deliveredTaskReminders.v1"
    private var deliveredIDs: [String] = []
    private var deliveredSet: Set<String> = []
    private var isStarted = false

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: deliveredKey) {
            deliveredIDs = saved
            deliveredSet = Set(saved)
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        // 启动后延迟 3.5 秒首次检查（避开冷启动视觉竞争），之后每 20 秒轻量巡检一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            self?.checkNow()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 20.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkNow()
            }
        }
    }

    func checkNow() {
        guard PinnedNotesStore.shared.hasCompletedOnboarding else { return }
        // 截屏模式不触发真实提醒干扰
        if CommandLine.arguments.contains("--snapshot") { return }

        let now = Date()
        let cal = Calendar.current
        let todayKey = CalendarStatsEngine.dateKey(from: now)
        let currentHour = cal.component(.hour, from: now)

        let stats = CalendarStatsEngine.scan(store: PinnedNotesStore.shared)
        var newlyTriggered: [ScheduledTaskReminder] = []

        let dateTimeFmt = DateFormatter()
        dateTimeFmt.dateFormat = "yyyy-MM-dd HH:mm"

        for (dayKey, summary) in stats {
            for task in summary.due {
                guard !task.isCompleted else { continue }
                let dueDate = task.dueDate ?? dayKey
                let dueTime = task.dueTime
                let reminderID = "\(task.sourceURL.standardizedFileURL.path)|\(dueDate)|\(dueTime ?? "allday")|\(task.text)"
                if deliveredSet.contains(reminderID) { continue }
                if activeReminders.contains(where: { $0.id == reminderID }) { continue }

                if let timeStr = dueTime, !timeStr.isEmpty {
                    // 精确到分钟的定时任务：到点触发（若开机时刚错过 18 小时内也补弹一次）
                    if let targetDate = dateTimeFmt.date(from: "\(dueDate) \(timeStr)") {
                        let elapsed = now.timeIntervalSince(targetDate)
                        if elapsed >= 0 && elapsed <= 18 * 3600 {
                            newlyTriggered.append(
                                ScheduledTaskReminder(
                                    id: reminderID,
                                    task: task,
                                    dueDate: dueDate,
                                    dueTime: timeStr,
                                    isExactTime: true
                                )
                            )
                        }
                    }
                } else {
                    // 按天到期任务：当天上午 09:00 后汇总提醒一次
                    if dueDate == todayKey && currentHour >= 9 {
                        newlyTriggered.append(
                            ScheduledTaskReminder(
                                id: reminderID,
                                task: task,
                                dueDate: dueDate,
                                dueTime: nil,
                                isExactTime: false
                            )
                        )
                    }
                }
            }
        }

        guard !newlyTriggered.isEmpty else { return }

        // 精确时间提醒排在最前
        newlyTriggered.sort { lhs, rhs in
            if lhs.isExactTime != rhs.isExactTime { return lhs.isExactTime }
            return (lhs.dueTime ?? "99:99") < (rhs.dueTime ?? "99:99")
        }

        for item in newlyTriggered {
            markDelivered(item.id)
            activeReminders.append(item)
        }
        presentReminderPanel(playSound: true)
    }

    func showDemoReminderForSnapshot() -> NSPanel? {
        let demoTask = CalendarTaskItem(
            text: L10n.t("参加 Q1 产品评审会并确认交互细节", "Join Q1 product review & confirm UX details"),
            kind: .due,
            isCompleted: false,
            completedDate: nil,
            dueDate: CalendarStatsEngine.dateKey(from: Date()),
            dueTime: "15:30",
            sourceURL: URL(fileURLWithPath: "/tmp/WeeklyPlan.md"),
            sourceTitle: L10n.t("本周计划", "Weekly Plan"),
            taskOrdinal: 0
        )
        activeReminders = [
            ScheduledTaskReminder(
                id: "demo-reminder-1",
                task: demoTask,
                dueDate: demoTask.dueDate ?? "",
                dueTime: demoTask.dueTime,
                isExactTime: true
            )
        ]
        presentReminderPanel(playSound: false)
        return panelController?.panel
    }

    func dismissReminder(_ reminder: ScheduledTaskReminder) {
        activeReminders.removeAll { $0.id == reminder.id }
        if activeReminders.isEmpty {
            panelController?.hide()
        } else {
            panelController?.updateLayout(count: activeReminders.count)
        }
    }

    func dismissAll() {
        activeReminders.removeAll()
        panelController?.hide()
    }

    func openReminderTask(_ reminder: ScheduledTaskReminder) {
        onOpenTask?(reminder.task)
        dismissReminder(reminder)
    }

    /// 直接把磁盘 Markdown 文件中的该任务标记为已完成并附带 ✅ YYYY-MM-DD
    func completeReminderTask(_ reminder: ScheduledTaskReminder) {
        let today = CalendarStatsEngine.dateKey(from: Date())
        mutateTaskLineOnDisk(for: reminder.task) { line in
            var updated = line
            if let range = updated.range(of: #"^(\s*[-*]\s+\[)[ xX\/!-](\]\s+)"#, options: .regularExpression) {
                let prefix = String(updated[range])
                let replacedPrefix = prefix.replacingOccurrences(
                    of: #"\[[ xX\/!-]\]"#,
                    with: "[x]",
                    options: .regularExpression
                )
                updated.replaceSubrange(range, with: replacedPrefix)
            }
            if updated.range(of: #"✅\s*\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil {
                updated = updated.trimmingCharacters(in: .whitespaces) + " ✅ \(today)"
            }
            return updated
        }
        dismissReminder(reminder)
    }

    /// 推迟任务：支持 +15 分钟 或 推迟到明天（保留原具体时间）
    func snoozeReminderTask(_ reminder: ScheduledTaskReminder, minutes: Int? = nil, toTomorrow: Bool = false) {
        let cal = Calendar.current
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        let timeFmt = DateFormatter()
        timeFmt.dateFormat = "HH:mm"

        var nextDateStr = reminder.dueDate
        var nextTimeStr = reminder.dueTime

        if let mins = minutes {
            let target = Date().addingTimeInterval(TimeInterval(mins * 60))
            nextDateStr = dateFmt.string(from: target)
            nextTimeStr = timeFmt.string(from: target)
        } else if toTomorrow {
            let base = cal.startOfDay(for: Date())
            if let tomorrow = cal.date(byAdding: .day, value: 1, to: base) {
                nextDateStr = dateFmt.string(from: tomorrow)
            }
        }

        let newTag = (nextTimeStr != nil && !(nextTimeStr ?? "").isEmpty)
            ? "📅 \(nextDateStr) \(nextTimeStr!)"
            : "📅 \(nextDateStr)"

        mutateTaskLineOnDisk(for: reminder.task) { line in
            if let range = line.range(of: #"(?:📅|⏳)\s*\d{4}-\d{2}-\d{2}(?:\s+\d{2}:\d{2})?"#, options: .regularExpression) {
                var updated = line
                updated.replaceSubrange(range, with: newTag)
                return updated
            }
            return line.trimmingCharacters(in: .whitespaces) + " \(newTag)"
        }
        dismissReminder(reminder)
    }

    private func mutateTaskLineOnDisk(for task: CalendarTaskItem, transform: (String) -> String) {
        let url = task.sourceURL
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return }
        var lines = raw.components(separatedBy: "\n")
        let taskRegex = try? NSRegularExpression(pattern: #"^\s*[-*]\s+\[([ xX\/!-])\]\s+(.+)$"#)

        var ordinal = 0
        var targetLineIndex: Int?
        for (idx, line) in lines.enumerated() {
            let ns = line as NSString
            guard let m = taskRegex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 3 else { continue }
            let body = ns.substring(with: m.range(at: 2))
            let cleaned = CalendarStatsEngine.cleanTaskText(body)
            if let expectedOrdinal = task.taskOrdinal, ordinal == expectedOrdinal, cleaned == task.text {
                targetLineIndex = idx
                break
            }
            if targetLineIndex == nil, cleaned == task.text {
                targetLineIndex = idx
            }
            ordinal += 1
        }

        guard let lineIdx = targetLineIndex else { return }
        lines[lineIdx] = transform(lines[lineIdx])
        let nextRaw = lines.joined(separator: "\n")
        try? nextRaw.write(to: url, atomically: true, encoding: .utf8)
    }

    private func markDelivered(_ id: String) {
        guard deliveredSet.insert(id).inserted else { return }
        deliveredIDs.append(id)
        if deliveredIDs.count > 240 {
            let overflow = deliveredIDs.count - 240
            let dropped = deliveredIDs.prefix(overflow)
            deliveredIDs.removeFirst(overflow)
            for item in dropped {
                deliveredSet.remove(item)
            }
        }
        UserDefaults.standard.set(deliveredIDs, forKey: deliveredKey)
    }

    private func presentReminderPanel(playSound: Bool) {
        if panelController == nil {
            panelController = TaskReminderPanelController(manager: self)
        }
        panelController?.show(count: activeReminders.count)
        if playSound {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }
}

// MARK: - 屏幕右上角无焦点悬浮 Liquid Glass 提醒窗控制器

@MainActor
private final class TaskReminderPanelController {
    let panel: NSPanel
    private let hostingView: NSHostingView<TaskReminderBannerRootView>
    private let cardWidth: CGFloat = 344

    init(manager: TaskReminderManager) {
        let contentView = TaskReminderBannerRootView(manager: manager)
        hostingView = NSHostingView(rootView: contentView)

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: cardWidth, height: 150),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = hostingView
    }

    func show(count: Int) {
        updateLayout(count: count)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    func updateLayout(count: Int) {
        let visibleCount = min(max(count, 1), 3)
        let targetHeight = CGFloat(visibleCount) * 124 + 44
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = visibleFrame.maxX - cardWidth - 18
        let y = visibleFrame.maxY - targetHeight - 16
        panel.setFrame(NSRect(x: x, y: y, width: cardWidth, height: targetHeight), display: true, animate: panel.isVisible)
    }

    func hide() {
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                self?.panel.orderOut(nil)
            }
        })
    }
}

// MARK: - 主动提醒卡片 SwiftUI 视图（遵循无 @State 规范）

private struct TaskReminderBannerRootView: View {
    @ObservedObject var manager: TaskReminderManager

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            ForEach(manager.activeReminders.prefix(3)) { reminder in
                TaskReminderCardView(
                    reminder: reminder,
                    totalCount: manager.activeReminders.count,
                    onOpen: { manager.openReminderTask(reminder) },
                    onComplete: { manager.completeReminderTask(reminder) },
                    onSnooze15m: { manager.snoozeReminderTask(reminder, minutes: 15) },
                    onSnoozeTomorrow: { manager.snoozeReminderTask(reminder, toTomorrow: true) },
                    onDismiss: { manager.dismissReminder(reminder) }
                )
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

private struct TaskReminderCardView: View {
    let reminder: ScheduledTaskReminder
    let totalCount: Int
    let onOpen: () -> Void
    let onComplete: () -> Void
    let onSnooze15m: () -> Void
    let onSnoozeTomorrow: () -> Void
    let onDismiss: () -> Void

    @StateObject private var hovered = LocalState(false)

    private var accentColor: Color {
        reminder.isExactTime
            ? Color(red: 0.90, green: 0.49, blue: 0.13)
            : Color(red: 0.16, green: 0.35, blue: 0.94)
    }

    private var subtitleText: String {
        if let t = reminder.dueTime, !t.isEmpty {
            return L10n.t("\(t) 到点提醒 · \(reminder.task.sourceTitle)", "\(t) Reminder · \(reminder.task.sourceTitle)")
        }
        return L10n.t("今日到期 · \(reminder.task.sourceTitle)", "Due Today · \(reminder.task.sourceTitle)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accentColor.opacity(0.14))
                        .frame(width: 28, height: 28)
                    Image(systemName: reminder.isExactTime ? "bell.badge.fill" : "calendar.badge.clock")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accentColor)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(subtitleText)
                        .font(.custom("PingFang SC", size: 11).weight(.semibold))
                        .foregroundStyle(accentColor)
                        .lineLimit(1)

                    Text(reminder.task.text)
                        .font(.custom("PingFang SC", size: 13.5).weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.94))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.45))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(hovered.value ? 0.08 : 0.04)))
                }
                .buttonStyle(.plain)
                .help(L10n.t("忽略本次提醒", "Dismiss"))
            }

            HStack(spacing: 6) {
                Button(action: onComplete) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                        Text(L10n.t("完成", "Done"))
                            .font(.custom("PingFang SC", size: 11.5).weight(.semibold))
                    }
                    .foregroundStyle(Color(red: 0.15, green: 0.62, blue: 0.18))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(Color(red: 0.15, green: 0.62, blue: 0.18).opacity(0.13)))
                }
                .buttonStyle(.plain)

                if reminder.isExactTime {
                    Button(action: onSnooze15m) {
                        Text(L10n.t("15分钟后", "+15m"))
                            .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                            .foregroundStyle(Color.primary.opacity(0.76))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onSnoozeTomorrow) {
                    Text(L10n.t("改到明天", "Tomorrow"))
                        .font(.custom("PingFang SC", size: 11.5).weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.76))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: onOpen) {
                    Text(L10n.t("查看", "Open"))
                        .font(.custom("PingFang SC", size: 11.5).weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(13)
        .background(ReminderGlassCardBackground(cornerRadius: 18))
        .onHover { hovered.value = $0 }
    }
}

private struct ReminderGlassCardBackground: View {
    var cornerRadius: CGFloat = 18

    var body: some View {
        if #available(macOS 26.0, *) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.clear)
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
        } else {
            ZStack {
                ReminderBlurVisualEffect(cornerRadius: cornerRadius)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: NSColor(name: nil) { app in
                        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                            ? NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.17, alpha: 0.72)
                            : NSColor(calibratedRed: 0.99, green: 0.99, blue: 1.0, alpha: 0.78)
                    }))
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
        }
    }
}

private struct ReminderBlurVisualEffect: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.layer?.cornerRadius = cornerRadius
        nsView.layer?.cornerCurve = .continuous
    }
}
