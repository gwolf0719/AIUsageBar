import Foundation

// 官方 agy CLI 與 Antigravity App 的登入分開。CLI 只支援目前登入帳號；
// 不讀取、複製或寫入 OAuth/keychain token，不在背景切換帳號。
struct AgyProvider: Provider {
    let id = "agy", short = "AGY", title = "Antigravity CLI（agy 官方用量）"
    let login = LoginAction.terminal(title: "Antigravity CLI 手動登入", command: "agy login")
    static let switchLogin = LoginAction.terminal(title: "Antigravity CLI 手動切換", command: "if agy login --status; then agy logout && agy login; else agy login; fi")

    private static var executable: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func run(_ args: [String]) throws -> String {
        guard let path = executable else { throw UsageError("尚未安裝 agy CLI") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // CLI 只用自己已保存的 Google OAuth，避免外部 API key / ADC 改變額度來源。
        var env = ProcessInfo.processInfo.environment
        for key in ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENAI_USE_VERTEXAI", "GOOGLE_GENAI_USE_ENTERPRISE", "GOOGLE_APPLICATION_CREDENTIALS"] {
            env.removeValue(forKey: key)
        }
        process.environment = env
        do { try process.run() } catch { throw UsageError("無法啟動 agy CLI") }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else {
            throw UsageError(args.first == "login" ? "尚未確認 agy 登入，請手動登入" : "agy 用量查詢失敗，請稍後更新", needsLogin: args.first == "login")
        }
        return text
    }

    static func email(fromStatus status: String) -> String? {
        guard let line = status.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Signed in as ") }),
              let candidate = line.dropFirst("Signed in as ".count).split(separator: " ").first
        else { return nil }
        return normalizeEmail(String(candidate))
    }

    static func normalizeEmail(_ value: String) -> String? {
        let email = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.count <= 254, email.range(of: #"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil else { return nil }
        return email
    }

    static func currentEmail() throws -> String? {
        email(fromStatus: try run(["login", "--status"]))
    }

    func fetch() async throws -> Snapshot {
        guard let before = try Self.currentEmail() else {
            throw UsageError("agy 未回傳可辨識的 Google 帳號", needsLogin: true)
        }
        let text = try Self.run(["usage", "--json"])
        // 查詢前後皆確認同一帳號，避免手動切換的競態把額度歸到錯的人。
        guard try Self.currentEmail() == before else {
            throw UsageError("agy 帳號已變更，請重新更新")
        }
        guard let body = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { throw UsageError("agy 用量格式不符") }
        return try Self.parse(body, email: before)
    }

    static func parse(_ body: Any, email: String, now: Date = Date()) throws -> Snapshot {
        guard let root = body as? [String: Any], root["status"] as? String == "SUCCESS",
              let command = root["command"] as? [String: Any], command["name"] as? String == "usage",
              let data = command["data"] as? [String: Any], let groups = data["groups"] as? [[String: Any]],
              let account = normalizeEmail(email)
        else { throw UsageError("agy 沒有回傳 Google 訂閱額度") }
        var windows: [UsageWindow] = []
        for group in groups {
            guard let rawName = group["name"] as? String else { continue }
            let name = rawName == "Gemini Models" ? "Gemini" : rawName == "Claude and GPT models" ? "Claude / GPT" : rawName
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                let span: String
                switch bucket["window"] as? String {
                case "5h": span = "5 小時"
                case "weekly": span = "每週"
                default: continue
                }
                let off = bucket["disabled"] as? Bool == true
                let reset = (bucket["reset_time"] as? String).flatMap(parseISO)
                guard let f = double(bucket["remaining_fraction"]), f.isFinite, (0...1).contains(f) else {
                    if off { windows.append(UsageWindow(name: span, usedPercent: 0, resetsAt: reset, headline: false, group: name, disabled: true)) }
                    continue
                }
                windows.append(UsageWindow(name: span, usedPercent: (1-f)*100, resetsAt: reset, headline: !off, group: name, disabled: off ? true : nil))
            }
        }
        guard !windows.isEmpty else { throw UsageError("agy 沒有回傳可用的額度視窗") }
        // 群組的順序保留，5 小時列在每週前。
        var ordered: [UsageWindow] = []
        for group in windows.compactMap(\.group).reduce(into: [String](), { if !$0.contains($1) { $0.append($1) } }) {
            ordered += windows.filter { $0.group == group }.sorted { $0.name == "5 小時" && $1.name != "5 小時" }
        }
        return Snapshot(plan: nil, windows: ordered, fetchedAt: now, account: account, accountKey: account)
    }
}
