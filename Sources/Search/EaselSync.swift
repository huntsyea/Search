import CryptoKit
import Foundation

/// What one folder sync read and wrote, back from the thread that did it:
/// the boards this Mac and the folder's other copies agree on, and the
/// pictures the folder had that this Mac did not, read and hash-checked in
/// memory for `Easels.adoptFolderSync` to write here.
struct EaselFolderSyncResult: Sendable {
    var documents: [UUID: EaselDocument] = [:]
    var importedAssets: [String: Data] = [:]
}

/// The disk half of a folder sync. Everything it reads, decodes, merges and
/// writes runs here, on a thread of its own: a folder on a slow disk — iCloud
/// Drive before it has let go of a file, a network volume — used to hold the
/// window for as long as the disk took.
enum EaselSync {
    /// A test's look at the disk phase, from the thread it runs on, given the
    /// profile's own scope folder it is about to read: nil in the app.
    nonisolated(unsafe) static var diskPhaseForTests: (@Sendable (URL) -> Void)?

    /// Each Mac owns its copies in the shared folder. Merge before publishing
    /// and keep deleted boards and objects as tombstones for offline Macs.
    /// `snapshot` is the boards as they stood on the main thread before this
    /// ran; the merge with what is drawn meanwhile is `Easels.adoptFolderSync`.
    /// Nothing here writes this Mac's own store: `assetsFolder` is only read,
    /// and what the folder has and this Mac lacks comes back in
    /// `importedAssets` for `adoptFolderSync` to write, once the pass knows
    /// the profile is still here.
    nonisolated static func syncFolderDisk(
        profileFolder: URL, device: String, snapshot: [UUID: EaselDocument], assetsFolder: URL
    ) throws -> EaselFolderSyncResult {
        let fm = FileManager.default
        let shared = profileFolder.appendingPathComponent("Easels", isDirectory: true)
        guard !snapshot.isEmpty || fm.fileExists(atPath: shared.path) else { return EaselFolderSyncResult() }
        let mine = shared.appendingPathComponent(device, isDirectory: true)
        let media = shared.appendingPathComponent("Assets", isDirectory: true)
        // This Mac's copy of the boards and the shared assets: both inside the
        // folder, which a deleted profile does not erase.
        for dir in [mine, media] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        diskPhaseForTests?(profileFolder)
        var documents = snapshot
        for deviceFolder in try fm.contentsOfDirectory(at: shared, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard deviceFolder.lastPathComponent != device, deviceFolder.lastPathComponent != "Assets",
                (try? deviceFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { continue }
            for file in try fm.contentsOfDirectory(at: deviceFolder, includingPropertiesForKeys: nil) {
                if file.pathExtension == "icloud" {
                    try? fm.startDownloadingUbiquitousItem(at: file)
                    continue
                }
                guard file.pathExtension == "json",
                    let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                    let data = try? Data(contentsOf: file),
                    let other = try? JSONDecoder().decode(EaselDocument.self, from: data),
                    other.version == 1, other.id == id
                else { continue }
                documents[id] = documents[id]?.merging(other) ?? other
            }
        }
        var result = EaselFolderSyncResult(documents: documents)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for doc in documents.values {
            let file = mine.appendingPathComponent(doc.id.uuidString + ".json")
            let data = try encoder.encode(doc)
            if (try? Data(contentsOf: file)) != data { try data.write(to: file, options: .atomic) }
            for hash in Set(doc.visible.compactMap(\.asset)) where Easels.validAsset(hash) {
                let from = assetsFolder.appendingPathComponent(hash)
                let to = media.appendingPathComponent(hash)
                if !fm.fileExists(atPath: to.path), fm.fileExists(atPath: from.path) {
                    do { try fm.copyItem(at: from, to: to) } catch  where fm.fileExists(atPath: to.path) {}
                } else if !fm.fileExists(atPath: from.path) {
                    guard let bytes = try? Data(contentsOf: to), Easels.hash(bytes) == hash else {
                        try? fm.startDownloadingUbiquitousItem(at: to)
                        continue
                    }
                    // Kept in memory, never written here: the profile this
                    // belongs to may have gone while the folder was read, and
                    // a thread of its own must not make its store again.
                    result.importedAssets[hash] = bytes
                }
            }
        }
        return result
    }
}

extension Easels {
    /// The boards in this profile's scope folder, merged with the ones here,
    /// and the assets they use: the folder read and written off the main
    /// thread, the merge with what is on screen back on it. `documents` is
    /// taken as it stands first, so what is drawn while the disk answers is
    /// merged in by `adoptFolderSync`, never written over.
    func syncFolder(_ profileFolder: URL, device: String) async throws {
        let snapshot = documents
        let assetsFolder = assets
        let result = try await Task.detached(priority: .utility) {
            try EaselSync.syncFolderDisk(
                profileFolder: profileFolder, device: device, snapshot: snapshot, assetsFolder: assetsFolder)
        }.value
        try adoptFolderSync(result)
    }

    /// What the folder brought back, onto the boards here. An edit made on the
    /// canvas while the folder was being read lives in `documents` and is
    /// merged in, never replaced by the older copy the disk carried. The
    /// pictures the folder had are written here too, and only here: the pass
    /// asks `Sync.carriesOn` once more before this, and nothing waits on the
    /// disk after it, so a profile that went while its boards were read is
    /// given no store back.
    func adoptFolderSync(_ result: EaselFolderSyncResult) throws {
        if !result.importedAssets.isEmpty {
            for (hash, bytes) in result.importedAssets { try saveAsset(bytes, as: hash) }
            noteAssetsChanged()
        }
        for doc in result.documents.values {
            let merged = documents[doc.id]?.merging(doc) ?? doc
            guard documents[doc.id] != merged else { continue }
            guard save(merged) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// CloudKit's existing encrypted data field is bounded per record.
    /// Store image chunks separately; the ledger keeps just a receipt.
    struct Chunk {
        static let size = 384 * 1024
        let hash: String
        let index: Int
        let count: Int
        var key: String { "easel-asset.\(hash).\(index).\(count)" }
        init(hash: String, index: Int, count: Int) {
            self.hash = hash
            self.index = index
            self.count = count
        }
        init?(_ key: String) {
            let parts = key.split(separator: ".")
            guard parts.count == 4, parts[0] == "easel-asset", Easels.validAsset(String(parts[1])),
                let index = Int(parts[2]), let count = Int(parts[3]), count > 0, count <= 65536,
                (0..<count).contains(index)
            else { return nil }
            self.init(hash: String(parts[1]), index: index, count: count)
        }
    }

    func cloudRecords(_ put: (String, Data, Date) -> Void) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var sent = Set<String>()
        func chunks(_ hash: String, at date: Date) {
            guard Self.validAsset(hash), sent.insert(hash).inserted else { return }
            let file = assets.appendingPathComponent(hash)
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return }
            let count = (size + Chunk.size - 1) / Chunk.size
            for i in 0..<count { put(Chunk(hash: hash, index: i, count: count).key, Data(), date) }
        }
        func record<T: Encodable>(_ value: T, key: String, at date: Date) {
            do {
                let data = try encoder.encode(value)
                if data.count <= Chunk.size {
                    put(key, data, date)
                    return
                }
                let hash = Self.hash(data)
                try saveAsset(data, as: hash)
                chunks(hash, at: date)
                put(key, try encoder.encode(Payload(easelPayload: hash)), date)
            } catch { problem = error.localizedDescription }
        }
        for doc in documents.values {
            var header = doc
            header.objects = []
            let prefix = "easel." + doc.id.uuidString
            if doc.modified != .distantPast { record(header, key: prefix, at: doc.modified) }
            for item in doc.objects {
                record(item, key: prefix + "." + item.id.uuidString, at: item.modified)
                if !item.removed, let hash = item.asset { chunks(hash, at: item.created) }
            }
        }
    }

    private struct Payload: Codable { let easelPayload: String }
    static func payloadHash(_ data: Data) -> String? {
        guard data.count < 160, let pointer = try? JSONDecoder().decode(Payload.self, from: data),
            validAsset(pointer.easelPayload)
        else { return nil }
        return pointer.easelPayload
    }

    func bytes(for chunk: Chunk) -> Data? {
        let file = assets.appendingPathComponent(chunk.hash)
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(chunk.index * Chunk.size))
            return try handle.read(upToCount: Chunk.size)
        } catch { return nil }
    }
    @discardableResult func receive(_ chunk: Chunk, data: Data) throws -> Bool {
        let fm = FileManager.default
        let target = assets.appendingPathComponent(chunk.hash)
        guard !fm.fileExists(atPath: target.path) else { return false }
        guard !data.isEmpty, data.count <= Chunk.size, chunk.index == chunk.count - 1 || data.count == Chunk.size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let pending = root.appendingPathComponent("Incoming").appendingPathComponent(chunk.hash)
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        try data.write(to: pending.appendingPathComponent(String(chunk.index)), options: .atomic)
        let parts = try fm.contentsOfDirectory(atPath: pending.path)
        guard parts.count == chunk.count else { return false }
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        let assembled = assets.appendingPathComponent(UUID().uuidString + ".partial")
        guard fm.createFile(atPath: assembled.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at: assembled) }
        let writer = try FileHandle(forWritingTo: assembled)
        defer { try? writer.close() }
        var digest = SHA256()
        for i in 0..<chunk.count {
            let part = try Data(contentsOf: pending.appendingPathComponent(String(i)))
            digest.update(data: part)
            try writer.write(contentsOf: part)
        }
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard hash == chunk.hash else { throw CocoaError(.fileReadCorruptFile) }
        try fm.moveItem(at: assembled, to: target)
        try? fm.removeItem(at: pending)
        // A file the folder brought in is drawn from here on.
        noteAssetsChanged()
        return true
    }

    /// Rows can arrive before their board header. Such a board stays hidden
    /// until the header arrives, and can also receive its deletion first.
    func applyRecord(_ key: String, data: Data) {
        let parts = key.split(separator: ".")
        guard (2...3).contains(parts.count), parts[0] == "easel", let id = UUID(uuidString: String(parts[1])) else {
            return
        }
        let bytes: Data
        if let hash = Self.payloadHash(data) {
            guard let resolved = try? Data(contentsOf: assets.appendingPathComponent(hash)) else { return }
            bytes = resolved
        } else {
            bytes = data
        }
        var fragment = EaselDocument(id: id, modified: .distantPast, removed: true)
        if parts.count == 2 {
            guard let value = try? JSONDecoder().decode(EaselDocument.self, from: bytes), value.id == id,
                value.version == 1
            else { return }
            fragment = value
            fragment.objects = []
        } else {
            guard let item = try? JSONDecoder().decode(EaselObject.self, from: bytes),
                item.id == UUID(uuidString: String(parts[2]))
            else { return }
            fragment.objects = [item]
        }
        let result = documents[id]?.merging(fragment) ?? fragment
        if documents[id] != result { save(result) }
    }
}
