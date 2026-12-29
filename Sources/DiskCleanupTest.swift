import Foundation
import Darwin

// Fixture-only acceptance. No real tool state, real cache, credentials or
// macOS Trash is touched. All moves happen inside a unique temporary root.
func runCleanupTest() -> Bool {
    let fm = FileManager.default
    guard let resolved = realpath(fm.temporaryDirectory.path, nil) else { return false }
    let physicalTemp = String(cString: resolved); free(resolved)
    let home = URL(fileURLWithPath: physicalTemp).appendingPathComponent("AIUsageBar-cleanup-test-" + UUID().uuidString)
    let prefix = "Library/Application Support/Fixture/Code Cache/electron-preload"
    let cache = home.appendingPathComponent(prefix)
    let fakeTrash = home.appendingPathComponent("FixtureTrash")
    var failures = 0
    func check(_ label: String, _ value: Bool) {
        if !value { failures += 1 }
        print("\(value ? "PASS" : "FAIL")  清理：\(label)")
    }
    do {
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        var now = Date().addingTimeInterval(31*86400)
        var busy = false, open = Set<String>(), receiptOK = true
        var saved: [CleanupReceipt] = []
        var duringActive: (() -> Void)?
        let tool = DiskTool(id: "fixture", title: "Fixture",
                            roots: ["Library/Application Support/Fixture"],
                            preloadRoots: [prefix], processMarkers: ["fixture"])
        let engine = CleanupEngine(home: home, tools: [tool], now: { now },
                                   active: { _ in duringActive?(); return busy }, opened: { open.contains($0.path) },
                                   moveToTrash: { url in
                                       let destination = fakeTrash.appendingPathComponent(UUID().uuidString)
                                       try fm.moveItem(at: url, to: destination)
                                       return destination
                                   }, trashRoot: { _ in fakeTrash },
                                   persist: { if !receiptOK { return false }; saved = $0; return true },
                                   maxEntries: 10000, secondsPerTool: 5)
        func leaf(_ character: String) -> URL {
            cache.appendingPathComponent(String(repeating: character, count: 64) + "-" + String(repeating: "0", count: 64) + ".cache")
        }
        let a = leaf("a"), b = leaf("b"), c = leaf("c"), d = leaf("d"), e = leaf("e")
        let bytes = Data(repeating: 1, count: 8192)
        try bytes.write(to: a); try bytes.write(to: b); try bytes.write(to: c)
        try fm.createSymbolicLink(at: d, withDestinationURL: b)
        try fm.linkItem(at: a, to: e)
        try bytes.write(to: cache.appendingPathComponent("index"))
        let protected = home.appendingPathComponent("Library/Application Support/Fixture/worktrees/uncommitted.txt")
        try fm.createDirectory(at: protected.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: protected)
        open.insert(c.path)
        let scan = engine.scan()
        check("暫存 fixture 的實體路徑與父層可核實", engine.parentNodes(prefix + "/" + b.lastPathComponent) != nil)
        check("只有單一獨立、封閉的 hash 快取可選", scan.candidates.count == 1 && scan.candidates[0].relativePath.hasSuffix(b.lastPathComponent))
        let expected = [a, b, c, protected, cache.appendingPathComponent("index")].compactMap { FileIdentity($0)?.allocated }.reduce(0, +)
        check("配置容量精確包含唯讀資料並去重硬連結", scan.footprints.first?.bytes == expected)
        busy = true
        check("工具執行時不列候選", engine.scan().candidates.isEmpty)
        busy = false
        now = Date()
        check("未滿 30 天不列候選", engine.scan().candidates.isEmpty)
        now = Date().addingTimeInterval(31*86400)
        guard let old = scan.candidates.first else { return false }

        var checks = 0
        duringActive = {
            checks += 1
            if checks == 2 { try? Data([9]).write(to: b, options: .atomic) }
        }
        check("程序查詢時被替換的檔案必須保留", engine.validated(old) == nil && checks == 2)
        duringActive = nil

        // Changed after preview -> no move, even though name remains valid.
        try Data(repeating: 2, count: 16384).write(to: b)
        check("預覽後改變跳過", engine.move([old], receipts: []).moved.isEmpty && fm.fileExists(atPath: b.path))

        guard let current = engine.scan().candidates.first else { return false }
        receiptOK = false
        check("紀錄無法保存時不搬移", engine.move([current], receipts: []).moved.isEmpty && fm.fileExists(atPath: b.path))
        receiptOK = true
        open.insert(b.path)
        check("搬移時已開啟跳過", engine.move([current], receipts: []).moved.isEmpty)
        open.remove(b.path)
        let batch = engine.move([current], receipts: [])
        check("搬移回傳實際目的地並記錄", batch.moved.count == 1 && saved.count == 1 &&
              !fm.fileExists(atPath: b.path) && fm.fileExists(atPath: batch.moved[0].trashedPath))
        guard let receipt = batch.moved.first else { return false }
        try bytes.write(to: b)
        check("復原不覆寫同名新檔", engine.restore(receipt, receipts: saved) == .blocked)
        // Move collision aside inside fixture, never delete.
        try fm.moveItem(at: b, to: home.appendingPathComponent("collision"))
        check("原位置空缺才復原", engine.restore(receipt, receipts: saved) == .restored &&
              fm.fileExists(atPath: b.path) && saved.isEmpty)
        check("未提交工作、索引及連結保留", fm.fileExists(atPath: protected.path) && fm.fileExists(atPath: a.path) &&
              fm.fileExists(atPath: e.path) && fm.fileExists(atPath: d.path) &&
              fm.fileExists(atPath: cache.appendingPathComponent("index").path))

        // Replacing an ancestor with a symlink must block a stale candidate.
        guard let candidate = engine.scan().candidates.first else { return false }
        let renamed = cache.deletingLastPathComponent().appendingPathComponent("saved-preload")
        try fm.moveItem(at: cache, to: renamed)
        try fm.createSymbolicLink(at: cache, withDestinationURL: renamed)
        check("父層被置換為符號連結跳過", engine.move([candidate], receipts: []).moved.isEmpty)
        check("路徑跳脫與非白名單不允許", engine.parentNodes("../outside") == nil &&
              !engine.allowed("Library/Application Support/Fixture/worktrees/danger.cache", tool: tool))
        let store = CleanupReceiptStore(home: home)
        check("本機復原紀錄可保存", store.save([]) && store.load().isEmpty)
        let corrupt = home.appendingPathComponent("Library/Application Support/AIUsageBar/cleanup/receipts.json")
        let invalidData = Data("not-valid-receipt".utf8)
        try invalidData.write(to: corrupt)
        check("損壞紀錄拒絕覆寫", !store.save([]) && (try? Data(contentsOf: corrupt)) == invalidData)
        // Restore a reopened independent fixture directory, then inject a
        // persistence failure after the fake Trash move (not before).
        let newCache = cache.deletingLastPathComponent().appendingPathComponent("electron-preload-fixture2")
        try fm.createDirectory(at: newCache, withIntermediateDirectories: false)
        let secondPrefix = prefix + "-fixture2"
        let secondTool = DiskTool(id: "fixture", title: "Fixture", roots: ["Library/Application Support/Fixture"],
                                  preloadRoots: [secondPrefix], processMarkers: ["fixture"])
        let secondFile = newCache.appendingPathComponent(b.lastPathComponent)
        try bytes.write(to: secondFile)
        var persistCalls = 0
        let failingEngine = CleanupEngine(home: home, tools: [secondTool], now: { now },
                                          active: { _ in false }, opened: { _ in false },
                                          moveToTrash: { u in let t = fakeTrash.appendingPathComponent(UUID().uuidString)
                                              try fm.moveItem(at: u, to: t); return t },
                                          trashRoot: { _ in fakeTrash },
                                          persist: { _ in persistCalls += 1; return persistCalls == 1 },
                                          maxEntries: 10000, secondsPerTool: 5)
        let secondScan = failingEngine.scan()
        let failed = failingEngine.move(secondScan.candidates, receipts: [])
        check("搬移後寫入失敗仍保留實際目的地與停止旗標",
              failed.moved.count == 1 && failed.persistenceFailed && !failed.uncertainMove &&
              fm.fileExists(atPath: failed.moved.first?.trashedPath ?? ""))
    } catch { check("隔離 fixture 執行", false) }
    // Keep fixture in OS temporary area for normal OS lifecycle; never rm.
    print("清理測試：\(failures == 0 ? "全數通過" : "\(failures) 失敗")")
    return failures == 0
}
