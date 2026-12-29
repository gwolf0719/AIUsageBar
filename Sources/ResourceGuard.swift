import Foundation
import SwiftUI
import AppKit

struct GuardEvent: Decodable {
    let time: Double
    let kind: String
    let amount: Int64
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        time = try values.decode(Double.self)
        kind = try values.decode(String.self)
        amount = try values.decode(Int64.self)
    }

    var description: String {
        switch kind {
        case "godot":
            return L("已向 \(amount) 個 Godot 測試送出結束要求", "Godot tests asked to quit: \(amount)", "Godot テスト \(amount) 件に終了を要求")
        case "npx":
            return L("已回收 \(amount) 個 npx 環境", "npx environments removed: \(amount)", "npx 環境を \(amount) 件削除")
        case "electron":
            return L("已移除 \(amount) 個 Electron 壓縮檔", "Electron archives removed: \(amount)", "Electron 圧縮ファイルを \(amount) 件削除")
        case "uv":
            let delta = diskBytes(amount)
            return L("uv 已清理，可用空間變化 \(delta)", "uv cleaned · free space change: \(delta)", "uv を整理 · 空き容量の変化 \(delta)")
        default:
            return L("已對 \(amount) 個測試程序送出結束要求", "Test processes asked to quit: \(amount)", "テストプロセス \(amount) 件に終了を要求")
        }
    }
}

struct GuardReport: Decodable {
    let enabled, running, failed, outdated: Bool
    let checked: Double?
    let pending: Int
    let godot: Bool?
    let godotPending: Int?

    var godotStatus: String {
        if enabled && outdated { return L("請更新背景工具", "Update the helper", "更新が必要です") }
        if !enabled || godot != true { return L("已停用", "Off", "オフ") }
        let count = godotPending ?? 0
        return L("已啟用 · \(count) 個待複查", "On · \(count) pending review", "オン · 再確認待ち \(count) 件")
    }

    let history: [GuardEvent]
    let results: [String: String]
    let due: [String: Double]

    var state: String {
        if !enabled { return L("未啟用", "Off", "オフ") }
        if running { return L("正在檢查", "Checking", "確認中") }
        if failed { return L("上次執行失敗", "Last run failed", "前回の実行に失敗") }
        if outdated { return L("有更新可用", "Update available", "アップデートあり") }
        if let checked, Date().timeIntervalSince1970 - checked > 1200 { return L("等候排程回報", "Waiting for status", "実行報告待ち") }
        return L("已啟用", "On", "オン")
    }

    func result(_ key: String, lowSpace: Bool) -> String {
        if !enabled { return L("已停用", "Disabled", "無効") }
        if !lowSpace { return L("空間充足", "Enough free space", "空き容量は十分です") }
        switch results[key] {
        case "busy": return L("使用中，稍後重試", "Busy · retry later", "使用中 · 後で再試行")
        case "missing": return L("未找到工具或快取", "Tool or cache missing", "ツールかキャッシュなし")
        case "recent": return L("近期有變動", "Recently changed", "最近変更あり")
        case "changed": return L("狀態改變，已保留", "Changed · kept", "変更を検出 · 保持")
        case "version", "unknown-layout": return L("版本或結構未支援", "Unsupported version or layout", "未対応のバージョンまたは構成")
        case "empty": return L("無暫存環境", "No temporary environments", "一時環境なし")
        case "ok": return L("已檢查", "Checked", "確認済み")
        case nil: return L("等待檢查", "Pending check", "確認待ち")
        default: return L("無法確認，稍後重試", "Unverified · retry later", "未確認 · 後で再試行")
        }
    }
}

enum GuardCommand: String {
    case status, enable, disable
    case godotOn = "godot-on", godotOff = "godot-off"
    func run() throws -> GuardReport {
        guard let control = Bundle.main.url(forResource: "install_guard", withExtension: "py"),
              Bundle.main.url(forResource: "resource_guard", withExtension: "py") != nil else {
            throw CocoaError(.fileNoSuchFile)
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-I", "-B", control.path, rawValue]
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return try JSONDecoder().decode(GuardReport.self, from: data)
    }
}

struct HostUsage {
    var pressure = "未知"
    var swap: Int64?
    var free: Int64?
    var total: Int64?

    var displayPressure: String {
        switch pressure {
        case "正常": return L("正常", "Normal", "正常")
        case "偏高": return L("偏高", "Elevated", "高め")
        case "嚴重": return L("嚴重", "Critical", "深刻")
        default: return L("未知", "Unknown", "不明")
        }
    }

    var lowSpace: Bool {
        guard let free, let total else { return true }
        return free < total / 10
    }

    static func read() -> HostUsage {
        var stats = HostUsage()
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            stats.pressure = [1: "正常", 2: "偏高", 4: "嚴重"][level] ?? "未知"
        }
        var swap = xsw_usage()
        size = MemoryLayout.size(ofValue: swap)
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            stats.swap = Int64(swap.xsu_used)
        }
        var disk = statfs()
        if statfs(FileManager.default.homeDirectoryForCurrentUser.path, &disk) == 0 {
            stats.free = Int64(disk.f_bavail) * Int64(disk.f_bsize)
            stats.total = Int64(disk.f_blocks) * Int64(disk.f_bsize)
        }
        return stats
    }
}

@MainActor
final class GuardModel: ObservableObject {
    @Published var report: GuardReport?
    @Published var usage = HostUsage()
    private enum Problem { case missingTools, status }
    @Published private var problem: Problem?

    var message: String? {
        switch problem {
        case .missingTools:
            return L("需安裝 Xcode Command Line Tools 和 Python 3.9 以上。",
                     "Install Xcode Command Line Tools and Python 3.9 or later.",
                     "Xcode Command Line Tools と Python 3.9 以降が必要です。")
        case .status:
            return L("無法確認排程。請檢查系統設定的背景項目，或等目前檢查結束再試。",
                     "Couldn’t verify the schedule. Check background items in System Settings or retry after the current check finishes.",
                     "スケジュールを確認できません。システム設定でバックグラウンド項目を確認するか、現在のチェックが終わってから再試行してください。")
        case nil: return nil
        }
    }

    @Published var loading = false
    @Published var confirming = false
    var demo = false
    var visible = false

    func refresh(_ command: GuardCommand = .status) {
        guard !demo, !loading else { return }
        loading = true
        if command != .status { confirming = false }
        Task {
            let (stats, result) = await Task.detached(priority: .utility) {
                let stats = HostUsage.read()
                guard let dev = shell("/usr/bin/xcode-select", ["-p"]), !dev.isEmpty else {
                    return (stats, Result<GuardReport, Error>.failure(CocoaError(.fileNoSuchFile)))
                }
                return (stats, Result { try command.run() })
            }.value
            usage = stats
            switch result {
            case .success(let value):
                report = value
                problem = nil
            case .failure(let error):
                problem = (error as? CocoaError)?.code == .fileNoSuchFile ? .missingTools : .status
                report = nil
                confirming = false
            }
            loading = false
        }
    }
}

private func guardStamp(_ value: Double) -> String {
    Date(timeIntervalSince1970: value).formatted(.dateTime.month(.twoDigits).day(.twoDigits)
        .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(AppLanguage.current.locale))
}

private struct GuardStatus: View {
    @ObservedObject var model: GuardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L("背景自動回收", "Automatic cleanup", "バックグラウンド自動整理"))
                .font(.system(size: 14, weight: .semibold))
            Text(model.report?.state ?? (model.loading ? L("讀取中", "Loading", "読み込み中") : L("無法讀取", "Status unavailable", "取得できません")))
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct GuardSettings: View {
    @ObservedObject var model: GuardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                GuardStatus(model: model)
                Spacer()
                if let report = model.report, !report.running {
                    if report.enabled && report.outdated {
                        Button(L("更新", "Update", "更新")) { model.confirming = true }
                    }
                    Button(report.enabled ? L("停用", "Disable", "無効にする") : L("啟用", "Enable", "有効にする")) {
                        if report.enabled { model.refresh(.disable) }
                        else { model.confirming = true }
                    }
                } else {
                    Button(L("重新整理", "Refresh", "再読み込み")) { model.refresh() }
                }
            }
            .disabled(model.loading || model.confirming)
            if model.confirming, let report = model.report {
                Text(L("每 5 分鐘檢查一次，結束工作台後仍會執行。會終止符合條件的專用測試程序，並永久移除符合條件的快取與環境，再次使用時可能需要下載。",
                       "Checks run every 5 minutes, even after you quit the app. Eligible dedicated test processes are stopped and eligible caches and environments are permanently removed. You may need to download them again.",
                       "アプリの終了後も 5 分ごとに確認します。対象の専用テストプロセスを停止し、対象のキャッシュと環境を完全に削除するため、次回の使用時に再ダウンロードが必要になる場合があります。"))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("取消", "Cancel", "キャンセル")) { model.confirming = false }
                    Button(report.enabled ? L("確認更新並檢查", "Update and check", "更新して確認") :
                               L("確認啟用並檢查", "Enable and check", "有効にして確認")) {
                        model.refresh(.enable)
                    }
                    .disabled(model.loading || report.running)
                }
            } else {
                Text(L("每 5 分鐘檢查一次，結束工作台後仍會執行。", "When enabled, checks run every 5 minutes even after you quit the app.",
                       "有効にすると、アプリ終了後も 5 分ごとに確認します。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let report = model.report, report.enabled && (!report.outdated || report.godot == true) {
                Toggle(L("回收閒置的 Godot 無視窗測試", "Stop idle headless Godot tests", "アイドル状態の Godot ヘッドレステストを終了"),
                       isOn: Binding(get: { report.godot == true },
                                     set: { model.refresh($0 ? .godotOn : .godotOff) }))
                    .toggleStyle(.switch).disabled(model.confirming || model.loading)
                Text(L("Codex 任務結束滿 30 分鐘，兩次檢查都閒置才要求測試退出。保留編輯器、視窗遊戲和匯出作業。",
                       "After a Codex task ends, two idle checks start after 30 minutes. Editors, windowed games and exports are kept.",
                       "Codex タスク終了の 30 分後から 2 回の確認で使用がなければ終了を要求します。エディタ、ウィンドウ表示のゲーム、書き出しは対象外です。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.message {
                Text(message).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .onAppear { model.refresh() }
    }
}

struct GuardPanel: View {
    @ObservedObject var model: GuardModel
    let openSettings: () -> Void
    private var report: GuardReport? { model.report }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 9) {
                metric(L("記憶體壓力", "Memory pressure", "メモリプレッシャー"), icon: "memorychip",
                       value: model.usage.displayPressure,
                       note: model.usage.swap.map { L("交換空間已用 ", "Swap used: ", "スワップ使用量 ") + diskBytes($0) }
                           ?? L("交換空間未知", "Swap unknown", "スワップ使用量不明"))
                metric(L("磁碟可用", "Free disk space", "ディスク空き容量"), icon: "internaldrive",
                       value: model.usage.free.map(diskBytes) ?? "—",
                       note: L("低於 10% 才檢查快取", "Cache checks below 10% free", "空き 10% 未満でキャッシュ確認"))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    GuardStatus(model: model)
                    Spacer()
                    Button(L("回收設定", "Cleanup settings", "自動整理の設定"), action: openSettings)
                }
                if let checked = report?.checked {
                    Text(L("上次執行 ", "Last run: ", "前回の実行 ") + guardStamp(checked)
                         + (report?.enabled == true ? L(" · 每 5 分鐘檢查", " · Every 5 minutes", " · 5 分ごとに確認") : ""))
                        .foregroundStyle(.secondary)
                }
                if let message = model.message {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                let pending = max(0, (report?.pending ?? 0) - (report?.godotPending ?? 0))
                row(L("模擬器與遊戲預覽", "Simulators and game previews", "シミュレータとゲームプレビュー"),
                    L("\(pending) 個待複查", "\(pending) pending review", "再確認待ち \(pending) 件"))
                Text(L("有專用標記的模擬器和遊戲預覽會在任務結束 30 分鐘後複查，保留共用裝置。",
                       "Tagged simulators and game previews are rechecked 30 minutes after a task ends. Shared devices are kept.",
                       "専用の印があるシミュレータとゲームプレビューは、タスク終了の 30 分後に再確認します。共有デバイスは保持します。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let report {
                    Divider()
                    row(L("Godot 無視窗測試", "Headless Godot tests", "Godot ヘッドレステスト"), report.godotStatus)
                    Divider()
                    row(L("uv 快取環境", "uv cache", "uv キャッシュ環境"), report.result("uv", lowSpace: model.usage.lowSpace))
                    row(L("npx 環境 · 60 天", "npx environments · 60 days", "npx 環境 · 60 日"), report.result("npx", lowSpace: model.usage.lowSpace))
                    row(L("Electron 下載 · 30 天", "Electron downloads · 30 days", "Electron ダウンロード · 30 日"), report.result("electron", lowSpace: model.usage.lowSpace))
                    if report.enabled, let due = report.due["uv"], report.results["uv"] == "busy",
                       due > Date().timeIntervalSince1970, model.usage.lowSpace {
                        let time = guardStamp(due)
                        Text(L("uv 下次檢查約在 \(time)", "Next uv check around \(time)", "uv の次回確認は \(time) 頃"))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(L("uv 閒置且目錄 12 小時未變動時，可清除整批快取環境。保留專案、資料庫與對話。",
                       "All cached uv environments may be removed when uv is idle and the folder has been unchanged for 12 hours. Projects, databases and chats are kept.",
                       "uv が未使用でフォルダに 12 時間変更がない場合、キャッシュされた環境を一括削除できます。プロジェクト、データベース、会話は保持します。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
            HStack {
                Text(L("最近回收", "Recent cleanup", "最近の整理履歴")).font(.system(size: 13, weight: .semibold))
                Spacer()
                if report?.checked != nil {
                    Button(L("查看紀錄", "Show log", "ログを表示")) {
                        let dir = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Application Support/AIUsageBar/guard/status.json")
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                }
            }
            if let events = report?.history, !events.isEmpty {
                ForEach(events.indices, id: \.self) { i in row(events[i].description, guardStamp(events[i].time)) }
            } else {
                Text(L("尚無回收紀錄", "No cleanup history yet", "整理履歴はまだありません")).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 14).padding(.bottom, 12)
        .onAppear { model.refresh() }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            if model.visible && !model.confirming { model.refresh() }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 6)
            Text(value).foregroundStyle(.secondary).monospacedDigit().multilineTextAlignment(.trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ title: String, icon: String, value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(11)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
    }
}
