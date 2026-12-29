import SwiftUI
import ServiceManagement

enum AppLanguage: String, CaseIterable {
    case system, zh = "zh-Hant", en, ja

    func resolve(_ preferred: [String]) -> Self {
        guard self == .system else { return self }
        for tag in preferred {
            switch Locale(identifier: tag).language.languageCode?.identifier {
            case "zh": return .zh
            case "ja": return .ja
            case "en": return .en
            default: continue
            }
        }
        return .en
    }

    var locale: Locale { Locale(identifier: self == .zh ? "zh_TW" : rawValue) }
    var title: String {
        switch self {
        case .system: return L("跟隨系統", "System default", "システム設定")
        case .zh: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    // 測試使用獨立的行程內設定，絕不覆寫使用者偏好。
    static var current: Self {
        if let override = testLanguage { return override }
        return Preferences.language(in: .standard).resolve(Locale.preferredLanguages)
    }
    static var testLanguage: Self?
}

func L(_ zh: String, _ en: String, _ ja: String) -> String {
    switch AppLanguage.current {
    case .ja: return ja
    case .en: return en
    default: return zh
    }
}

struct Preferences: Equatable {
    static let intervals = [5, 10, 15, 30]
    static let thresholds = [10, 20, 30]
    var language = AppLanguage.system
    var minutes = 5
    var alerts = true
    var threshold = 20
    var hidden: Set<String> = []

    static func language(in defaults: UserDefaults) -> AppLanguage {
        AppLanguage(rawValue: defaults.string(forKey: "interfaceLanguage") ?? "") ?? .system
    }
    static func load(_ defaults: UserDefaults = .standard) -> Self {
        var p = Self()
        p.language = language(in: defaults)
        let minutes = defaults.integer(forKey: "refreshMinutes")
        let threshold = defaults.integer(forKey: "agyThreshold")
        if intervals.contains(minutes) { p.minutes = minutes }
        if thresholds.contains(threshold) { p.threshold = threshold }
        p.alerts = defaults.object(forKey: "agyAlerts") as? Bool ?? true
        let ids = Set(allProviders.map(\.id))
        let hidden = ids.intersection(defaults.stringArray(forKey: "menuHidden") ?? [])
        if hidden != ids { p.hidden = hidden }
        return p
    }
    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(language.rawValue, forKey: "interfaceLanguage")
        defaults.set(minutes, forKey: "refreshMinutes")
        defaults.set(alerts, forKey: "agyAlerts")
        defaults.set(threshold, forKey: "agyThreshold")
        defaults.set(hidden.sorted(), forKey: "menuHidden")
    }
    var menuProviders: [Provider] { allProviders.filter { !hidden.contains($0.id) } }
    mutating func show(_ id: String, visible: Bool) {
        if visible { hidden.remove(id) }
        else if menuProviders.count > 1 { hidden.insert(id) }
    }
    func warn(_ remaining: Double) -> Bool { alerts && remaining < Double(threshold) }
}

struct SettingsPanel: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            section(L("一般", "General", "一般"), "slider.horizontal.3") {
                field(L("語言", "Language", "言語")) {
                    Picker(L("語言", "Language", "言語"), selection: $model.preferences.language) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 155)
                }
                Divider()
                field(L("登入時啟動", "Open at login", "ログイン時に開く")) {
                    if model.loginItem.status == .requiresApproval {
                        Text(model.loginItem.label).foregroundStyle(.secondary)
                    } else {
                        Toggle(L("登入時啟動", "Open at login", "ログイン時に開く"), isOn: Binding(
                            get: { model.loginItem.status == .enabled }, set: model.setLaunchAtLogin))
                            .labelsHidden().toggleStyle(.switch)
                            .disabled(model.changingLogin)
                    }
                }
                if let hint = model.loginItem.hint {
                    note(hint)
                    HStack {
                        Button(L("系統設定", "System Settings", "システム設定")) { SMAppService.openSystemSettingsLoginItems() }
                        if model.loginItem.status == .requiresApproval {
                            Button(L("取消登記", "Remove login item", "登録を解除")) { model.setLaunchAtLogin(false) }
                                .disabled(model.changingLogin)
                        }
                    }
                }
            }
            section(L("AI 額度", "AI usage", "AI 使用量"), "chart.bar") {
                field(L("自動更新", "Automatic refresh", "自動更新")) {
                    Picker(L("更新間隔", "Interval", "更新間隔"), selection: $model.preferences.minutes) {
                        ForEach(Preferences.intervals, id: \.self) { n in
                            Text(L("每 \(n) 分鐘", "Every \(n) min", "\(n) 分ごと")).tag(n)
                        }
                    }.labelsHidden().frame(width: 142)
                }
                Text(L("選單列顯示", "Show in menu bar", "メニューバーに表示"))
                HStack(spacing: 12) {
                    ForEach(allProviders.indices, id: \.self) { i in
                        let p = allProviders[i]
                        let shown = !model.preferences.hidden.contains(p.id)
                        Toggle(p.id == "agy" ? "Antigravity" : p.id == "codex" ? "ChatGPT" : "Claude",
                               isOn: Binding(get: { shown }, set: { model.preferences.show(p.id, visible: $0) }))
                            .disabled(shown && model.preferences.menuProviders.count == 1)
                    }
                }.toggleStyle(.checkbox)
                note(L("隱藏的服務仍會更新。服務限流時會延後查詢。", "Hidden services still refresh. Rate limits may delay updates.", "非表示のサービスも更新します。利用制限時は更新が遅れます。"))
                Divider()
                Toggle(L("Antigravity 低額度提醒", "Antigravity low quota alerts", "Antigravity 残量通知"), isOn: $model.preferences.alerts)
                    .toggleStyle(.switch)
                if model.preferences.alerts {
                    field(L("剩餘額度低於", "Alert below", "通知する残量の下限")) {
                        Picker(L("提醒門檻", "Threshold", "しきい値"), selection: $model.preferences.threshold) {
                            ForEach(Preferences.thresholds, id: \.self) { Text("\($0)%").tag($0) }
                        }.labelsHidden().frame(width: 85)
                    }
                    note(L("每個額度週期提醒一次，需允許 macOS 通知。", "Once per quota cycle. Requires macOS notification permission.", "各利用枠のリセットまでに1回通知します。macOS の通知許可が必要です。"))
                }
            }
            section(L("資源管理", "Resources", "リソース管理"), "arrow.triangle.2.circlepath") {
                GuardSettings(model: model.guardModel)
            }
            HStack {
                Text("AIUsageBar \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").foregroundStyle(.secondary)
                Spacer()
                Button(L("重設偏好", "Reset preferences", "設定をリセット")) { model.confirmingReset = true }
            }
            if model.confirmingReset {
                note(L("重設語言、更新頻率、選單列與提醒。保留帳號、登入啟動與回收排程。", "Reset language, refresh, menu bar and alerts. Accounts, login and cleanup stay unchanged.", "言語、更新間隔、メニューバー、通知をリセットします。アカウント、ログイン項目、自動整理は維持します。"))
                HStack {
                    Button(L("取消", "Cancel", "キャンセル")) { model.confirmingReset = false }
                    Button(L("確認重設", "Reset", "リセット")) {
                        model.confirmingReset = false
                        model.preferences = Preferences()
                    }
                }
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    private func field<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
        HStack { Text(title); Spacer(); content() }
    }
    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
    }
    private func section<V: View>(_ title: String, _ icon: String, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 14, weight: .semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(RoundedRectangle(cornerRadius: 11).fill(Theme.card))
    }
}
