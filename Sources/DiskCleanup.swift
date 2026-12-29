import Foundation
import Darwin

// Metadata only. Unknown paths are reported, never offered for cleaning.
struct DiskTool: Identifiable {
    let id: String
    let title: String
    let roots: [String]
    let preloadRoots: [String]
    let processMarkers: [String]

    static let catalog: [DiskTool] = [
        .init(id: "codex", title: "Codex", roots: [".codex", "Library/Application Support/Codex", "Library/Application Support/Codex Workspace", "Library/Application Support/com.openai.codex", "Library/Caches/Codex", "Library/Caches/com.openai.codex"], preloadRoots: ["Library/Application Support/Codex/Code Cache/electron-preload"], processMarkers: ["codex"]),
        .init(id: "claude", title: "Claude / Claude Code", roots: [".claude", "Library/Application Support/Claude", "Library/Application Support/Claude-3p", "Library/Caches/com.anthropic.claudefordesktop", "Library/Caches/claude-cli-nodejs", "Library/Caches/claude-hostloop-plugins"], preloadRoots: ["Library/Application Support/Claude/Code Cache/electron-preload", "Library/Application Support/Claude-3p/Code Cache/electron-preload"], processMarkers: ["claude", "anthropic"]),
        .init(id: "agy", title: "Antigravity / Gemini", roots: [".gemini", ".antigravity", ".agy", "Library/Application Support/Antigravity", "Library/Application Support/Antigravity IDE", "Library/Caches/antigravity", "Library/Caches/com.google.antigravity", "Library/Caches/com.google.antigravity-ide", "Library/Caches/com.google.GeminiMacOS"], preloadRoots: ["Library/Application Support/Antigravity/Code Cache/electron-preload", "Library/Application Support/Antigravity IDE/Code Cache/electron-preload"], processMarkers: ["antigravity", "gemini", "/agy", " agy"]),
        .init(id: "orca", title: "Orca", roots: ["Library/Application Support/orca", "Library/Application Support/Orca", "Library/Caches/com.stablyai.orca", "Library/Caches/orca-updater"], preloadRoots: ["Library/Application Support/orca/Code Cache/electron-preload", "Library/Application Support/Orca/Code Cache/electron-preload"], processMarkers: ["orca"]),
        .init(id: "other", title: "其他 AI 工具", roots: [".cursor", ".opencode", "Library/Application Support/Cursor", "Library/Application Support/ai.opencode.desktop", "Library/Caches/ai.opencode.desktop", ".local/share/opencode", ".cache/opencode", "Library/Application Support/Windsurf", ".windsurf", "Library/Application Support/ChatGPT"], preloadRoots: [], processMarkers: [])
    ]
}

struct FileIdentity: Codable, Hashable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let allocated: Int64
    let modifiedSec: Int64
    let modifiedNS: Int64
    let changedSec: Int64
    let changedNS: Int64
    let accessedSec: Int64
    let accessedNS: Int64
    let mode: UInt16
    let links: UInt64
    let owner: UInt32

    init?(_ url: URL) {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { return nil }
        device = Int64(s.st_dev); inode = UInt64(s.st_ino)
        size = Int64(s.st_size); allocated = max(0, Int64(s.st_blocks) * 512)
        modifiedSec = Int64(s.st_mtimespec.tv_sec); modifiedNS = Int64(s.st_mtimespec.tv_nsec)
        changedSec = Int64(s.st_ctimespec.tv_sec); changedNS = Int64(s.st_ctimespec.tv_nsec)
        accessedSec = Int64(s.st_atimespec.tv_sec); accessedNS = Int64(s.st_atimespec.tv_nsec)
        mode = s.st_mode; links = UInt64(s.st_nlink); owner = UInt32(s.st_uid)
    }
    var directory: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFDIR) }
    var regular: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFREG) }
    var privateLeaf: Bool { regular && links == 1 && owner == getuid() }
    func sameNode(_ other: FileIdentity) -> Bool { device == other.device && inode == other.inode }
    func oldEnough(_ now: Date) -> Bool {
        let latest = max(modifiedSec, max(changedSec, accessedSec))
        return now.timeIntervalSince1970 - Double(latest) >= 30 * 86400
    }
}

struct CleanupCandidate: Identifiable, Codable, Equatable {
    let tool: String
    let relativePath: String
    let identity: FileIdentity
    let parents: [FileIdentity]
    var id: String { relativePath }
    var bytes: Int64 { identity.allocated }
    var label: String { "獨立預載程式快取 · " + String(URL(fileURLWithPath: relativePath).lastPathComponent.prefix(12)) + "…" }
}

struct CleanupReceipt: Identifiable, Codable {
    let id: UUID
    let candidate: CleanupCandidate
    let trashedPath: String
    let trashedIdentity: FileIdentity
    let movedAt: Date
}

struct DiskFootprint: Identifiable {
    let id: String
    let title: String
    var bytes: Int64 = 0
    var present = false
    var partial = false
    var busy = false
    var candidates: Int = 0
    var entries: Int = 0
    var rootsRead: Int = 0
}

struct CleanupScan {
    var footprints: [DiskFootprint] = []
    var candidates: [CleanupCandidate] = []
    var finished = Date()
    var bytesAvailable: Int64?
    var limitReached = false
}

enum CleanupRestoreOutcome: Equatable {
    case blocked, restored, restoredReceiptUnsaved
}

struct CleanupBatch {
    var moved: [CleanupReceipt] = []
    var skipped = 0
    var persistenceFailed = false
    var uncertainMove = false
    var bytes: Int64 { moved.reduce(0) { $0 + $1.candidate.bytes } }
}

/// Strictly allowlist independently generated, hash-named Electron preload bytecode
/// files. Other cache files may share a cache index; never delete them individually.
struct CleanupEngine {
    let home: URL
    let tools: [DiskTool]
    let now: () -> Date
    let active: (DiskTool) -> Bool
    let opened: (URL) -> Bool
    let moveToTrash: (URL) throws -> URL
    let trashRoot: (URL) -> URL?
    let persist: ([CleanupReceipt]) -> Bool
    let maxEntries: Int
    let secondsPerTool: TimeInterval

    static func live() -> CleanupEngine {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return CleanupEngine(home: home, tools: DiskTool.catalog, now: Date.init,
                             active: processRunning, opened: fileOpen,
                             moveToTrash: { url in
                                 var target: NSURL?
                                 try FileManager.default.trashItem(at: url, resultingItemURL: &target)
                                 guard let target = target as URL? else { throw CocoaError(.fileWriteUnknown) }
                                 return target
                             },
                             trashRoot: { url in
                                 try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                              appropriateFor: url, create: false)
                             },
                             persist: { CleanupReceiptStore(home: home).save($0) },
                             maxEntries: 350_000, secondsPerTool: 8)
    }

    static func preloadFilename(_ name: String) -> Bool {
        name.range(of: "^[a-fA-F0-9]{64}-[a-fA-F0-9]{64}\\.cache$", options: .regularExpression) != nil
    }

    // Check each path component using lstat, not resolving symlinks. Never accept
    // traversal or a symlink even if its current target appears legitimate.
    func parentNodes(_ path: String) -> [FileIdentity]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        guard let origin = FileIdentity(home), origin.directory, origin.owner == getuid() else { return nil }
        var absolute = URL(fileURLWithPath: "/")
        for part in home.path.split(separator: "/") {
            absolute.appendPathComponent(String(part))
            guard let node = FileIdentity(absolute), node.directory else { return nil }
        }
        var url = home
        var nodes = [origin]
        for part in parts.dropLast() {
            url.appendPathComponent(String(part))
            guard let id = FileIdentity(url), id.directory, id.device == origin.device else { return nil }
            nodes.append(id)
        }
        return nodes
    }

    func allowed(_ path: String, tool: DiskTool) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        guard Self.preloadFilename(name) else { return false }
        return tool.preloadRoots.contains { path == $0 + "/" + name }
    }

    func scan() -> CleanupScan {
        let fm = FileManager.default
        var result = CleanupScan()
        var seen = Set<String>(), candidateNodes = Set<String>()
        let date = now()
        for tool in tools {
            var info = DiskFootprint(id: tool.id, title: tool.title)
            info.busy = active(tool)
            var count = 0
            let deadline = Date().addingTimeInterval(secondsPerTool)
            for root in tool.roots {
                let url = home.appendingPathComponent(root)
                guard let rootIdentity = FileIdentity(url) else {
                    if errno != ENOENT && errno != ENOTDIR { info.partial = true }
                    continue
                }
                guard rootIdentity.directory, let parents = parentNodes(root),
                      rootIdentity.device == parents.first?.device else { info.partial = true; continue }
                info.present = true
                let key = "\(rootIdentity.device):\(rootIdentity.inode)"
                guard seen.insert(key).inserted else { continue }
                if count >= maxEntries || Date() >= deadline { info.partial = true; break }
                info.rootsRead += 1
                let rootStart = count
                let rootLimit = min(maxEntries, max(25_000, maxEntries / max(1, tool.roots.count)))
                let rootDeadline = min(deadline, Date().addingTimeInterval(max(1, secondsPerTool / Double(max(1, tool.roots.count)))))
                var stack = [url]
                while let directory = stack.popLast() {
                    if count >= maxEntries || count - rootStart >= rootLimit || Date() >= rootDeadline { info.partial = true; break }
                    guard let current = FileIdentity(directory), current.directory,
                          current.device == rootIdentity.device else { info.partial = true; continue }
                    do {
                        let entries = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                        for leaf in entries {
                            if count >= maxEntries || count - rootStart >= rootLimit || Date() >= rootDeadline { info.partial = true; break }
                            count += 1
                            guard let id = FileIdentity(leaf) else { info.partial = true; continue }
                            let k = "\(id.device):\(id.inode)"
                            if id.directory {
                                if id.device != rootIdentity.device { info.partial = true; continue }
                                if seen.insert(k).inserted { stack.append(leaf) }
                            } else if id.regular, seen.insert(k).inserted {
                                info.bytes += id.allocated
                            }
                        }
                    } catch { info.partial = true }
                }
            }
            info.entries = count
            // Candidate enumeration is separately bounded and does not depend on
            // the broad footprint scan reaching the cache directory.
            if !info.busy {
                let candidateDeadline = Date().addingTimeInterval(secondsPerTool)
                for root in tool.preloadRoots {
                    guard parentNodes(root + "/leaf") != nil else { continue }
                    let u = home.appendingPathComponent(root)
                    guard let files = try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil) else { continue }
                    for f in files.prefix(1000) {
                        if result.candidates.count >= 100 || Date() >= candidateDeadline { result.limitReached = true; break }
                        let relative = root + "/" + f.lastPathComponent
                        guard allowed(relative, tool: tool), let parents = parentNodes(relative),
                              let id = FileIdentity(f), id.privateLeaf, id.device == parents.first?.device,
                              id.oldEnough(date), id.allocated > 0, !opened(f),
                              FileIdentity(f) == id,
                              candidateNodes.insert("\(id.device):\(id.inode)").inserted else { continue }
                        result.candidates.append(.init(tool: tool.id, relativePath: relative, identity: id, parents: parents))
                        info.candidates += 1
                    }
                    if files.count > 1000 { result.limitReached = true }
                }
            }
            result.footprints.append(info)
        }
        result.candidates.sort { $0.bytes > $1.bytes }
        result.finished = now()
        if let capacity = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            result.bytesAvailable = capacity
        }
        return result
    }

    func validated(_ c: CleanupCandidate) -> URL? {
        guard let tool = tools.first(where: { $0.id == c.tool }), allowed(c.relativePath, tool: tool),
              !active(tool), let nodes = parentNodes(c.relativePath), nodes.count == c.parents.count,
              zip(nodes, c.parents).allSatisfy({ $0.sameNode($1) }) else { return nil }
        let u = home.appendingPathComponent(c.relativePath)
        guard let id = FileIdentity(u), id.privateLeaf, id.device == nodes.first?.device, id == c.identity,
              id.oldEnough(now()), !opened(u) else { return nil }
        // Recheck after process/open-file checks; neither can be treated as a lock.
        guard !active(tool), let recent = parentNodes(c.relativePath), recent.count == nodes.count,
              zip(recent, nodes).allSatisfy({ $0.sameNode($1) }), FileIdentity(u) == id else { return nil }
        return u
    }

    func move(_ selected: [CleanupCandidate], receipts: [CleanupReceipt]) -> CleanupBatch {
        var batch = CleanupBatch()
        // Verify receipt destination is writable before any action, otherwise no move.
        guard persist(receipts) else { batch.skipped = selected.count; batch.persistenceFailed = true; return batch }
        var saved = receipts
        var handled = Set<String>()
        for c in selected {
            guard handled.insert(c.id).inserted, let u = validated(c) else { batch.skipped += 1; continue }
            do {
                let target = try moveToTrash(u)
                guard let identity = FileIdentity(target), identity.privateLeaf, identity.sameNode(c.identity),
                      let root = trashRoot(u), target.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else {
                    batch.persistenceFailed = true; batch.uncertainMove = true; break
                }
                let receipt = CleanupReceipt(id: UUID(), candidate: c, trashedPath: target.path,
                                             trashedIdentity: identity, movedAt: now())
                batch.moved.append(receipt); saved.append(receipt)
                if !persist(saved) { batch.persistenceFailed = true; break }
            } catch {
                // A move could have occurred before an OS error; never call it
                // skipped if the original vanished, and stop further actions.
                if FileIdentity(u) == nil { batch.persistenceFailed = true; batch.uncertainMove = true; break }
                batch.skipped += 1
            }
        }
        if batch.persistenceFailed, !batch.uncertainMove, persist(saved) { batch.persistenceFailed = false }
        // Never claim Trash moves release free storage.
        return batch
    }

    func restore(_ r: CleanupReceipt, receipts: [CleanupReceipt]) -> CleanupRestoreOutcome {
        let c = r.candidate
        guard let tool = tools.first(where: { $0.id == c.tool }), allowed(c.relativePath, tool: tool),
              !active(tool), let parents = parentNodes(c.relativePath), parents.count == c.parents.count,
              zip(parents, c.parents).allSatisfy({ $0.sameNode($1) }) else { return .blocked }
        let target = home.appendingPathComponent(c.relativePath)
        var check = stat()
        guard lstat(target.path, &check) != 0, errno == ENOENT,
              let root = trashRoot(target), let rootID = FileIdentity(root), rootID.directory else { return .blocked }
        let source = URL(fileURLWithPath: r.trashedPath)
        guard source.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              let identity = FileIdentity(source), identity.privateLeaf, identity == r.trashedIdentity,
              identity.sameNode(c.identity), !opened(source), persist(receipts),
              !active(tool) else { return .blocked }
        guard let newParents = parentNodes(c.relativePath), newParents.count == parents.count,
              zip(newParents, parents).allSatisfy({ $0.sameNode($1) }),
              FileIdentity(source) == identity, let latestRoot = FileIdentity(root),
              latestRoot.sameNode(rootID), latestRoot.directory else { return .blocked }
        // POSIX renamex_np(RENAME_EXCL) is atomic no-overwrite on APFS/HFS+.
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else { return .blocked }
        return persist(receipts.filter { $0.id != r.id }) ? .restored : .restoredReceiptUnsaved
    }

    private static func run(_ executable: String, _ args: [String]) -> (Int32, String, String)? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: executable); p.arguments = args
        let out = Pipe()
        p.standardOutput = out; p.standardError = out
        do { try p.run() } catch { return nil }
        let timeout = DispatchWorkItem {
            if p.isRunning { _ = Darwin.kill(p.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: timeout)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        let output = String(decoding: data, as: UTF8.self)
        return (p.terminationStatus, output, p.terminationReason == .exit ? "" : "unknown")
    }

    static func processRunning(_ tool: DiskTool) -> Bool {
        guard !tool.processMarkers.isEmpty,
              let (status, output, error) = run("/bin/ps", ["-axo", "comm="]),
              status == 0, error.isEmpty, !output.isEmpty,
              !output.lowercased().contains("warning:"), !output.lowercased().contains("error:"),
              !output.lowercased().contains("denied") else { return true }
        return output.lowercased().split(separator: "\n").contains { line in
            tool.processMarkers.contains { line.contains($0) } || line.contains("node") // unknown Node-based CLI: fail closed
        }
    }

    static func fileOpen(_ url: URL) -> Bool {
        guard let (status, output, error) = run("/usr/sbin/lsof", ["-nP", "-t", "--", url.path]) else { return true }
        return status != 1 || !output.isEmpty || !error.isEmpty
    }
}

struct CleanupReceiptStore {
    let home: URL
    private var directory: URL { home.appendingPathComponent("Library/Application Support/AIUsageBar/cleanup") }
    private var file: URL { directory.appendingPathComponent("receipts.json") }

    private func safeDirectory(create: Bool) -> Bool {
        var parent = home
        for part in ["Library", "Application Support", "AIUsageBar", "cleanup"] {
            parent.appendPathComponent(part)
            if let i = FileIdentity(parent) {
                guard i.directory, i.owner == getuid() else { return false }
            } else {
                guard create, part == "cleanup" || part == "AIUsageBar" else { return false }
                do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                                              attributes: [.posixPermissions: 0o700]) }
                catch { return false }
            }
        }
        return true
    }
    func load() -> [CleanupReceipt] {
        guard safeDirectory(create: false), let identity = FileIdentity(file), identity.privateLeaf,
              identity.size <= 10_000_000, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([CleanupReceipt].self, from: data)) ?? []
    }
    func save(_ records: [CleanupReceipt]) -> Bool {
        guard safeDirectory(create: true) else { return false }
        if let i = FileIdentity(file) {
            guard i.privateLeaf, i.size <= 10_000_000, let data = try? Data(contentsOf: file),
                  (try? JSONDecoder().decode([CleanupReceipt].self, from: data)) != nil else { return false }
        }
        do {
            try JSONEncoder().encode(records).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch { return false }
    }
}
