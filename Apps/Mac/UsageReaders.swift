import Foundation
import PanelKit
import Security

/// Reads AI usage limits on this Mac:
/// - Claude: uses Claude Code's own sign-in (Keychain item "Claude Code-credentials",
///   or ~/.claude/.credentials.json) to ask Anthropic for the plan's 5-hour and weekly usage.
/// - Antigravity: runs `agy usage --json` (Antigravity CLI 1.5.22 or newer).
/// Nothing is stored; the token is only ever sent to api.anthropic.com.
enum UsageReaders {
    static func readAll() async -> [UsageSection] {
        async let claude = readClaude()
        async let agy = readAntigravity()
        return await [claude] + agy
    }

    // MARK: Claude

    static func readClaude() async -> UsageSection {
        let failed = { (why: String) in
            UsageSection(tool: .claude, meters: [], problem: why)
        }
        guard let token = claudeToken() else {
            return failed("Couldn't find a Claude Code sign-in. Run `claude` in Terminal and log in.")
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.timeoutInterval = 20
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-code/2.1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200: return try AIUsageParsing.claude(data)
            case 401: return failed("Claude sign-in expired. Run `claude` once to refresh it.")
            case 429: return failed("Anthropic is rate-limiting usage checks; trying again later.")
            default: return failed("Claude usage check failed (HTTP \(code)).")
            }
        } catch {
            return failed("Claude usage check failed: \(error.localizedDescription)")
        }
    }

    static func claudeToken() -> String? {
        // Keychain first (where Claude Code keeps it on macOS). macOS asks once
        // whether LED Panel may read it; choose "Always Allow".
        // Claude Code saves it under the macOS user name. Other tools can leave
        // stale items with the same service name, so ask for ours by account
        // first and only then take whatever matches.
        for account in [NSUserName(), nil] {
            var query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: "Claude Code-credentials",
                kSecReturnData: true,
                kSecMatchLimit: kSecMatchLimitOne,
            ]
            if let account { query[kSecAttrAccount] = account }
            var item: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data, let t = token(from: data) {
                return t
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".claude")
        if let data = try? Data(contentsOf: dir.appendingPathComponent(".credentials.json")) {
            return token(from: data)
        }
        return nil
    }

    static func token(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = root["claudeAiOauth"] as? [String: Any] else { return nil }
        return oauth["accessToken"] as? String
    }

    // MARK: Antigravity

    static func readAntigravity() async -> [UsageSection] {
        let failed = { (why: String) in
            [UsageSection(tool: .gemini, meters: [], problem: why), UsageSection(tool: .antigravity, meters: [], problem: why)]
        }
        guard let agy = findAgy() else {
            return failed("Couldn't find the Antigravity CLI (agy). Install it from Antigravity, then try again.")
        }
        do {
            let data = try await run(agy, ["usage", "--json"], timeout: 30)
            return try AIUsageParsing.antigravity(data)
        } catch {
            return failed("Antigravity usage check failed. Make sure agy is 1.5.22 or newer and signed in.")
        }
    }

    static func findAgy() -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/agy", "/usr/local/bin/agy", "\(home)/.local/bin/agy",
            "\(home)/.antigravity/bin/agy", "\(home)/bin/agy",
            "/Applications/Gemini.app/Contents/Helpers/agy", "\(home)/Applications/Gemini.app/Contents/Helpers/agy",
            "/Applications/Antigravity.app/Contents/Helpers/agy",
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return hit }
        // Ask a login shell, which sees the user's PATH.
        if let out = try? runSync("/bin/zsh", ["-lc", "command -v agy"]),
           let path = String(data: out, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func runSync(_ exe: String, _ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return data
    }

    static func run(_ exe: String, _ args: [String], timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
                p.environment = env
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(throwing: error); return }
                let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                killer.cancel()
                if p.terminationStatus == 0 { cont.resume(returning: data) } else { cont.resume(throwing: CocoaError(.executableLoad)) }
            }
        }
    }
}
