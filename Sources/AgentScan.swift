// Which coding agents are working right now. Kept apart from the menu so the rule can be
// tested on its own, without launching the app.
//
// The rule: an agent counts when it lives in a terminal (its process has a controlling tty).
// It counts even while it silently waits for the next message: a session that answers a chat
// bot must not go quiet. Background helpers without a terminal (`claude -p` started by a
// service, the Chrome bridge) do not count, otherwise the Mac would never sleep.

import Foundation

enum AgentScan {
    /// Known command-line agents: settings id, menu name, process names.
    /// A process name is the basename of the first word of the command line, or of the
    /// second word for node/python/bun scripts (so `node …/gemini.js` is recognised as gemini).
    static let known: [(id: String, name: String, procs: [String])] = [
        ("claude",   "Claude Code",         ["claude"]),
        ("codex",    "Codex CLI",           ["codex"]),
        ("gemini",   "Gemini CLI",          ["gemini"]),
        ("copilot",  "GitHub Copilot CLI",  ["copilot", "github-copilot-cli"]),
        ("cursor",   "Cursor Agent",        ["cursor-agent"]),
        ("aider",    "Aider",               ["aider"]),
        ("opencode", "OpenCode",            ["opencode"]),
        ("amp",      "Amp",                 ["amp"]),
        ("goose",    "Goose",               ["goose"]),
        ("qwen",     "Qwen Code",           ["qwen"]),
        ("kimi",     "Kimi CLI",            ["kimi"]),
        ("grok",     "Grok CLI",            ["grok"]),
        ("continue", "Continue CLI",        ["cn"]),
        ("kiro",     "Kiro CLI",            ["kiro-cli", "kiro"]),
        ("crush",    "Crush",               ["crush"]),
        ("cline",    "Cline CLI",           ["cline"]),
    ]

    private static let interpreters: Set<String> = ["node", "python", "python3", "bun", "deno", "uv", "npx"]

    /// The process list: terminal and command line. nil when `ps` failed, so the caller can
    /// keep its previous answer instead of letting the Mac fall asleep over a hiccup.
    static func processList() -> String? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "tty=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        do { try ps.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        guard ps.terminationStatus == 0, !data.isEmpty else { return nil }
        // Lenient decoding: one odd byte in someone's arguments must not hide every agent.
        return String(decoding: data, as: UTF8.self)
    }

    /// Menu names of the agents found in `list`, minus the ones the user unticked.
    static func running(in list: String, disabled: Set<String>) -> [String] {
        var seen = Set<String>()
        for line in list.split(separator: "\n") {
            let tokens = line.split(separator: " ", maxSplits: 3)
            guard tokens.count > 1 else { continue }
            // "??" (or "-") in the first column means there is no terminal behind the process.
            if tokens[0].hasPrefix("?") || tokens[0] == "-" { continue }
            if line.contains("chrome-native-host") { continue }
            let first = (String(tokens[1]) as NSString).lastPathComponent
            seen.insert(first)
            if interpreters.contains(first), tokens.count > 2 {
                let second = (String(tokens[2]) as NSString).lastPathComponent
                seen.insert((second as NSString).deletingPathExtension)
            }
        }
        return known
            .filter { !disabled.contains($0.id) && !$0.procs.filter { seen.contains($0) }.isEmpty }
            .map { $0.name }
    }
}
