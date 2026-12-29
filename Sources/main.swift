import AppKit

// 命令列模式（驗證用）：
//   --selftest            跑解析器與格式化的自我測試
//   --dump                實際抓一次三家用量並印出（不印任何金鑰）
//   --snapshot <png>      抓一次並把狀態列圖像輸出成 PNG
//   --login-item on|off|status
//   --render-dashboard <路徑>  把儀表板輸出成淺色／深色 PNG
//   --where               印出狀態列項目的螢幕位置（診斷是否被瀏海擠掉）
//   --terminal-test <檔案> 用登入同一條路徑開終端機，只建立標記檔
//   --accounts-test       用暫存檔與測試用鑰匙圈項目演練「存帳號→切換→切回」，不碰真正的登入

let args = CommandLine.arguments
if args.contains("--selftest") || args.contains("--accounts-test") {
    AppLanguage.testLanguage = .zh
}

func describe(_ results: [String: Result<Snapshot, UsageError>]) {
    for p in allProviders {
        switch results[p.id] {
        case .success(let s):
            print("\(localMessage(p.title))  \(L("方案", "Plan", "プラン")): \(s.plan ?? "?")")
            for w in s.windows {
                let amount = percentText(w.remaining)
                let time = countdown(w.resetsAt)
                let state = w.disabled == true ? L("暫不適用", "Unavailable", "対象外") :
                    L("剩 \(amount)，\(time) 後重置", "\(amount) left, resets in \(time)", "残り \(amount)、\(time) 後にリセット")
                print("  \(w.headline ? "*" : " ") \(w.title): \(state)")
            }
        case .failure(let e): print("\(localMessage(p.title))  \(localMessage(e.message))")
        case nil: print("\(localMessage(p.title))  \(L("無結果", "No result", "データなし"))")
        }
    }
}

if args.contains("--guard-status") {
    do {
        let report = try GuardCommand.status.run()
        let usage = HostUsage.read()
        print(L("記憶體壓力", "Memory pressure", "メモリプレッシャー") + " " + usage.displayPressure + " · " + L("磁碟可用", "Free disk", "空き容量") + " " + (usage.free.map(diskBytes) ?? "—"))
        print(L("背景回收", "Cleanup", "自動整理") + " " + report.state + " · " + L("待複查", "Pending", "再確認待ち") + " \(report.pending) · " + L("歷史", "History", "履歴") + " \(report.history.count)")
        print("Godot · " + report.godotStatus)
        exit(0)
    } catch { print(L("無法讀取資源回收狀態", "Cleanup status unavailable", "自動整理の状態を取得できません")); exit(1) }
} else if let i = args.firstIndex(of: "--render-guard-demo"), i+1 < args.count {
    Task { @MainActor in
        let model = DashboardModel()
        model.tab = "guard"
        let guardModel = model.guardModel
        guardModel.demo = true
        model.loginItem = LoginItem(status: .requiresApproval)
        guardModel.usage = HostUsage(pressure: "正常", swap: 400_000_000, free: 45_000_000_000, total: 1_000_000_000_000)
        let demo = #"{"enabled":true,"running":false,"failed":false,"outdated":false,"pending":1,"godot":true,"godotPending":1,"history":[[1798509624,"godot",1],[1798509624,"electron",2]],"results":{"electron":"ok","npx":"ok","uv":"busy"},"due":{}}"#
        guardModel.report = try! JSONDecoder().decode(GuardReport.self, from: Data(demo.utf8))
        renderDashboardPNG(model, dark: false, to: args[i+1] + "-light.png")
        renderDashboardPNG(model, dark: true, to: args[i+1] + "-dark.png")
        model.tab = "settings"
        renderDashboardPNG(model, dark: false, to: args[i+1] + "-settings.png")
        model.loginItem = LoginItem(status: .enabled)
        renderDashboardPNG(model, dark: true, to: args[i+1] + "-enabled.png")
        guardModel.report = try! JSONDecoder().decode(GuardReport.self, from: Data(demo.replacingOccurrences(of: "true", with: "false").utf8))
        model.loginItem = LoginItem(status: .notFound)
        guardModel.confirming = true
        renderDashboardPNG(model, dark: false, to: args[i+1] + "-confirm.png")
        model.maxCardsHeight = 320
        renderDashboardPNG(model, dark: false, to: args[i+1] + "-short.png")
        exit(0)
    }
    RunLoop.main.run()
} else if args.contains("--cleanup-test") {
    exit(runCleanupTest() ? 0 : 1)
} else if args.contains("--cleanup-scan") {
    let scan = CleanupEngine.live().scan()
    for f in scan.footprints {
        let bytes = f.present ? diskBytes(f.bytes) : L("未發現或不可讀", "Missing or unreadable", "不明または読み取り不可")
        let partial = f.partial ? L("（部分）", " (partial)", "（一部）") : ""
        let status = f.busy ? L("唯讀／使用中或未知", "Read only / busy or unknown", "読み取り専用／使用中または不明") : L("候選", "Candidates", "候補") + " \(f.candidates)"
        print("\(f.displayTitle): \(bytes)\(partial) · \(status) · \(f.rootsRead) roots / \(f.entries) entries")
    }
    print(L("安全候選", "Eligible files", "対象ファイル") + ": \(scan.candidates.count)")
    exit(0)
} else if args.contains("--selftest") {
    let usage = runSelfTest()
    let cleanup = runCleanupTest()
    exit(usage && cleanup ? 0 : 1)
} else if args.contains("--accounts-test") {
    exit(runAccountsTest() ? 0 : 1)
} else if let i = args.firstIndex(of: "--track-agy-accounts") {
    let emails = Array(args.dropFirst(i + 1))
    guard emails.count == 2 else { print("請提供兩個 Google 帳號 email"); exit(1) }
    do { try AccountVault().saveAgyAccounts(emails); print("已保存兩個追蹤帳號（僅 email）") }
    catch { print("帳號設定失敗"); exit(1) }
} else if let i = args.firstIndex(of: "--verify-agy"), i + 1 < args.count {
    // 只實跑官方 agy，不觸發其他服務；本機私有額度快照與截圖，無登入變更。
    Task { @MainActor in
        let vault = AccountVault()
        let (states, book) = await refreshEverything([AgyProvider()], states: [:], book: vault.loadBook(), vault: vault)
        do { try vault.saveAgyBook(book) }
        catch { print("agy 快照保存失敗"); exit(1) }
        let model = DashboardModel()
        model.providers = [AgyProvider()]
        model.states = states; model.book = book
        model.lastRefresh = Date()
        model.maxCardsHeight = 950
        renderDashboardPNG(model, dark: false, to: args[i+1] + "-light.png")
        renderDashboardPNG(model, dark: true, to: args[i+1] + "-dark.png")
        if let s = states["agy"]?.snapshot {
            print("已核實目前 agy 帳號：\(s.account ?? "?")")
            describe(["agy": .success(s)])
            for r in book.others("agy") { print("其他帳號：\(r.email)・\(r.snapshot == nil ? "尚未讀取" : "上次實測")") }
            exit(0)
        }
        print(states["agy"]?.error ?? "agy 尚無資料")
        exit(1)
    }
    RunLoop.main.run()
} else if args.contains("--dump") || args.contains("--snapshot") {
    Task {
        let results = await fetchAll(allProviders)
        describe(results)
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            var states: [String: ProviderState] = [:]
            for (id, r) in results {
                if case .success(let s) = r { states[id] = ProviderState(snapshot: s) } else { states[id] = ProviderState() }
            }
            var columns = StatusRenderer.columns(allProviders, states)
            // 多畫兩欄示範「額度不足」與「資料過期」的樣子。
            columns.append(StatusColumn(icon: "claude", label: "CL", top: "12%", bottom: "45m", low: true))
            columns.append(StatusColumn(icon: "gemini", label: "GM", top: "60%", bottom: "2h10m", dim: true))
            try? StatusRenderer.writePNG(StatusRenderer.image(columns), to: args[i + 1])
        }
        exit(0)
    }
    RunLoop.main.run()
} else if let i = args.firstIndex(of: "--render-cleanup-demo"), i + 1 < args.count {
    Task { @MainActor in
        let model = DashboardModel(); model.tab = "disk"
        var scan = CleanupScan()
        scan.footprints = [
            DiskFootprint(id: "codex", title: "Codex", bytes: 8_900_000_000, present: true, partial: true, busy: true),
            DiskFootprint(id: "claude", title: "Claude / Claude Code", bytes: 1_200_000_000, present: true, busy: true),
            DiskFootprint(id: "agy", title: "Antigravity / Gemini", bytes: 250_000_000, present: true),
            DiskFootprint(id: "orca", title: "Orca", bytes: 4_400_000_000, present: true, busy: true),
            DiskFootprint(id: "other", title: "其他 AI 工具", bytes: 45_000_000, present: true)]
        scan.bytesAvailable = 15_000_000_000
        model.diskCleanup.snapshot = scan
        renderDashboardPNG(model, dark: false, to: args[i+1] + "-light.png")
        model.maxCardsHeight = 350
        renderDashboardPNG(model, dark: true, to: args[i+1] + "-short.png")
        exit(0)
    }
    RunLoop.main.run()
} else if let i = (args.firstIndex(of: "--render-dashboard-preview") ?? args.firstIndex(of: "--render-dashboard-demo")), i + 1 < args.count {
    // UI 驗收專用。只讀本機既有快照或全部假資料，不打任何額度 API。
    Task { @MainActor in
        let model = DashboardModel()
        let now = Date()
        model.now = now
        if args.contains("--render-dashboard-demo") {
            func snap(_ email: String, _ plan: String?, _ windows: [UsageWindow], offset: TimeInterval = 0) -> Snapshot {
                Snapshot(plan: plan, windows: windows, fetchedAt: now.addingTimeInterval(offset), account: email, accountKey: email)
            }
            let codex = snap("demo.personal@example.com", "Pro", [
                UsageWindow(name: "5 小時", usedPercent: 28, resetsAt: now.addingTimeInterval(2*3600)),
                UsageWindow(name: "每週", usedPercent: 71, resetsAt: now.addingTimeInterval(86400*3))])
            let claude = snap("demo.work@example.com", "Max 5x", [
                UsageWindow(name: "5 小時", usedPercent: 9, resetsAt: now.addingTimeInterval(4*3600)),
                UsageWindow(name: "每週", usedPercent: 24, resetsAt: now.addingTimeInterval(86400*5))])
            let agy = snap("demo.company@example.com", nil, [
                UsageWindow(name: "每週", usedPercent: 0, resetsAt: now.addingTimeInterval(86400*6+3600), group: "Gemini")])
            let other = snap("demo.personal@example.com", "Pro", [
                UsageWindow(name: "5 小時", usedPercent: 0, resetsAt: nil, headline: false, group: "Gemini", disabled: true),
                UsageWindow(name: "每週", usedPercent: 100, resetsAt: now.addingTimeInterval(86400*3+3600), group: "Gemini"),
                UsageWindow(name: "5 小時", usedPercent: 12, resetsAt: nil, group: "Claude / GPT"),
                UsageWindow(name: "每週", usedPercent: 7, resetsAt: nil, group: "Claude / GPT")], offset: -1200)
            model.states = [
                "codex": ProviderState(snapshot: codex),
                "claude": ProviderState(snapshot: claude),
                "agy": ProviderState(snapshot: agy)]
            var b = AccountBook()
            b.active["agy"] = "demo.company@example.com"
            b.records = [
                AccountRecord(provider: "agy", key: "demo.personal@example.com", email: "demo.personal@example.com", snapshot: other, error: "上次實測，非即時", hasCredential: false)
            ]
            model.book = b
            model.lastRefresh = now
        } else {
            let records = Store().load()
            for p in model.providers {
                if let snap = records[p.id] {
                    let stale = now.timeIntervalSince(snap.fetchedAt) > 720 || snap.headline?.resetsAt.map { $0 <= now } == true
                    model.states[p.id] = ProviderState(snapshot: snap, error: stale ? "資料為本機上次紀錄" : nil)
                } else {
                    model.states[p.id] = ProviderState(error: "尚未取得額度")
                }
            }
            model.book = AccountVault().loadBook()
            model.lastRefresh = model.states.values.compactMap { $0.snapshot?.fetchedAt }.max()
        }
        let base = args[i+1]
        renderDashboardPNG(model, dark: false, to: base + "-light.png")
        renderDashboardPNG(model, dark: true, to: base + "-dark.png")
        // 展開並驗證帳號資訊仍保留；再驗證小螢幕與無法登入的狀態。
        model.expandedAccounts = Set(model.providers.flatMap { p in model.book.others(p.id).map { p.id + "|" + $0.key } })
        renderDashboardPNG(model, dark: false, to: base + "-expanded.png")
        model.maxCardsHeight = 350
        renderDashboardPNG(model, dark: true, to: base + "-short.png")
        if args.contains("--render-dashboard-demo") {
            model.maxCardsHeight = 10000; model.expandedAccounts = []
            model.states["claude"] = ProviderState(error: "登入已過期，請重新登入", needsLogin: true)
            model.states["codex"]?.error = "連線失敗：網路離線"
            renderDashboardPNG(model, dark: false, to: base + "-states.png")
        }
        exit(0)
    }
    RunLoop.main.run()
} else if let i = args.firstIndex(of: "--render-dashboard"), i + 1 < args.count {
    // 驗證用：實際抓一次，把儀表板畫成淺色與深色兩張 PNG（<路徑>-light.png、<路徑>-dark.png）。
    Task { @MainActor in
        let results = await fetchAll(allProviders)
        let model = DashboardModel()
        for (id, r) in results {
            switch r {
            case .success(let s): model.states[id] = ProviderState(snapshot: s)
            case .failure(let e): model.states[id] = ProviderState(error: e.message, needsLogin: e.needsLogin)
            }
        }
        model.lastRefresh = Date()
        model.book = AccountVault().loadBook()
        renderDashboardPNG(model, dark: false, to: args[i + 1] + "-light.png")
        renderDashboardPNG(model, dark: true, to: args[i + 1] + "-dark.png")
        // 第三張：示範「未登入」「連線失敗＋額度偏低」的樣子（假資料，只用於檢查排版）。
        let soon = Date().addingTimeInterval(45 * 60)
        // 這張全部是假資料（不含真實帳號），README 的截圖用它。
        model.states["claude"] = ProviderState(error: "未登入", needsLogin: true)
        model.states["gemini"] = ProviderState(snapshot: Snapshot(plan: "Google AI Pro", windows: [
            UsageWindow(name: "5 小時", usedPercent: 8, resetsAt: Date().addingTimeInterval(4 * 3600), group: "Gemini"),
            UsageWindow(name: "每週", usedPercent: 42, resetsAt: Date().addingTimeInterval(4 * 86400 + 5 * 3600), group: "Gemini"),
            UsageWindow(name: "每週", usedPercent: 12, resetsAt: Date().addingTimeInterval(6 * 86400), group: "Gemini 4 Argon"),
            UsageWindow(name: "5 小時", usedPercent: 0, resetsAt: Date().addingTimeInterval(5 * 3600), headline: false, group: "Claude / GPT"),
            UsageWindow(name: "每週", usedPercent: 0, resetsAt: Date().addingTimeInterval(7 * 86400), headline: false, group: "Claude / GPT")],
            fetchedAt: Date(), account: "me@gmail.com", accountKey: "me@gmail.com"))
        model.states["codex"] = ProviderState(
            snapshot: Snapshot(plan: "plus", windows: [
                UsageWindow(name: "5 小時", usedPercent: 88, resetsAt: soon),
                UsageWindow(name: "每週", usedPercent: 61, resetsAt: Date().addingTimeInterval(3 * 86400))],
                fetchedAt: Date().addingTimeInterval(-1800), account: "me@example.com", accountKey: "a"),
            error: "連線失敗：網路離線")
        model.states["agy"] = ProviderState(snapshot: Snapshot(plan: nil, windows: [
            UsageWindow(name: "5 小時", usedPercent: 0, resetsAt: nil, headline: false, group: "Gemini", disabled: true),
            UsageWindow(name: "每週", usedPercent: 100, resetsAt: Date().addingTimeInterval(2*86400), group: "Gemini"),
            UsageWindow(name: "5 小時", usedPercent: 12, resetsAt: Date().addingTimeInterval(5400), group: "Claude / GPT"),
            UsageWindow(name: "每週", usedPercent: 20, resetsAt: nil, group: "Claude / GPT")
        ], fetchedAt: Date(), account: "person@example.com", accountKey: "person@example.com"))
        // 假的其他帳號：一個即時、一個舊紀錄且已過重置時間（應顯示回滿）。
        var demo = AccountBook()
        demo.active["codex"] = "a"
        demo.active["agy"] = "person@example.com"
        demo.records = [
            AccountRecord(provider: "agy", key: "work@example.com", email: "work@example.com", snapshot: Snapshot(plan: nil, windows: [
                UsageWindow(name: "5 小時", usedPercent: 25, resetsAt: Date().addingTimeInterval(3600), group: "Gemini"),
                UsageWindow(name: "每週", usedPercent: 40, resetsAt: Date().addingTimeInterval(3*86400), group: "Gemini")
            ], fetchedAt: Date().addingTimeInterval(-600), account: "work@example.com", accountKey: "work@example.com"), error: "上次實測，非即時", hasCredential: false),
            AccountRecord(provider: "codex", key: "b", email: "work@example.com",
                          snapshot: Snapshot(plan: "team", windows: [UsageWindow(name: "每週", usedPercent: 35, resetsAt: Date().addingTimeInterval(2 * 86400))],
                                             fetchedAt: Date()), hasCredential: true),
            AccountRecord(provider: "codex", key: "c", email: "side-project@example.com",
                          snapshot: Snapshot(plan: "plus", windows: [UsageWindow(name: "每週", usedPercent: 97, resetsAt: Date().addingTimeInterval(-600))],
                                             fetchedAt: Date().addingTimeInterval(-86400 * 3)), error: "登入已過期", hasCredential: true),
            AccountRecord(provider: "gemini", key: "g2", email: "old@gmail.com",
                          snapshot: Snapshot(plan: "Free", windows: [UsageWindow(name: "Gemini 3 Pro", usedPercent: 80, resetsAt: Date().addingTimeInterval(3 * 3600))],
                                             fetchedAt: Date().addingTimeInterval(-7200)), error: "不在使用中", hasCredential: false),
        ]
        model.book = demo
        renderDashboardPNG(model, dark: false, to: args[i + 1] + "-states.png")
        // 第四張：螢幕高度不夠時，卡片區應改成捲動，標題與底列仍在。
        model.maxCardsHeight = 420
        renderDashboardPNG(model, dark: true, to: args[i + 1] + "-short.png")
        exit(0)
    }
    RunLoop.main.run()
} else if let i = args.firstIndex(of: "--terminal-test"), i + 1 < args.count {
    // 驗證用：走跟「點這裡登入」完全相同的 .command 開啟路徑，只是指令換成建立一個標記檔。
    let ok = performLogin(.terminal(title: "AIUsageBar 終端機測試", command: "touch '\(args[i + 1])'"))
    print(ok ? "已交給終端機開啟" : "開啟失敗")
} else if let i = args.firstIndex(of: "--login-item") {
    exit(LoginItem.command(i + 1 < args.count ? args[i + 1] : ""))
} else {
    MainActor.assumeIsolated {
        // 瀏海機種選單列太擠時，新項目會被排到最左邊而看不見；第一次啟動時預設放在靠右的位置。
        // 之後使用者按住 ⌘ 拖曳調整的位置會被系統記住，不會再被這裡覆蓋。
        let positionKey = "NSStatusItem Preferred Position AIUsageBar"
        if UserDefaults.standard.object(forKey: positionKey) == nil { UserDefaults.standard.set(260, forKey: positionKey) }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
