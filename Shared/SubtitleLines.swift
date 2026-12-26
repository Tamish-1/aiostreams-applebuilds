#if canImport(AetherHost)
import AetherHost
#else
import AetherEngineFeatures
#endif
import Combine
import Foundation

/**
 * The page's `player-subtitle-lines`: when the lines of one of the file's own subtitles show, for its automatic
 * sync, which lines an added subtitle up against them. All at once from the file's index where it has one, as
 * AIOStreams' desktop and Android apps send them: the page's match then has the whole file and settles in a moment,
 * a subtitle timed for another frame rate included, whose drift a few minutes of lines hide. For a text track, and
 * for any without an index (a TS file, a source read straight through, an index that couldn't be read), also as the
 * engine decodes the track on its second subtitle channel, which leaves what's on screen alone.
 */
@MainActor
final class SubtitleLines {
    typealias Line = (start: Double, end: Double)

    private let engine: AetherEngine
    /// Every line of a track from the file's index, in milliseconds; nil without one.
    private let indexed: (Int) async -> [Line]?
    /// Whether what plays is a catch-up's archive, whose panel may allow one connection.
    private let isCatchUp: () -> Bool
    /// Where in the programme the engine's clock starts, for a catch-up's archive asked for from a later minute: the
    /// lines go to the page on the programme's time, as the index's and the page's added subtitles are.
    private let offset: () -> Double
    private let changed: () -> Void
    /// Each step in the app's log, so a sync that never settles shows where it stopped.
    private let note: (String) -> Void

    /// The track the page asked for, kept for a reopened load (`resume`) also when it isn't there yet.
    private var asked: Int?
    /// The track being read, whose reach the engine is told of (the players' `applySubtitleReach`).
    private(set) var track: Int? { didSet { if track != oldValue { changed() } } }
    private var send: (([[String: Double]]) -> Void)?
    private var indexSent = false
    private var sent = SentLines()
    private var reading: Task<Void, Never>?
    private var decoding: AnyCancellable?

    init(engine: AetherEngine, indexed: @escaping (Int) async -> [Line]?, isCatchUp: @escaping () -> Bool,
         offset: @escaping () -> Double, changed: @escaping () -> Void, note: @escaping (String) -> Void) {
        self.engine = engine
        self.indexed = indexed
        self.isCatchUp = isCatchUp
        self.offset = offset
        self.changed = changed
        self.note = note
    }

    func start(_ index: Int, send: @escaping ([[String: Double]]) -> Void) {
        stop()
        asked = index
        self.send = send
        begin()
    }

    func stop() {
        pause()
        asked = nil
        send = nil
        track = nil
        indexSent = false
        sent = SentLines()
    }

    /// The engine's second channel goes with a load, so a reopened one asks for it again (`resume`), keeping what
    /// was sent: only lines the page hasn't had go to it.
    func pause() {
        reading?.cancel()
        reading = nil
        guard decoding != nil else { return }
        decoding = nil
        engine.clearSecondarySubtitle()
    }

    func resume() {
        pause()
        sent.load += 1
        begin()
    }

    private func begin() {
        guard let index = asked else { return }
        guard let own = engine.subtitleTracks.first(where: { $0.id == index && !$0.isExternal }) else {
            track = nil
            return note("the page asked for track \(index)'s lines, which isn't one of the file's own")
        }
        let pictures = SubtitleCodec.isPicture(own.codec)
        // Text decodes from what the engine has read. Pictures also start its reading ahead for them, a second
        // connection, which a panel allowing one may refuse or use to break playback.
        guard !(pictures && isCatchUp()) else {
            asked = nil
            track = nil
            return note("no second read of a catch-up's picture subtitles, track \(index)")
        }
        track = index
        reading = Task { [weak self] in
            let lines = await self?.indexed(index)
            guard let self, !Task.isCancelled, self.track == index else { return }
            if let lines, !lines.isEmpty {
                if !self.indexSent {
                    self.indexSent = true
                    self.note(String(format: "%d lines of track %d from the file's index sent to the page, %.1f s to %.1f s",
                                     lines.count, index, (lines.first?.start ?? 0) / 1000, (lines.last?.end ?? 0) / 1000))
                    self.send?(lines.map { ["startMs": $0.start, "endMs": $0.end] })
                }
                // A picture's decoded end can still change after it shows, so its index is enough. A text track's
                // decode gives any the index leaves out.
                if pictures { return }
            }
            self.note("reading track \(index)'s lines (\(own.codec), \(own.language ?? "no language")) as they're decoded")
            self.decode(index, pictures: pictures)
        }
    }

    /**
     * A picture subtitle (PGS, DVD, DVB) has no end of its own. The engine publishes each with an open placeholder
     * end and closes it later from the next packet on its stream, and that end can still shorten after a later
     * picture shows: the engine withholds an end it can't vouch for yet, takes an upper bound across a stretch it
     * hasn't read, and leaves a second picture of the same display set open. The page keeps the first end it gets
     * for a line and drops any longer than 12 s, so taking each picture as soon as a later one came lost those lines
     * or stretched them into the gap after, and the match never came out sure of itself. A picture goes once the
     * playhead has passed its end, as the engine has read past it by then, one line for all the pictures of a
     * display set. A text line's end is its own from the first.
     */
    private func decode(_ index: Int, pictures: Bool) {
        engine.selectSecondarySubtitleTrack(index: index)
        let offset = offset()
        var last: Double?
        var reported = 0, long = 0, skipped = 0
        decoding = engine.$secondarySubtitleCues
            .combineLatest(engine.clock.$sourceTime)
            .sink { [weak self] cues, playhead in
                guard let self, self.track == index else { return }
                // Pictures behind a jump may be closed at the landing rather than at their own end: left out.
                let jumped = last.map { abs(playhead - $0) > Self.jump } ?? false
                last = playhead
                var lines: [Line] = []
                if pictures {
                    // A display set's pictures share its start; the line ends with the last of them.
                    var ends: [Double: Double] = [:]
                    for cue in cues where cue.endTime > cue.startTime {
                        let end = cue.endTime - cue.startTime >= Self.openEnded ? Double.infinity : cue.endTime
                        ends[cue.startTime] = max(ends[cue.startTime] ?? 0, end)
                    }
                    for (start, end) in ends where start < playhead {
                        if jumped {
                            if self.sent.insert(start: start + offset, end: nil) { skipped += 1 }
                        } else if end <= playhead, self.sent.insert(start: start + offset, end: nil) {
                            lines.append((start + offset, end + offset))
                        }
                    }
                } else {
                    // Cues come again as the decoded window moves; each line goes once.
                    for cue in cues where cue.endTime > cue.startTime && cue.endTime - cue.startTime < Self.openEnded {
                        let start = cue.startTime + offset, end = cue.endTime + offset
                        if self.sent.insert(start: start, end: end) { lines.append((start, end)) }
                    }
                }
                guard !lines.isEmpty else { return }
                long += lines.filter { $0.end - $0.start > Self.longest }.count
                // The first lines, then at 30 and 60, where the page tries a match (30 lines over a minute, 60 to
                // stand alone), then every hundred.
                let count = self.sent.count - skipped
                if reported == 0 || (reported < 30 && count >= 30) || (reported < 60 && count >= 60)
                    || count / 100 > reported / 100 {
                    reported = count
                    self.note(String(format: "%d lines of track %d sent to the page, from %.1f s to %.1f s (playing at %.1f s); %d longer than 12 s, %d left out at jumps",
                                     count, index, lines.map(\.start).min() ?? 0, lines.map(\.end).max() ?? 0, playhead, long, skipped))
                }
                self.send?(lines.sorted { $0.start < $1.start }.map { ["startMs": $0.start * 1000, "endMs": $0.end * 1000] })
            }
    }

    /// The engine's open end for a line whose end hasn't come, an hour being past any authored one.
    private static let openEnded: Double = 3600
    /// A playhead move between two of the clock's ticks that only a seek makes.
    private static let jump: Double = 3
    /// The page's longest line; longer ones it takes for signs or songs and leaves out of the match.
    private static let longest: Double = 12
}

/**
 * The lines sent to the page's sync, each with the load that decoded it. Within a load a line is the same line only
 * at the same times. Across a catch-up's reopened loads, whose clocks the minute offset only brings near (a panel
 * starts "minute m" at a packet near it, not on it), one starting within `near` with a like length is taken for the
 * same, so the page doesn't get a stretch twice at two offsets. A picture's line goes by its start alone.
 */
private struct SentLines {
    private var buckets: [Int: [(start: Double, end: Double?, load: Int)]] = [:]
    private(set) var count = 0
    /// The load lines are being decoded on now, counted from the watch's first.
    var load = 0
    private static let near = 1.5, exact = 0.05, likeLength = 0.25

    /// Records the line; false when it was sent already.
    mutating func insert(start: Double, end: Double?) -> Bool {
        let key = Int(start.rounded(.down))
        for bucket in (key - 2)...(key + 2) {
            for line in buckets[bucket] ?? [] {
                let sameLoad = line.load == load
                guard abs(line.start - start) <= (sameLoad ? Self.exact : Self.near) else { continue }
                switch (end, line.end) {
                case (nil, nil):
                    return false
                case let (end?, had?):
                    if abs((had - line.start) - (end - start)) <= (sameLoad ? Self.exact : Self.likeLength) { return false }
                default:
                    continue
                }
            }
        }
        buckets[key, default: []].append((start, end, load))
        count += 1
        return true
    }
}

enum SubtitleCodec {
    private static let pictures: Set<String> = [
        "pgssub", "dvdsub", "dvbsub", "hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle",
    ]
    /// A subtitle made of pictures, by the engine's decoder name or FFmpeg's descriptor name.
    static func isPicture(_ codec: String) -> Bool { pictures.contains(codec.lowercased()) }
}
