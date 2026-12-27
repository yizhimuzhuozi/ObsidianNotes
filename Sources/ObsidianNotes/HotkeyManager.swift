import Carbon
import Foundation

@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var currentConfig: HotkeyConfig?
    private var callback: (() -> Void)?

    private init() {}

    @discardableResult
    func register(config: HotkeyConfig, onTrigger: @escaping () -> Void) -> Bool {
        unregister()
        currentConfig = config
        callback = onTrigger

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.callback?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )

        guard status == noErr else { return false }

        let hotKeyID = EventHotKeyID(signature: OSType(0x4F424E54), id: 1) // "OBNT"
        let regStatus = RegisterEventHotKey(
            config.keyCode,
            config.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if regStatus != noErr {
            unregister()
            return false
        }
        return true
    }

    /// 录制新快捷键前临时挂起已注册的全局热键，避免按下原热键直接隐藏窗口
    func suspend() {
        unregister()
    }

    /// 取消录制后恢复原先的全局热键
    @discardableResult
    func resume() -> Bool {
        guard let config = currentConfig, let cb = callback else { return false }
        return register(config: config, onTrigger: cb)
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
