import Foundation
import Renderer
import UIKit

/**
 * This run's log on disk, `app.log`, and the last run's beside it, `app.last.log`, which a crash report reads:
 * the logs the app menu shows are in memory and go with the app. It has the lines `EngineLogBook` keeps for the menu,
 * the page's errors and the app's memory each minute. It stays small: past `limit`, only its newest lines are kept.
 */
enum RunLog {
    static let folder = AppFolders.caches.appendingPathComponent("run-log", isDirectory: true)
    private static let limit = 256 * 1024
    private static let keptLines = 200

    private static let lock = NSLock()
    private static var file: FileHandle?
    private static var size = 0
    private static var newest: [String] = []

    /// Moves the last run's log aside and opens this run's. Once a launch, before anything is written.
    static func start() {
        lock.lock()
        defer { lock.unlock() }
        guard file == nil else { return }
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = folder.appendingPathComponent("app.log"), last = folder.appendingPathComponent("app.last.log")
        try? files.removeItem(at: last)
        try? files.moveItem(at: now, to: last)
        files.createFile(atPath: now.path, contents: nil)
        file = try? FileHandle(forWritingTo: now)
    }

    /// Called from any thread. Written at once, as a line held back would go with the app. `message` is kept to one line,
    /// and `under` goes below it as it is, without a time: a crash's frames.
    static func write(_ message: String, under: [String] = []) {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        let told = message.prefix(600).split(whereSeparator: \.isNewline).joined(separator: " | ")
        let line = (["\(clock.string(from: Date())) \(told)"] + under).joined(separator: "\n")
        newest.append(line)
        if newest.count > keptLines { newest.removeFirst(newest.count - keptLines) }
        var data = Data((line + "\n").utf8)
        if size + data.count > limit {
            try? file.truncate(atOffset: 0)
            size = 0
            data = Data((newest.joined(separator: "\n") + "\n").utf8)
        }
        try? file.write(contentsOf: data)
        size += data.count
    }

    /// Swift traps go to this run's log too (`SwiftTraps`).
    static func watchTraps() {
        lock.lock()
        defer { lock.unlock() }
        if let file { SwiftTraps.log(to: file.fileDescriptor) }
    }

    /// When the last run last wrote to its log, in milliseconds since 1970: within a minute of its end.
    static var lastEnded: Double {
        let path = folder.appendingPathComponent("app.last.log").path
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? Date()
        return (date.timeIntervalSince1970 * 1000).rounded()
    }

    /// The last run's last lines.
    static func last(_ count: Int) -> [String] {
        tail(folder.appendingPathComponent("app.last.log"), count)
    }

    static func tail(_ file: URL, _ count: Int) -> [String] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").suffix(count).map(String.init)
    }

    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return format
    }()
}

/**
 * The last run's crash, which the page offers to send once at its next start (`crash-report`), as the iPhone and iPad
 * app's does (its `Crashes`): the renderer's own report of a fatal signal or panic, an exception or a Swift trap, or the
 * app ending while it was in front, as when tvOS ends it for its memory, which leaves no other trace. Addresses are cut
 * and keys taken out before it's kept, as in the app menu's report, which goes on showing it once the page has.
 */
enum Crashes {
    private static let logLines = 80
    private static let memoryLines = 12
    /// A crash's own line, at its start only: another run's line may tell of one.
    private static let crashed = #"^(\d{4}-\d\d-\d\d \S+ )?\[app\] (?=crashed: )"#
    private static let timed = #"^\d{4}-\d\d-\d\d "#
    private static let frames = 12

    private static var kept: URL { RunLog.folder.appendingPathComponent("crash.json") }
    /// There while the app is in front, with which copy of it (`installed`), so the next launch knows it ended there.
    private static var inFront: URL { RunLog.folder.appendingPathComponent("in-front") }
    private static var build: String {
        "\(Identity.version) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"))"
    }
    /// This copy of the app: installed again, as an update or a sideloading tool's refresh does, it's in a new folder.
    private static var installed: String { build + "\n" + Bundle.main.bundlePath }

    /// At launch, before the page starts: the renderer moves its log on to the next run then.
    @MainActor
    static func start() {
        RunLog.start()
        RunLog.write("[app] AIOStreams for Apple TV \(build) started")
        NSSetUncaughtExceptionHandler { exception in
            RunLog.write("[app] crashed: \(exception.name.rawValue): \(exception.reason ?? "")",
                         under: Array(exception.callStackSymbols.prefix(12)))
        }
        RunLog.watchTraps()
        try? FileManager.default.createDirectory(at: RendererLog.folder, withIntermediateDirectories: true)
        let renderer = RendererView.log(toFolder: RendererLog.folder.path)
        let marker = try? String(contentsOf: inFront, encoding: .utf8)
        try? FileManager.default.removeItem(at: inFront)
        watchFront()

        let all = RunLog.last(.max)
        let log = Array(all.suffix(logLines))
        let own = ownCrash(in: log)
        // Another copy in the marker: the app was in front as it was installed again, which ends it too.
        guard renderer != nil || own != nil || marker == installed else { return }
        let ran = marker?.components(separatedBy: "\n").first ?? build
        let cause = own ?? renderer?["cause"] as? String ?? "The app stopped while it was in use."
        let summary = clean("AIOStreams for Apple TV \(ran) on \(model), tvOS \(UIDevice.current.systemVersion)\n\(cause)")
        let rendererLog = renderer?["log"] as? String
            ?? RunLog.tail(RendererLog.folder.appendingPathComponent("renderer.last.log"), logLines).joined(separator: "\n")
        // Apart, as a busy player's lines push them out of the last ones.
        let memory = all.filter { $0.contains(" [memory] ") }.suffix(memoryLines)
        var lines: [String] = ["", "", "Memory:"]
        lines += memory
        lines += ["", "App log:"]
        lines += log
        lines += ["", "Renderer log:", rendererLog]
        let details = summary + clean(lines.joined(separator: "\n"))
        save([
            "at": (renderer?["at"] as? NSNumber)?.doubleValue ?? RunLog.lastEnded,
            "summary": summary,
            "details": details,
        ])
        EngineLogBook.note("[app] the last run crashed: \(clean(cause).split(separator: "\n").first ?? "")")
    }

    /// An exception or a Swift trap the last run wrote as it ended, with the frames under it.
    private static func ownCrash(in log: [String]) -> String? {
        guard let at = log.lastIndex(where: { $0.range(of: crashed, options: .regularExpression) != nil }) else { return nil }
        let line = log[at].replacingOccurrences(of: crashed, with: "", options: .regularExpression)
        let under = log[(at + 1)...].prefix { $0.range(of: timed, options: .regularExpression) == nil }
        return ([line] + under.prefix(frames)).joined(separator: "\n")
    }

    /// The page's question at its start: the report, or none once it has been shown.
    static func answer() -> Message {
        guard var report = read(), report.flag("seen") != true else { return ["type": "crash-report"] }
        report["type"] = "crash-report"
        return report
    }

    /// The page showed it: it isn't offered again.
    static func seen(at: Double) {
        guard var report = read(), report.number("at") == at else { return }
        report["seen"] = true
        save(report)
    }

    /// The last crash, for the app menu's report.
    static var report: [String] {
        guard let report = read(), let at = report.number("at"), let details = report.text("details") else { return [] }
        let when = DateFormatter.localizedString(
            from: Date(timeIntervalSince1970: at / 1000), dateStyle: .medium, timeStyle: .medium)
        return ["", "Last crash, \(when):"] + details.components(separatedBy: "\n").map { "  " + $0 }
    }

    private static func read() -> Message? {
        guard let text = try? String(contentsOf: kept, encoding: .utf8) else { return nil }
        return JSON.parse(text)
    }

    private static func save(_ report: Message) {
        guard let json = JSON.string(report) else { return }
        try? json.write(to: kept, atomically: true, encoding: .utf8)
    }

    /// Addresses keep their host and file name, and keys and tokens go.
    private static func clean(_ text: String) -> String {
        EngineLogBook.withoutKeys(LogExport.redacted(text))
    }

    /// Gone as soon as the app isn't active, so one closed from tvOS's app switcher doesn't count as a crash.
    private static func watchFront() {
        let marker = inFront, text = installed
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            try? text.write(to: marker, atomically: true, encoding: .utf8)
        }
        for away in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIApplication.willTerminateNotification] {
            center.addObserver(forName: away, object: nil, queue: .main) { _ in
                try? FileManager.default.removeItem(at: marker)
            }
        }
    }

    /// The Apple TV's model, such as `AppleTV14,1`.
    private static var model: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
