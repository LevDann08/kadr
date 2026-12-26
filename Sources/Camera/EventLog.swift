import Foundation

/// Короткий журнал для экрана диагностики: консоли Xcode у нас нет.
enum EventLog {
    private static let lock = NSLock()
    private static var lines: [String] = []

    static func add(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        lock.lock()
        lines.append("\(time)  \(text)")
        if lines.count > 60 { lines.removeFirst() }
        lock.unlock()
    }

    static func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}
