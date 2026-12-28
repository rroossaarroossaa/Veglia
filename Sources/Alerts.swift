// Where a battery warning goes.
//
//   • This Mac: a notification and a sound. Always.
//   • The user's own Telegram bot: only after they enter its token and a chat id.
//   • The user's own script: only after they pick one. It gets the percentage as the first
//     argument and "low" or "sleep" as the second.
//
// Until the last two are set up Veglia sends nothing anywhere. The channels do not wait for
// each other: a dead network never delays or cancels the warning on the Mac.
//
// The token lives in the Keychain and in memory only. It is part of the request address, so
// network errors are never logged: their text would contain it.

import Cocoa
import Security
import UserNotifications

enum AlertKind: String { case low, sleep }

/// The Telegram token in the user's login Keychain.
enum TokenStore {
    static var service = (Bundle.main.bundleIdentifier ?? "com.rosathings.veglia") + ".telegram"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "bot-token"]
    }

    static func save(_ token: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// May wait for the user: after an update macOS can ask to allow access. Never call on main.
    static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove() { SecItemDelete(query as CFDictionary) }
}

enum Telegram {
    #if TESTING
    static var base = ProcessInfo.processInfo.environment["VEGLIA_FAKE_TELEGRAM"] ?? "https://api.telegram.org"
    #else
    static let base = "https://api.telegram.org"
    #endif

    // Ephemeral: the address with the token must not end up in a cache on disk.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        c.timeoutIntervalForResource = 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    static func validToken(_ s: String) -> Bool {
        s.range(of: "^[0-9]+:[A-Za-z0-9_-]{20,}$", options: .regularExpression) != nil
    }
    static func validChat(_ s: String) -> Bool {
        s.range(of: "^(-?[0-9]+|@[A-Za-z0-9_]+)$", options: .regularExpression) != nil
    }

    /// Returns at once; `done` arrives on the main thread, in 15 seconds at the latest.
    static func send(_ text: String, token: String, chat: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard validToken(token), validChat(chat), let url = URL(string: "\(base)/bot\(token)/sendMessage") else {
            DispatchQueue.main.async { done(false) }
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["chat_id": chat, "text": text])
        session.dataTask(with: request) { _, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async { done(ok) }
        }.resume()
    }
}

enum UserScript {
    static let limit: TimeInterval = 30

    /// Runs in the background; a script that hangs is stopped after 30 seconds.
    static func run(_ path: String, percent: Int, kind: AlertKind) {
        let p = Process()
        let args = [String(percent), kind.rawValue]
        if FileManager.default.isExecutableFile(atPath: path) {
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
        } else {
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = [path] + args
        }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { NSLog("Veglia: could not run the battery script"); return }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) { if p.isRunning { p.terminate() } }
    }
}

final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Alerts()

    private static let chatKey = "telegramChat"
    private static let scriptKey = "batteryScript"

    private var token: String?
    private(set) var chat: String? {
        get { UserDefaults.standard.string(forKey: Self.chatKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.chatKey) }
    }
    var script: String? {
        get { UserDefaults.standard.string(forKey: Self.scriptKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.scriptKey) }
    }
    var telegramOn: Bool { chat != nil }

    /// Called at launch. Asks to allow notifications (only on a Mac with a battery) and reads
    /// the token ahead of time, so that a warning never waits for the Keychain.
    func start() {
        #if TESTING
        token = ProcessInfo.processInfo.environment["VEGLIA_FAKE_TOKEN"]
        #else
        if Power.read() != nil {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        #endif
        guard telegramOn else { return }
        DispatchQueue.global().async {
            let value = TokenStore.load()
            DispatchQueue.main.async { if self.token == nil { self.token = value } }
        }
    }

    func connectTelegram(token: String, chat: String) -> Bool {
        guard TokenStore.save(token) else { return false }
        self.token = token
        self.chat = chat
        return true
    }

    func disconnectTelegram() {
        TokenStore.remove()
        token = nil
        chat = nil
    }

    static func text(_ kind: AlertKind, percent: Int) -> String {
        String(format: L.t(kind == .low ? .batteryLow : .batterySleep), percent)
    }

    func send(_ kind: AlertKind, percent: Int) {
        let text = Self.text(kind, percent: percent)
        onThisMac(text, urgent: kind == .sleep || percent <= 20)
        if let token = token, let chat = chat { Telegram.send("🔋 " + text, token: token, chat: chat) }
        if let script = script { UserScript.run(script, percent: percent, kind: kind) }
    }

    private func onThisMac(_ text: String, urgent: Bool) {
        #if TESTING
        print("TEST mac: \(text)"); fflush(stdout)
        #else
        // The screen may be off or the lid closed, so the sound matters more than the banner.
        for i in 0..<(urgent ? 3 : 1) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.5) {
                (NSSound(named: "Sosumi")?.copy() as? NSSound)?.play()
            }
        }
        let content = UNMutableNotificationContent()
        content.title = "Veglia"
        content.body = text
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "battery", content: content, trigger: nil))
        #endif
    }

    /// Show the banner even while Veglia's own menu or window is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
}
