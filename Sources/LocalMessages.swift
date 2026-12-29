import Foundation

/// 只在顯示時翻譯。帳號識別、已存快照、重置提醒的去重鍵都沿用原文。
func localMessage(_ source: String) -> String {
    func text(_ en: String, _ ja: String) -> String { L(source, en, ja) }

    switch source {
    case "無法備份目前登入，已停止切換": return text("Could not back up the current sign-in. Account switch cancelled.", "現在のログイン情報を保存できないため、切り替えを中止しました。")
    // 服務、CLI 登入及帳號名稱
    case "ChatGPT（Codex CLI）": return text("ChatGPT (Codex CLI)", source)
    case "Claude（Claude Code CLI）": return text("Claude (Claude Code CLI)", source)
    case "Gemini（Antigravity App）": return text("Gemini (Antigravity App)", source)
    case "Antigravity CLI（agy 官方用量）": return text("Antigravity CLI (official agy usage)", "Antigravity CLI（agy 公式の使用状況）")
    case "agy 官方用量": return text("Official agy usage", "agy 公式の使用状況")
    case "登入 ChatGPT（Codex CLI）": return text("Sign in to ChatGPT (Codex CLI)", "ChatGPT にログイン（Codex CLI）")
    case "登入 Claude（Claude Code CLI）": return text("Sign in to Claude (Claude Code CLI)", "Claude にログイン（Claude Code CLI）")
    case "Antigravity CLI 手動登入": return text("Sign in to Antigravity CLI manually", "Antigravity CLI に手動でログイン")
    case "Antigravity CLI 手動切換": return text("Switch Antigravity CLI accounts manually", "Antigravity CLI のアカウントを手動で切り替え")
    case "ChatGPT 帳號": return text("ChatGPT account", "ChatGPT アカウント")
    case "Claude 帳號": return text("Claude account", "Claude アカウント")
    case "目前的帳號": return text("Current account", "現在のアカウント")
    case "AIUsageBar 終端機測試": return text("AIUsageBar Terminal test", "AIUsageBar ターミナルテスト")

    // 本機紀錄與狀態
    case "未登入": return text("Signed out", "未ログイン")
    case "登入已過期": return text("Session expired", "ログインの有効期限切れ")
    case "登入已過期，請重新登入": return text("Session expired. Sign in again.", "有効期限が切れました。再度ログインしてください。")
    case "登入已失效": return text("Session invalid", "ログインが無効です")
    case "不在使用中": return text("Inactive", "未使用")
    case "已重置": return text("Reset", "リセット済み")
    case "待更新": return text("Stale", "要更新")
    case "尚未更新": return text("Not updated yet", "未更新")
    case "尚未取得額度": return text("No quota data yet", "利用枠は未取得です")
    case "資料為本機上次紀錄": return text("Showing the last local record", "前回この端末に保存した記録を表示中")
    case "上次實測，非即時": return text("Last reading · not live", "前回の取得値（リアルタイム更新なし）")
    case "上次實測": return text("Last reading", "前回の取得値")
    case "尚未讀取": return text("Not checked yet", "未取得")
    case "暫不適用": return text("Unavailable", "現在は対象外")
    case "最緊額度": return text("Lowest remaining", "残量最少")
    case "使用中的帳號已變更，稍後會重新查詢": return text("The active account changed. Retrying shortly.", "使用中のアカウントが変わりました。まもなく再取得します。")
    case "連線失敗：網路離線": return text("Connection failed: offline", "接続失敗：オフラインです")
    case "正常": return text("Normal", "正常")
    case "偏高": return text("Elevated", "高め")
    case "嚴重": return text("Critical", "深刻")
    case "未知": return text("Unknown", "不明")
    case "其他 AI 工具": return text("Other AI tools", "その他の AI ツール")

    // 切換帳號
    case "帳號 email 無效或重複": return text("Invalid or duplicate email address", "メールアドレスが無効か重複しています")
    case "找不到這個帳號存下來的登入資料": return text("Saved credentials for this account were not found.", "このアカウントの保存済みログイン情報が見つかりません。")
    case "Claude 正在更新登入，請稍後再切換帳號": return text("Claude is refreshing the session. Switch accounts later.", "Claude のログイン情報を更新中です。しばらくしてから切り替えてください。")
    case "憑證太長，無法安全寫入鑰匙圈": return text("Credentials are too long to save safely in Keychain.", "認証情報が長すぎるため、キーチェーンに安全に保存できません。")
    case "寫入鑰匙圈失敗": return text("Could not save to Keychain.", "キーチェーンに保存できませんでした。")
    case "登入位置無法寫入": return text("Cannot write to the credentials location.", "ログイン情報の保存先に書き込めません。")

    // ChatGPT 與 Claude
    case "ChatGPT 回應格式不符": return text("Unexpected ChatGPT response format", "ChatGPT の応答形式が想定と異なります")
    case "ChatGPT 沒有回傳額度資料": return text("ChatGPT returned no quota data.", "ChatGPT から利用枠のデータが返されませんでした。")
    case "Claude 回應格式不符": return text("Unexpected Claude response format", "Claude の応答形式が想定と異なります")
    case "Claude 沒有回傳額度資料": return text("Claude returned no quota data.", "Claude から利用枠のデータが返されませんでした。")
    case "Claude 正在切換帳號，稍後會重新查詢": return text("Claude is switching accounts. Retrying shortly.", "Claude のアカウントを切り替え中です。まもなく再取得します。")
    case "Claude 登入救援副本無法讀取，請重新登入確認": return text("Cannot read the Claude recovery copy. Sign in again to verify.", "Claude の復旧用コピーを読み込めません。再度ログインして確認してください。")
    case "Claude 新登入已備份，暫時無法寫回，稍後重試": return text("New Claude credentials backed up. Retrying the write later.", "Claude の新しい認証情報をバックアップしました。後で書き込みを再試行します。")
    case "Claude 無法清理登入救援副本": return text("Could not remove the Claude recovery copy.", "Claude の復旧用コピーを削除できませんでした。")
    case "Claude 登入位置或備援目錄無法寫入，未自動換新": return text("Cannot write to the Claude credentials or backup folder. Automatic refresh skipped.", "Claude の認証情報またはバックアップ先に書き込めないため、自動更新を見送りました。")
    case "Claude 換新登入的回應格式不符": return text("Unexpected Claude session refresh response", "Claude のログイン更新時の応答形式が想定と異なります")
    case "Claude 登入已被其他程式更新，已略過寫回": return text("Another app updated the Claude credentials. Write skipped.", "別のアプリが Claude の認証情報を更新したため、書き込みを見送りました。")
    case "Claude 登入更新後無法儲存，請重新登入": return text("Could not save the refreshed Claude credentials. Sign in again.", "更新した Claude の認証情報を保存できません。再度ログインしてください。")
    case "Claude 已更新登入，但無法清理救援副本": return text("Claude credentials updated. Could not remove the recovery copy.", "Claude の認証情報を更新しました。復旧用コピーは削除できませんでした。")

    // agy 及舊版 Antigravity
    case "尚未以此帳號登入 agy 查詢": return text("Sign in to agy with this account to check usage.", "このアカウントで agy にログインして使用状況を確認してください。")
    case "agy 帳號識別失敗": return text("Could not identify the agy account.", "agy のアカウントを識別できませんでした。")
    case "agy 尚未更新": return text("agy usage has not been updated yet.", "agy の使用状況は未更新です。")
    case "agy 尚無資料": return text("No agy data yet", "agy のデータはまだありません")
    case "尚未安裝 agy CLI": return text("agy CLI is not installed.", "agy CLI がインストールされていません。")
    case "無法啟動 agy CLI": return text("Could not start agy CLI.", "agy CLI を起動できませんでした。")
    case "尚未確認 agy 登入，請手動登入": return text("Could not verify the agy session. Sign in manually.", "agy のログインを確認できません。手動でログインしてください。")
    case "agy 用量查詢失敗，請稍後更新": return text("Could not get agy usage. Refresh later.", "agy の使用状況を取得できません。後で更新してください。")
    case "agy 未回傳可辨識的 Google 帳號": return text("agy returned no identifiable Google account.", "agy の応答から Google アカウントを識別できません。")
    case "agy 帳號已變更，請重新更新": return text("The agy account changed. Refresh again.", "agy のアカウントが変わりました。再度更新してください。")
    case "agy 用量格式不符": return text("Unexpected agy usage format", "agy の使用状況の形式が想定と異なります")
    case "agy 沒有回傳 Google 訂閱額度": return text("agy returned no Google subscription quota.", "agy から Google サブスクリプションの利用枠が返されませんでした。")
    case "agy 沒有回傳可用的額度視窗": return text("agy returned no usable quota windows.", "agy から有効な期間別の利用枠が返されませんでした。")
    case "Antigravity 未執行": return text("Antigravity is not running.", "Antigravity が起動していません。")
    case "Antigravity 本機服務沒有回應（可能尚未登入）": return text("Antigravity’s local service did not respond. You may need to sign in.", "Antigravity のローカルサービスが応答しません。ログインが必要な場合があります。")
    case "Antigravity 回應格式不符": return text("Unexpected Antigravity response format", "Antigravity の応答形式が想定と異なります")
    case "Antigravity 沒有回傳額度資料": return text("Antigravity returned no quota data.", "Antigravity から利用枠のデータが返されませんでした。")
    default: break
    }

    // 系統提供的詳細錯誤訊息保持原樣。
    let failure = "連線失敗："
    if source.hasPrefix(failure), source.count > failure.count {
        let detail = source.dropFirst(failure.count)
        return text("Connection failed: \(detail)", "接続失敗：\(detail)")
    }
    if let minutes = messageNumber(source, after: "Claude 查詢過於頻繁，約 ", before: " 分鐘後再查"), minutes > 0 {
        return text("Claude rate limit reached. Retrying in about \(minutes) min.", "Claude のリクエスト上限に達しました。約\(minutes)分後に再試行します。")
    }
    for service in ["ChatGPT", "Claude"] {
        if let status = messageNumber(source, after: "\(service) 回應 HTTP ") {
            return text("\(service) returned HTTP \(status)", "\(service) の応答：HTTP \(status)")
        }
    }
    if let status = messageNumber(source, after: "Claude 換新登入失敗 HTTP ") {
        return text("Claude session refresh failed (HTTP \(status))", "Claude の認証情報を更新できませんでした（HTTP \(status)）")
    }
    return localizedQuotaName(source, allowFeatureName: false)
}

/// 僅接受程式插值產生的完整非負整數。
private func messageNumber(_ source: String, after prefix: String = "", before suffix: String = "") -> Int? {
    guard source.hasPrefix(prefix), source.hasSuffix(suffix) else { return nil }
    let digits = source.dropFirst(prefix.count).dropLast(suffix.count)
    guard let value = Int(digits), value >= 0, String(value) == digits else { return nil }
    return value
}

/// 額度欄位可能帶有 Codex 自訂功能名稱，此入口只用於 UsageWindow.name 或 title。
func localQuotaName(_ source: String) -> String {
    localizedQuotaName(source, allowFeatureName: true)
}

private func localizedQuotaName(_ source: String, allowFeatureName: Bool) -> String {
    switch source {
    case "每日": return L(source, "Daily", "日次")
    case "每週": return L(source, "Weekly", "週次")
    case "每月": return L(source, "Monthly", "月次")
    case "每週 Sonnet": return L(source, "Weekly Sonnet", "Sonnet 週次")
    case "每週 Opus": return L(source, "Weekly Opus", "Opus 週次")
    case "額度": return L(source, "Quota", "利用枠")
    case "其他": return L(source, "Other", "その他")
    default: break
    }
    guard source.contains(" "), !source.contains("@") else { return source }

    // 早期 Antigravity 合併額度的格式為「模型 A / 模型 B 等 N 個」。
    if allowFeatureName, let marker = source.range(of: " 等 ", options: .backwards),
       let count = messageNumber(String(source[marker.upperBound...]), before: " 個"), count > 2 {
        let models = source[..<marker.lowerBound]
        if models.contains(" / ") {
            return L(source, "\(models) +\(count - 2)", "\(models) ほか\(count - 2)件")
        }
    }

    // Codex 的額外功能與 UsageWindow.title 都會將名稱放在週期之前。
    // 只拆解尾端的完整週期，保留服務提供的模型與功能名稱。
    let parts = source.split(separator: " ", omittingEmptySubsequences: false)
    guard let unit = parts.last, !parts.contains(where: { $0.isEmpty }) else { return source }
    let span: String
    let prefix: String
    switch unit {
    case "每日", "每週", "每月", "額度":
        span = localQuotaName(String(unit))
        prefix = parts.dropLast().joined(separator: " ")
    case "天", "小時":
        guard let n = messageNumber(String(parts[parts.count - 2])) else { return source }
        let original = "\(n) \(unit)"
        span = unit == "天" ? L(original, n == 1 ? "1 day" : "\(n) days", "\(n)日")
                            : L(original, n == 1 ? "1 hour" : "\(n) hours", "\(n)時間")
        prefix = parts.dropLast(2).joined(separator: " ")
    default: return source
    }
    guard !prefix.isEmpty else { return span }
    guard allowFeatureName || ["其他", "Gemini", "Gemini 4 Argon", "Claude / GPT"].contains(prefix) else { return source }
    let label = prefix == "其他" ? localQuotaName(prefix) : prefix
    return "\(label) \(span)"
}
