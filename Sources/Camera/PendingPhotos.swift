import Foundation

/// Снимок сразу после камеры, ещё без пресета.
struct RawPhoto {
    let data: Data
    let isRAW: Bool
    let preset: Preset
}

/// Очередь проявки на диске. Снимок лежит здесь, пока не сохранён в «Фото»,
/// поэтому не пропадёт, даже если приложение закрыли сразу после спуска.
enum PendingPhotos {
    struct Item {
        let url: URL
        let preset: Preset
        var isRAW: Bool { url.pathExtension == "dng" }
    }

    private static var folder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Pending", isDirectory: true)
    }

    static func add(_ photo: RawPhoto) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Время в начале имени задаёт порядок проявки.
        let time = Int(Date().timeIntervalSince1970 * 1000)
        let name = "\(time)_\(photo.preset.rawValue)_\(UUID().uuidString)"
        let url = folder.appendingPathComponent(name).appendingPathExtension(photo.isRAW ? "dng" : "heic")
        try photo.data.write(to: url, options: .atomic)
    }

    static func oldest() -> Item? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let url = files.min(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return nil }
        let parts = url.lastPathComponent.split(separator: "_")
        let preset = parts.count > 1 ? Preset(rawValue: String(parts[1])) : nil
        return Item(url: url, preset: preset ?? .cinema)
    }

    static func remove(_ item: Item) {
        try? FileManager.default.removeItem(at: item.url)
    }
}
