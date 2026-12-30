import AetherEngineFeatures
import Foundation

/**
 * AetherEngine's own log lines, for a problem report: why a video didn't load, its sound is silent or its subtitles don't
 * show is often only in them. Sorted as the Apple TV app's (`EngineLines`), each kind with its own last lines, as one
 * would push out the others, and apart from the app's log, as they'd push out the rest of it. They're on disk too, in the
 * order they came, for the crash report the next launch makes (`Crashes`).
 */
enum VideoEngineLog {
    private struct Lines {
        let title: String
        let limit: Int
        var lines: [String] = []

        mutating func keep(_ line: String) {
            lines.append(line)
            if lines.count > limit { lines.removeFirst(lines.count - limit) }
        }
    }

    private static let lock = NSLock()
    private static var loading = Lines(title: "Video engine's audio and loading log", limit: 40)
    private static var upscaling = Lines(title: "Upscaling log", limit: 40)
    private static var subtitles = Lines(title: "Video engine's subtitle log", limit: 30)
    private static var producerSlowAt: Date?

    /// The last run's file, in `AppLog.folder`.
    static let lastRun = "engine.last.log"
    private static var file: FileHandle?
    private static var size = 0
    private static let sizeLimit = 256 * 1024
    /// What the file starts again with once it's full.
    private static var newest: [String] = []
    private static let keptNewest = 200

    /// Once a launch, before the engine is made and before `Crashes` reads the last run's file, which this moves aside.
    /// The engine calls the handler from its own threads.
    static func start() {
        let files = FileManager.default
        let now = AppLog.folder.appendingPathComponent("engine.log"), last = AppLog.folder.appendingPathComponent(lastRun)
        try? files.removeItem(at: last)
        try? files.moveItem(at: now, to: last)
        files.createFile(atPath: now.path, contents: nil)
        file = try? FileHandle(forWritingTo: now)
        EngineLog.handler = { line in
            let about = EngineLines.about(line)
            guard about.audioOrLoading || about.upscaling || about.slowProducer || about.subtitle != nil else { return }
            lock.lock()
            defer { lock.unlock() }
            if about.slowProducer { producerSlowAt = Date() }
            let kept = stamped(line)
            if about.upscaling { upscaling.keep(kept) }
            if let subtitle = about.subtitle { subtitles.keep(stamped(subtitle)) }
            if about.audioOrLoading { loading.keep(kept) }
            write(kept)
        }
    }

    /// With the time, on one line, and its addresses cut before its length, as a cut could leave part of one.
    private static func stamped(_ line: String) -> String {
        let told = LogExport.redacted(line).prefix(500).split(whereSeparator: \.isNewline).joined(separator: " | ")
        return "\(AppLog.now) \(told)"
    }

    /// At once, as a line held back would go with the app.
    private static func write(_ line: String) {
        newest.append(line)
        if newest.count > keptNewest { newest.removeFirst(newest.count - keptNewest) }
        guard let file else { return }
        var data = Data((line + "\n").utf8)
        if size + data.count > sizeLimit {
            try? file.truncate(atOffset: 0)
            size = 0
            data = Data((newest.joined(separator: "\n") + "\n").utf8)
        }
        try? file.write(contentsOf: data)
        size += data.count
    }

    /// The engine has said since `date` that it makes the video's segments slower than it plays (AE#850).
    static func producerSlow(since date: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return producerSlowAt.map { $0 >= date } ?? false
    }

    /// Each kind under its title, newest last. The first always, so a report tells an empty log from a missing one.
    static var report: String {
        lock.lock()
        defer { lock.unlock() }
        return [loading, upscaling, subtitles].enumerated()
            .filter { $0.offset == 0 || !$0.element.lines.isEmpty }
            .map { ([$0.element.title + ":"] + ($0.element.lines.isEmpty ? ["none"] : $0.element.lines)).joined(separator: "\n") }
            .joined(separator: "\n\n")
    }
}
