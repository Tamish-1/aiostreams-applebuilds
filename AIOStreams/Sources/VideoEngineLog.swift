import AetherEngineFeatures
import Foundation

/**
 * AetherEngine's own log lines, for a problem report: why a video didn't load, its sound is silent or its subtitles don't
 * show is often only in them. Sorted as the Apple TV app's (`EngineLines`), each kind with its own last lines, as one
 * would push out the others, and apart from the app's log, as they'd push out the rest of it.
 */
enum VideoEngineLog {
    private struct Lines {
        let title: String
        let limit: Int
        var lines: [String] = []

        mutating func keep(_ line: String) {
            // The address goes from the whole line, as a cut could leave part of one.
            lines.append("\(AppLog.now) \(LogExport.redacted(line).prefix(500))")
            if lines.count > limit { lines.removeFirst(lines.count - limit) }
        }
    }

    private static let lock = NSLock()
    private static var loading = Lines(title: "Video engine's audio and loading log", limit: 40)
    private static var upscaling = Lines(title: "Upscaling log", limit: 40)
    private static var subtitles = Lines(title: "Video engine's subtitle log", limit: 30)
    private static var producerSlowAt: Date?

    /// Once a launch, before the engine is made. It calls this from its own threads.
    static func start() {
        EngineLog.handler = { line in
            let about = EngineLines.about(line)
            guard about.audioOrLoading || about.upscaling || about.slowProducer || about.subtitle != nil else { return }
            lock.lock()
            defer { lock.unlock() }
            if about.slowProducer { producerSlowAt = Date() }
            if about.upscaling { upscaling.keep(line) }
            if let subtitle = about.subtitle { subtitles.keep(subtitle) }
            if about.audioOrLoading { loading.keep(line) }
        }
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
