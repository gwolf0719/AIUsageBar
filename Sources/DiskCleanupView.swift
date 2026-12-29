import SwiftUI
import AppKit

@MainActor
final class DiskCleanupModel: ObservableObject {
    @Published var snapshot: CleanupScan?
    @Published var receipts: [CleanupReceipt] = []
    @Published var selected: Set<String> = []
    @Published var working = false
    @Published var reviewing = false
    @Published private var notice: Notice?
    var message: String? { notice?.text }

    private enum Notice {
        case moved(Int, Int64, Int, Bool, Bool)
        case restore(CleanupRestoreOutcome)
        case saved(Bool)

        var text: String {
            switch self {
            case let .moved(count, bytes, skipped, failed, uncertain):
                let size = diskBytes(bytes)
                var result = L("已搬至垃圾桶 \(count) 個（\(size)），略過 \(skipped) 個。垃圾桶仍占用磁碟。",
                               "Moved to Trash: \(count) (\(size)). Skipped: \(skipped). Items in Trash still use disk space.",
                               "ゴミ箱に \(count) 件（\(size)）移動し、\(skipped) 件をスキップしました。ゴミ箱の中でも容量を使用します。")
                if failed {
                    result += L(" 復原紀錄寫入未完整確認，已停止後續搬移。請勿清空垃圾桶或結束程式，先重試保存。",
                                " Moves stopped because the restore history may be incomplete. Retry saving before quitting the app or emptying the Trash.",
                                " 復元履歴の保存を確認できず、移動を停止しました。ゴミ箱を空にしたりアプリを終了したりせず、先に保存を再試行してください。")
                }
                if uncertain {
                    result += L(" 有一筆可能已搬移但無法核實位置，請在 Finder 垃圾桶檢查。",
                                " One item may have moved, but its location is unverified. Check the Trash in Finder.",
                                " 移動先を確認できない項目が 1 件あります。Finder でゴミ箱を確認してください。")
                }
                return result
            case .restore(.restored):
                return L("已復原，未覆寫任何檔案。", "Restored without overwriting any files.", "ファイルを上書きせずに復元しました。")
            case .restore(.restoredReceiptUnsaved):
                return L("檔案已復原，但復原紀錄更新失敗。請重試保存紀錄。",
                         "File restored, but the restore history could not be updated. Retry saving it.",
                         "ファイルを復元しましたが、復元履歴を更新できませんでした。保存を再試行してください。")
            case .restore(.blocked):
                return L("未復原。工具仍在執行、路徑或檔案改變、原位置已有檔案，或垃圾桶已清空。",
                         "Couldn’t restore. The tool may be running, the path or file may have changed, the original location may be occupied, or the Trash may have been emptied.",
                         "復元できません。ツールが実行中、パスやファイルが変更済み、元の場所にファイルがある、またはゴミ箱が空の可能性があります。")
            case .saved(true):
                return L("已保存復原紀錄。", "Restore history saved.", "復元履歴を保存しました。")
            case .saved(false):
                return L("復原紀錄仍無法保存，請保留垃圾桶中的檔案。", "Still unable to save restore history. Keep the files in Trash.",
                         "復元履歴を保存できません。ゴミ箱のファイルはそのまま残してください。")
            }
        }
    }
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
        if !receiptWarning { notice = nil }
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
            notice = .moved(batch.moved.count, batch.bytes, batch.skipped, batch.persistenceFailed, batch.uncertainMove)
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
            if restored == .restoredReceiptUnsaved { receiptWarning = true }
            notice = .restore(restored)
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
            notice = .saved(successful)
        }
    }
}

func diskBytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(AppLanguage.current.locale))
}

extension DiskFootprint {
    var displayTitle: String {
        id == "other" ? L("其他 AI 工具", "Other AI tools", "その他の AI ツール") : title
    }

    fileprivate var displayStatus: String {
        if !present { return L("未發現或無法讀取", "Missing or unreadable", "未検出または読み取り不可") }
        if id == "other" { return L("唯讀 · 尚不支援清理", "Read-only · cleanup unsupported", "読み取り専用 · 整理未対応") }
        if busy {
            return L("唯讀 · 執行中或無法確認停用", "Read-only · running or status unknown", "読み取り専用 · 実行中または停止未確認")
        }
        if candidates > 0 { return L("\(candidates) 個可預覽項目", "Available to review: \(candidates)", "プレビュー可能な項目 \(candidates) 件") }
        return L("唯讀 · 無合格項目", "Read-only · no eligible items", "読み取り専用 · 対象なし")
    }
}

private extension CleanupCandidate {
    var displayTool: String {
        if tool == "other" { return L("其他 AI 工具", "Other AI tools", "その他の AI ツール") }
        return DiskTool.catalog.first { $0.id == tool }?.title ?? tool
    }

    var displayLabel: String {
        let name = URL(fileURLWithPath: relativePath).lastPathComponent.prefix(12)
        return L("獨立預載程式快取", "Preload cache", "プリロードキャッシュ") + " · \(name)…"
    }
}

struct DiskCleanupPanel: View {
    @ObservedObject var model: DiskCleanupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive.fill").foregroundStyle(.blue).font(.system(size: 18))
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("AI 磁碟管理", "AI disk usage", "AI のディスク使用量")).font(.system(size: 15, weight: .bold))
                    if let space = model.snapshot?.bytesAvailable { Text(L("磁碟預估可用 ", "Estimated free space: ", "空き容量の目安 ") + diskBytes(space)).font(.system(size: 11)).foregroundStyle(.secondary) }
                    else { Text(L("本機掃描，不上傳內容", "Local scan · no uploads", "ローカルでスキャン · 送信なし")).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(action: model.scan) {
                    if model.working { ProgressView().controlSize(.small) }
                    else { Label(L("掃描", "Scan", "スキャン"), systemImage: "arrow.clockwise") }
                }.disabled(model.working).controlSize(.small)
            }
            if let snapshot = model.snapshot {
                let total = snapshot.footprints.reduce(Int64(0)) { $0 + $1.bytes }
                let partial = snapshot.footprints.contains(where: { $0.partial })
                let used = (partial ? "≥ " : "") + diskBytes(total)
                Text(L("已盤點 \(used) · 檔案配置容量估計", "Estimated allocated space: \(used)", "割り当て済み容量の概算 \(used)"))
                    .font(.system(size: 11, weight: .medium))
                if partial {
                    Text(L("部分資料夾因範圍或權限限制未完整掃描，數字為下限。",
                           "Scan limits or permissions prevented a full scan of some folders. Actual usage may be higher.",
                           "スキャン範囲や権限の制限で一部のフォルダを完全に調べられなかったため、表示は下限値です。"))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                VStack(spacing: 6) {
                    ForEach(snapshot.footprints) { tool in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.displayTitle).font(.system(size: 12, weight: .semibold))
                                Text(tool.displayStatus)
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(tool.present ? (tool.partial ? "≥ " : "") + diskBytes(tool.bytes) : "—")
                                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
                        .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(Theme.card))
                        .help(L("已掃描 \(tool.rootsRead) 個已知資料夾、\(tool.entries) 筆目錄項目。僅限符合條件的項目可搬移",
                                "Known folders scanned: \(tool.rootsRead). Entries: \(tool.entries). Only eligible items can be moved.",
                                "既知のフォルダ \(tool.rootsRead) 件、項目 \(tool.entries) 件をスキャン。使用量のうち対象項目のみ移動できます。"))
                    }
                }
                Text(L("歷史、對話、工作樹、建置備份與未知快取僅供檢視，不列入可清理容量。同一檔案的硬連結只計一次。",
                       "History, chats, worktrees, build backups and unrecognized caches are read-only and excluded from cleanup. Hard links to the same file are counted once.",
                       "履歴、会話、ワークツリー、ビルドのバックアップ、不明なキャッシュは読み取り専用で整理対象外です。同じファイルのハードリンクは 1 回だけ集計します。"))
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Rectangle().fill(Theme.hairline).frame(height: 1)
                HStack {
                    Text(L("安全清理預覽", "Cleanup preview", "整理対象のプレビュー")).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    let count = snapshot.candidates.count
                    Text(L("\(count) 項", count == 1 ? "1 item" : "\(count) items", "\(count) 件") + " · " + diskBytes(snapshot.candidates.reduce(0) { $0 + $1.bytes }))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(L("只列 30 天未讀寫、確認程式已結束的獨立預載程式快取。保留對話、帳密、工作樹、專案、資料庫與建置備份。",
                       "Only standalone preload caches untouched for 30 days are listed, after confirming the app has quit. Chats, credentials, worktrees, projects, databases and build backups are kept.",
                       "アプリの終了を確認でき、30 日間読み書きされていない独立したプリロードキャッシュのみ表示します。会話、認証情報、ワークツリー、プロジェクト、データベース、ビルドのバックアップは保持します。"))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if snapshot.limitReached { Text(L("預覽已達安全筆數上限。", "The preview has reached its safety limit.", "プレビューは安全のための表示上限に達しました。")).font(.caption).foregroundStyle(.secondary) }
                if snapshot.candidates.isEmpty {
                    Label(L("目前沒有可安全搬移的項目", "No items can be safely moved right now", "安全に移動できる項目はありません"), systemImage: "checkmark.shield")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if snapshot.footprints.contains(where: { $0.busy && $0.id != "other" }) {
                        Text(L("可先正常結束工具及執行中的 CLI／Node 工作，再掃描。無法驗證停用時一律保留。",
                               "Quit the tools and finish any CLI or Node tasks, then scan again. Items are kept until the app is confirmed to have quit.",
                               "ツールと実行中の CLI や Node の処理を正常に終了してから再スキャンしてください。終了を確認できない場合は保持します。"))
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ForEach(snapshot.candidates) { item in
                        Toggle(isOn: Binding(get: { model.selected.contains(item.id) }, set: { checked in
                            if checked { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                        })) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayLabel).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                                    Text(item.displayTool)
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(diskBytes(item.bytes)).font(.system(size: 11)).monospacedDigit()
                            }
                        }.toggleStyle(.checkbox).disabled(model.reviewing || model.working)
                    }
                    if model.reviewing {
                        let count = model.selectedItems.count
                        let size = diskBytes(model.selectedBytes)
                        let files = count == 1 ? "1 file" : "\(count) files"
                        Text(L("確認將 \(count) 個檔案（\(size)）搬至垃圾桶？不會永久刪除或清空垃圾桶。",
                               "Move \(files) (\(size)) to Trash? Nothing will be permanently deleted and the Trash won’t be emptied.",
                               "\(count) 件（\(size)）をゴミ箱に移動しますか？完全削除やゴミ箱を空にする操作は行いません。"))
                            .font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(L("取消", "Cancel", "キャンセル")) { model.reviewing = false }
                            Spacer()
                            Button(L("確認搬至垃圾桶", "Move to Trash", "ゴミ箱に移動"), action: model.moveSelected).buttonStyle(.borderedProminent)
                        }
                    } else {
                        let count = model.selectedItems.count
                        Button(L("檢視已選 \(count) 個", "Review selection (\(count))", "選択した \(count) 件を確認") + " · " + diskBytes(model.selectedBytes)) { model.reviewing = true }
                            .disabled(model.selected.isEmpty || model.working || model.receiptWarning).buttonStyle(.borderedProminent)
                    }
                }
            } else {
                Text(L("按「掃描」取得目前各工具已知資料夾的占用量。掃描不讀檔案內容、不改動任何資料。",
                       "Click Scan to check disk usage in each tool’s known folders. Scanning leaves data unchanged and skips file contents.",
                       "「スキャン」で各ツールの既知のフォルダが使う容量を調べます。ファイルの内容の読み取りやデータの変更は行いません。"))
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.message {
                Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(Theme.card))
            }
            if model.receiptWarning {
                Button(L("重試保存復原紀錄", "Retry saving restore history", "復元履歴の保存を再試行"), action: model.retryReceiptSave).disabled(model.working)
            }
            if !model.receipts.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                Text(L("垃圾桶復原紀錄", "Restore from Trash", "ゴミ箱から復元")).font(.system(size: 12, weight: .semibold))
                Text(L("只復原原檔、絕不覆寫已重新產生的檔案。",
                       "Only original files are restored. Recreated files are never overwritten.",
                       "元のファイルのみ復元します。再作成されたファイルは上書きしません。")).font(.system(size: 10)).foregroundStyle(.secondary)
                ForEach(model.receipts.sorted { $0.movedAt > $1.movedAt }) { receipt in
                    HStack {
                        Text(receipt.candidate.displayLabel).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("查看", "Show", "表示")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: receipt.trashedPath)])
                        }.controlSize(.small)
                        Button(L("復原", "Restore", "復元")) { model.restore(receipt) }.disabled(model.working || model.reviewing || model.receiptWarning).controlSize(.small)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}
