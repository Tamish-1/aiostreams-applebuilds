import Foundation
import Renderer
import UIKit

/**
 * The last run's crash, which the page offers to save or copy at its next start (`crash-report`), as upstream's Apple app
 * and the other apps keep one: the renderer's own report of a fatal signal or panic, an exception or a Swift
 * trap, or the app ending while it was in front, as when the system ends it for its memory, which leaves no other trace.
 */
@MainActor
enum Crashes {
    private static let logLines = 80
    private static let frames = 12
    /// A crash's own line, at its start only: another run's line may tell of one.
    private static let crashed = #"^(\[app\] |\S+ W app: )(?=crashed: )"#

    private static var kept: URL { AppLog.folder.appendingPathComponent("crash.json") }
    /// Present while the app is in front, with which copy of it (`installed`), so the next launch knows it ended there.
    private static var inUse: URL { AppLog.folder.appendingPathComponent("in-use") }
    /// This copy of the app: installed again, as an update or a sideloading tool's refresh does, it's in a new folder.
    private static var installed: String { AppInfo.version + "\n" + Bundle.main.bundlePath }

    /// At launch, before the page starts, which moves the renderer's log on to the next run.
    static func start() {
        // Moves the last run's app log aside first.
        AppLog.info("app", "looking for the last run's crash")
        NSSetUncaughtExceptionHandler { exception in
            let frames = exception.callStackSymbols.prefix(12).joined(separator: "\n")
            AppLog.warn("app", "crashed: \(exception.name.rawValue): \(exception.reason ?? "")\n\(frames)")
        }
        AppLog.watchTraps()
        let renderer = RendererView.log(toFolder: AppLog.folder.path)
        let marker = try? String(contentsOf: inUse, encoding: .utf8)
        // When the last run was last known to run, before the marker goes.
        let ended = [inUse, AppLog.folder.appendingPathComponent("app.last.log"),
                     AppLog.folder.appendingPathComponent(VideoEngineLog.lastRun),
                     AppLog.folder.appendingPathComponent("renderer.last.log")].compactMap { modified($0) }.max()
        try? FileManager.default.removeItem(at: inUse)
        watchFront()
        let app = AppLog.tail("app.last.log", lines: logLines)
        let own = ownCrash(in: app)
        // Another copy in the marker: the app was in front as it was installed again, which ends it too.
        guard renderer != nil || own != nil || marker == installed else { return }
        let ran = marker?.components(separatedBy: "\n").first.flatMap { $0.isEmpty ? nil : $0 } ?? AppInfo.version
        let cause = own ?? renderer?["cause"] as? String ?? "The app stopped while it was in use."
        let summary = "AIOStreams iOS \(ran) on \(AppInfo.deviceModel), iOS \(UIDevice.current.systemVersion)\n\(cause)"
        let rendererLog = renderer?["log"] as? String ?? AppLog.tail("renderer.last.log", lines: logLines)
        let engineLog = AppLog.tail(VideoEngineLog.lastRun, lines: logLines)
        var details: [String] = [summary, "App log:\n\(app)"]
        // None where nothing was played.
        if !engineLog.isEmpty { details.append("Video engine log:\n\(engineLog)") }
        details.append("Renderer log:\n\(rendererLog)")
        let at = (renderer?["at"] as? NSNumber)?.doubleValue ?? ended ?? (Date().timeIntervalSince1970 * 1000).rounded()
        let report: [String: Any] = [
            "at": at,
            "summary": summary,
            "details": details.joined(separator: "\n\n"),
        ]
        if let json = JSON.encode(report) { try? json.write(to: kept, atomically: true, encoding: .utf8) }
        AppLog.warn("app", "the last run crashed: \(cause.split(separator: "\n").first ?? "")")
    }

    /// The page's question at its start: the report, or none.
    static func answer() -> [String: Any] {
        // The screenshots' runs are each stopped in front (`DemoMode`), and the report would lie over the next one's page.
        let demo = UserDefaults.standard.string(forKey: "demoServer") != nil
        var answer: [String: Any] = demo ? [:] : read() ?? [:]
        answer["type"] = "crash-report"
        return answer
    }

    /// The page showed it: it isn't offered again.
    static func seen(at: Double) {
        guard let report = read(), JSON.number(report["at"]) == at else { return }
        try? FileManager.default.removeItem(at: kept)
    }

    /// The renderer's log, for a problem report.
    static var rendererLog: String { AppLog.tail("renderer.log", lines: logLines) }

    private static func read() -> [String: Any]? {
        guard let data = try? Data(contentsOf: kept) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func watchFront() {
        let center = NotificationCenter.default
        let front = { try? installed.write(to: inUse, atomically: true, encoding: .utf8) }
        let away = { try? FileManager.default.removeItem(at: inUse) }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in front() }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in away() }
        center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in away() }
    }

    /// An exception or a Swift trap the last run logged as it ended, with the frames under it.
    private static func ownCrash(in log: String) -> String? {
        let lines = log.components(separatedBy: "\n")
        guard let at = lines.lastIndex(where: { $0.range(of: crashed, options: .regularExpression) != nil }) else { return nil }
        let line = lines[at].replacingOccurrences(of: crashed, with: "", options: .regularExpression)
        let under = lines[(at + 1)...].prefix { $0.range(of: #"^\d{4}-\d\d-\d\d"#, options: .regularExpression) == nil }
        return ([line] + under.prefix(frames)).joined(separator: "\n")
    }

    /// In milliseconds since 1970, or nil without the file.
    private static func modified(_ file: URL) -> Double? {
        guard let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        else { return nil }
        return (date.timeIntervalSince1970 * 1000).rounded()
    }
}
