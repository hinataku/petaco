import Foundation
import CoreGraphics
import AppKit

// 全定型文に対応するグローバルホットキーを CGEventTap で監視し、押されたらペーストを実行する。
// Carbon の RegisterEventHotKey と異なり、XP-Pen 等のデバイスドライバ経由のキーも検出できる。
final class HotkeyManager {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let store: SnippetStore
    private var isSuspended = false
    // CGEventTap コールバック内で NSWorkspace を呼ぶと Windows App 等で誤検出するため、
    // 通知でキャッシュしておく。
    private var cachedFrontmostApp: NSRunningApplication?
    private var appObserver: NSObjectProtocol?
    // 起動時にアクセシビリティ権限が無くタップ作成に失敗した場合の再試行タイマー
    private var retryTimer: Timer?

    // RDP/VM 系アプリ: Cmd+V キー合成が効かないのでクリップボードに置くだけ
    private static let remoteDesktopBundleIDs: Set<String> = [
        "com.microsoft.rdc.macos",
        "com.parallels.desktop",
        "com.vmware.fusion",
        "com.utmapp.UTM",
    ]

    init(store: SnippetStore, historyStore: PasteHistoryStore) {
        self.store = store
        cachedFrontmostApp = NSWorkspace.shared.frontmostApplication
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self?.cachedFrontmostApp = app
            }
        }
        installEventTap()
    }

    private func installEventTap() {
        guard eventTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        eventTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { (_, type, event, userData) -> Unmanaged<CGEvent>? in
                guard let userData else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                // コールバックが遅い・ユーザー操作などで macOS がタップを自動停止することがある。
                // そのままだと以後ホットキーが一切効かなくなるので、すぐに再有効化する。
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    manager.reenableEventTap(reason: type == .tapDisabledByTimeout ? "timeout" : "userInput")
                    return Unmanaged.passUnretained(event)
                }
                return manager.handleEvent(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )

        guard let eventTap else {
            PetacoLog.hotkey.error("CGEventTap の作成に失敗しました。アクセシビリティ権限を確認してください。")
            scheduleRetry()
            return
        }
        retryTimer?.invalidate()
        retryTimer = nil

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
        PetacoLog.hotkey.notice("CGEventTap を登録しました")
    }

    // 権限が付与されるまで定期的にタップ作成をやり直す（アプリ再起動不要にする）
    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.installEventTap()
        }
    }

    private func reenableEventTap(reason: String) {
        guard let eventTap else { return }
        CGEvent.tapEnable(tap: eventTap, enable: true)
        PetacoLog.hotkey.notice("CGEventTap を再有効化しました reason=\(reason, privacy: .public)")
    }

    private func handleEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard !isSuspended else { return Unmanaged.passUnretained(event) }

        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        for snippet in store.snippets {
            guard snippet.keyCode == keyCode,
                  Modifiers(rawValue: snippet.modifiers).matches(flags) else { continue }

            PetacoLog.hotkey.notice("ホットキー一致 keyCode=\(keyCode, privacy: .public)")

            let bundleID = cachedFrontmostApp?.bundleIdentifier ?? ""
            let content = snippet.content
            // タップのコールバック内で重い処理（クリップボード書き込み等）をすると
            // タイムアウトでタップが停止されるため、実処理は次のランループに回してすぐ返す。
            DispatchQueue.main.async {
                if Self.remoteDesktopBundleIDs.contains(bundleID) {
                    // RDP/VM: Cmd+V を送らずクリップボードにだけ置く
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(content, forType: .string)
                    ClipboardMonitor.ignore(changeCount: pasteboard.changeCount)
                } else {
                    PasteManager.paste(text: content, restorePreviousApplication: false)
                }
            }
            return nil // イベントを消費して背後のアプリへ渡さない
        }

        return Unmanaged.passUnretained(event)
    }

    // 現在の snippets に合わせてホットキーを更新する（CGEventTap は常時起動しているため再登録不要）
    func reloadAllHotkeys() {
        isSuspended = false
        // 念のため、停止・未作成のタップをここでも復旧させる
        if let eventTap {
            if !CGEvent.tapIsEnabled(tap: eventTap) {
                reenableEventTap(reason: "reload")
            }
        } else {
            installEventTap()
        }
    }

    // キー入力キャプチャ中はホットキーを無効化する
    func suspendAllHotkeys() {
        isSuspended = true
    }

    deinit {
        retryTimer?.invalidate()
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
    }
}
