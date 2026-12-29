import AppKit
import SwiftUI

// 點狀態列彈出的儀表板（取代原本的文字選單）。

@MainActor
final class DashboardModel: ObservableObject {
    @Published var states: [String: ProviderState] = [:]
    var providers: [Provider] = allProviders
    @Published var refreshing = false
    @Published var lastRefresh: Date?
    @Published var now = Date()
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.preferences = Preferences.load(defaults)
    }
    @Published var preferences: Preferences {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save(defaults)
            onPreferences(oldValue)
        }
    }
    var onPreferences: (Preferences) -> Void = { _ in }
    @Published var loginItem = LoginItem.current
    @Published var changingLogin = false
    @Published var confirmingReset = false
    @Published var book = AccountBook()
    @Published var expandedAccounts: Set<String> = []
    @Published var tab = "usage"
    let guardModel = GuardModel()
    let diskCleanup = DiskCleanupModel()
    /// 卡片區的高度上限（螢幕放不下時改成捲動）。
    @Published var maxCardsHeight: CGFloat = 10_000

    var onRefresh: () -> Void = {}
    var onLogin: (Provider) -> Void = { _ in }
    var onSwitch: (Provider, String) -> Void = { _, _ in }
    var onRemove: (Provider, String) -> Void = { _, _ in }
    var onOpenStore: () -> Void = {}

    func setLaunchAtLogin(_ on: Bool) {
        guard !changingLogin else { return }
        changingLogin = true
        Task {
            loginItem = await Task.detached { LoginItem.set(on) }.value
            changingLogin = false
        }
    }

    func reloadLoginItem() {
        guard !changingLogin else { return }
        loginItem = .current
    }
}

// MARK: - 樣式

enum Theme {
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.135, green: 0.145, blue: 0.165, alpha: 1)
            : NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
    })
    static func brand(_ id: String) -> Color {
        switch id {
        case "codex": return Color(red: 0.06, green: 0.64, blue: 0.50)
        case "claude": return Color(red: 0.85, green: 0.47, blue: 0.34)
        default: return Color(red: 0.26, green: 0.52, blue: 0.96)
        }
    }

    /// 依剩餘比例上色：充足綠、偏低黃、不足紅。
    static func level(_ remaining: Double) -> Color {
        if remaining < 20 { return Color(red: 0.90, green: 0.27, blue: 0.24) }
        if remaining < 50 { return Color(red: 0.93, green: 0.62, blue: 0.13) }
        return Color(red: 0.20, green: 0.70, blue: 0.40)
    }

    /// 圖示本身的顏色：OpenAI 標誌是單色，跟著文字色走；其他用品牌色。
    static func mark(_ id: String) -> Color { id == "codex" ? .primary : brand(id) }

    static let card = Color.primary.opacity(0.045)
    static let hairline = Color.primary.opacity(0.08)
}

/// 品牌圖示（Resources/<id>.svg，向量、當成範本圖上色）。
@MainActor
func brandImage(_ id: String) -> NSImage? {
    if let cached = brandImageCache[id] { return cached }
    guard let url = Bundle.main.url(forResource: id, withExtension: "svg"), let image = NSImage(contentsOf: url) else { return nil }
    image.isTemplate = true
    brandImageCache[id] = image
    return image
}
@MainActor private var brandImageCache: [String: NSImage] = [:]

struct BrandIcon: View {
    let id: String
    let fallback: String
    var size: CGFloat = 30
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(Theme.brand(id).opacity(0.13))
            .frame(width: size, height: size)
            .overlay(Group {
                if let image = brandImage(id) {
                    Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
                        .foregroundColor(Theme.mark(id)).padding(size * 0.2)
                } else {
                    Text(fallback).font(.system(size: size * 0.33, weight: .bold, design: .rounded)).foregroundColor(Theme.brand(id))
                }
            })
    }
}

// MARK: - 工作台：先看狀態，再看數字；沒有平均不同方案的額度

private extension QuotaHealth {
    var title: String {
        switch self {
        case .ample: return L("充足", "Good", "十分")
        case .watch: return L("偏低", "Low", "少なめ")
        case .critical: return L("快用完", "Very low", "残りわずか")
        case .exhausted: return L("已用完", "Used up", "残量なし")
        case .stale: return L("待更新", "Stale", "要更新")
        case .login: return L("需登入", "Sign in", "要ログイン")
        case .unknown: return L("待確認", "Unknown", "未確認")
        }
    }

    var color: Color {
        switch self {
        case .ample: return Theme.level(80)
        case .watch: return Theme.level(35)
        case .critical, .exhausted: return Theme.level(10)
        default: return .secondary
        }
    }

    var icon: String {
        switch self {
        case .ample: return "checkmark.circle.fill"
        case .watch: return "exclamationmark.circle.fill"
        case .critical, .exhausted: return "exclamationmark.triangle.fill"
        case .login: return "person.crop.circle.badge.exclamationmark"
        case .stale: return "clock"
        case .unknown: return "questionmark.circle"
        }
    }
}

private func shortDate(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = AppLanguage.current.locale
    f.dateFormat = "M/d HH:mm"
    return f.string(from: date)
}

private func shortTime(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = AppLanguage.current.locale
    f.dateFormat = "HH:mm"
    return f.string(from: date)
}

struct DashboardView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(spacing: 0) {
            header
            ViewThatFits(in: .vertical) {
                content
                ScrollView(.vertical, showsIndicators: true) { content }
            }
            .frame(maxHeight: model.maxCardsHeight)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            footer
        }
        .environment(\.locale, AppLanguage.current.locale)
        .id(model.preferences.language)
        .frame(width: 420)
        .background(Theme.surface)
    }

    @ViewBuilder private var content: some View {
        if model.tab == "guard" { GuardPanel(model: model.guardModel, openSettings: { model.tab = "settings" }) }
        else if model.tab == "settings" { SettingsPanel(model: model) }
        else if model.tab == "disk" { DiskCleanupPanel(model: model.diskCleanup) }
        else { cards }
    }

    private var cards: some View {
        VStack(spacing: 7) {
            ForEach(model.providers.indices, id: \.self) { i in
                let p = model.providers[i]
                ProviderCard(provider: p, state: model.states[p.id] ?? ProviderState(), now: model.now,
                             others: model.book.others(p.id), expandedAccounts: $model.expandedAccounts,
                             onLogin: { model.onLogin(p) },
                             onSwitch: { model.onSwitch(p, $0) },
                             onRemove: { model.onRemove(p, $0) })
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.tab == "settings" ? L("設定", "Settings", "設定") : L("AI 工作台", "AI dashboard", "AI ダッシュボード"))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .tracking(0.15)
                    Text(model.tab == "usage" ? updatedText : L("本機資源 · 資料留在這台 Mac", "Local data stays on this Mac", "データはこの Mac に保存されます")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.tab == "guard" {
                    Button(L("重新整理", "Refresh", "再読み込み"), systemImage: "arrow.clockwise") { model.guardModel.refresh() }
                        .controlSize(.small).keyboardShortcut("r")
                } else if model.tab == "usage" {
                Button(action: model.onRefresh) {
                    HStack(spacing: 5) {
                        if model.refreshing {
                            ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 15, height: 15)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold))
                        }
                        Text(model.refreshing ? L("更新中", "Updating", "更新中") : L("更新", "Refresh", "更新")).font(.system(size: 12, weight: .semibold))
                    }
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r")
                .help(L("立即更新（⌘R）", "Refresh now (⌘R)", "今すぐ更新（⌘R）"))
                .disabled(model.refreshing)
                .accessibilityLabel(L("立即更新用量", "Refresh usage", "使用量を更新"))
                }
            }
            Picker(L("工作台", "Dashboard", "ダッシュボード"), selection: $model.tab) {
                Text(L("AI 額度", "Usage", "使用量")).tag("usage")
                Text(L("資源管理", "Resources", "リソース")).tag("guard")
                Text(L("磁碟清理", "Cleanup", "ディスク整理")).tag("disk")
                Text(L("設定", "Settings", "設定")).tag("settings")
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: model.tab) { _, tab in
                    model.confirmingReset = false
                    model.guardModel.confirming = false
                    if tab == "settings" { model.reloadLoginItem() }
                 }
            if model.tab == "usage" { summary }
        }
        .padding(.horizontal, 16)
        .padding(.top, 11)
        .padding(.bottom, 8)
    }

    private var nextReset: (String, Date)? {
        let candidates: [(String, Date)] = model.providers.flatMap { p -> [(String, Date)] in
            let state = model.states[p.id] ?? ProviderState()
            guard QuotaHealth.assess(state, now: model.now).isFresh, let s = state.snapshot else { return [] }
            let name = p.title.components(separatedBy: "（").first ?? p.title
            return s.windows.compactMap { w in
                guard w.disabled != true, let reset = w.resetsAt, reset > model.now else { return nil }
                return ("\(name) · \(w.title)", reset)
            }
        }
        return candidates.min { $0.1 < $1.1 }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                ForEach(model.providers.indices, id: \.self) { i in
                    let p = model.providers[i]
                    let state = model.states[p.id] ?? ProviderState()
                    QuickQuotaChip(name: p.id == "agy" ? "Antigravity" : p.title.components(separatedBy: "（").first ?? p.title,
                                   remaining: state.snapshot?.headline?.remaining,
                                   health: QuotaHealth.assess(state, now: model.now))
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Text(L("下一次重置", "Next reset", "次のリセット")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                if let next = nextReset {
                    Text(next.0).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 3)
                    Text(resetMoment(next.1, now: model.now)).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
                } else {
                    Spacer()
                    Text(L("尚無可確認時間", "No reset scheduled", "時刻未定")).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.hairline))
    }

    private var updatedText: String {
        if model.refreshing { return L("正在核對官方額度…", "Checking usage…", "使用量を確認中…") }
        guard let last = model.lastRefresh else { return L("尚未更新", "Not updated yet", "未更新") }
        let n = model.preferences.minutes
        return L("上次更新 \(shortTime(last)) · 每 \(n) 分鐘", "Updated \(shortTime(last)) · Every \(n) min", "更新 \(shortTime(last)) · \(n) 分ごと")
    }

    private var footer: some View {
        HStack(spacing: 14) {
            FooterButton(title: L("用量紀錄", "Usage logs", "使用履歴"), systemImage: "folder", action: model.onOpenStore)
            Spacer()
            FooterButton(title: L("結束", "Quit", "終了"), systemImage: "power") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

private struct QuickQuotaChip: View {
    let name: String
    let remaining: Double?
    let health: QuotaHealth

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(health.color).frame(width: 6, height: 6)
                Text(name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(remaining.map(percentText) ?? "—")
                    .font(.system(size: 19, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(health.color).lineLimit(1).layoutPriority(1)
                Text(health.title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(L("顯示目前帳號剩餘比例最低的額度，各服務分開計算。",
                "Shows the lowest remaining quota for the current account. Each service is measured separately.",
                "現在のアカウントで残りの割合が最も低い利用枠をサービスごとに表示します。"))
    }
}

struct FooterButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).labelStyle(.titleAndIcon)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

private struct HealthBadge: View {
    let health: QuotaHealth

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(health.color).frame(width: 6, height: 6)
            Text(health.title).font(.system(size: 10.5, weight: .semibold))
        }
        .foregroundStyle(health.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Capsule().fill(health.color.opacity(0.12)))
        .fixedSize()
    }
}

// MARK: - 服務卡片

struct ProviderCard: View {
    let provider: Provider
    let state: ProviderState
    let now: Date
    var others: [AccountRecord] = []
    @Binding var expandedAccounts: Set<String>
    let onLogin: () -> Void
    var onSwitch: (String) -> Void = { _ in }
    var onRemove: (String) -> Void = { _ in }

    private var switchable: Bool { provider is CredentialSource }
    private var isAgy: Bool { provider is AgyProvider }
    private var brand: Color { Theme.brand(provider.id) }
    private var health: QuotaHealth { .assess(state, now: now) }
    private var name: String { provider.title.components(separatedBy: "（").first ?? provider.title }
    private var accountLabel: String {
        if let account = state.snapshot?.account { return localMessage(account) }
        if isAgy { return L("agy 官方用量", "Official agy usage", "agy 公式の使用量") }
        return provider.title.components(separatedBy: "（").dropFirst().first?.replacingOccurrences(of: "）", with: "") ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            titleRow
            if let snapshot = state.snapshot, !snapshot.windows.isEmpty {
                QuotaGrid(windows: snapshot.windows, now: now, stale: !health.isFresh)
            } else if !state.needsLogin {
                Text(state.error == nil ? L("正在確認額度…", "Checking quota…", "利用枠を確認中…")
                     : L("目前沒有可顯示的額度", "No quota data available", "表示できる利用枠がありません"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            }
            if let error = state.error { notice(localMessage(error)) }
            else if state.needsLogin { notice(L("請登入帳號後查詢", "Sign in to check your quota.", "ログインして利用枠を確認してください。")) }
            if !others.isEmpty { otherAccounts }
            if isAgy && !others.isEmpty {
                Text(L("其他帳號為上次實測，不自動切換。",
                       "Other accounts show the last reading. Switching is manual.",
                       "他のアカウントは前回の取得値です。切り替えは手動です。"))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 13).fill(Color.primary.opacity(0.038))
        )
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.hairline))
    }

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 9) {
            BrandIcon(id: provider.id, fallback: provider.short, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
                    if let plan = state.snapshot?.plan {
                        Text(plan).font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(brand).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(brand.opacity(0.11)))
                            .lineLimit(1)
                    }
                }
                Text(accountLabel)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(accountLabel)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                HealthBadge(health: health)
                if let snapshot = state.snapshot {
                    let time = shortDate(snapshot.fetchedAt)
                    Text(health.isFresh ? shortTime(snapshot.fetchedAt) : time)
                        .font(.system(size: 9.5)).foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                        .help(L("資料時間 \(time)", "Checked \(time)", "取得日時 \(time)")
                              + (health.isFresh ? "" : L("（非即時）", " (stale)", "（過去の値）")))
                }
            }
            accountMenu
        }
    }

    private var loginLabel: String {
        if isAgy { return L("手動登入／切換…", "Sign in or switch manually…", "手動でログイン・切り替え…") }
        if switchable { return L("登入其他帳號…", "Sign in to another account…", "別のアカウントでログイン…") }
        return L("登入…", "Sign in…", "ログイン…")
    }

    private var accountMenu: some View {
        Menu {
            Button(loginLabel, action: onLogin)
            if (switchable || isAgy) && !others.isEmpty {
                Divider()
                ForEach(others, id: \.key) { r in
                    if r.hasCredential || isAgy {
                        let account = localMessage(r.email)
                        Button(L("切換到 \(account)", "Switch to \(account)", "\(account) に切り替え")) { onSwitch(r.key) }
                    }
                }
            }
            if !others.isEmpty {
                Divider()
                Menu(L("移除帳號", "Remove account", "アカウントを削除")) {
                    ForEach(others, id: \.key) { r in Button(localMessage(r.email)) { onRemove(r.key) } }
                }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 26)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("帳號管理：登入、切換、移除", "Sign in, switch or remove accounts", "ログイン、アカウントの切り替え・削除"))
        .accessibilityLabel(L("\(name) 帳號管理", "Manage \(name) accounts", "\(name) のアカウント管理"))
    }

    private var otherAccounts: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack {
                Text(L("其他帳號", "Other accounts", "他のアカウント")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Text("\(others.count)").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Text(L("點開看各額度", "Expand to view quotas", "開いて利用枠を確認")).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(others, id: \.key) { r in
                let k = provider.id + "|" + r.key
                AccountRow(record: r, now: now, brand: brand, isAgy: isAgy,
                           canSwitch: (switchable && r.hasCredential) || isAgy,
                           expanded: expandedAccounts.contains(k),
                           onExpand: {
                    if expandedAccounts.contains(k) { expandedAccounts.remove(k) }
                    else { expandedAccounts.insert(k) }
                }, onSwitch: { onSwitch(r.key) })
            }
        }
    }

    private func notice(_ error: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: state.needsLogin ? "person.crop.circle.badge.exclamationmark" : "exclamationmark.triangle")
                .foregroundStyle(state.needsLogin ? brand : Color.orange)
            Text(error).font(.system(size: 11.5, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 3)
            if state.needsLogin {
                Button(L("登入", "Sign in", "ログイン"), action: onLogin)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(brand)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(brand.opacity(0.14)))
                    .buttonStyle(.plain).fixedSize()
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9).fill((state.needsLogin ? brand : .orange).opacity(0.08)))
    }
}

// MARK: - 額度小卡：同一模型群組的 5 小時／每週並排

struct QuotaGrid: View {
    let windows: [UsageWindow]
    let now: Date
    var stale = false

    private var groups: [(name: String?, windows: [UsageWindow])] {
        var list: [(name: String?, windows: [UsageWindow])] = []
        for w in windows {
            if let i = list.firstIndex(where: { $0.name == w.group }) { list[i].windows.append(w) }
            else { list.append((w.group, [w])) }
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(groups.indices, id: \.self) { i in
                let group = groups[i]
                VStack(alignment: .leading, spacing: 4) {
                    if let groupName = group.name {
                        Text(groupName).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    ForEach(Array(stride(from: 0, to: group.windows.count, by: 2)), id: \.self) { start in
                        HStack(alignment: .top, spacing: 7) {
                            ForEach(Array(group.windows.indices.dropFirst(start).prefix(2)), id: \.self) { j in
                                QuotaTile(window: group.windows[j], now: now, stale: stale)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct QuotaTile: View {
    let window: UsageWindow
    let now: Date
    var stale = false

    private var inactive: Bool { window.disabled == true }
    private var color: Color { inactive || stale ? .secondary : Theme.level(window.remaining) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(localQuotaName(window.name)).font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 3)
                if inactive {
                    Text("—").font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                } else {
                    Text(percentText(window.remaining))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(color).lineLimit(1).fixedSize()
                }
            }
            UsageBar(fraction: inactive ? 0 : window.remaining / 100, color: color)
            HStack(spacing: 4) {
                if inactive {
                    Text(L("官方暫不適用", "Currently unavailable", "現在は対象外"))
                } else if let reset = window.resetsAt {
                    if reset > now {
                        Image(systemName: "clock").font(.system(size: 9))
                        Text(resetMoment(reset, now: now))
                            .fontWeight(.medium).monospacedDigit().lineLimit(1).layoutPriority(1)
                        Spacer(minLength: 1)
                        if reset.timeIntervalSince(now) < 1 {
                            Text(L("即將重置", "Any moment", "まもなく"))
                        } else {
                            let duration = countdownLong(reset, now: now)
                            Text(L("\(duration) 後", "in \(duration)", "\(duration)後")).monospacedDigit()
                        }
                    } else {
                        Text(L("重置時間已到，待查", "Reset due, check again", "リセット時刻経過・要確認"))
                    }
                } else {
                    Text(L("未提供重置時間", "No reset time provided", "リセット時刻は未定"))
                }
            }
            .font(.system(size: 10.5)).foregroundStyle(.secondary)
            .lineLimit(2).minimumScaleFactor(0.88).fixedSize(horizontal: false, vertical: true)
        }
        .padding(7)
        .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .controlBackgroundColor).opacity(0.72)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline))
        .help(detail)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(detail)
    }

    private var detail: String {
        let title = window.title
        if inactive { return L("\(title) 官方暫不適用", "\(title) is currently unavailable", "\(title) は現在対象外です") }
        let amount = percentText(window.remaining)
        var text = L("\(title) 剩餘 \(amount)", "\(title), \(amount) remaining", "\(title) の残りは \(amount)")
        if stale { text += L("，非即時", ", stale data", "、過去の値") }
        if let reset = window.resetsAt {
            let date = shortDate(reset)
            text += L("，\(date) 重置", ", reset time \(date)", "、リセット時刻 \(date)")
        }
        return text
    }
}

struct UsageBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule().fill(color).frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 4)
    }
}

// MARK: - 其他帳號：先看摘要，可展開全部視窗；不將歷史資料推算成即時

private struct AccountRow: View {
    let record: AccountRecord
    let now: Date
    let brand: Color
    let isAgy: Bool
    let canSwitch: Bool
    let expanded: Bool
    let onExpand: () -> Void
    let onSwitch: () -> Void

    private var account: String { localMessage(record.email) }
    private var stale: Bool { isAgy || record.error != nil || record.snapshot?.headline?.resetsAt.map { $0 <= now } == true }

    private var summary: [(String, UsageWindow)] {
        guard let snapshot = record.snapshot else { return [] }
        var groupNames: [String] = []
        var items: [String: UsageWindow] = [:]
        for w in snapshot.windows where w.disabled != true {
            let label = w.group ?? "最緊額度"
            if items[label] == nil { groupNames.append(label) }
            if let old = items[label], old.remaining <= w.remaining { continue }
            items[label] = w
        }
        return groupNames.compactMap { label in items[label].map { (label, $0) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 7) {
                Button(action: onExpand) {
                    HStack(spacing: 7) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account).font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1).truncationMode(.middle)
                            Text(statusText).font(.system(size: 10)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? L("收起帳號額度", "Hide quotas", "利用枠を閉じる")
                      : L("展開帳號額度", "Show quotas", "利用枠を開く"))
                .accessibilityLabel(expanded
                    ? L("收起 \(account) 額度", "Hide quotas for \(account)", "\(account) の利用枠を閉じる")
                    : L("展開 \(account) 額度", "Show quotas for \(account)", "\(account) の利用枠を開く"))
                .accessibilityValue(statusText)
                if canSwitch {
                    Button(action: onSwitch) {
                        Label(L("切換", "Switch", "切り替え"), systemImage: "arrow.left.arrow.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(brand)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(brand.opacity(0.12)))
                    }
                    .buttonStyle(.plain).fixedSize()
                    .help(isAgy
                          ? L("開啟 Terminal，手動登入此 Google 帳號", "Open Terminal to sign in to this Google account manually",
                              "ターミナルを開いてこの Google アカウントに手動でログイン")
                          : L("切換到此帳號", "Switch to this account", "このアカウントに切り替え"))
                    .accessibilityLabel(L("切換至 \(account)", "Switch to \(account)", "\(account) に切り替え"))
                }
            }

            if !expanded && !summary.isEmpty {
                // 摘要顯示 each group 的最緊視窗，不把不同群組合併成一個平均值。
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(summary.indices, id: \.self) { i in
                        let (label, w) = summary[i]
                        HStack(spacing: 5) {
                            Text(w.group == nil ? L("最緊額度", "Lowest remaining", "最小残量") : label)
                                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                            Text(percentText(w.remaining)).font(.system(size: 11.5, weight: .bold)).monospacedDigit()
                                .foregroundStyle(stale ? Color.secondary : Theme.level(w.remaining))
                            Spacer(minLength: 4)
                            Text(resetLabel(w)).font(.system(size: 10)).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.86)
                        }
                    }
                }
                .padding(.leading, 17)
            }
            if expanded {
                if let snapshot = record.snapshot {
                    QuotaGrid(windows: snapshot.windows, now: now, stale: stale)
                } else {
                    Text(L("尚未取得此帳號額度。", "No quota data yet for this account.", "このアカウントの利用枠は未取得です。"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let error = record.error, !isAgy {
                    Text(localMessage(error)).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline))
    }

    private var statusText: String {
        guard let snapshot = record.snapshot else { return L("尚未讀取", "Not checked yet", "未取得") }
        let date = shortDate(snapshot.fetchedAt)
        if stale {
            return L("上次實測 \(date) · 非即時", "Last checked \(date) · Stale", "前回取得 \(date) · 過去の値")
        }
        return L("資料時間 \(date)", "Checked \(date)", "取得日時 \(date)")
    }

    private func resetLabel(_ w: UsageWindow) -> String {
        guard let reset = w.resetsAt else { return L("未提供重置時間", "No reset time provided", "リセット時刻は未定") }
        if reset <= now { return L("重置時間已到", "Reset time reached", "リセット時刻経過") }
        let date = resetMoment(reset, now: now)
        return L("\(date) 重置", "Resets \(date)", "\(date) リセット")
    }
}

// MARK: - 驗證用：把儀表板畫成 PNG

@MainActor
func renderDashboardPNG(_ model: DashboardModel, dark: Bool, to path: String) {
    let host = NSHostingView(rootView: DashboardView(model: model)
        .background(Theme.surface))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let size = host.fittingSize
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = host.appearance
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    host.display()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
