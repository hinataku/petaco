import Foundation
import AppKit
import UserNotifications

// GitHub Releases の最新版と現在のバージョンを比較し、新しい版があれば知らせる。
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    private static let latestReleaseAPI = URL(string: "https://api.github.com/repos/hinataku/petaco/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/hinataku/petaco/releases/latest")!
    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let notifiedVersionKey = "updateNotifiedVersion"

    /// 新しいバージョンが見つかったときだけ値が入る（例: "1.2.0"）
    @Published private(set) var availableVersion: String?
    @Published private(set) var releaseURL: URL = UpdateChecker.releasesPage

    private var timer: Timer?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// 起動時に1回チェックし、その後は定期的にチェックする
    func start() {
        guard timer == nil else { return }
        check(userInitiated: false)
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            self?.check(userInitiated: false)
        }
    }

    /// userInitiated=true（メニューから手動確認）のときは「最新です」なども表示する
    func check(userInitiated: Bool) {
        var request = URLRequest(url: Self.latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.handleResponse(data: data, response: response, error: error, userInitiated: userInitiated)
            }
        }.resume()
    }

    private func handleResponse(data: Data?, response: URLResponse?, error: Error?, userInitiated: Bool) {
        if let error {
            if userInitiated { showAlert(title: "アップデートを確認できませんでした", message: error.localizedDescription) }
            return
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let data,
              let release = try? JSONDecoder().decode(Release.self, from: data) else {
            if userInitiated { showAlert(title: "アップデートを確認できませんでした", message: "公開されているリリースが見つかりません。") }
            return
        }
        let latest = Self.normalize(release.tagName)

        if Self.isVersion(latest, newerThan: currentVersion) {
            availableVersion = latest
            releaseURL = URL(string: release.htmlURL) ?? Self.releasesPage
            notifyOnce(version: latest)
            if userInitiated { promptToOpenRelease(version: latest) }
        } else {
            availableVersion = nil
            if userInitiated {
                showAlert(title: "ペタコは最新です", message: "現在のバージョン \(currentVersion) が最新です。")
            }
        }
    }

    func openReleasePage() {
        NSWorkspace.shared.open(releaseURL)
    }

    // MARK: - 表示

    private func notifyOnce(version: String) {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.notifiedVersionKey) != version else { return }
        defaults.set(version, forKey: Self.notifiedVersionKey)

        let content = UNMutableNotificationContent()
        content.title = "ペタコの新しいバージョンがあります"
        content.body = "バージョン \(version) が公開されました（現在 \(currentVersion)）。メニューバーのペタコから更新できます。"
        let request = UNNotificationRequest(identifier: "petaco-update", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func promptToOpenRelease(version: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "新しいバージョン \(version) があります"
        alert.informativeText = "現在のバージョンは \(currentVersion) です。ダウンロードページを開きますか？"
        alert.addButton(withTitle: "ダウンロードページを開く")
        alert.addButton(withTitle: "あとで")
        if alert.runModal() == .alertFirstButtonReturn {
            openReleasePage()
        }
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    // MARK: - バージョン比較

    private static func normalize(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let l = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let r = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(l.count, r.count) {
            let a = i < l.count ? l[i] : 0
            let b = i < r.count ? r[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    private struct Release: Decodable {
        let tagName: String
        let htmlURL: String

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
        }
    }
}
