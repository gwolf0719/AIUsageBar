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
        case "npx": return "已回收 \(amount) 個 npx 環境"
        case "electron": return "已移除 \(amount) 個 Electron 壓縮檔"
        case "uv": return "uv 已清理，可用空間變化 \(diskBytes(amount))"
        default: return "已對 \(amount) 個測試程序送出結束要求"
        }
    }
}

struct GuardReport: Decodable {
    let enabled, running, failed, outdated: Bool
    let checked: Double?
    let pending: Int
    let history: [GuardEvent]
    let results: [String: String]
    let due: [String: Double]

    var state: String {
        if !enabled { return "未啟用" }
        if running { return "正在檢查" }
        if failed { return "上次執行失敗" }
        if outdated { return "有更新可用" }
        if let checked, Date().timeIntervalSince1970 - checked > 1200 { return "等候排程回報" }
        return "已啟用"
    }

    func result(_ key: String, lowSpace: Bool) -> String {
        if !enabled { return "已停用" }
        if !lowSpace { return "空間充足" }
        switch results[key] {
        case "busy": return "使用中，稍後重試"
        case "missing": return "未找到工具或快取"
        case "recent": return "近期有變動"
        case "changed": return "狀態改變，已保留"
        case "version", "unknown-layout": return "版本或結構未支援"
        case "empty": return "無暫存環境"
        case "ok": return "已檢查"
        case nil: return "等待檢查"
        default: return "無法確認，稍後重試"
        }
    }
}

enum GuardCommand: String {
    case status, enable, disable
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
    @Published var message: String?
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
                message = nil
            case .failure(let error):
                message = (error as? CocoaError)?.code == .fileNoSuchFile ?
                    "需安裝 Xcode Command Line Tools 和 Python 3.9 以上。" :
                    "無法確認排程。請檢查系統設定的背景項目，或等目前檢查結束再試。"
                if command == .status { report = nil }
            }
            loading = false
        }
    }
}

struct GuardPanel: View {
    @ObservedObject var model: GuardModel
    private var report: GuardReport? { model.report }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                metric("記憶體壓力", icon: "memorychip", value: model.usage.pressure,
                       note: model.usage.swap.map { "交換空間已用 " + diskBytes($0) } ?? "交換空間未知")
                metric("磁碟可用", icon: "internaldrive", value: model.usage.free.map(diskBytes) ?? "—",
                       note: "低於 10% 才檢查快取")
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("背景自動回收").font(.system(size: 14, weight: .semibold))
                    Text(report?.state ?? (model.loading ? "讀取中" : "無法讀取")).foregroundStyle(.secondary)
                    Spacer()
                    if let report {
                        Button(report.enabled ? "停用" : "啟用") {
                            if report.enabled { model.refresh(.disable) }
                            else { model.confirming = true }
                        }.disabled(model.loading || report.running || model.confirming)
                        if report.outdated && report.enabled {
                            Button("更新") { model.confirming = true }.disabled(model.loading || report.running)
                        }
                    }
                }
                if model.confirming {
                    Text("每 5 分鐘檢查一次，結束工作台後仍會執行。符合條件的快取與環境會永久移除，再次使用時可能需要下載。")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("取消") { model.confirming = false }
                        Button("確認啟用並檢查") { model.refresh(.enable) }
                    }
                } else if let checked = report?.checked {
                    Text("上次執行 \(stamp(checked))" + (report?.enabled == true ? " · 每 5 分鐘檢查" : ""))
                        .foregroundStyle(.secondary)
                }
                if let message = model.message {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                row("任務專用測試程序", "\(report?.pending ?? 0) 個待複查")
                Text("只處理有專用標記的模擬器和遊戲預覽。任務結束 30 分鐘後再複查，保留共用裝置。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let report {
                    Divider()
                    ForEach(["uv", "npx", "electron"], id: \.self) { key in
                        row(["uv": "uv 快取環境", "npx": "npx 環境 · 60 天", "electron": "Electron 下載 · 30 天"][key]!,
                            report.result(key, lowSpace: model.usage.lowSpace))
                    }
                    if report.enabled, let due = report.due["uv"], report.results["uv"] == "busy",
                       due > Date().timeIntervalSince1970, model.usage.lowSpace {
                        Text("uv 下次檢查約在 \(stamp(due))").foregroundStyle(.secondary)
                    }
                }
                Text("uv 閒置且目錄 12 小時未變動時，可清除整批快取環境。保留專案、資料庫與對話。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
            HStack {
                Text("最近回收").font(.system(size: 13, weight: .semibold))
                Spacer()
                if report?.checked != nil {
                    Button("查看紀錄") {
                        let dir = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Application Support/AIUsageBar/guard/status.json")
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                }
            }
            if let events = report?.history, !events.isEmpty {
                ForEach(events.indices, id: \.self) { i in row(events[i].description, stamp(events[i].time)) }
            } else {
                Text("尚無回收紀錄").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 14).padding(.bottom, 12)
        .onAppear { model.refresh() }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
            if model.visible && !model.confirming { model.refresh() }
        }
    }

    private func stamp(_ value: Double) -> String {
        Date(timeIntervalSince1970: value).formatted(.dateTime.month(.twoDigits).day(.twoDigits)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "zh_TW")))
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).foregroundStyle(.secondary).monospacedDigit() }
    }

    private func metric(_ title: String, icon: String, value: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(11)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
    }
}
