import CryptoKit
import Foundation

extension Easels {
    /// Each Mac owns its copies in the shared folder. Merge before publishing
    /// and keep deleted boards and objects as tombstones for offline Macs.
    func syncFolder(_ profileFolder: URL, device: String) throws {
        let fm = FileManager.default
        let shared = profileFolder.appendingPathComponent("Easels", isDirectory: true)
        guard !documents.isEmpty || fm.fileExists(atPath: shared.path) else { return }
        let mine = shared.appendingPathComponent(device, isDirectory: true)
        let media = shared.appendingPathComponent("Assets", isDirectory: true)
        for dir in [mine, media, assets] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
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
                let merged = documents[id]?.merging(other) ?? other
                if documents[id] != merged { guard save(merged) else { throw CocoaError(.fileWriteUnknown) } }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for doc in documents.values {
            let file = mine.appendingPathComponent(doc.id.uuidString + ".json")
            let data = try encoder.encode(doc)
            if (try? Data(contentsOf: file)) != data { try data.write(to: file, options: .atomic) }
            for hash in Set(doc.visible.compactMap(\.asset)) where Self.validAsset(hash) {
                let from = assets.appendingPathComponent(hash)
                let to = media.appendingPathComponent(hash)
                if !fm.fileExists(atPath: to.path), fm.fileExists(atPath: from.path) {
                    do { try fm.copyItem(at: from, to: to) } catch  where fm.fileExists(atPath: to.path) {}
                } else if !fm.fileExists(atPath: from.path) {
                    guard let bytes = try? Data(contentsOf: to), Self.hash(bytes) == hash else {
                        try? fm.startDownloadingUbiquitousItem(at: to)
                        continue
                    }
                    try bytes.write(to: from, options: .atomic)
                    objectWillChange.send()
                }
            }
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
        objectWillChange.send()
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
