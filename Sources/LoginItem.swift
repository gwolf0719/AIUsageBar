import Foundation
import ServiceManagement

// 以 macOS 回報為準。register() 成功時仍有可能尚待允許。
struct LoginItem {
    typealias Status = SMAppService.Status
    let status: Status
    enum Failure { case remove, register(Int?) }
    var failure: Failure?

    static var current: Self { Self(status: SMAppService.mainApp.status) }

    var label: String {
        switch status {
        case .enabled: return L("開", "On", "オン")
        case .notRegistered: return L("關", "Off", "オフ")
        case .requiresApproval: return L("待允許", "Approval needed", "許可待ち")
        case .notFound: return L("找不到程式", "App not found", "アプリが見つかりません")
        @unknown default: return L("狀態未知", "Unknown", "不明")
        }
    }

    var hint: String? {
        switch failure {
        case .remove: return L("未能取消啟動，請在系統設定移除 AIUsageBar 登入項目。", "Could not disable startup. Remove AIUsageBar from Login Items in System Settings.", "解除できません。システム設定のログイン項目から AIUsageBar を削除してください。")
        case .register(let errorCode): return errorCode.map { L("設定失敗（錯誤 \($0)），請檢查登入項目。", "Error \($0). Check Login Items.", "エラー \($0)。ログイン項目を確認してください。") }
                ?? L("系統尚未套用設定，請檢查登入項目。", "Change not applied. Check Login Items.", "設定が反映されていません。ログイン項目を確認してください。")
        case nil: break
        }
        switch status {
        case .requiresApproval: return L("請在「登入項目」的背景 App 活動中開啟 AIUsageBar。", "In Login Items, allow AIUsageBar under App Background Activity.", "「ログイン項目」のバックグラウンドアクティビティで AIUsageBar を許可してください。")
        case .notFound: return L("請將 AIUsageBar 安裝到「應用程式」後重新開啟。", "Move AIUsageBar to Applications and reopen it.", "AIUsageBar をアプリケーションに移動して開き直してください。")
        case .enabled, .notRegistered: return nil
        @unknown default: return L("請到系統設定確認登入項目。", "Check Login Items in System Settings.", "システム設定でログイン項目を確認してください。")
        }
    }

    func matches(_ enabled: Bool) -> Bool {
        status == (enabled ? .enabled : .notRegistered)
    }

    static func set(_ enabled: Bool,
                    read: () -> Status = { SMAppService.mainApp.status },
                    change: (Bool) throws -> Void = { on in
                        if on { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                    }) -> Self {
        let before = Self(status: read())
        if before.matches(enabled) || (enabled && before.status == .requiresApproval) {
            return before
        }
        var errorCode: Int?
        do { try change(enabled) }
        catch { errorCode = (error as NSError).code }
        var result = Self(status: read())
        if !enabled && !result.matches(false) {
            result.failure = .remove
        } else if enabled && result.status == .notRegistered {
            result.failure = .register(errorCode)
        }
        return result
    }

    func exitCode(for enabled: Bool) -> Int32 {
        if matches(enabled) { return 0 }
        return enabled && status == .requiresApproval ? 2 : 1
    }

    static func command(_ action: String) -> Int32 {
        let result: Self
        switch action {
        case "status": result = current
        case "on", "off": result = set(action == "on")
        default:
            print("用法：--login-item on|off|status")
            return 64
        }
        print(L("登入時自動啟動：\(result.label)", "Open at login: \(result.label)", "ログイン時に開く：\(result.label)"))
        if let hint = result.hint { print(hint) }
        return action == "status" ? 0 : result.exitCode(for: action == "on")
    }
}
