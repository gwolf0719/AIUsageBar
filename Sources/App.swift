import AppKit
import CryptoKit
import SwiftUI
import UserNotifications

// MARK: - 紀錄：~/Library/Application Support/AIUsageBar/

func quotaWarningKey(_ email: String, _ title: String) -> String {
    SHA256.hash(data: Data((email + "|" + title).utf8)).map { String(format: "%02x", $0) }.joined()
}

struct Store {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIUsageBar")
    private var lastURL: URL { dir.appendingPathComponent("last.json") }
    private var historyURL: URL { dir.appendingPathComponent("history.jsonl") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    func load() -> [String: Snapshot] {
        guard let data = try? Data(contentsOf: lastURL) else { return [:] }
        return (try? Self.decoder.decode([String: Snapshot].self, from: data)) ?? [:]
    }

    func save(_ snapshots: [String: Snapshot]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Self.encoder.encode(snapshots).write(to: lastURL, options: .atomic)
    }

    /// 每次數值有變動就追加一行（JSON Lines），方便之後用 jq / 試算表分析。
    func appendHistory(_ id: String, _ snapshot: Snapshot) {
        struct Line: Encodable { let provider: String; let snapshot: Snapshot }
        guard var data = try? Self.encoder.encode(Line(provider: id, snapshot: snapshot)) else { return }
        data.append(0x0A)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: historyURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: historyURL)
        }
    }
}

// MARK: - 狀態列圖像（每家一欄：上排「品牌圖示 剩餘%」、下排「重置倒數」）

struct StatusColumn {
    /// 品牌圖示（Resources/<icon>.svg）；找不到圖時改畫 label 文字。
    var icon = ""
    var label = ""
    var top: String
    var bottom: String
    var low = false   // 剩餘不足 20%：上排反白
    var dim = false   // 資料不是最新：整欄變淡
}

enum StatusRenderer {
    static func columns(_ providers: [Provider], _ states: [String: ProviderState], now: Date = Date()) -> [StatusColumn] {
        providers.map { p in
            let state = states[p.id] ?? ProviderState()
            guard let w = state.snapshot?.headline else {
                return StatusColumn(icon: p.id, label: p.short, top: "—", bottom: state.needsLogin ? L("未登入", "Sign in", "未ログイン") : "--", dim: true)
            }
            let health = QuotaHealth.assess(state, now: now)
            let bottom = health == .login ? L("未登入", "Sign in", "未ログイン") : health == .stale ? L("待更新", "Stale", "要更新") : countdown(w.resetsAt, now: now)
            return StatusColumn(icon: p.id, label: p.short, top: percentText(w.remaining), bottom: bottom,
                                low: w.remaining < 20, dim: !health.isFresh)
        }
    }

    static func icon(_ name: String) -> NSImage? {
        guard !name.isEmpty, let url = Bundle.main.url(forResource: name, withExtension: "svg") else { return nil }
        return NSImage(contentsOf: url)
    }

    static func image(_ columns: [StatusColumn]) -> NSImage {
        // 圖示放不進來時（例如沒有包成 .app 執行），退回文字代號。
        let icons = columns.map { icon($0.icon) }
        let columns = zip(columns, icons).map { c, icon -> StatusColumn in
            var c = c
            if icon == nil, !c.label.isEmpty { c.top = "\(c.label) \(c.top)" }
            return c
        }
        let iconSize: CGFloat = 9.5, iconGap: CGFloat = 2.5
        let topFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let bottomFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let gap: CGFloat = 9, pad: CGFloat = 3
        func text(_ s: String, _ font: NSFont, _ alpha: CGFloat) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black.withAlphaComponent(alpha)])
        }
        func topWidth(_ i: Int) -> CGFloat {
            text(columns[i].top, topFont, 1).size().width + (icons[i] == nil ? 0 : iconSize + iconGap)
        }
        let widths = columns.indices.map { i in
            ceil(max(topWidth(i), text(columns[i].bottom, bottomFont, 1).size().width)) + pad * 2
        }
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, columns.count - 1))
        let image = NSImage(size: NSSize(width: max(total, 1), height: 22), flipped: false) { _ in
            var x: CGFloat = 0
            for (i, (c, width)) in zip(columns, widths).enumerated() {
                let alpha: CGFloat = c.dim ? 0.45 : 1
                let top = text(c.top, topFont, c.low ? 1 : alpha), bottom = text(c.bottom, bottomFont, alpha)
                let startX = x + (width - topWidth(i)) / 2
                let iconRect = NSRect(x: startX, y: 11.5, width: iconSize, height: iconSize)
                let topOrigin = NSPoint(x: startX + (icons[i] == nil ? 0 : iconSize + iconGap), y: 10.5)
                if c.low {
                    NSColor.black.withAlphaComponent(alpha).setFill()
                    NSBezierPath(roundedRect: NSRect(x: x, y: 10.5, width: width, height: 11.5), xRadius: 3, yRadius: 3).fill()
                    icons[i]?.draw(in: iconRect, from: .zero, operation: .destinationOut, fraction: 1)
                    NSGraphicsContext.current?.compositingOperation = .destinationOut
                    top.draw(at: topOrigin)
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                } else {
                    icons[i]?.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: alpha)
                    top.draw(at: topOrigin)
                }
                bottom.draw(at: NSPoint(x: x + (width - bottom.size().width) / 2, y: 0))
                x += width + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// 驗證用：把狀態列圖像放大畫在淺灰底上輸出成 PNG。
    static func writePNG(_ image: NSImage, to path: String, scale: CGFloat = 4) throws {
        let size = NSSize(width: image.size.width + 12, height: image.size.height + 8)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(x: 6, y: 4, width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var poll: Timer?
    private func startPolling() {
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: Double(model.preferences.minutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        poll?.tolerance = 30
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store = Store()
    private let model = DashboardModel()
    private let vault = AccountVault()
    private var book = AccountBook() {
        didSet { model.book = book }
    }
    private let popover = NSPopover()
    private var states: [String: ProviderState] = [:] {
        didSet { model.states = states }
    }
    private var lastRefresh = Date.distantPast
    private var refreshing = false {
        didSet { model.refreshing = refreshing }
    }
    /// 使用者按了登入之後的這段時間內，每 15 秒查一次，登入完成能馬上反映。
    private var fastPollUntil = Date.distantPast
    private var agyLoginPending = false
    private var agyLoginStarted = Date.distantPast
    private var agyWaitingFrom: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        if let warnings = defaults.dictionary(forKey: "agyLowQuotaWarned"), warnings.keys.contains(where: { $0.contains("@") }) {
            defaults.set(warnings.filter { !$0.key.contains("@") }, forKey: "agyLowQuotaWarned")
        }
        for (id, snapshot) in store.load() { states[id] = ProviderState(snapshot: snapshot, error: "尚未更新") }
        book = vault.loadBook()
        item.autosaveName = "AIUsageBar"

        model.onRefresh = { [weak self] in ClaudeProvider.pacing.allowNow(); self?.refresh() }
        model.onOpenStore = { [weak self] in self?.openStore() }
        model.onLogin = { [weak self] provider in self?.login(provider) }
        model.onSwitch = { [weak self] provider, key in self?.confirmSwitch(provider, key) }
        model.onRemove = { [weak self] provider, key in self?.confirmRemove(provider, key) }
        let hosting = NSHostingController(rootView: DashboardView(model: model))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = true
        item.button?.target = self
        item.button?.action = #selector(togglePopover)

        render()
        refresh()
        if CommandLine.arguments.contains("--show-resources") || CommandLine.arguments.contains("--show-settings") {
            model.tab = CommandLine.arguments.contains("--show-settings") ? "settings" : "guard"
            DispatchQueue.main.async { [weak self] in self?.togglePopover() }
        }
        if CommandLine.arguments.contains("--where") {
            // 診斷用：印出狀態列項目的實際位置後結束（瀏海機種項目太多時會被擠到看不見）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [item] in
                let w = item.button?.window
                print("frame:", w?.frame ?? .zero, "visible:", w?.occlusionState.contains(.visible) ?? false,
                      "screen:", w?.screen?.frame ?? .zero, "safeTop:", w?.screen?.safeAreaInsets.top ?? 0)
                exit(0)
            }
        }
        startPolling()
        model.onPreferences = { [weak self] previous in
            guard let self else { return }
            if previous.minutes != self.model.preferences.minutes { self.startPolling() }
            self.render()
        }
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard Date() < self.fastPollUntil else {
                    self.agyLoginPending = false
                    return
                }
                if self.agyLoginPending {
                    let previous = self.agyWaitingFrom
                    let current = await Task.detached { try? AgyProvider.currentEmail() }.value
                    if let current, current != previous {
                        self.agyLoginPending = false
                        self.refresh()
                        return
                    }
                }
                // 只看本機登入狀態有沒有變（新帳號登入完成、或登入恢復），有變才真的去查網路。
                let changed = allProviders.contains { p in
                    guard let source = p as? CredentialSource else { return false }
                    return source.readActive()?.key != self.book.active[p.id]
                }
                if changed || self.states.values.contains(where: \.needsLogin) { self.refresh() }
            }
        }
        // 倒數每分鐘重畫一次（不打網路）。
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.render() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        model.guardModel.visible = false
        model.confirmingReset = false
        model.guardModel.confirming = false
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = item.button else { return }
        model.now = Date()
        // 卡片區最多到螢幕可用高度扣掉標題、底列與彈出框邊距，超過就捲動。
        if let screen = button.window?.screen ?? NSScreen.main {
            model.maxCardsHeight = max(230, screen.visibleFrame.height - 205)
        }
        model.reloadLoginItem()
        if Date().timeIntervalSince(lastRefresh) >= Double(model.preferences.minutes * 60) { refresh() }
        model.guardModel.visible = true
        if model.tab == "guard" || model.tab == "settings" { model.guardModel.refresh() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            let (next, nextBook) = await refreshEverything(allProviders, states: states, book: book, vault: vault)
            // 紀錄：任何帳號的數值有變就追加一行（snapshot 內含帳號 email）。
            for r in nextBook.records {
                guard let s = r.snapshot, book.record(r.provider, r.key)?.snapshot?.windows != s.windows else { continue }
                store.appendHistory(r.provider, s)
            }
            states = next
            book = nextBook
            try? vault.saveBook(book)
            store.save(states.compactMapValues(\.snapshot))
            lastRefresh = Date()
            model.lastRefresh = lastRefresh
            refreshing = false
            notifyAgyLow()
            render()
        }
    }

    private var notificationInFlight = false

    private func currentNotice() -> QuotaNotice? {
        guard !refreshing, let account = book.active["agy"],
              let state = states["agy"], state.error == nil, let snapshot = state.snapshot,
              snapshot.accountKey == account,
              QuotaNotice.canNotify(fetched: snapshot.fetchedAt, loginStarted: agyLoginStarted,
                                    pending: agyLoginPending, now: Date()) else { return nil }
        let defaults = UserDefaults.standard
        let previous = defaults.dictionary(forKey: "agyLowQuotaWarned") as? [String: String] ?? [:]
        let notice = QuotaNotice(snapshot: snapshot, account: account, preferences: model.preferences,
                                 previous: previous, now: Date())
        if previous != notice.sent { defaults.set(notice.sent, forKey: "agyLowQuotaWarned") }
        return notice.pending.isEmpty ? nil : notice
    }

    private func notifyAgyLow() {
        guard !notificationInFlight, currentNotice() != nil else { return }
        notificationInFlight = true
        Task {
            defer { notificationInFlight = false }
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
                  let notice = currentNotice() else { return }
            let titles = notice.titles.joined(separator: "・")
            let content = UNMutableNotificationContent()
            content.title = L("Antigravity CLI 額度偏低", "Antigravity CLI quota is low", "Antigravity CLI の残量が少なくなりました")
            content.body = L("\(titles)。請自行決定是否切換。", "\(titles). Review your account in AIUsageBar.", "\(titles)。必要に応じてアカウントを切り替えてください。")
            content.sound = .default
            do {
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                let saved = notice.sent.merging(notice.pending) { _, new in new }
                UserDefaults.standard.set(saved, forKey: "agyLowQuotaWarned")
            } catch { return }
        }
    }

    private func render() {
        model.now = Date()
        item.button?.image = StatusRenderer.image(StatusRenderer.columns(model.preferences.menuProviders, states))
        item.button?.toolTip = L("AI 用量：剩餘百分比／距離重置", "AI quota remaining and time until reset", "AI の残量とリセットまでの時間")
    }

    // MARK: 帳號

    private func login(_ provider: Provider) {
        if provider is AgyProvider {
            if book.active[provider.id] != nil {
                guard ask(L("手動切換 Antigravity CLI？", "Switch Antigravity CLI accounts?", "Antigravity CLI のアカウントを切り替えますか？"), L("agy 只支援目前 Google 帳號。此操作會先登出目前 CLI，請確認已結束執行中的工作，並在接下來的 Google 登入頁由你選擇帳號。舊帳號只保留額度紀錄。", "Finish running CLI tasks first. This signs you out of agy and opens Google sign-in to select an account. Only the previous usage history is kept.", "CLI の作業を終了してください。agy からログアウトした後、Google でアカウントを選択します。以前の使用履歴のみ保持します。"), confirm: L("開啟手動登入", "Open sign-in", "ログインを開く")) else { return }
                guard canEditAccounts() else { return }
                agyLoginPending = performLogin(AgyProvider.switchLogin)
            } else {
                popover.performClose(nil)
                agyLoginPending = performLogin(provider.login)
            }
            if agyLoginPending { agyLoginStarted = Date() }
            agyWaitingFrom = book.active[provider.id]
            fastPollUntil = Date().addingTimeInterval(300)
            return
        }
        popover.performClose(nil)
        // 登入新帳號會蓋掉 CLI 現在的登入：先把目前這份存起來，之後才切得回來。
        if let source = provider as? CredentialSource, let current = source.readActive(), !vault.save(provider.id, current) {
            let alert = NSAlert()
            alert.messageText = localMessage("無法備份目前登入，已停止切換")
            alert.runModal()
            return
        }
        performLogin(provider.login)
        fastPollUntil = Date().addingTimeInterval(300)
    }

    private func ask(_ title: String, _ detail: String, confirm: String) -> Bool {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: L("取消", "Cancel", "キャンセル"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func canEditAccounts() -> Bool {
        if !refreshing { return true }
        let alert = NSAlert()
        alert.messageText = L("正在更新額度，請稍後再操作帳號", "Wait for the usage update before changing accounts.", "使用量の更新後に操作してください。")
        alert.runModal()
        return false
    }

    private func confirmSwitch(_ provider: Provider, _ key: String) {
        guard canEditAccounts() else { return }
        if provider is AgyProvider {
            guard let target = book.record(provider.id, key),
                  ask(L("手動登入 \(target.email)？", "Sign in as \(target.email)?", "\(target.email) でログインしますか？"), L("官方 agy 沒有雙帳號登入切換指令；請先結束執行中的 CLI 工作。接下來只開啟官方登出／登入流程，由你選擇這個 Google 帳號。原額度紀錄保留。", "Finish CLI tasks first. After agy signs out, choose this Google account when signing back in. Usage history is kept.", "CLI の作業を終了してから、agy のログアウト後にこの Google アカウントを選択してください。使用履歴は保持されます。"), confirm: L("開啟手動登入", "Open sign-in", "ログインを開く")) else { return }
            guard canEditAccounts() else { return }
            agyLoginPending = performLogin(AgyProvider.switchLogin)
            if agyLoginPending { agyLoginStarted = Date() }
            agyWaitingFrom = book.active[provider.id]
            fastPollUntil = Date().addingTimeInterval(300)
            return
        }
        guard let source = provider as? CredentialSource, let target = book.record(provider.id, key) else { return }
        let name = provider.title.components(separatedBy: "（").first ?? provider.title
        let current = book.active[provider.id].flatMap { book.record(provider.id, $0)?.email } ?? L("目前的帳號", "the current account", "現在のアカウント")
        guard ask(L("把 \(name) 切換到 \(target.email)？", "Switch \(name) to \(target.email)?", "\(name) を \(target.email) に切り替えますか？"),
                  L("會先保存 \(current) 的登入，之後可切回。請重新開啟 CLI 以套用新帳號。", "The sign-in for \(current) will be saved so you can switch back. Restart the CLI to use the new account.", "\(current) のログイン情報を保存します。切り替え後に CLI を再起動してください。"),
                  confirm: L("切換", "Switch", "切り替える")) else { return }
        guard canEditAccounts() else { return }
        do {
            try switchAccount(source, provider: provider.id, to: key, vault: vault)
            refresh()
        } catch {
            let alert = NSAlert()
            alert.messageText = L("切換失敗", "Could not switch accounts", "切り替えに失敗しました")
            alert.informativeText = localMessage(error.localizedDescription)
            alert.runModal()
        }
    }

    private func confirmRemove(_ provider: Provider, _ key: String) {
        guard canEditAccounts(), let record = book.record(provider.id, key),
              ask(L("移除 \(record.email)？", "Remove \(record.email)?", "\(record.email) を削除しますか？"), L("移除帳號清單中的項目與登入副本。用量歷史仍保留信箱與額度，CLI 維持登入。", "Remove the account entry and local sign-in copy. Usage logs retain the email and quotas. The CLI stays signed in.", "一覧からアカウントとログイン情報のコピーを削除します。使用履歴にはメールアドレスと使用量が残ります。CLI のログインは維持されます。"), confirm: L("移除", "Remove", "削除")) else { return }
        guard canEditAccounts(), book.active[provider.id] != key else { return }
        do {
            var updated = book
            updated.remove(provider.id, key)
            if provider is AgyProvider {
                try vault.saveAgyAccounts(vault.agyAccounts().filter { $0 != key })
                try vault.saveAgyBook(updated)
            } else {
                try vault.delete(provider.id, key)
                try vault.saveBook(updated)
            }
            book = updated
        } catch {
            let alert = NSAlert()
            alert.messageText = L("移除未完整完成", "Removal incomplete", "一部を削除できませんでした")
            alert.informativeText = L("請檢查本機檔案權限並重試。已移除的登入副本不會自動復原。", "Check file permissions and retry. Deleted sign-in copies cannot be restored automatically.", "ファイルのアクセス権を確認して再試行してください。削除済みのコピーは自動復元されません。")
            alert.runModal()
        }
    }

    private func openStore() {
        popover.performClose(nil)
        try? FileManager.default.createDirectory(at: store.dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(store.dir)
    }
}
