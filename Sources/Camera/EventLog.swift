import Foundation

/// Журнал на диске: консоли Xcode у нас нет, а после сбоя надо знать, что случилось.
enum EventLog {
    private static let lock = NSLock()
    private static let folder = URL.applicationSupportDirectory
    private static let current = folder.appendingPathComponent("log.txt")
    private static let previous = folder.appendingPathComponent("log-previous.txt")

    /// Вызывается один раз при запуске: журнал прошлого запуска откладывается отдельно.
    static func startNew() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(currentText().utf8).write(to: previous)
        try? Data().write(to: current)
    }

    static func add(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        lock.lock()
        defer { lock.unlock() }
        guard let handle = try? FileHandle(forWritingTo: current) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data("\(time)  \(text)\n".utf8))
    }

    static func currentText() -> String { text(of: current) }
    static func previousText() -> String { text(of: previous) }

    private static func text(of url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

/// Замечает, что прошлый запуск оборвался во время работы с камерой.
/// Тогда приложение стартует в простом режиме, а не падает по кругу.
enum CrashGuard {
    private static let marker = URL.applicationSupportDirectory.appendingPathComponent("camera-busy.txt")

    /// Возвращает true, если в прошлый раз случился сбой.
    static func install() -> Bool {
        EventLog.startNew()
        let hasCrashed = (try? String(contentsOf: marker, encoding: .utf8)) == "busy"
        leave()
        NSSetUncaughtExceptionHandler { exception in
            CrashGuard.enter()
            EventLog.add("СБОЙ \(exception.name.rawValue): \(exception.reason ?? "без описания")")
        }
        return hasCrashed
    }

    static func enter() { try? Data("busy".utf8).write(to: marker) }
    static func leave() { try? Data("idle".utf8).write(to: marker) }
}
