import AppKit
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        PasteManager.startTrackingPasteTarget()

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { _, _ in }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "ペタコ")
            button.action = #selector(handleClick)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item

        UpdateChecker.shared.start()

        // ウィンドウが用意された後にデリゲートをセットする
        DispatchQueue.main.async {
            self.attachWindowDelegate()
        }
    }

    private func attachWindowDelegate() {
        guard let window = NSApp.windows.first(where: { !($0 is NSPanel) }) else { return }
        window.delegate = self
    }

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showMenu()
        } else {
            showMainWindow()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "ペタコを開く", action: #selector(showMainWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(NSMenuItem.separator())
        let checker = UpdateChecker.shared
        if let version = checker.availableVersion {
            let updateItem = NSMenuItem(title: "新しいバージョン \(version) をダウンロード…", action: #selector(openReleasePage), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }
        let checkItem = NSMenuItem(title: "アップデートを確認…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkItem.target = self
        menu.addItem(checkItem)
        let versionItem = NSMenuItem(title: "バージョン \(checker.currentVersion)", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        menu.addItem(quitItem)
        if let button = statusItem?.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
        }
    }

    @objc private func checkForUpdates() {
        UpdateChecker.shared.check(userInitiated: true)
    }

    @objc private func openReleasePage() {
        UpdateChecker.shared.openReleasePage()
    }

    @objc private func showMainWindow() {
        guard let window = NSApp.windows.first(where: { !($0 is NSPanel) }) else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // 赤い閉じるボタンでアプリを終了せず非表示にする
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    // アプリがアクティブな状態でも通知バナーを表示する
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
}
