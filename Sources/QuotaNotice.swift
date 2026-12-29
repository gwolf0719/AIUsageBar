import Foundation

// 通知鍵只使用未翻譯的名稱。沒有重置時間時須實測回滿才視為新週期。
struct QuotaNotice {
    static func canNotify(fetched: Date, loginStarted: Date, pending: Bool, now: Date) -> Bool {
        // 等候同一帳號重新登入或取消最多五分鐘，仍只用登入動作之後取得的資料。
        fetched >= loginStarted && (!pending || now.timeIntervalSince(loginStarted) >= 300)
    }

    var sent: [String: String]
    var pending: [String: String] = [:]
    var titles: [String] = []

    init(snapshot: Snapshot, account: String, preferences: Preferences, previous: [String: String], now: Date) {
        sent = previous.filter { !$0.key.contains("@") }
        guard snapshot.accountKey == account else { return }
        for window in snapshot.windows where window.disabled != true {
            let key = quotaWarningKey(account, window.stableTitle)
            if window.resetsAt == nil && window.remaining >= 100 && sent[key] == "unknown" {
                sent.removeValue(forKey: key)
            }
            if let reset = window.resetsAt, reset <= now { continue }
            guard preferences.warn(window.remaining) else { continue }
            let cycle = window.resetsAt.map { String(Int($0.timeIntervalSince1970)) } ?? "unknown"
            guard sent[key] != cycle, pending[key] == nil else { continue }
            pending[key] = cycle
            titles.append("\(window.title) \(percentText(window.remaining))")
        }
    }
}
