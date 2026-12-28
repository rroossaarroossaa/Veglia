// Tests for the sleep rule, the battery warnings and the lid guard. Run: tests/run.sh
import Foundation
var failed = 0
func expect(_ ok: Bool, _ name: String) { print((ok ? "ok    " : "FAIL  ") + name); if !ok { failed += 1 } }
func agents(_ list: String, off: Set<String> = []) -> [String] { AgentScan.running(in: list, disabled: off) }

expect(agents("ttys001  /Users/x/.local/bin/claude --resume abc --channels plugin:telegram") == ["Claude Code"], "chat bot session in a terminal counts")
expect(agents("ttys032  claude --resume abc") == ["Claude Code"], "short name in a terminal counts")
expect(agents("??       claude -p --input-format stream-json --system-prompt x") == [], "background claude -p does not count")
expect(agents("??       claude -p x\nttys003  claude") == ["Claude Code"], "background and terminal together: counts")
expect(agents("??       /x/claude --chrome-native-host") == [], "Chrome bridge does not count")
expect(agents("ttys004  -zsh\nttys004  vim claude.md\nttys004  /bin/zsh -c claude") == [], "empty terminal does not count")
expect(agents("ttys005  node /opt/homebrew/bin/gemini.js --x") == ["Gemini CLI"], "node script recognised")
expect(agents("??       node /opt/homebrew/bin/gemini.js") == [], "node script without a terminal does not count")
expect(agents("ttys006  claude", off: ["claude"]) == [], "unticked agent does not count")
expect(agents("") == [], "empty list")
expect(AgentScan.known.count == 16, "all 16 agents are known")

// Live: a real terminal session has a tty in `ps`; compare with an independent count.
let list = AgentScan.processList()
expect(list != nil, "ps answers")
print("live:", agents(list ?? ""))

let t0 = Date(timeIntervalSince1970: 0)
func r(_ p: Int, battery: Bool = true, closed: Bool = true) -> PowerReading { PowerReading(onBattery: battery, percent: p, lidClosed: closed) }

// Battery warnings
func run(_ steps: [PowerReading?], holding: Bool = true) -> [Int] { var a = BatteryAlerts(); return steps.compactMap { a.step($0, holding: holding) } }
let down = stride(from: 100, through: 1, by: -1)
expect(run(down.map { r($0, closed: false) }) == [40, 30, 20, 15], "open lid, 100 to 1 %: 40, 30, 20, 15 once each")
expect(run(down.map { r($0) }) == [40, 30, 20, 15], "closed lid: the same")
expect(run(down.map { r($0, battery: false) }) == [], "on the charger: silence")
expect(run(down.map { r($0) }, holding: false) == [], "Veglia is not holding: silence")
expect(run([r(25), r(25), r(24)]) == [30], "start at 25 %: one warning")
expect(run([r(35), r(35, battery: false), r(35)]) == [40, 40], "charger in and out: counts again")
expect(run([r(35), nil, r(35)]) == [40], "unreadable battery does not repeat a warning")
expect(run([r(30), r(31), r(30)]) == [30], "wobbling charge does not repeat a warning")

// Closed lid at 15 %
var g = LidGuard()
expect(g.step(r(16), working: true, now: t0) == .none, "16 %: nothing")
expect(g.step(r(15), working: true, now: t0) == .announce && !g.paused, "15 %: last warning first")
expect(g.step(r(15), working: true, now: t0 + 30) == .none && !g.paused, "not sooner than a minute")
expect(g.step(r(15), working: true, now: t0 + 60) == .sleep && g.paused, "a minute later: sleep")
expect(g.step(r(14), working: true, now: t0 + 65) == .none && g.paused, "no second sleep")
expect(g.step(nil, working: true, now: t0 + 70) == .none && g.paused, "unreadable battery changes nothing")
expect(g.step(r(14, closed: false), working: true, now: t0 + 90) == .none && !g.paused, "lid opened: holds again")
g = LidGuard(); _ = g.step(r(9), working: true, now: t0)
expect(g.step(r(9, battery: false), working: true, now: t0 + 30) == .none && !g.paused, "charger within the minute: no sleep")
expect(g.step(r(9), working: true, now: t0 + 70) == .announce, "unplugged again: a new minute")
g = LidGuard()
expect(g.step(r(5, closed: false), working: true, now: t0) == .none, "open lid: never interferes")
expect(g.step(r(5), working: false, now: t0) == .none, "lid mode off or no work: never interferes")

// Texts
for (lang, t) in L.tables { for k in [L.Key.batteryLow, .batterySleep] {
    let s = String(format: t[k]!, 15); if !s.contains("15") || !s.contains("%") || s.contains("%%") { expect(false, "text \(lang) \(k): \(s)") } } }
expect(Telegram.validToken("123456:" + String(repeating: "a", count: 35)) && !Telegram.validToken("1:a/../x?") && !Telegram.validToken(""), "token shape checked")
expect(Telegram.validChat("-100123") && Telegram.validChat("@name") && !Telegram.validChat("1 2"), "chat id shape checked")

// Keychain: a dummy under a test name, removed right away
TokenStore.service = "com.rosathings.veglia.unit-test.telegram"
expect(TokenStore.save("one") && TokenStore.load() == "one", "Keychain keeps the token")
expect(TokenStore.save("two") && TokenStore.load() == "two", "Keychain replaces the token")
TokenStore.remove(); expect(TokenStore.load() == nil, "Keychain forgets the token")

// Telegram against a local stand-in (port from the environment)
if let port = ProcessInfo.processInfo.environment["FAKE_PORT"] {
    let token = "123456:" + String(repeating: "a", count: 35)
    func ask(_ base: String) -> (Bool, returned: Double, done: Double) {
        Telegram.base = base; var res: Bool?; let t = Date()
        Telegram.send("test 20%", token: token, chat: "42") { res = $0 }
        let returned = Date().timeIntervalSince(t)
        while res == nil && Date().timeIntervalSince(t) < 25 { RunLoop.main.run(until: Date() + 0.05) }
        return (res ?? true, returned, Date().timeIntervalSince(t))
    }
    var a = ask("http://127.0.0.1:\(port)/ok"); expect(a.0, "message delivered")
    a = ask("http://127.0.0.1:\(port)/deny"); expect(!a.0, "refused token reported")
    a = ask("http://127.0.0.1:1"); expect(!a.0 && a.done < 3, "no network: fails at once")
    a = ask("http://127.0.0.1:\(port)/hang"); expect(!a.0 && a.returned < 0.2 && a.done < 16, "silent server: gives up after \(Int(a.done)) s, caller not blocked")
}
print("live power:", Power.read().map { "\($0)" } ?? "none")
expect(L.tables.count == 20 && L.tables.values.allSatisfy { t in L.Key.allCases.allSatisfy { t[$0] != nil } }, "menu complete in 20 languages")
print(failed == 0 ? "ALL PASSED" : "\(failed) FAILED"); exit(failed == 0 ? 0 : 1)
