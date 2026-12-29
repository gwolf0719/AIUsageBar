import Foundation

/// 不依賴 XCTest（這台只有 Command Line Tools）：`AIUsageBar --selftest`，build.sh 每次建置都會跑。
func runSelfTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        if !ok { failures += 1 }
        print("\(ok ? "PASS" : "FAIL")  \(name)")
    }
    func json(_ s: String) -> Any { try! JSONSerialization.jsonObject(with: Data(s.utf8)) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // 使用替身驗證登入項目，測試不可變動 macOS 的登入設定。
    var state: LoginItem.Status = .notRegistered
    var writes = 0
    func changeLogin(_ on: Bool) {
        writes += 1
        state = on ? .requiresApproval : .notRegistered
    }
    let pending = LoginItem.set(true, read: { state }, change: changeLogin)
    check("登入：登記成功但待允許時提供指引", !pending.matches(true) && pending.hint != nil && pending.label == "待允許")
    _ = LoginItem.set(true, read: { state }, change: changeLogin)
    check("登入：待允許不重複登記", writes == 1)
    state = .enabled
    check("登入：已開啟不重複登記", LoginItem.set(true, read: { state }, change: changeLogin).matches(true) && writes == 1)
    check("登入：取消後重讀系統狀態", LoginItem.set(false, read: { state }, change: changeLogin).matches(false) && writes == 2)
    check("登入：關閉可重複操作", LoginItem.set(false, read: { state }, change: changeLogin).matches(false) && writes == 2)
    let denied = LoginItem.set(true, read: { state }) { _ in throw CocoaError(.fileWriteNoPermission) }
    check("登入：錯誤保留原狀並顯示提示", denied.matches(false) && denied.hint != nil)
    let ignored = LoginItem.set(true, read: { state }) { _ in }
    check("登入：系統未套用不得回報成功", !ignored.matches(true) && ignored.hint != nil)
    check("登入：未獲允許時開啟回傳 2", pending.exitCode(for: true) == 2)
    let uncancelled = LoginItem.set(false, read: { .requiresApproval }) { _ in }
    let cancelError = LoginItem.set(false, read: { .requiresApproval }) { _ in throw CocoaError(.fileWriteNoPermission) }
    check("登入：取消未套用或拋錯，不引導允許啟動", [uncancelled, cancelError].allSatisfy {
        $0.exitCode(for: false) == 1 && $0.hint?.contains("移除") == true
    })
    state = .requiresApproval
    let cancelled = LoginItem.set(false, read: { state }, change: changeLogin)
    check("登入：待允許能取消登記", cancelled.exitCode(for: false) == 0 && cancelled.hint == nil && writes == 3)
    let missing = LoginItem(status: .notFound)
    check("登入：找不到程式另行提示", !missing.matches(false) && missing.hint != nil)

    // 只操作拋棄式 suite。驗證從設定模型套用後重新載入，並保留實際登入與背景項目。
    let suite = "local.aiusagebar.tests.\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suite) {
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = Preferences.load(defaults)
        check("設定：預設跟隨系統、5 分鐘、20% 提醒", initial == Preferences())
        check("設定：比對系統偏好順序與後備語言", AppLanguage.system.resolve(["de-DE","ja-JP","en-US"]) == .ja
              && AppLanguage.system.resolve(["zh-TW"]) == .zh && AppLanguage.system.resolve(["fr-FR"]) == .en)
        var changed = initial
        changed.language = .ja
        changed.threshold = 10
        changed.minutes = 15
        check("設定：低額度邊界與停用", changed.warn(9.9) && !changed.warn(10))
        changed.alerts = false
        for p in allProviders { changed.show(p.id, visible: false) }
        check("設定：保留最後一欄並停用提醒", changed.menuProviders.count == 1 && !changed.warn(0))
        changed.save(defaults)
        check("設定：所有偏好可跨啟動還原", Preferences.load(defaults) == changed)
        defaults.set(0, forKey: "refreshMinutes")
        defaults.set(-1, forKey: "agyThreshold")
        defaults.set(allProviders.map(\.id), forKey: "menuHidden")
        defaults.set("unknown", forKey: "interfaceLanguage")
        let fixed = Preferences.load(defaults)
        check("設定：舊值或損壞資料有安全預設", fixed.minutes == 5 && fixed.threshold == 20 && fixed.hidden.isEmpty && fixed.language == .system)
        MainActor.assumeIsolated {
            let m = DashboardModel(defaults: defaults)
            let login = m.loginItem.status
            var applied = 0
            m.onPreferences = { _ in applied += 1 }
            m.preferences = changed
            let m2 = DashboardModel(defaults: defaults)
            check("設定：變更即套用並由新工作台讀回", m2.preferences == changed && applied == 1)
            m.preferences = Preferences()
            check("設定：重設不改登入項目和排程", m.loginItem.status == login && m.guardModel.report == nil
                  && Preferences.load(defaults) == initial && applied == 2)
        }
    } else { check("設定：隔離偏好可建立", false) }
    let span = UsageWindow(name: "每週", usedPercent: 50, resetsAt: nil, group: "Gemini")
    let dedup = quotaWarningKey("sample@example.com", span.stableTitle)
    for (lang, expected, today) in [(AppLanguage.en, "Gemini Weekly", "Today"), (.ja, "Gemini 週次", "今日"), (.zh, "Gemini 每週", "今天")] {
        AppLanguage.testLanguage = lang
        check("多語：\(lang) 視窗、時間與通知鍵", span.title == expected && resetMoment(now, now: now).hasPrefix(today)
              && quotaWarningKey("sample@example.com", span.stableTitle) == dedup
              && localMessage("test@example.com") == "test@example.com")
    }
    AppLanguage.testLanguage = .zh

    func notice(_ used: Double, _ reset: Date?, _ previous: [String: String], _ account: String = "a") -> QuotaNotice {
        let window = UsageWindow(name: "每週", usedPercent: used, resetsAt: reset)
        let snap = Snapshot(windows: [window], fetchedAt: now, accountKey: "a")
        return QuotaNotice(snapshot: snap, account: account, preferences: Preferences(), previous: previous, now: now)
    }
    let start = now.addingTimeInterval(-300)
    check("通知：取消、同帳號或逾時登入後恢復", QuotaNotice.canNotify(fetched: now, loginStarted: start, pending: true, now: now)
          && !QuotaNotice.canNotify(fetched: now, loginStarted: now, pending: true, now: now))
    check("通知：切換後只接受新資料", QuotaNotice.canNotify(fetched: now, loginStarted: start, pending: false, now: now)
          && !QuotaNotice.canNotify(fetched: start.addingTimeInterval(-1), loginStarted: start, pending: false, now: now))
    let low = notice(90, nil, [:])
    let full = notice(0, nil, low.pending)
    check("通知：無重置時間，回滿再下降才重發", low.pending.count == 1 && notice(95, nil, low.pending).pending.isEmpty
          && full.sent.isEmpty && notice(90, nil, full.sent).pending.count == 1)
    let future = now.addingTimeInterval(3600)
    let sent = notice(90, future, [:]).pending
    check("通知：固定週期只提醒一次", sent.count == 1 && notice(92, future, sent).pending.isEmpty
          && notice(90, future.addingTimeInterval(10), sent).pending.count == 1)
    check("通知：帳號不符或過期都保留靜默", notice(90, future, [:], "b").pending.isEmpty && notice(90, now, [:]).pending.isEmpty)
    AppLanguage.testLanguage = .en
    check("登入：錯誤隨切換語言更新", cancelError.hint?.contains("Remove AIUsageBar") == true)
    AppLanguage.testLanguage = .zh

    // 倒數格式
    check("倒數：天", countdown(now.addingTimeInterval(6 * 86400 + 23 * 3600 + 59), now: now) == "6d23h")
    check("倒數：小時", countdown(now.addingTimeInterval(2 * 3600 + 10 * 60), now: now) == "2h10m")
    check("倒數：分鐘", countdown(now.addingTimeInterval(45 * 60), now: now) == "45m")
    check("倒數：不足一分鐘顯示 1m", countdown(now.addingTimeInterval(20), now: now) == "1m")
    check("倒數：已過", countdown(now.addingTimeInterval(-5), now: now) == "已重置")
    check("倒數：未知", countdown(nil, now: now) == "--")
    check("完整倒數：天＋小時", countdownLong(now.addingTimeInterval(4 * 86400 + 13 * 3600 + 30), now: now) == "4 天 13 小時")
    check("完整倒數：整天", countdownLong(now.addingTimeInterval(2 * 86400 + 59), now: now) == "2 天")
    check("完整倒數：小時＋分", countdownLong(now.addingTimeInterval(4 * 3600 + 56 * 60), now: now) == "4 小時 56 分")
    check("完整倒數：分鐘、已過", countdownLong(now.addingTimeInterval(20), now: now) == "1 分鐘"
          && countdownLong(now.addingTimeInterval(-1), now: now) == "已重置")
    do {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Taipei")!
        let mon = cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 20, minute: 0))!  // 週一
        func at(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }
        check("重置時刻：今天／明天", resetMoment(at(16, 21, 3), now: mon, calendar: cal) == "今天 21:03"
              && resetMoment(at(17, 1, 1), now: mon, calendar: cal) == "明天 01:01")
        check("重置時刻：一週內寫星期幾", resetMoment(at(21, 9, 4), now: mon, calendar: cal) == "週六 09:04")
        check("重置時刻：下週同一天加日期", resetMoment(at(23, 20, 1), now: mon, calendar: cal) == "11/23 週一 20:01")
    }
    check("ISO 含小數秒", parseISO("2026-11-16T08:03:10.123456+00:00") != nil)
    check("ISO 不含小數秒", parseISO("2026-11-22T14:15:38Z") != nil)

    // 工作台摘要不把不同方案平均，也不把過期、未登入或停用的資料當可用。
    func status(_ remaining: Double, reset: Date? = nil, disabled: Bool? = nil, error: String? = nil, login: Bool = false) -> QuotaHealth {
        let snapshot = Snapshot(plan: nil, windows: [UsageWindow(name: "每週", usedPercent: 100-remaining, resetsAt: reset, disabled: disabled)], fetchedAt: now)
        return QuotaHealth.assess(ProviderState(snapshot: snapshot, error: error, needsLogin: login), now: now)
    }
    check("工作台：50% 正常，20% 偏低，低於 20% 快用完，0% 已用完",
          status(50) == .ample && status(20) == .watch && status(19) == .critical && status(0) == .exhausted)
    check("工作台：過重置時間未重新查詢仍待更新，不是假 100%", status(0, reset: now.addingTimeInterval(-1)) == .stale)
    check("工作台：停用視窗或空資料不計為充足", status(100, disabled: true) == .unknown && QuotaHealth.assess(ProviderState(), now: now) == .unknown)
    check("工作台：錯誤與未登入不能計為可用", status(90, error: "offline") == .stale && status(90, error: "login", login: true) == .login)

    // Codex（形狀取自 2026-11-16 實測回應）
    let codex = try? CodexProvider.parse(json("""
    {"plan_type":"prolite","rate_limit":{"allowed":true,"primary_window":{"used_percent":73,"limit_window_seconds":604800,
     "reset_after_seconds":603816,"reset_at":1795406560},"secondary_window":null},"additional_rate_limits":null}
    """), now: now)
    check("Codex：單一每週視窗", codex?.windows.map(\.name) == ["每週"] && codex?.plan == "prolite")
    check("Codex：剩餘 27%", codex?.headline?.remaining == 27)
    check("Codex：重置時間", codex?.windows.first?.resetsAt == Date(timeIntervalSince1970: 1795406560))
    let codex2 = try? CodexProvider.parse(json("""
    {"rate_limit":{"primary_window":{"used_percent":10,"limit_window_seconds":18000,"reset_at":1},
     "secondary_window":{"used_percent":95.5,"limit_window_seconds":604800,"reset_at":2}}}
    """), now: now)
    check("Codex：雙視窗取最緊的", codex2?.windows.count == 2 && codex2?.headline?.name == "每週")
    check("Codex：沒有額度資料要報錯", (try? CodexProvider.parse(json("{\"rate_limit\":null}"))) == nil)

    // Claude（形狀取自 /api/oauth/usage 文件）
    let claude = try? ClaudeProvider.parse(json("""
    {"five_hour":{"utilization":42.0,"resets_at":"2026-11-16T10:00:00.000000+00:00"},
     "seven_day":{"utilization":88,"resets_at":"2026-11-20T03:00:00+00:00"},
     "seven_day_opus":null,"seven_day_sonnet":{"utilization":5,"resets_at":null}}
    """), now: now)
    check("Claude：略過 null 視窗", claude?.windows.map(\.name) == ["5 小時", "每週", "每週 Sonnet"])
    check("Claude：最緊的是每週 12%", claude?.headline?.name == "每週" && claude?.headline?.remaining == 12)
    check("Claude：重置時間可解析", claude?.windows.first?.resetsAt != nil && claude?.windows.last?.resetsAt == nil)
    check("Claude：方案名稱", ClaudeProvider.planName(["subscriptionType": "max", "rateLimitTier": "default_claude_max_5x"]) == "Max 5x")
    check("Claude：空回應要報錯", (try? ClaudeProvider.parse(json("{}"))) == nil)

    check("Antigravity：唯一入口為 agy CLI，無桌面版重複卡片", allProviders.map(\.id) == ["codex", "claude", "agy"])
    if case .terminal(_, let command) = AgyProvider.switchLogin {
        check("agy：手動切換只走官方 CLI", command.contains("agy logout && agy login") && !command.contains("Antigravity.app"))
    } else { check("agy：手動切換只走官方 CLI", false) }

    // 官方 agy 1.6.4 JSON：0% 是用完，disabled 不能顯示為 100%，未知重置時間保持 nil。
    let agy = try? AgyProvider.parse(json("""
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"window":"weekly","remaining_fraction":0,"reset_time":"2026-12-28T02:33:27Z"},
        {"window":"5h","disabled":true,"remaining_fraction":1}]},
      {"name":"Claude and GPT models","buckets":[
        {"window":"weekly","remaining_fraction":1},{"window":"5h","remaining_fraction":0.37}]}
    ]}}}
    """), email: "PERSON@example.com", now: now)
    check("agy：分組、5 小時與每週、帳號歸屬", agy?.accountKey == "person@example.com" && agy?.windows.map(\.name) == ["5 小時", "每週", "5 小時", "每週"])
    check("agy：disabled 不參與 headline", agy?.windows.first?.disabled == true && agy?.windows.first?.headline == false && agy?.headline?.remaining == 0)
    check("agy：0% 與空重置時間保留", agy?.windows[1].resetsAt == parseISO("2026-12-28T02:33:27Z") && agy?.windows[2].resetsAt == nil && abs((agy?.windows[2].remaining ?? 0) - 37) < 0.0001)
    check("agy：只認官方 status 帳號", AgyProvider.email(fromStatus: "Signed in as PERSON@example.com (Google OAuth).") == "person@example.com" && AgyProvider.email(fromStatus: "Not signed in.") == nil)
    check("agy：錯誤回應不可當作額度", (try? AgyProvider.parse(json(#"{"status":"ERROR"}"#), email: "person@example.com")) == nil)
    if let agy {
        var b = AccountBook()
        let tracked = ["person@example.com", "work@example.com"]
        let first = applyAgyResult(.success(agy), tracked: tracked, book: &b, now: now)
        check("agy：雙帳號已指定但未登入不能偽造額度", first.snapshot == agy && b.active["agy"] == tracked[0] && b.record("agy", tracked[1])?.snapshot == nil)
        var work = agy
        work.account = tracked[1]; work.accountKey = tracked[1]; work.windows[1].usedPercent = 30
        let second = applyAgyResult(.success(work), tracked: tracked, book: &b, now: now)
        check("agy：切換成不同帳號不覆蓋前次額度", second.snapshot == work && b.active["agy"] == tracked[1] && b.record("agy", tracked[0])?.snapshot == agy && b.record("agy", tracked[0])?.error != nil)
        let failed = applyAgyResult(.failure(UsageError("離線")), tracked: tracked, book: &b, now: now)
        check("agy：查詢失敗不宣稱現在帳號或清除已存數值", failed.snapshot == nil && b.active["agy"] == nil && b.record("agy", tracked[1])?.snapshot == work)
    }

    // Gemini / Antigravity（形狀取自 2026-11-16 本機實測回應）
    let gemini = try? GeminiProvider.parse(json("""
    {"userStatus":{"userTier":{"name":"Google AI Pro"},"cascadeModelConfigData":{"clientModelConfigs":[
     {"label":"Gemini 4 Argon (Medium)","quotaInfo":{"remainingFraction":0.97,"resetTime":"2026-11-22T14:15:38Z"}},
     {"label":"Gemini 4 Argon (High)","quotaInfo":{"remainingFraction":0.97,"resetTime":"2026-11-22T14:15:38Z"}},
     {"label":"Claude Opus 5.5 (Low)","quotaInfo":{"remainingFraction":0.05,"resetTime":"2026-11-16T09:18:29Z"}},
     {"label":"Gemini 3.8 Flash (Low)","quotaInfo":{"resetTime":"2026-11-16T08:03:10Z"}},
     {"label":"Gemini 4 Carbon","quotaInfo":{}}]}}}
    """), now: now)
    check("Gemini：同池歸併、略過無配額模型", gemini?.windows.count == 3 && gemini?.plan == "Google AI Pro")
    check("Gemini：Gemini 系列排前面", gemini?.windows.map(\.headline) == [true, true, false])
    check("Gemini：缺 remainingFraction 視為用完", gemini?.headline?.name == "Gemini 3.8 Flash" && gemini?.headline?.remaining == 0)
    check("Gemini：非 Gemini 模型不影響狀態列", gemini?.headline?.name != "Claude Opus 5.5")
    // RetrieveUserQuotaSummary（形狀取自 2026-11-16 本機實測回應）
    let p0 = Date(timeIntervalSince1970: 1_000_000)
    var pacer = QueryPacer()
    check("節流：沒查過可以馬上查", pacer.wait(now: p0) == 0)
    pacer.succeeded(now: p0)
    check("節流：成功後下一輪（5 分鐘）不查、再下一輪（10 分鐘）才查",
          pacer.wait(now: p0.addingTimeInterval(300)) > 0 && pacer.wait(now: p0.addingTimeInterval(570)) == 0)
    pacer.allowNow()
    check("節流：手動更新可略過成功後的間隔", pacer.wait(now: p0) == 0)
    pacer.rateLimited(now: p0); let first = pacer.wait(now: p0)
    pacer.allowNow()
    pacer.rateLimited(now: p0); let second = pacer.wait(now: p0)
    for _ in 0..<10 { pacer.rateLimited(now: p0) }
    check("節流：被限流後等待加倍、上限一小時、手動更新不能略過",
          first == 570 && second == 1140 && pacer.wait(now: p0) == 3600)
    pacer.succeeded(now: p0)
    check("節流：成功後退避歸零", pacer.limitedCount == 0 && pacer.wait(now: p0) == 570)
    let pacing = ClaudePacing(), sample = Snapshot(plan: nil, windows: [], fetchedAt: p0, account: nil, accountKey: "a")
    pacing.succeeded("a", sample, now: p0)
    var cachedHit = false, limitedHit = false
    if case .cached? = pacing.hold("a", now: p0.addingTimeInterval(60)) { cachedHit = true }
    pacing.rateLimited("b", now: p0)
    if case .limited(let w)? = pacing.hold("b", now: p0.addingTimeInterval(60)) { limitedHit = w == 510 }
    check("節流：間隔內回上次結果、限流中回等待時間、各帳號分開算",
          cachedHit && limitedHit && pacing.hold("a", now: p0.addingTimeInterval(600)) == nil && pacing.hold("c", now: p0) == nil)
    check("節流：限流訊息寫出大約幾分鐘", ClaudeProvider.limitedError(510).message == "Claude 查詢過於頻繁，約 9 分鐘後再查")

    check("Gemini：本機服務每個埠 HTTPS 與 HTTP 都試（2.42 起只有 HTTP）", GeminiProvider.baseURLs([9, 8])
          == ["https://127.0.0.1:8", "http://127.0.0.1:8", "https://127.0.0.1:9", "http://127.0.0.1:9"])

    let summary = GeminiProvider.parseSummary(json("""
    {"response":{"groups":[
     {"displayName":"Gemini Models","buckets":[
      {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.83,"resetTime":"2026-11-21T01:04:55Z"},
      {"bucketId":"gemini-5h","window":"5h","resetTime":"2026-11-16T13:03:10Z"}]},
     {"displayName":"Claude and GPT models","buckets":[
      {"bucketId":"3p-weekly","window":"weekly","remainingFraction":1,"resetTime":"2026-11-23T12:01:12Z"},
      {"bucketId":"3p-5h","window":"5h","remainingFraction":1,"resetTime":"2026-11-16T17:01:12Z"}]},
     {"displayName":"Gemini 4 Argon","buckets":[
      {"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0.97,"resetTime":"2026-11-22T14:15:38Z"}]}]}}
    """))
    check("Gemini 摘要：每個群組的 5 小時與每週都有、5 小時在前", summary?.map(\.title)
          == ["Gemini 5 小時", "Gemini 每週", "Gemini 4 Argon 每週", "Claude / GPT 5 小時", "Claude / GPT 每週"])
    check("Gemini 摘要：每週有下次重置時間", summary?.first { $0.title == "Gemini 每週" }?.resetsAt == parseISO("2026-11-21T01:04:55Z"))
    check("Gemini 摘要：缺 remainingFraction 視為用完、只有 Gemini 影響狀態列",
          summary.map { Snapshot(windows: $0, fetchedAt: Date()) }?.headline?.title == "Gemini 5 小時"
          && summary?.filter(\.headline).count == 3)
    check("Gemini 摘要：格式不符回傳 nil", GeminiProvider.parseSummary(json(#"{"response":{}}"#)) == nil
          && GeminiProvider.parseSummary(json(#"{"response":{"groups":[]}}"#)) == nil)
    check("Gemini：解析啟動參數", GeminiProvider.argument("--csrf_token", in: "/x/language_server --a 1 --csrf_token abc-123 --b") == "abc-123"
          && GeminiProvider.argument("--csrf_token", in: "ls --csrf_token=zzz") == "zzz"
          && GeminiProvider.argument("--csrf_token", in: "ls --other") == nil)
    let oldSecret = #"{"claudeAiOauth":{"accessToken":"a1","expiresAt":1000,"rateLimitTier":"default_claude_max_5x","refreshToken":"r1","scopes":["user:inference"]},"other":{"keep":1}}"#
    let t0 = Date(timeIntervalSince1970: 2_000_000)
    let merged = ClaudeProvider.renewed(oldSecret, with: ["access_token": "a2", "refresh_token": "r2", "expires_in": 3600], now: t0)
    let mergedRoot = merged.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
    let mergedOAuth = mergedRoot?["claudeAiOauth"] as? [String: Any] ?? [:]
    check("Claude：換發回應併入憑證", mergedOAuth["accessToken"] as? String == "a2" && mergedOAuth["refreshToken"] as? String == "r2"
          && double(mergedOAuth["expiresAt"]) == 2_003_600_000 && mergedOAuth["rateLimitTier"] as? String == "default_claude_max_5x"
          && mergedOAuth["scopes"] as? [String] == ["user:inference"] && (mergedRoot?["other"] as? [String: Any])?["keep"] as? Int == 1)
    check("Claude：回應沒有新 refresh token 就沿用舊的",
          ((ClaudeProvider.renewed(oldSecret, with: ["access_token": "a2", "expires_in": 60], now: t0).flatMap(ClaudeProvider.oauth))?["refreshToken"] as? String) == "r1")
    check("Claude：換發回應不完整就不採用", ClaudeProvider.renewed(oldSecret, with: ["refresh_token": "r2", "expires_in": 60]) == nil
          && ClaudeProvider.renewed(oldSecret, with: ["access_token": "a2"]) == nil && ClaudeProvider.renewed(oldSecret, with: nil) == nil)
    check("Claude：到期判斷", ClaudeProvider.expired(oldSecret, now: t0) && !ClaudeProvider.expired(merged ?? "", now: t0)
          && !ClaudeProvider.expired(#"{"claudeAiOauth":{"accessToken":"a"}}"#))
    // 2.34 起命令列沒有 --csrf_token，權杖在 `ps eww` 尾端的環境變數裡。
    check("Gemini：CSRF 權杖（參數或環境變數）",
          GeminiProvider.csrfToken(in: "/x/language_server --standalone --https_server_port 0 HOME=/Users/me ANTIGRAVITY_SERVER_CSRF_TOKEN=aa-11 LANG=zh_TW.UTF-8") == "aa-11"
          && GeminiProvider.csrfToken(in: "ls --csrf_token old ANTIGRAVITY_SERVER_CSRF_TOKEN=new") == "old"
          && GeminiProvider.csrfToken(in: "ls --standalone ANTIGRAVITY_SERVER_CSRF_TOKEN=") == nil
          && GeminiProvider.csrfToken(in: "ls --standalone HOME=/x") == nil)

    // 狀態列欄位
    let columns = StatusRenderer.columns([CodexProvider(), ClaudeProvider()],
                                         ["codex": ProviderState(snapshot: codex2, error: "離線")], now: now)
    check("狀態列：低額度反白＋過期變淡", columns[0].top == "5%" && columns[0].icon == "codex" && columns[0].low && columns[0].dim)
    check("狀態列：沒有資料顯示破折號", columns[1].top == "—" && columns[1].bottom == "--")

    // 下次重置：取最近、且還沒過的
    let resets = Snapshot(plan: nil, windows: [
        UsageWindow(name: "a", usedPercent: 0, resetsAt: now.addingTimeInterval(-60)),
        UsageWindow(name: "b", usedPercent: 0, resetsAt: now.addingTimeInterval(7200)),
        UsageWindow(name: "c", usedPercent: 0, resetsAt: now.addingTimeInterval(3600)),
        UsageWindow(name: "d", usedPercent: 0, resetsAt: nil)], fetchedAt: now)
    check("下次重置：略過已過與未知", resets.nextReset(after: now) == now.addingTimeInterval(3600))
    check("下次重置：全部已過回傳 nil", Snapshot(plan: nil, windows: [resets.windows[0]], fetchedAt: now).nextReset(after: now) == nil)

    // 未登入：狀態列顯示「未登入」，登入腳本內容正確
    let loggedOut = StatusRenderer.columns([ClaudeProvider()], ["claude": ProviderState(error: "未登入", needsLogin: true)], now: now)
    check("狀態列：未登入提示", loggedOut[0].top == "—" && loggedOut[0].label == "CL" && loggedOut[0].bottom == "未登入")
    let script = loginScript(title: "登入 Claude", command: "claude auth login")
    check("登入腳本：zsh 登入殼層並執行指令", script.hasPrefix("#!/bin/zsh -l\n") && script.contains("\nclaude auth login\n"))
    if case .terminal(_, let cmd) = ClaudeProvider().login { check("Claude 登入指令", cmd == "claude auth login") } else { check("Claude 登入指令", false) }
    if case .terminal(_, let cmd) = CodexProvider().login { check("Codex 登入指令", cmd == "codex login") } else { check("Codex 登入指令", false) }

    // 紀錄可往返
    if let codex, let data = try? JSONEncoder().encode(["codex": codex]) {
        check("紀錄：編碼後可還原", (try? JSONDecoder().decode([String: Snapshot].self, from: data))?["codex"] == codex)
    } else { check("紀錄：編碼後可還原", false) }

    // 多帳號
    let stale = Snapshot(plan: nil, windows: [
        UsageWindow(name: "5 小時", usedPercent: 90, resetsAt: now.addingTimeInterval(-60)),
        UsageWindow(name: "每週", usedPercent: 40, resetsAt: now.addingTimeInterval(3600))], fetchedAt: now)
    check("推估：過了重置時間視為回滿", stale.projected(now: now).windows.map(\.usedPercent) == [0, 40]
          && stale.projected(now: now).headline?.name == "每週")
    let codexAuth = fakeCodexAuth(email: "a@example.com", account: "acc-1", exp: now.addingTimeInterval(86400))
    let cred = CodexProvider.credential(from: codexAuth)
    check("Codex：從 JWT 認出帳號", cred?.email == "a@example.com" && cred?.key == "acc-1|a@example.com")
    var measured = stale
    measured.accountKey = cred?.key
    check("查詢後核對目前帳號並排除登出", matchesActiveAccount(measured, cred) && !matchesActiveAccount(measured, nil))
    measured.accountKey = "another"
    check("帳號切換時捨棄舊額度", !matchesActiveAccount(measured, cred))
    check("通知去重鍵不含信箱", !quotaWarningKey("a@example.com", "5h").contains("@"))
    check("JWT：壞格式回傳 nil", jwtClaims("abc") == nil)
    check("鑰匙圈屬性解析", keychainAttribute("acct", in: "    \"acct\"<blob>=\"me\"\n    \"svce\"<blob>=\"x\"") == "me")
    var book = AccountBook()
    book.active["codex"] = "k1"
    book.upsert(AccountRecord(provider: "codex", key: "k1", email: "b@x", hasCredential: true))
    book.upsert(AccountRecord(provider: "codex", key: "k2", email: "a@x", hasCredential: true))
    book.upsert(AccountRecord(provider: "claude", key: "k3", email: "c@x", hasCredential: true))
    book.upsert(AccountRecord(provider: "codex", key: "k2", email: "a2@x", hasCredential: false))
    check("帳號簿：其他帳號不含使用中、不重複", book.others("codex").map(\.email) == ["a2@x"] && book.records.count == 3)
    if let old = try? JSONDecoder().decode(Snapshot.self, from: Data(#"{"windows":[],"fetchedAt":0}"#.utf8)) {
        check("舊版紀錄（沒有帳號欄位）可讀", old.account == nil)
    } else { check("舊版紀錄（沒有帳號欄位）可讀", false) }

    print(failures == 0 ? "全部通過" : "\(failures) 項失敗")
    return failures == 0
}

/// 測試用的假 auth.json（JWT 沒有簽章，只有 payload）。
func fakeCodexAuth(email: String, account: String, exp: Date) -> String {
    let payload: [String: Any] = ["exp": exp.timeIntervalSince1970, "https://api.openai.com/profile": ["email": email]]
    let b64 = (try! JSONSerialization.data(withJSONObject: payload)).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    let auth: [String: Any] = ["tokens": ["access_token": "e30.\(b64).sig", "account_id": account, "refresh_token": "r-\(account)"]]
    return String(data: try! JSONSerialization.data(withJSONObject: auth, options: [.sortedKeys]), encoding: .utf8)!
}

/// 記錄假的換發介面被呼叫了幾次、收到哪些 refresh token。
actor CallLog {
    private(set) var seen: [String] = []
    var count: Int { seen.count }
    func add(_ token: String) -> Int { seen.append(token); return seen.count }
}

/// 測試用：在同步的測試流程裡等一段 async 工作做完。
final class ResultBox<T>: @unchecked Sendable { var value: T? }

func blocking<T>(_ work: @escaping () async -> T) -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached { box.value = await work(); done.signal() }
    done.wait()
    return box.value!
}

/// 演練切換與換發：全部用暫存資料夾與測試專用的鑰匙圈項目，不碰真正的 CLI 登入。
func runAccountsTest() -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) { print(ok ? "✓" : "✗", name); if !ok { failures += 1 } }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("AIUsageBar-accounts-\(UUID().uuidString)")
    let service = "AIUsageBar-accounts-test-" + UUID().uuidString
    defer {
        try? FileManager.default.removeItem(at: tmp)
        _ = shell("/usr/bin/security", ["delete-generic-password", "-s", service])
    }
    let vault = AccountVault(dir: tmp.appendingPathComponent("vault"))
    let read = { (path: String) in FileManager.default.contents(atPath: path).flatMap { String(data: $0, encoding: .utf8) } }

    // Codex：A 登入中 → 被存起來 → 登入 B → 切回 A → 再切到 B
    let codex = CodexProvider(authPath: tmp.appendingPathComponent("codex/auth.json").path)
    let future = Date().addingTimeInterval(86400)
    let authA = fakeCodexAuth(email: "a@example.com", account: "A", exp: future)
    let authB = fakeCodexAuth(email: "b@example.com", account: "B", exp: future)
    try? writePrivateFile(Data(authA.utf8), to: codex.authPath)
    let keyA = codex.readActive()!.key
    vault.save("codex", codex.readActive()!)
    try? writePrivateFile(Data(authB.utf8), to: codex.authPath)
    let keyB = codex.readActive()!.key
    do {
        let blocked = AccountVault(dir: tmp.appendingPathComponent("backup-test"))
        try FileManager.default.copyItem(at: vault.dir, to: blocked.dir)
        try FileManager.default.createDirectory(at: blocked.dir.appendingPathComponent("backup-codex-auth.json"), withIntermediateDirectories: false)
        var refused = false
        do { try switchAccount(codex, provider: "codex", to: keyA, vault: blocked) }
        catch { refused = true }
        check("Codex：備份失敗保留原登入", refused && read(codex.authPath) == authB)
        try writePrivateFile(Data(authB.utf8), to: codex.authPath)
    } catch { check("無法建立備份失敗案例", false) }
    do {
        try switchAccount(codex, provider: "codex", to: keyA, vault: vault)
        check("Codex：切到 A", read(codex.authPath) == authA)
        check("Codex：切換前自動存下 B", vault.load("codex", keyB)?.secret == authB)
        let mode = (try? FileManager.default.attributesOfItem(atPath: codex.authPath)[.posixPermissions] as? Int) ?? 0
        check("Codex：auth.json 權限 0600", mode == 0o600)
        try switchAccount(codex, provider: "codex", to: keyB, vault: vault)
        check("Codex：切回 B", read(codex.authPath) == authB)
    } catch { check("Codex 切換：\(error.localizedDescription)", false) }

    // Claude：鑰匙圈（測試項目）＋ ~/.claude.json 的 oauthAccount（暫存檔）
    let claude = ClaudeProvider(keychainService: service, credentialsFile: tmp.appendingPathComponent("none.json").path,
                                configPath: tmp.appendingPathComponent("claude.json").path)
    func claudeSecret(_ n: String) -> String { #"{"claudeAiOauth":{"accessToken":"at-\#(n)","expiresAt":9999999999999,"refreshToken":"rt-\#(n)","scopes":["user:inference"],"subscriptionType":"max"}}"# }
    func config(_ n: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["numStartups": 42, "projects": ["/x": ["a": 1]],
                                                     "oauthAccount": ["accountUuid": "u-\(n)", "organizationUuid": "o", "emailAddress": "\(n)@example.com"]])
    }
    do {
        try keychainWrite(service: service, account: NSUserName(), secret: claudeSecret("A"))
        try writePrivateFile(config("A"), to: claude.configPath)
        let a = claude.readActive()
        check("Claude：認出 A", a?.email == "A@example.com" && a?.secret == claudeSecret("A"))
        vault.save("claude", a!)
        try keychainWrite(service: service, account: NSUserName(), secret: claudeSecret("B"))
        try writePrivateFile(config("B"), to: claude.configPath)
        try switchAccount(claude, provider: "claude", to: a!.key, vault: vault)
        let now = claude.readActive()
        check("Claude：鑰匙圈換回 A", now?.secret == claudeSecret("A"))
        check("Claude：oauthAccount 換回 A", now?.email == "A@example.com")
        let cfg = readJSON(claude.configPath) ?? [:]
        check("Claude：其他設定保留", (cfg["numStartups"] as? Int) == 42 && (cfg["projects"] as? [String: Any])?["/x"] != nil)
        check("Claude：B 已存起來可切回", vault.load("claude", "u-B|o")?.secret == claudeSecret("B"))
        check("Claude：切換前有備份設定檔", FileManager.default.fileExists(atPath: vault.dir.appendingPathComponent("backup-claude.json").path))
    } catch { check("Claude 切換：\(error.localizedDescription)", false) }

    // Claude 換發：假的換發回應＋測試鑰匙圈項目。
    let renewing: ClaudeProvider = {
        var c = claude; c.pendingPath = tmp.appendingPathComponent("vault/claude-pending.json").path; return c
    }()
    let calls = CallLog()
    @Sendable func exchange(status: Int = 200) -> ClaudeProvider.TokenExchange {
        { refresh, _ in
            let n = await calls.add(refresh)
            try? await Task.sleep(nanoseconds: 200_000_000)   // 拉長一點，讓同時進來的第二個請求撞上
            return (status, ["access_token": "at-new\(n)", "refresh_token": "rt-new\(n)", "expires_in": 28800,
                             "refresh_token_expires_in": 2_592_000, "scope": "user:inference user:profile"])
        }
    }
    func stale(_ n: String) -> String { claudeSecret(n).replacingOccurrences(of: "9999999999999", with: "1000") }
    func oauth(_ secret: String?) -> [String: Any] { secret.flatMap(ClaudeProvider.oauth) ?? [:] }
    let pendingExists = { FileManager.default.fileExists(atPath: renewing.pendingPath) }
    do {
        try keychainWrite(service: service, account: NSUserName(), secret: claudeSecret("A"))
        _ = blocking { try? await renewing.activeCredential(exchange: exchange()) }
        check("換發：沒過期不換", blocking { await calls.count } == 0)

        try keychainWrite(service: service, account: NSUserName(), secret: stale("A"))
        let pair = blocking { () -> [String?] in
            async let x = try? renewing.activeCredential(exchange: exchange())
            async let y = try? renewing.activeCredential(exchange: exchange())
            return [await x?.secret, await y?.secret]
        }
        let stored = oauth(renewing.readActive()?.secret)
        check("換發：同時兩個請求只換一次", blocking { await calls.seen } == ["rt-A"] && pair[0] != nil && pair[0] == pair[1])
        check("換發：新憑證寫回鑰匙圈", stored["accessToken"] as? String == "at-new1" && stored["refreshToken"] as? String == "rt-new1"
              && pair[0] == renewing.readActive()?.secret)
        check("換發：到期時間更新、其他欄位保留", !ClaudeProvider.expired(renewing.readActive()!.secret)
              && (double(stored["refreshTokenExpiresAt"]) ?? 0) > Date().timeIntervalSince1970 * 1000
              && stored["subscriptionType"] as? String == "max" && (stored["scopes"] as? [String])?.count == 2)
        check("換發：成功後不留暫存", !pendingExists())

        try keychainWrite(service: service, account: NSUserName(), secret: stale("B"))
        let denied = blocking { () -> UsageError? in
            do { _ = try await renewing.activeCredential(exchange: exchange(status: 400)); return nil } catch { return error as? UsageError }
        }
        check("換發：被拒絕就要求重新登入，鑰匙圈不動", denied?.needsLogin == true && renewing.readActive()?.secret == stale("B") && !pendingExists())

        // 上次換到新憑證但沒寫成功：下次補寫，不再換一次。
        let before = blocking { await calls.count }
        let left = ClaudeProvider.PendingRenewal(replaces: ClaudeProvider.digest(stale("B")), secret: claudeSecret("B2"))
        try writePrivateFile(try JSONEncoder().encode(left), to: renewing.pendingPath)
        let recovered = blocking { try? await renewing.activeCredential(exchange: exchange()) }
        check("換發：補寫上次沒寫成功的新憑證", recovered?.secret == claudeSecret("B2") && renewing.readActive()?.secret == claudeSecret("B2")
              && !pendingExists() && blocking { await calls.count } == before)

        // CLI 已自行更新（登入位置不是被換掉的那份）：暫存作廢。
        try writePrivateFile(try JSONEncoder().encode(left), to: renewing.pendingPath)
        _ = blocking { try? await renewing.activeCredential(exchange: exchange()) }
        check("換發：登入位置已被 CLI 更新就丟掉暫存", renewing.readActive()?.secret == claudeSecret("B2") && !pendingExists())

        // 模擬換發中按下切換；租約應在讀／寫備份以前擋下切換。
        try keychainWrite(service: service, account: NSUserName(), secret: stale("A"))
        try writePrivateFile(config("A"), to: renewing.configPath)
        let switchBlocked = CallLog()
        let afterBlockedSwitch = blocking {
            try? await renewing.activeCredential { _, _ in
                do { try switchAccount(renewing, provider: "claude", to: "u-B|o", vault: vault) }
                catch { _ = await switchBlocked.add("busy") }
                return (200, ["access_token": "safe", "expires_in": 300])
            }
        }
        check("換發：同時切換被拒絕，不會混用帳號",
              blocking { await switchBlocked.count } == 1 && afterBlockedSwitch?.key == "u-A|o"
              && oauth(renewing.readActive()?.secret)["accessToken"] as? String == "safe")
        try switchAccount(renewing, provider: "claude", to: "u-B|o", vault: vault)
        check("換發：完成後可正常切換", renewing.readActive()?.key == "u-B|o")

        // 模擬 CLI 在網路等待期間改寫相同帳號的憑證。
        try keychainWrite(service: service, account: NSUserName(), secret: stale("B"))
        let externalSecret = claudeSecret("external")
        let changed = blocking { () -> UsageError? in
            do {
                _ = try await renewing.activeCredential { _, _ in
                    try keychainWrite(service: service, account: NSUserName(), secret: externalSecret)
                    return (200, ["access_token": "do-not-store", "expires_in": 300])
                }
                return nil
            } catch { return error as? UsageError }
        }
        check("換發：保留 CLI 外部更新", changed?.message.contains("略過寫回") == true
              && renewing.readActive()?.secret == externalSecret && !pendingExists())

        enum SyntheticFailure: Error { case write }
        var wrote = false, removed = false
        try ClaudeProvider.persistRenewal(journal: { throw SyntheticFailure.write }, write: { wrote = true }, cleanup: { removed = true })
        check("換發：備援失敗，正式寫入成功仍可用", wrote && !removed)
        var recoverable: UsageError?
        do { try ClaudeProvider.persistRenewal(journal: {}, write: { throw SyntheticFailure.write }, cleanup: { removed = true }) }
        catch { recoverable = error as? UsageError }
        check("換發：正式寫入失敗保留備援並回報", recoverable?.message.contains("已備份") == true && !removed)
        var lost: UsageError?
        do { try ClaudeProvider.persistRenewal(journal: { throw SyntheticFailure.write }, write: { throw SyntheticFailure.write }, cleanup: {}) }
        catch { lost = error as? UsageError }
        check("換發：兩處都失敗會要求重新登入", lost?.needsLogin == true)

        // 登入位置寫不進去（唯讀資料夾裡的憑證檔）：不可以把 refresh token 用掉。
        _ = shell("/usr/bin/security", ["delete-generic-password", "-s", service])
        let locked = tmp.appendingPathComponent("locked")
        var filed = renewing
        filed.credentialsFile = locked.appendingPathComponent("credentials.json").path
        try writePrivateFile(Data(stale("C").utf8), to: filed.credentialsFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        let count = blocking { await calls.count }
        let blocked = blocking { () -> UsageError? in
            do { _ = try await filed.activeCredential(exchange: exchange()); return nil } catch { return error as? UsageError }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
        check("換發：寫不進登入位置就不換", blocked?.needsLogin == true && blocking { await calls.count } == count && read(filed.credentialsFile) == stale("C"))
    } catch { check("Claude 換發：\(error.localizedDescription)", false) }

    print(failures == 0 ? "全部通過" : "\(failures) 項失敗")
    return failures == 0
}
