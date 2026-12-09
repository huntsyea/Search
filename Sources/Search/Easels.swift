import AppKit
import CryptoKit
import Observation
import SwiftUI

struct EaselClip: Codable, Equatable {
    var url: URL
    var viewport: CGSize
    var region: CGRect
    var scroll: CGPoint
    var selector: String?
    var space: UUID?
    var canPlay: Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host() != nil
            && viewport.width.isFinite && viewport.height.isFinite && viewport.width > 0 && viewport.height > 0
            && !region.isEmpty && CGRect(origin: .zero, size: viewport).contains(region)
    }
}

struct EaselObject: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case text, rectangle, ellipse, arrow, pen, image, link, capture }
    var id = UUID()
    var kind: Kind
    var frame: CGRect
    var text = ""
    var color = "blue"
    var fontSize = 22.0
    var bold = false
    var italic = false
    var family: String?
    var richText: Data?
    var layer: Int?
    var points: [CGPoint] = []
    var asset: String?
    var clip: EaselClip?
    var created = Date()
    var modified = Date()
    var removed = false
}

struct EaselDocument: Codable, Identifiable, Equatable {
    var version = 1
    var id = UUID()
    var title = "Untitled Easel"
    var modified = Date()
    var removed = false
    var objects: [EaselObject] = []
    var heading: EaselObject?
    var titleObject: EaselObject {
        var item =
            heading
            ?? EaselObject(
                id: id, kind: .text, frame: CGRect(x: 160, y: 32, width: 640, height: 70),
                color: "ink", fontSize: 26, bold: true, created: modified, modified: modified)
        item.id = id
        item.text = title
        return item
    }

    var visible: [EaselObject] {
        objects.filter { !$0.removed }.sorted {
            ($0.layer ?? 0, $0.created, $0.id.uuidString) < ($1.layer ?? 0, $1.created, $1.id.uuidString)
        }
    }

    /// A concurrent edit to one object cannot replace edits to a different one.
    func merging(_ other: Self) -> Self {
        guard id == other.id, version == other.version else { return self }
        var result =
            (modified, removed ? 1 : 0, title) < (other.modified, other.removed ? 1 : 0, other.title) ? other : self
        if modified == other.modified && removed == other.removed && title == other.title && heading != other.heading {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let a = try? encoder.encode(heading), let b = try? encoder.encode(other.heading),
                a.lexicographicallyPrecedes(b)
            {
                result = other
            }
        }
        var items = Dictionary(objects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for item in other.objects {
            if let old = items[item.id], old.modified > item.modified { continue }
            if let old = items[item.id], old.modified == item.modified, old != item {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                if let a = try? encoder.encode(old), let b = try? encoder.encode(item), b.lexicographicallyPrecedes(a) {
                    continue
                }
            }
            items[item.id] = item
        }
        result.objects = items.values.sorted { $0.id.uuidString < $1.id.uuidString }
        return result
    }
}

@MainActor
@Observable
final class Easels {
    // Static, so the macro leaves it alone: one store per profile, made once.
    private static var profiles: [UUID: Easels] = [:]
    static func store(_ profile: UUID) -> Easels {
        if let store = profiles[profile] { return store }
        let store = Easels(
            root: Store.folder.appendingPathComponent("Easels").appendingPathComponent(profile.uuidString))
        profiles[profile] = store
        return store
    }

    static func forget(profile: UUID) {
        let dir = store(profile).root
        profiles.removeValue(forKey: profile)
        if FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.removeItem(at: dir) }
    }
    let root: URL
    private(set) var documents: [UUID: EaselDocument] = [:]
    var problem: String?
    /// How many times pictures have arrived from somewhere other than this
    /// page — another Mac's sync, an agent's capture (EaselSync.swift). The
    /// canvas reads it, so a picture that lands draws again on its own.
    private(set) var assetVersion = 0
    static let changed = Notification.Name("SearchEaselChanged")
    @ObservationIgnored let images = NSCache<NSString, NSImage>()
    var boards: [EaselDocument] { documents.values.filter { !$0.removed }.sorted { $0.modified > $1.modified } }
    var assets: URL { root.appendingPathComponent("Assets", isDirectory: true) }

    init(root: URL) {
        self.root = root
        images.totalCostLimit = 32 << 20
        do {
            let files = FileManager.default
            guard files.fileExists(atPath: root.path) else { return }
            for file in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.pathExtension == "json" {
                do {
                    let doc = try JSONDecoder().decode(EaselDocument.self, from: Data(contentsOf: file))
                    guard doc.version == 1, file.deletingPathExtension().lastPathComponent == doc.id.uuidString else {
                        continue
                    }
                    documents[doc.id] = doc
                } catch { problem = "Could not read \(file.lastPathComponent)." }
            }
        } catch { problem = error.localizedDescription }
    }

    /// Pictures arrived from somewhere else — another Mac's sync, an agent's
    /// capture — and the boards that use them are drawn again.
    @MainActor func noteAssetsChanged() { assetVersion += 1 }

    @discardableResult func save(_ doc: EaselDocument) -> Bool {
        do {
            let files = FileManager.default
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(doc).write(
                to: root.appendingPathComponent(doc.id.uuidString + ".json"), options: .atomic)
            documents[doc.id] = doc
            NotificationCenter.default.post(name: Self.changed, object: self)
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func make(copy: EaselDocument? = nil) -> UUID? {
        var doc = copy ?? EaselDocument()
        doc.id = UUID()
        doc.modified = Date()
        if copy != nil { doc.title += " Copy" }
        return save(doc) ? doc.id : nil
    }

    func change(_ id: UUID, _ edit: (inout EaselDocument) -> Void) {
        guard var doc = documents[id], !doc.removed else { return }
        edit(&doc)
        save(doc)
    }

    func add(_ image: NSImage) throws -> String {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
            let data = rep.representation(using: .png, properties: [:])
        else { throw CocoaError(.fileReadCorruptFile) }
        let key = Self.hash(data)
        try saveAsset(data, as: key)
        return key
    }

    func saveAsset(_ data: Data, as key: String) throws {
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let url = assets.appendingPathComponent(key)
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
    }

    nonisolated static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func validAsset(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func image(_ key: String?) -> NSImage? {
        guard let key, Self.validAsset(key) else { return nil }
        if let found = images.object(forKey: key as NSString) { return found }
        guard let image = NSImage(contentsOf: assets.appendingPathComponent(key)) else { return nil }
        images.setObject(
            image, forKey: key as NSString, cost: Int(min(32_000_000, image.size.width * image.size.height * 4)))
        return image
    }
}

extension Browser {
    func newEasel() {
        let store = Easels.store(profileID)
        if let id = store.make() {
            easelTitleFocus = id
            show(InternalPage(.easels, id.uuidString))
        } else {
            show(InternalPage(.easels))
        }
    }
}
