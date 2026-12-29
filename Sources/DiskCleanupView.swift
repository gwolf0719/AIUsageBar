import SwiftUI
import AppKit

@MainActor
final class DiskCleanupModel: ObservableObject {
    @Published var snapshot: CleanupScan?
    @Published var receipts: [CleanupReceipt] = []
    @Published var selected: Set<String> = []
    @Published var working = false
    @Published var reviewing = false
    @Published var message: String?
    @Published var receiptWarning = false
    private var restoredIDs = Set<UUID>()
    private let engine: CleanupEngine
    private let receiptStore: CleanupReceiptStore

    init(engine: CleanupEngine = .live()) {
        self.engine = engine
        self.receiptStore = CleanupReceiptStore(home: engine.home)
    }
    var selectedItems: [CleanupCandidate] {
        (snapshot?.candidates ?? []).filter { selected.contains($0.id) }
    }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    func scan() {
        guard !working else { return }
        working = true; selected.removeAll(); reviewing = false
        if !receiptWarning { message = nil }
        let engine = self.engine, store = self.receiptStore
        Task {
            let (scan, saved) = await Task.detached(priority: .utility) { (engine.scan(), store.load()) }.value
            self.snapshot = scan
            // Preserve an actual returned Trash URL if a prior save failed.
            let old = self.receipts
            var merged: [UUID: CleanupReceipt] = [:]
            for record in saved where !self.restoredIDs.contains(record.id) { merged[record.id] = record }
            for record in old where !self.restoredIDs.contains(record.id) { merged[record.id] = record }
            self.receipts = Array(merged.values)
            self.working = false
        }
    }

    func moveSelected() {
        guard !working, !receiptWarning, reviewing, !selectedItems.isEmpty else { return }
        let items = selectedItems, saved = receipts, engine = self.engine
        working = true; reviewing = false; selected = []
        Task {
            let batch = await Task.detached(priority: .utility) { engine.move(items, receipts: saved) }.value
            let scan = await Task.detached(priority: .utility) { engine.scan() }.value
            receipts = saved + batch.moved
            receiptWarning = batch.persistenceFailed
            snapshot = scan; working = false
            message = "已搬至垃圾桶 \(batch.moved.count) 個（\(diskBytes(batch.bytes))），略過 \(batch.skipped) 個。垃圾桶仍占用磁碟。" +
                (batch.persistenceFailed ? " 復原紀錄寫入未完整確認；已停止後續搬移，請勿清空垃圾桶或結束程式，先重試保存。" : "") +
                (batch.uncertainMove ? " 有一筆可能已搬移但無法核實位置，請在 Finder 垃圾桶檢查。" : "")
        }
    }

    func restore(_ record: CleanupReceipt) {
        guard !working, !receiptWarning else { return }
        let engine = self.engine, saved = receipts
        working = true; reviewing = false
        Task {
            let restored = await Task.detached(priority: .utility) { engine.restore(record, receipts: saved) }.value
            if restored != .blocked {
                receipts.removeAll { $0.id == record.id }
                restoredIDs.insert(record.id)
            }
            snapshot = await Task.detached(priority: .utility) { engine.scan() }.value
            working = false
            switch restored {
            case .restored: message = "已復原，原位置保留未覆寫。"
            case .restoredReceiptUnsaved:
                receiptWarning = true
                message = "檔案已復原，但復原紀錄更新失敗；請重試保存紀錄。"
            case .blocked: message = "未復原：工具仍在執行、路徑或檔案改變、原位置已有檔案，或垃圾桶已清空。"
            }
        }
    }

    func retryReceiptSave() {
        guard !working else { return }
        let records = receipts, store = receiptStore
        working = true
        Task {
            let successful = await Task.detached(priority: .utility) { store.save(records) }.value
            receiptWarning = !successful
            working = false
            message = successful ? "已保存復原紀錄。" : "復原紀錄仍無法保存，請保留垃圾桶中的檔案。"
        }
    }
}

func diskBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct DiskCleanupPanel: View {
    @ObservedObject var model: DiskCleanupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive.fill").foregroundStyle(.blue).font(.system(size: 18))
                VStack(alignment: .leading, spacing: 3) {
                    Text("AI 磁碟管理").font(.system(size: 15, weight: .bold))
                    if let space = model.snapshot?.bytesAvailable { Text("磁碟預估可用 \(diskBytes(space))").font(.system(size: 11)).foregroundStyle(.secondary) }
                    else { Text("本機掃描，不上傳內容").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(action: model.scan) {
                    if model.working { ProgressView().controlSize(.small) }
                    else { Label("掃描", systemImage: "arrow.clockwise") }
                }.disabled(model.working).controlSize(.small)
            }
            if let snapshot = model.snapshot {
                let total = snapshot.footprints.reduce(Int64(0)) { $0 + $1.bytes }
                Text("已盤點 \(snapshot.footprints.contains(where: { $0.partial }) ? "≥ " : "")\(diskBytes(total)) · 檔案配置容量估計")
                    .font(.system(size: 11, weight: .medium))
                if snapshot.footprints.contains(where: { $0.partial }) {
                    Text("部分資料夾因範圍或權限限制未完整掃描，數字為下限。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                VStack(spacing: 6) {
                    ForEach(snapshot.footprints) { tool in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.title).font(.system(size: 12, weight: .semibold))
                                Text(!tool.present ? "未發現或無法讀取" : tool.id == "other" ? "唯讀 · 尚不支援清理" :
                                        tool.busy ? "唯讀 · 執行中或無法確認停用" :
                                        tool.candidates > 0 ? "\(tool.candidates) 個可預覽項目" : "唯讀 · 無合格項目")
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(tool.present ? (tool.partial ? "≥ " : "") + diskBytes(tool.bytes) : "—")
                                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
                        .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(Theme.card))
                        .help("已掃描 \(tool.rootsRead) 個已知資料夾、\(tool.entries) 筆目錄項目；占用量不等於可刪容量")
                    }
                }
                Text("唯讀資料不等於垃圾：歷史、對話、工作樹、建置備份與未知快取均不列入可清理容量；同一檔案硬連結只計一次。")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack {
                    Text("安全清理預覽").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(snapshot.candidates.count) 項 · \(diskBytes(snapshot.candidates.reduce(0){ $0 + $1.bytes }))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text("只列 30 天未讀寫、確認程式已結束的獨立預載程式快取；不碰對話、帳密、工作樹、專案、資料庫與建置備份。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if snapshot.limitReached { Text("預覽已達安全筆數上限。").font(.caption).foregroundStyle(.secondary) }
                if snapshot.candidates.isEmpty {
                    Label("目前沒有可安全搬移的項目", systemImage: "checkmark.shield")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if snapshot.footprints.contains(where: { $0.busy && $0.id != "other" }) {
                        Text("可先正常結束工具及執行中的 CLI／Node 工作，再掃描；無法驗證停用時一律保留。")
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ForEach(snapshot.candidates) { item in
                        Toggle(isOn: Binding(get: { model.selected.contains(item.id) }, set: { checked in
                            if checked { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                        })) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.label).font(.system(size: 11)).lineLimit(1)
                                    Text(DiskTool.catalog.first { $0.id == item.tool }?.title ?? item.tool)
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(diskBytes(item.bytes)).font(.system(size: 11)).monospacedDigit()
                            }
                        }.toggleStyle(.checkbox).disabled(model.reviewing || model.working)
                    }
                    if model.reviewing {
                        Text("確認將 \(model.selectedItems.count) 個檔案（\(diskBytes(model.selectedBytes))）搬至垃圾桶？不會永久刪除或清空垃圾桶。")
                            .font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("取消") { model.reviewing = false }
                            Spacer()
                            Button("確認搬至垃圾桶", action: model.moveSelected).buttonStyle(.borderedProminent)
                        }
                    } else {
                        Button("檢視已選 \(model.selectedItems.count) 個 · \(diskBytes(model.selectedBytes))") { model.reviewing = true }
                            .disabled(model.selected.isEmpty || model.working || model.receiptWarning).buttonStyle(.borderedProminent)
                    }
                }
            } else {
                Text("按「掃描」取得目前各工具已知資料夾的占用量。掃描不讀檔案內容、不改動任何資料。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(Theme.card))
            }
            if model.receiptWarning {
                Button("重試保存復原紀錄", action: model.retryReceiptSave).disabled(model.working)
            }
            if !model.receipts.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text("垃圾桶復原紀錄").font(.system(size: 12, weight: .semibold))
                Text("只復原原檔、絕不覆寫已重新產生的檔案。").font(.system(size: 10)).foregroundStyle(.secondary)
                ForEach(model.receipts.sorted { $0.movedAt > $1.movedAt }) { receipt in
                    HStack {
                        Text(receipt.candidate.label).font(.system(size: 11)).lineLimit(1)
                        Spacer()
                        Button("查看") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: receipt.trashedPath)])
                        }.controlSize(.small)
                        Button("復原") { model.restore(receipt) }.disabled(model.working || model.reviewing || model.receiptWarning).controlSize(.small)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}
