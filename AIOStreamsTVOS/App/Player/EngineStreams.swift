import AIOEngine
import Foundation
import UIKit

/**
 * The torrent and usenet engine (native/engine, `EngineHost`) as the page uses it: its stream messages go in
 * with `send` (MainViewController's `receive`), and the host's answers go to `toPage`. The bridge offers
 * the page torrents and usenet (`BridgeScript`), so it asks the server for those versions and plays them
 * from the loopback address the host gives.
 *
 * tvOS takes a suspended app's sockets away, and the host's loopback listener with them, whose accept
 * loop then fails for good: the player's address stops answering. So the host stops once the app has been off
 * the screen for `grace` (`leftScreen`), unless the picture-in-picture window keeps the app playing. Back sooner,
 * nothing has changed. Back later, a host starts and opens the page's streams again (`cameBack`). They come back at
 * other addresses, which only the player is told of (`moved`): the page keeps the ones it was given, and `current`
 * says where they are now. As upstream's Apple app has it (its `EngineChannel`), and the iPhone app (`EngineHost`).
 */
@MainActor
final class EngineStreams {
    static let shared = EngineStreams()

    /// Where the host's messages go, as JSON.
    var toPage: ((String) -> Void)?
    /// Hears the page's address of a stream that was opened again, or couldn't be.
    var moved: (_ address: String) -> Void = { _ in }

    /// A stream the page has open.
    private struct Stream {
        /// The page's messages for it, as JSON, sent again to the next host.
        let request: String
        var choice: String?
        var stats: String?
        /// What the page knows it by, once it was ready.
        var address: String?
        /// Where it is now; nil until it's ready, and while it's opened again.
        var current: String?
        /// It couldn't be opened again.
        var isGone = false
    }
    private var streams: [String: Stream] = [:]

    /// `EngineHost.setUp` has been called; the host itself starts with the first message that needs it.
    private var isSetUp = false
    /// Off the screen, with no picture-in-picture window: the host is about to stop, or has (`stopped`).
    private var ending: (timer: Timer, task: UIBackgroundTaskIdentifier)?
    /// Stopped and not back on the screen: a message that would start a host isn't sent, as it would
    /// die with the app's suspension.
    private var stopped = false
    /// A host runs, or is about to on `queue`.
    private var running = false
    /// The page's last settings, to tell a change by, whatever the order of their fields.
    private var settings: String?
    /// The host runs with settings from before the page's last.
    private var outdated = false
    /// Stops under way on `queue`: what comes meanwhile is from the host that's stopping.
    private var stopping = 0
    /// When the host last ended by itself, as a crash in it does.
    private var endedAt: Date?

    /// Kept through a short look at the Home screen or another app.
    private static let grace: TimeInterval = 15

    /**
     * Sends go to the host in order on a queue of their own: one can start a host, which waits up to
     * 5 s for the last to let go of its folders (a teardown tvOS may have frozen mid-way), and the main
     * thread doesn't wait with it. Stopping takes its turn on the same queue (`stopHost`), also without
     * the main thread waiting, so nothing sent before it starts a host after it.
     */
    private let queue = DispatchQueue(label: "io.github.aiostreams.tvos.engine")

    /// A page message for the host, which starts with the first that needs it (`EngineHost.send`).
    func send(_ json: String, type: String, id: String?) {
        setUp()
        // Kept for every host: a stream opened with none running opens as the app is back.
        switch type {
        case "engine-settings":
            // It takes no other settings, a VPN's among them, while it has a file open: with a stream of the
            // page's open, it starts again once that has closed. As the iPhone app (its `EngineHost`).
            let next = JSON.parse(json).flatMap(JSON.key)
            if settings != nil, next != settings { outdated = running && !streams.isEmpty }
            settings = next
        case "stream-open": if let id { streams[id] = Stream(request: json) }
        case "stream-choose": if let id { streams[id]?.choice = json }
        case "stream-stats": if let id { streams[id]?.stats = json }
        case "stream-close": if let id { streams[id] = nil } else { streams = [:] }
        default: break
        }
        // Neither starts a host: settings are kept for the next, and a close with none running is done.
        if stopped, type != "engine-settings", type != "stream-close" {
            EngineLogBook.noteStreams("\(type) not sent while the app is away")
            return
        }
        if outdated, streams.isEmpty {
            // The next message that needs a host starts one, with the settings the page has now.
            EngineLogBook.noteStreams("stopping for the page's new settings")
            return stopHost()
        }
        // The type alone: a stream-open carries the usenet servers' passwords and the NZB's address.
        EngineLogBook.noteStreams("page sent \(type)")
        if type == "engine-settings" {
            let folder = Self.folder
            queue.async { EngineHost.send(Self.withRoomFor(json, in: folder)) }
        } else {
            if type != "stream-close" { running = true }
            push(json)
        }
    }

    private func push(_ json: String) {
        queue.async { EngineHost.send(json) }
    }

    /// A stream the page has open, asked of the next host.
    private func open(_ id: String) {
        guard let request = streams[id]?.request else { return }
        running = true
        queue.async {
            guard !EngineHost.send(request) else { return }
            // No host could start; why is in its log lines.
            DispatchQueue.main.async { MainActor.assumeIsolated { EngineStreams.shared.giveUp(on: id) } }
        }
    }

    /// The stream isn't coming back: loading its old address then says so to the page.
    private func giveUp(on id: String) {
        guard let stream = streams[id], let address = stream.address, stream.current == nil, !stream.isGone, !stopped
        else { return }
        streams[id]?.isGone = true
        moved(address)
    }

    /**
     * The page's Keep on disk (patches/web/0157), capped at a quarter of what this Apple TV has free, what
     * the cache already holds counted as free, as the engine keeps to the size it's given whatever the
     * space. The player buffers within a quarter of the free space too, so the two leave half of it.
     * Asked again each time the page sends its settings, as each page load does; a smaller size than the
     * cache holds trims it, oldest first, as the next host starts.
     */
    nonisolated private static func withRoomFor(_ json: String, in folder: URL) -> String {
        guard let data = json.data(using: .utf8),
              var message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let asked = (message["cache"] as? NSNumber)?.int64Value, asked > 0
        else { return json }
        let held = cacheFolders(in: folder).reduce(Int64(0)) { $0 + bytes(in: $1) }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: folder.path)[.systemFreeSize]
            as? NSNumber)?.int64Value ?? 0
        let room = (free + held) / 4
        let kept = min(asked, room)
        EngineLogBook.noteStreams(
            "disk cache: \(asked >> 20) MiB asked, \(kept >> 20) MiB kept (\(held >> 20) MiB held, \(free >> 20) MiB free)"
        )
        guard kept != asked else { return json }
        message["cache"] = kept
        guard let capped = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: capped, encoding: .utf8)
        else { return json }
        return text
    }

    /// The host's state folder, in Caches.
    nonisolated private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("engine", isDirectory: true)
    }

    /// The engine's disk caches in its folder: torrents' pieces and usenet's articles (native/engine/vendor's host).
    nonisolated private static func cacheFolders(in folder: URL) -> [URL] {
        [folder.appendingPathComponent("cache", isDirectory: true),
         folder.appendingPathComponent("usenet-cache", isDirectory: true)]
    }

    nonisolated private static func bytes(in folder: URL) -> Int64 {
        guard let walk = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walk {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /**
     * The app's data reset: the host stops and what it kept on disk goes, after whatever was sent before,
     * so the page that loads next starts with an empty cache. Its state, NZBs and torrents' details, stays.
     */
    func reset() {
        guard isSetUp else {
            DispatchQueue.global(qos: .userInitiated).async {
                for dir in Self.cacheFolders(in: Self.folder) { try? FileManager.default.removeItem(at: dir) }
            }
            return
        }
        streams = [:]
        let folder = Self.folder
        stopHost {
            for dir in Self.cacheFolders(in: folder) { try? FileManager.default.removeItem(at: dir) }
        }
    }

    /// The host keeps its state, NZBs and disk cache in Caches, which tvOS may empty when short of space.
    private func setUp() {
        if isSetUp { return }
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        EngineHost.log { line in EngineLogBook.noteStreams(line) }
        // Which size this Apple TV got and the memory it was picked by, for the report.
        let memory = ProcessInfo.processInfo.physicalMemory
        EngineLogBook.noteStreams("engine profile \(Self.profile.rawValue) (\(memory >> 20) MiB of memory)")
        // The main queue keeps the host's order, a stream-ready before its stream-stats; a Task each needn't.
        EngineHost.setUp(directory: folder, profile: Self.profile) { json in
            DispatchQueue.main.async { MainActor.assumeIsolated { EngineStreams.shared.received(json) } }
        }
        isSetUp = true
    }

    private func received(_ json: String) {
        // From a host that's stopping: its addresses are gone.
        guard stopping == 0 else { return }
        let message = JSON.parse(json) ?? [:]
        let type = message.text("type") ?? ""
        // The app's to know, not the page's.
        if type == "engine-ended" { return endedItself() }
        // Stats come every second or so and would push out the rest; a failure's reason is in its own message.
        if type != "stream-stats" { EngineLogBook.noteStreams("from the engine: \(json)") }
        guard let id = message.text("id"), let stream = streams[id] else { toPage?(json); return }
        // Of one the page has already, news of its opening again is the app's alone.
        let again = stream.address != nil && stream.current == nil && !stream.isGone
        switch type {
        case "stream-ready":
            guard let url = message.text("url") else { break }
            streams[id]?.current = url
            streams[id]?.isGone = false
            guard let address = stream.address else {
                streams[id]?.address = url
                break
            }
            EngineLogBook.noteStreams("stream \(id) is open again")
            if let stats = stream.stats { push(stats) }
            moved(address)
            return
        case "stream-files":
            // The page's pick from the release, made the first time.
            if let choice = stream.choice { push(choice); return }
        case "stream-failed", "stream-problem":
            guard again else { break }
            EngineLogBook.noteStreams("stream \(id) couldn't be opened again")
            giveUp(on: id)
            return
        default:
            break
        }
        toPage?(json)
    }

    /**
     * A crash in the engine ends its host and every stream with it, but not the app. The next starts at once with the
     * streams the page has open, as after a stop. If it ends again within ten minutes, a stream is likely what does
     * it, and they're given up on.
     */
    private func endedItself() {
        let again = endedAt.map { Date().timeIntervalSince($0) < 600 } ?? false
        endedAt = Date()
        running = false
        outdated = false
        EngineLogBook.noteStreams("the engine ended by itself\(again ? " again" : ""), \(streams.count) streams open")
        for id in streams.keys { streams[id]?.current = nil }
        for id in streams.keys.sorted() {
            if !again {
                open(id)
            } else if streams[id]?.address != nil {
                giveUp(on: id)
            } else {
                streams[id] = nil
                if let json = JSON.string(["type": "stream-failed", "id": id, "reason": "The stream engine stopped"]) { toPage?(json) }
            }
        }
    }

    /// Stops the host after whatever was sent before, without the main thread waiting on it: a send ahead may be a
    /// host starting, waiting out the last one's teardown. `then` runs on the queue, `done` on the main thread.
    private func stopHost(then: @escaping @Sendable () -> Void = {}, done: @escaping @MainActor () -> Void = {}) {
        stopping += 1
        running = false
        outdated = false
        queue.async {
            if EngineHost.stop() { EngineLogBook.noteStreams("the engine stopped") }
            then()
            // After the last of its messages, and before the next host's.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    EngineStreams.shared.stopping -= 1
                    done()
                }
            }
        }
    }

    /// The app left the screen. The picture-in-picture window keeps it running and playing, so the
    /// host goes on there; otherwise it stops after `grace`, or as tvOS wants the app suspended, which is also as long as
    /// it waits for a stream still starting.
    func leftScreen(playingInWindow: Bool) {
        guard isSetUp, !playingInWindow, ending == nil, !stopped else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "stream-engine") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.grace, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // One the page still waits for, as a video just started: for as long as tvOS lets it, since the page
                // counts the time away in how long it waits.
                if self.streams.values.contains(where: { $0.address == nil }) { return }
                self.end()
            }
        }
        ending = (timer, task)
    }

    private func end() {
        guard let ending else { return }
        self.ending = nil
        ending.timer.invalidate()
        stopped = true
        for id in streams.keys { streams[id]?.current = nil }
        EngineLogBook.noteStreams("stopping with the app away, \(streams.count) streams open")
        stopHost(done: { UIApplication.shared.endBackgroundTask(ending.task) })
    }

    /// Back on the screen: a host that kept running goes on, and after one that stopped, the streams open again.
    func cameBack() {
        if let ending {
            self.ending = nil
            ending.timer.invalidate()
            UIApplication.shared.endBackgroundTask(ending.task)
        }
        guard stopped else { return }
        stopped = false
        for id in streams.keys.sorted() { open(id) }
    }

    /// Whether `url` is the page's address of a stream this engine serves.
    func serves(_ url: String) -> Bool {
        streams.values.contains { $0.address == url }
    }

    /// Where the stream the page knows by `url` is now; any other address as it is.
    func current(_ url: String) -> String {
        streams.values.first { $0.address == url }?.current ?? url
    }

    /// Whether the stream the page knows by `url` has stopped and isn't open again yet.
    func isMoving(_ url: String) -> Bool {
        streams.values.contains { $0.address == url && $0.current == nil && !$0.isGone }
    }

    /**
     * The engine's size for this Apple TV, by its memory. Not the TV profile, which is sized for Android
     * TV's sticks: its 48 MB of piece memory let the engine fetch only about 29 MB ahead of the player,
     * 3 s of a remux and a piece or two at once, with 20 peers once steady, so a torrent fell behind its
     * bitrate and buffered. With 4 GB (the Apple TV 4K from 2022), the engine's largest: 512 MB of
     * pieces, about 30 s of a remux ahead, with 120 then 50 peers. With less (the earlier 4K's 3 GB, the
     * Apple TV HD's 2 GB), the desktop app's: 128 MB, with 100 then 40 peers. Usenet's article memory is
     * 256 MB with either. The disk cache and upload stay as the page sends them, which replace the
     * profile's own as each host starts (`engine-settings`): on this Apple TV, its Keep
     * on disk within the free space (`withRoomFor`).
     */
    private static var profile: EngineHost.Profile {
        ProcessInfo.processInfo.physicalMemory >= largestFrom ? .server : .desktop
    }

    /// Past the 3 GB models, below what a 4 GB one reports.
    private static let largestFrom: UInt64 = 3_500 << 20
}
