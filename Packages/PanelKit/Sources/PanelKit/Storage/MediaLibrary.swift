import Foundation

public struct MediaItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var isAnimated: Bool
    public var byteCount: Int

    public init(id: UUID = UUID(), name: String, createdAt: Date = Date(), isAnimated: Bool, byteCount: Int) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.isAnimated = isAnimated
        self.byteCount = byteCount
    }

    var fileName: String { id.uuidString + (isAnimated ? ".gif" : ".png") }
}

/// Converted, panel-ready pictures and GIFs saved on this device.
@MainActor
public final class MediaLibrary: ObservableObject {
    @Published public private(set) var items: [MediaItem] = []
    private let dir: URL
    private var indexURL: URL { dir.appendingPathComponent("index.json") }

    public init(folder: String = "Media") {
        dir = AppPaths.support.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL), let list = try? JSONDecoder().decode([MediaItem].self, from: data) {
            items = list
        }
    }

    @discardableResult
    public func add(name: String, data: Data, isAnimated: Bool, id: UUID = UUID()) throws -> MediaItem {
        let item = MediaItem(id: id, name: name, isAnimated: isAnimated, byteCount: data.count)
        try data.write(to: dir.appendingPathComponent(item.fileName), options: .atomic)
        items.removeAll { $0.id == id }
        items.insert(item, at: 0)
        persist()
        return item
    }

    public func data(for id: UUID) -> Data? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(item.fileName))
    }

    public func contains(_ id: UUID) -> Bool { items.contains { $0.id == id } }

    public func rename(_ id: UUID, to name: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].name = name
        persist()
    }

    public func remove(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(item.fileName))
        items.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        try? JSONEncoder().encode(items).write(to: indexURL, options: .atomic)
    }
}
