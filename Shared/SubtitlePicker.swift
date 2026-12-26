#if canImport(AetherHost)
import AetherHost
#else
import AetherEngineFeatures
#endif
import Foundation

/**
 * Picks of the file's own subtitles, as they're made in the player.
 *
 * Picks close together settle into one, the last: each sends the engine's subtitle reader back to the playhead,
 * and a source that meters its requests refuses them after many in a row, which the engine then waits out for up
 * to a minute with nothing on screen.
 *
 * A pick sometimes showed nothing until the track was switched away and back. The engine decodes a picked track
 * from the packets it has kept of every subtitle stream, around the playhead; mpv, in the desktop app, reads the
 * stream again from the playhead on every pick instead (its "refresh" seek, the buffering seen there). With the
 * file's index the app knows when the track's lines are, and watches the pick until one of them is on screen: a
 * switch that showed nothing for a minute had lines due all along, so a look at the moment of the pick alone could
 * miss it. Where one is due and the engine has none there, its reader is started again at the playhead, once, as
 * each can open a connection to the source. Without an index, only a pick that has decoded no line at all after
 * `wait` is read again. A seek to where the video is did nothing for the subtitles.
 */
@MainActor
final class SubtitlePicker {
    typealias Line = (start: Double, end: Double)

    private let engine: AetherEngine
    /// The track's lines from the file's index, in milliseconds; nil without one.
    private let lines: (Int) async -> [Line]?
    /// Whether there is a video, not one that has ended.
    private let isOpen: () -> Bool
    /// Whether what plays is a catch-up's archive, whose panel may allow no second connection: its picks aren't
    /// checked.
    private let isCatchUp: () -> Bool
    /// Each pick's outcome, for the app's log.
    private let note: (String) -> Void
    /// The reader is being started again, so the clear in between isn't the page's to hear of.
    private(set) var reselecting = false

    private var pending: Task<Void, Never>?
    private var check: Task<Void, Never>?
    private var lastPick: TimeInterval = -.infinity

    init(engine: AetherEngine, lines: @escaping (Int) async -> [Line]?, isOpen: @escaping () -> Bool,
         isCatchUp: @escaping () -> Bool, note: @escaping (String) -> Void) {
        self.engine = engine
        self.lines = lines
        self.isOpen = isOpen
        self.isCatchUp = isCatchUp
        self.note = note
    }

    /// Drops a pick still settling and a check under way, as the video they were for goes (the next numbers its
    /// tracks afresh), or for none picked.
    func cancel() {
        pending?.cancel()
        pending = nil
        check?.cancel()
        check = nil
    }

    func pick(_ index: Int) {
        cancel()
        let now = ProcessInfo.processInfo.systemUptime
        let quiet = now - lastPick >= Self.settle
        lastPick = now
        guard !quiet else {
            engine.selectSubtitleTrack(index: index)
            return watch(index)
        }
        pending = Task { [weak self] in
            await Self.pause(Self.settle)
            guard let self, !Task.isCancelled, self.isOpen() else { return }
            self.pending = nil
            self.lastPick = ProcessInfo.processInfo.systemUptime
            if self.engine.activeSubtitleTrackIndex != index { self.engine.selectSubtitleTrack(index: index) }
            self.watch(index)
        }
    }

    /// The pick starts over: cleared first, which lets go of the reader the engine had for it.
    private func startAgain(_ index: Int) {
        guard engine.activeSubtitleTrackIndex != nil else { return engine.selectSubtitleTrack(index: index) }
        reselecting = true
        engine.clearSubtitle()
        engine.selectSubtitleTrack(index: index)
        reselecting = false
    }

    private func watch(_ index: Int) {
        // AVPlayer draws the subtitles of a stream it plays itself; the engine has none to look for.
        guard index < AetherEngine.externalSubtitleTrackIDBase, !engine.isLive, isOpen(), !isCatchUp(),
              engine.hasFirstFrameReadyForDisplay, engine.videoRoute != .remoteBypass,
              let track = engine.subtitleTracks.first(where: { $0.id == index }) else { return }
        let name = "track \(index) (\(track.codec), \(track.language ?? "no language"))"
        check = Task { [weak self] in
            await Self.pause(Self.look)
            guard let self, self.stillPicked(index) else { return }
            // Read once per file, a second or so the first time; the page's sync may have read it already.
            let indexed = await self.lines(index)
            guard self.stillPicked(index) else { return }
            if let indexed { return await self.follow(index, name: name, lines: indexed) }
            guard !self.engine.isSeeking else { return }
            await Self.pause(Self.wait - Self.look)
            guard self.stillPicked(index), !self.engine.isSeeking else { return }
            let decoded = self.engine.subtitleCues.count
            guard decoded == 0 else { return self.note("\(name) picked: \(decoded) lines decoded around the playhead") }
            self.note(String(format: "%@ picked: no line decoded in %.0f s and no index; starting its reader again at the playhead",
                             name, Self.wait))
            self.startAgain(index)
            await Self.pause(Self.restartWait)
            guard self.stillPicked(index) else { return }
            self.note("\(name) after starting its reader again: \(self.engine.subtitleCues.count) lines decoded, "
                + (self.isShown(at: self.engine.sourceTime) ? "one on screen" : "none on screen"))
        }
    }

    /// Looks at the pick as it plays until one of its lines is on screen, or `longest` has passed.
    private func follow(_ index: Int, name: String, lines: [Line]) async {
        let began = ProcessInfo.processInfo.systemUptime
        var passed: TimeInterval { ProcessInfo.processInfo.systemUptime - began }
        var missed = 0, restarted = false
        note("\(name) picked; watching for its lines against the file's index")
        while stillPicked(index), passed < Self.longest {
            if !engine.isSeeking, engine.state == .playing {
                let now = engine.sourceTime
                // One under way long enough for its decode to have landed, and not about to end.
                if let due = lines.first(where: { $0.start / 1000 <= now - Self.due && $0.end / 1000 > now + 0.2 }) {
                    if isShown(at: now) {
                        return note(String(format: "%@ on screen at %.1f s, the file's line from %.1f s%@", name, now, due.start / 1000,
                                           restarted ? ", after starting its reader again" : ""))
                    }
                    missed += 1
                    // The plain pick's move to the playhead gets its own time first.
                    if missed >= 2, passed >= Self.restartAfter {
                        let decoded = engine.subtitleCues.count
                        guard !restarted else {
                            return note(String(format: "%@ still not on screen at %.1f s after starting its reader again; %d lines decoded",
                                               name, now, decoded))
                        }
                        restarted = true
                        missed = 0
                        note(String(format: "%@: the file's line from %.1f s to %.1f s isn't decoded at %.1f s (%d lines are); starting its reader again at the playhead",
                                    name, due.start / 1000, due.end / 1000, now, decoded))
                        startAgain(index)
                        await Self.pause(Self.restartWait)
                        continue
                    }
                } else {
                    missed = 0
                }
            }
            await Self.pause(Self.step)
        }
        guard stillPicked(index) else { return }
        note(String(format: "%@: no line of the file's was due in %.0f s of watching", name, Self.longest))
    }

    private func isShown(at time: Double) -> Bool {
        engine.subtitleCues.contains { $0.startTime <= time && $0.endTime > time }
    }

    private func stillPicked(_ index: Int) -> Bool {
        !Task.isCancelled && isOpen() && engine.activeSubtitleTrackIndex == index
    }

    private static func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Picks closer together than this are one run, of which only the last is made.
    private static let settle: TimeInterval = 0.8
    /// How long after a pick its lines are first looked for.
    private static let look: TimeInterval = 0.75
    /// How far into a line it counts as due.
    private static let due: TimeInterval = 0.75
    /// Without an index, how long a pick has to decode any line.
    private static let wait: TimeInterval = 2
    private static let step: TimeInterval = 0.5
    private static let longest: TimeInterval = 120
    private static let restartAfter: TimeInterval = 6
    /// How long a reader started again gets to open the file, find the playhead and read (the engine's own budgets:
    /// 8 s each for its index read and its seek).
    private static let restartWait: TimeInterval = 8
}
