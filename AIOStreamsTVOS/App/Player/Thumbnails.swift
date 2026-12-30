import AetherHost
import Combine
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import QuartzCore

/**
 * Seek-bar thumbnails, answering the page's `player-thumbnail` asks as
 * AIOStreams' desktop and Android apps do: a keyframe's picture for the
 * position, the newest ask wins, the picture in `showingMs` isn't sent again,
 * and each picture is a JPEG sent to the page as a `data:` address, as the page itself serves nothing
 * under the page's own address but the web build.
 *
 * Where the player already holds the position, the engine makes the picture
 * from that (`scrubThumbnail`), asking the source for nothing. Elsewhere
 * AetherEngine's FrameExtractor makes them: a decoder of its own on the file,
 * which seeks to the keyframe at or before a position, tone maps HDR and
 * Dolby Vision to SDR, and backs off while the playing video is short of data.
 * Asks are rounded to the second, so the scrub row's neighbours and repeats
 * come from what was made before. All on the main thread but the decoding.
 *
 * A torrent's or a usenet release's stream, served by the app's engine (`EngineStreams`), gets its
 * pictures only from what the player already holds (`buffered`): an extractor's reads elsewhere in
 * the file would have the engine fetch those pieces or articles ahead of the ones playing, so the page
 * leaves the in-app engine's streams without pictures everywhere else.
 *
 * For fast sources (debrid CDNs, direct links) the extractor is tried anyway, with two consecutive too-slow
 * or failed reads putting the source back to `buffered`-only for the rest of the session (the breaker). Pictures
 * are kept to disk between launches (`ThumbnailStore`, capped), and once a file proves readable, a background
 * sweep fills in every 10 s of it while playing, one step at a time whenever nothing else is asking: the whole
 * file becomes scrubbable from what the player already holds or fetched, however large it is.
 */
@MainActor
final class Thumbnails {
    private let send: (Message) -> Void
    private let engine: AetherEngine
    /// Where in a catch-up programme the address now playing starts, in seconds (`AetherPlayer.catchUpOffsetSeconds`).
    private let catchUpOffset: () -> Double
    /// The player's load generation, to drop a still made by the session a catch-up reopen replaced.
    private let catchUpGeneration: () -> Int
    /// The catch-up's current session has loaded and hasn't failed (`AetherPlayer.catchUpThumbnailsReady`).
    private let catchUpReady: () -> Bool
    /// The archive an address names (`AetherPlayer.archive(for:)`).
    private let archiveFor: (String) -> Timeshift?

    private var url: String?
    private var file = 0
    private var extractor: FrameExtractor?
    /**
     * An Xtream catch-up archive (`Timeshift`), which addresses time rather than bytes: it answers a byte
     * range with the programme from its start, so the extractor's seeks all landed there and every picture
     * was the programme's first. Its pictures come from what the player already holds of it
     * (`scrubThumbnail`), which needs no connection of its own: what has played and is buffered since the
     * last seek. Elsewhere it answers only with a picture already kept from an earlier ask; it doesn't open
     * the archive, as a panel allowing one connection may refuse that one or take it from playback.
     */
    private var archive: Timeshift?
    /**
     * A stream the app's engine serves: its pictures come only from what the player holds, played and
     * buffered since the last seek, and from earlier asks kept. Nothing opens it a second time.
     */
    private var buffered = false
    /// An engine stream whose pictures kept coming too slowly or failing: `buffered`-only this session.
    private var sourceSlow = false
    /// Consecutive slow or failed reads from an engine stream; two trips `sourceSlow`.
    private var fastStreak = 0
    /// The file's length once the engine reports it, in milliseconds (for the background sweep).
    private var durationMs: Int64 = 0
    /// A background pass is in progress, filling in pictures every 10 s of the file.
    private var sweeping = false
    private var sweepCursorMs: Int64 = 0
    private var sweepLeft = 0
    private var sweepExtractor: FrameExtractor?
    private var sweepPace: DispatchWorkItem?
    private var lastSweepAt: CFTimeInterval = 0
    /// The page's own headers, kept for the sweep's decoder.
    private var headers: [String: String] = [:]
    private var cancellables = Set<AnyCancellable>()
    /// A position asked for, in rounded milliseconds, the picture showing then, and when it was asked.
    /// `sweep` marks a background position: kept, never sent to the page, never counted by the breaker.
    private typealias Ask = (ms: Int64, showing: Int64?, at: CFTimeInterval, sweep: Bool)
    /// The newest ask not yet answered.
    private var wanted: Ask?
    /// The position last asked for, answered or not.
    private var newest: Int64?
    private var working = false
    /// Positions that gave no picture after every try, and when: not tried again for `failedFor`.
    private var failed: [Int64: CFTimeInterval] = [:]
    /// Tries that gave no picture, by position.
    private var tries: [Int64: Int] = [:]
    /// Whether this file has given a picture yet, the tries that gave none before it did and when the first was, and
    /// if it was found to have none.
    private var madeOne = false
    private var misses = 0
    private var firstMiss: CFTimeInterval?
    private var hasNone = false
    private var retry: DispatchWorkItem?
    private var idle: DispatchWorkItem?

    init(engine: AetherEngine, catchUpOffset: @escaping () -> Double,
         catchUpGeneration: @escaping () -> Int, catchUpReady: @escaping () -> Bool,
         archive: @escaping (String) -> Timeshift?,
         send: @escaping (Message) -> Void) {
        self.engine = engine
        self.catchUpOffset = catchUpOffset
        self.catchUpGeneration = catchUpGeneration
        self.catchUpReady = catchUpReady
        self.archiveFor = archive
        self.send = send
        engine.$duration
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] seconds in
                guard let self else { return }
                self.durationMs = seconds > 0 ? Int64(seconds * 1000) : 0
                self.startSweepIfEligible()
                self.maybeSweep()
            }
            .store(in: &cancellables)
    }

    /// The picture for `positionMs`; without one, only opens the file, so the first ask waits less.
    func want(url: String, headers: [String: String], positionMs: Double?, showingMs: Double?) {
        self.headers = headers
        if url != self.url {
            close()
            guard URL(string: url) != nil else { return }
            self.url = url
            file += 1
            buffered = !engine.isLive && EngineStreams.shared.serves(url)
            archive = engine.isLive || buffered ? nil : archiveFor(url)
            sourceSlow = false
            fastStreak = 0
            sweeping = false
            sweepCursorMs = 0
            sweepLeft = Self.sweepMax
            lastSweepAt = 0
            sweepPace?.cancel()
            sweepPace = nil
            shutSweep()
        }
        // A live channel's pictures come from what the engine keeps of its rewind window
        // (`liveScrubThumbnail`), and an archive's from what the player holds or kept from earlier asks
        // (`pump`): a second connection could take the provider's only one from the player. Any other file
        // gets its decoder here, as it's asked for and again after the idle timer closed it (`stayOpen`),
        // which leaves `url` and `file` as they are, so the pictures already made are still the ones asked for.
        if extractor == nil, archive == nil, !engine.isLive, (!buffered || !sourceSlow),
           let address = URL(string: url) {
            extractor = engine.makeFrameExtractor(url: address, httpHeaders: headers)
        }
        stayOpen()
        guard extractor != nil || engine.isLive || archive != nil || buffered else { return }
        guard let positionMs else {
            if let extractor { Task { await extractor.prewarm() } }
            return
        }
        // By the second, as other files; an archive's within its length. Where only its minute's picture
        // can be had, that is the answer (`pump`).
        var ms = Int64(max(0, positionMs) / 1000) * 1000
        if let archive { ms = min(ms, Int64(archive.minutes * 60 - 1) * 1000) }
        newest = ms
        // Asked for again within the second, it'd be made and sent twice.
        retry?.cancel()
        let showing = showingMs.map { Int64($0.rounded()) }
        if let key = self.url, ThumbnailStore.has(Self.key(key, ms)) {
            wanted = nil
            if ms != showing { answer(ms) }
            return
        }
        if hasNone { return answer(nil) }
        // Not `src: null`: the page takes that for a file with no pictures at all, and stops asking.
        if let at = failed[ms] {
            if CACurrentMediaTime() - at < Self.failedFor { return }
            failed[ms] = nil
            tries[ms] = nil
        }
        wanted = (ms, showing, CACurrentMediaTime(), false)
        pump()
    }

    /// The page closed the player.
    func close() {
        idle?.cancel()
        idle = nil
        retry?.cancel()
        retry = nil
        if let extractor { Task { await extractor.shutdown() } }
        extractor = nil
        archive = nil
        buffered = false
        url = nil
        wanted = nil
        newest = nil
        failed = [:]
        tries = [:]
        sourceSlow = false
        fastStreak = 0
        sweeping = false
        sweepCursorMs = 0
        sweepLeft = 0
        lastSweepAt = 0
        sweepPace?.cancel()
        sweepPace = nil
        shutSweep()
        madeOne = false
        misses = 0
        firstMiss = nil
        hasNone = false
    }

    private func pump() {
        guard !working, let ask = wanted else { return }
        // The sweep keeps a decoder of its own, so filling the file in never touches the page's one.
        let extractor = ask.sweep ? sweepExtractor : self.extractor
        guard extractor != nil || engine.isLive || archive != nil || buffered else {
            if ask.sweep {
                sweeping = false
                shutSweep()
                wanted = nil
            }
            return
        }
        wanted = nil
        working = true
        let file = file
        let pageKey = self.url
        let engine = engine
        let archive = archive
        let buffered = buffered
        // The programme's seconds the address now playing starts at, which the engine's own run from.
        let offset = archive != nil ? catchUpOffset() : 0
        let generation = archive != nil ? catchUpGeneration() : 0
        Task { [weak self] in
            let seconds = Double(ask.ms) / 1000
            let began = CACurrentMediaTime()
            var picture: CGImage?
            // The extractor stood back for playback rather than failing.
            var yielded = false
            // The picture is kept and sent under this: the ask's own second, or for an archive's minute, the minute's.
            var keep = ask.ms
            if let extractor {
                // What the player holds of the file first, which asks the source for nothing: the first
                // keyframe of the segment that holds the position. Past that, the extractor's own reading.
                if engine.supportsCacheBackedStills {
                    picture = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: Self.width)
                }
                if picture == nil {
                    switch await extractor.thumbnailOutcome(at: seconds, maxWidth: Self.width) {
                    case .image(let made): picture = made
                    case .yielded: yielded = true
                    case .unavailable: break
                    }
                }
            } else if let archive {
                // What the player holds since the last seek: the picture at the second, with no connection.
                let within = seconds - offset
                if within >= 0, catchUpReady(), engine.supportsCacheBackedStills {
                    picture = await engine.scrubThumbnail(atSeconds: within, maxWidth: Self.width)
                }
                // Outside what the player holds, only a picture already kept from an earlier ask: opening the
                // archive just for a still is a second connection, which one-connection panels refuse or use to
                // break the programme playing.
                if picture == nil {
                    let minute = min(Int(ask.ms / 60_000), archive.minutes - 1)
                    keep = Int64(minute) * 60_000
                }
            } else if buffered {
                // The engine's stream: only what the player holds, which asks the engine for nothing more.
                if engine.supportsCacheBackedStills {
                    picture = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: Self.width)
                }
            } else if engine.isLive {
                picture = await engine.liveScrubThumbnail(atSessionSeconds: seconds, maxWidth: Self.width)
            } else {
                picture = nil
            }
            // Off the main thread, which this task runs on (the class is the main actor's): while scrubbing,
            // each picture's encode held up the remote's presses.
            var jpeg: Data?
            if let picture {
                jpeg = await Task.detached(priority: .userInitiated) { Self.jpeg(picture) }.value
            }
            guard let self else { return }
            self.working = false
            guard file == self.file else { return self.pump() }
            // A reopen while the await ran moved the engine onto another session (possibly at the same minute).
            // Its picture belongs to that session, not the programme position calculated above. Put the ask
            // back: the new session may hold it once its load finishes.
            if archive != nil,
               self.catchUpGeneration() != generation || self.catchUpOffset() != offset {
                if self.wanted == nil { self.wanted = ask }
                return self.pump()
            }
            let kept = pageKey.map { ThumbnailStore.has(Self.key($0, keep)) } ?? false
            let took = CACurrentMediaTime() - began
            if took >= Self.slow {
                EngineLogBook.note("[thumbnails] \(jpeg == nil ? "none" : "one") at \(ask.ms / 1000) s took \(Int(took)) s")
            }
            if jpeg != nil || kept {
                self.madeOne = true
                self.fastStreak = 0
                self.startSweepIfEligible()
                self.tries[ask.ms] = nil
                if let jpeg {
                    if let pageKey { ThumbnailStore.keep(Self.key(pageKey, keep), jpeg) }
                    // An archive's fallback asks for the minute's kept picture when its exact second isn't in
                    // the player's cache. Keep the first picture made in that minute under that key too.
                    if archive != nil {
                        let minute = ask.ms / 60_000 * 60_000
                        if let pageKey, !ThumbnailStore.has(Self.key(pageKey, minute)) { ThumbnailStore.keep(Self.key(pageKey, minute), jpeg) }
                    }
                }
                // Sent though a newer ask went past it, as upstream's Apple app does: the page asks for the next
                // chapter's after `ROW_WAIT_MS` and still takes this one. Held back, a file whose pictures each took
                // longer showed none until the page had been through them all, some 2 minutes. Not past
                // `answerable`, when the page would give it to another chapter; it's kept for the next ask.
                // Asked for again while it was made, this answers both: a second answer would go astray too.
                if !ask.sweep, self.wanted?.ms == ask.ms { self.wanted = nil }
                // The seek bar's (`showing`) goes only while it's the newest: over a kept one sent since, it'd stay.
                let sends = self.newest == ask.ms
                    || ask.showing == nil && CACurrentMediaTime() - ask.at < Self.answerable
                if !ask.sweep, sends, keep != ask.showing { self.answer(keep) }
            } else if ask.sweep {
                // A background position that gave nothing: it still says the source (not the place in the file) is struggling.
                self.noteSourceTrouble(yielded: yielded)
            } else {
                self.missed(ask, yielded: yielded, timedOut: took >= Self.slow)
            }
            self.pump()
            self.maybeSweep()
        }
    }

    /// An engine's stream whose pictures keep failing or running slow: buffered-only for the rest of the session.
    /// The breaker; two consecutive trouble-votes trip it, and the file goes back to exactly what it was before.
    private func noteSourceTrouble(yielded: Bool) {
        guard buffered, !sourceSlow, !yielded else { return }
        fastStreak += 1
        guard fastStreak >= 2 else { return }
        sourceSlow = true
        sweeping = false
        shutSweep()
        if let extractor = self.extractor {
            self.extractor = nil
            Task { await extractor.shutdown() }
        }
        EngineLogBook.note("[thumbnails] engine stream too slow; buffered-only for this session")
    }

    /**
     * No picture, which is mostly for now: the extractor yields while playback is short of data
     * (after it starts, and after each seek, until the buffer has held for 3 s), and an open can
     * fail on the network. Answered `src: null`, the page took the file to have none and asked for
     * nothing more until the setting was turned off and on. So the newest ask is tried again, and
     * the page is told there are none only once the file has given nothing for a while. A try the
     * extractor stood back from (`yielded`) says nothing of the file, so it counts for neither the
     * position nor the file: a slow start could turn a whole video's pictures off.
     */
    private func missed(_ ask: Ask, yielded: Bool, timedOut: Bool) {
        self.noteSourceTrouble(yielded: yielded)
        // A live channel has none outside what it keeps now; that isn't the channel having none.
        if engine.isLive { return }
        // A catch-up is the same, but one retry lets its one-minute read reach a position just ahead of the
        // playhead while the scrub row rests there. It never contributes to `hasNone`.
        // So is the engine's stream, past what the player holds.
        if archive != nil || buffered {
            let count = (tries[ask.ms] ?? 0) + 1
            tries[ask.ms] = count
            guard count == 1, wanted == nil else { return }
            retry?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.wanted == nil, self.archive != nil || self.buffered, !self.hasNone
                    else { return }
                    self.wanted = ask
                    self.pump()
                }
            }
            retry = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
            return
        }
        if yielded { return tryAgain(ask) }
        let now = CACurrentMediaTime()
        // One that ran out of time (the engine stops a picture's reading after 8 s) says the link is busy, not that
        // the file has none: a remux's 10 minutes ahead fill it for the first minutes.
        if !timedOut {
            if firstMiss == nil { firstMiss = now }
            misses += 1
        }
        let count = (tries[ask.ms] ?? 0) + 1
        tries[ask.ms] = count
        NSLog("[thumbnails] none at %lld ms (try %d)", ask.ms, count)
        if !madeOne, misses >= Self.missesBeforeNone, now - (firstMiss ?? now) >= Self.secondsBeforeNone {
            NSLog("[thumbnails] the file gave none for %.0f s; telling the page it has none", now - (firstMiss ?? now))
            EngineLogBook.note("[thumbnails] the file gave none")
            hasNone = true
            wanted = nil
            return answer(nil)
        }
        if count >= Self.triesPerPosition {
            failed[ask.ms] = now
            EngineLogBook.note("[thumbnails] none at \(ask.ms / 1000) s after \(count) tries")
            return
        }
        tryAgain(ask)
    }

    /// Only the newest ask is tried again; a newer one already waiting goes first.
    private func tryAgain(_ ask: Ask) {
        guard wanted == nil else { return }
        retry?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.wanted == nil, self.extractor != nil || self.archive != nil, !self.hasNone
                else { return }
                self.wanted = ask
                self.pump()
            }
        }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retrySeconds, execute: item)
    }

    /// First picture proves the file is readable fast enough; fill in the rest in the background.
    private func startSweepIfEligible() {
        guard !sweeping, self.madeOne, !sourceSlow, archive == nil, !engine.isLive, durationMs > 0 else { return }
        sweeping = true
        sweepCursorMs = 0
        sweepLeft = Self.sweepMax
        lastSweepAt = 0
        sweepPace?.cancel()
        sweepPace = nil
    }

    /// One 10-second step per pace interval, through the same pump as any ask. A person's ask always wins
    /// (`wanted` set, or set before a step starts), each step is kept, never sent to the page, and the
    /// pass stops when the file proved slow. The decoder is its own (`sweepExtractor`), kept for the
    /// pass's life and closed with it, and the pass resumes — where the cursor left off — on the next ask.
    private func maybeSweep() {
        guard sweeping, !sourceSlow, archive == nil, !engine.isLive,
              wanted == nil, !working, durationMs > 0,
              let key = self.url else { return }
        let wait = Self.sweepPaceSeconds - (CACurrentMediaTime() - lastSweepAt)
        if wait > 0 {
            sweepPace?.cancel()
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.maybeSweep() }
            }
            sweepPace = item
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
            return
        }
        sweepPace?.cancel()
        sweepPace = nil
        var ms: Int64?
        while sweepLeft > 0, sweepCursorMs < durationMs {
            let candidate = sweepCursorMs
            sweepCursorMs += Self.sweepStepMs
            if ThumbnailStore.has(Self.key(key, candidate)) { continue }
            sweepLeft -= 1
            ms = candidate
            break
        }
        guard let step = ms else {
            sweeping = false
            shutSweep()
            return
        }
        // What the player holds first doesn't need one; positions past it do.
        if sweepExtractor == nil, let address = URL(string: key) {
            sweepExtractor = engine.makeFrameExtractor(url: address, httpHeaders: headers)
        }
        guard sweepExtractor != nil || engine.supportsCacheBackedStills else {
            sweeping = false
            shutSweep()
            return
        }
        lastSweepAt = CACurrentMediaTime()
        wanted = (step, nil, lastSweepAt, true)
        pump()
    }

    /// Closes the sweep's decoder, if it has one open.
    private func shutSweep() {
        guard let extractor = sweepExtractor else { return }
        sweepExtractor = nil
        Task { await extractor.shutdown() }
    }

    /// A stable file name for a position of a stream, without leaking the address.
    private static func key(_ url: String, _ ms: Int64) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
        return digest.prefix(8).map { String(format: "%02x", Int($0)) }.joined() + "-\(ms).jpg"
    }

    /// Sends the picture, or with nil, that there's none.
    private func answer(_ ms: Int64?) {
        guard let url else { return }
        var message: Message = ["type": "player-thumbnail", "url": url, "src": NSNull()]
        if let ms, let jpeg = ThumbnailStore.image(Self.key(url, ms)) {
            message["positionMs"] = Double(ms)
            message["src"] = "data:image/jpeg;base64," + jpeg.base64EncodedString()
        }
        send(message)
    }

    /// A decoder holds a connection, so it closes when the page stops asking.
    private func stayOpen() {
        idle?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let extractor = self.extractor else { return }
                // One still being made: asked again later.
                if self.working { return self.stayOpen() }
                self.extractor = nil
                Task { await extractor.shutdown() }
                // The next ask opens it again (`want`), for the same file: its pictures are kept.
            }
        }
        idle = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTimeout, execute: item)
    }

    /// The picture's width; the page shows it about 224 points wide.
    private static let width = 384
    private static let idleTimeout: TimeInterval = 45
    nonisolated private static let quality = 0.75
    /// The background pass: one 10-second step per pace interval, at most this many, only once the file is proven readable.
    private static let sweepStepMs: Int64 = 10_000
    private static let sweepMax = 900
    /// How far apart the background pass takes its steps.
    private static let sweepPaceSeconds: TimeInterval = 10
    /// A position given no picture is tried again this long after.
    private static let retrySeconds: TimeInterval = 1
    /// A position is given up after this many tries.
    private static let triesPerPosition = 5
    /// And tried again when asked for this long after: the tries can all fall while playback is short of data.
    private static let failedFor: TimeInterval = 8
    /// A picture a newer ask went past is sent until this long after its own: the page forgets an ask after 15 s
    /// (`ANSWERABLE_MS`), and takes an answer to it for another's.
    private static let answerable: TimeInterval = 14
    /// A picture that took longer is noted in the log: the page has asked for the next by then (`ROW_WAIT_MS`).
    private static let slow: TimeInterval = 5
    /// Until the file has given a picture, the page is told it has none after this many tries, wherever they were,
    /// this long after the first: a server that refuses a second connection isn't asked on and on, and a short
    /// break in the network doesn't turn a video's pictures off.
    private static let missesBeforeNone = 10
    private static let secondsBeforeNone: TimeInterval = 30

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }
}

/**
 * The JPEGs made for the seek bar, on disk. Kept between launches (`Caches`, which the system may
 * purge under pressure), capped at `maxBytes` with oldest-first eviction. Keyed by the stream's
 * address, so a stream whose address is stable across launches — a direct link, a kept file —
 * shows kept pictures without reading anything; an engine's address usually rotates with the host,
 * so its pictures persist only as long as the address lasts (normally within a launch).
 */
enum ThumbnailStore {
    private static let maxBytes: Int64 = 2 << 30
    private static let lock = NSLock()
    /// Loaded once, with a total to evict by.
    private static var loaded = false
    private static var total: Int64 = 0
    private static let dir: URL = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIOStreamsThumbnails/v1", isDirectory: true)

    private static func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var files: [(url: URL, size: Int64, mtime: Date)] = []
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            for case let file as URL in enumerator {
                guard let values = try? file.resourceValues(forKeys: Set(keys)) else { continue }
                files.append((file, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
            }
        }
        let sum = files.reduce(Int64(0)) { $0 + $1.size }
        // Oldest out first when a previous run left the budget spent.
        if sum > maxBytes {
            var rest = sum
            for file in files.sorted(by: { $0.mtime < $1.mtime }) {
                try? FileManager.default.removeItem(at: file.url)
                rest -= file.size
                if rest <= maxBytes { break }
            }
            total = max(rest, 0)
        } else {
            total = sum
        }
    }

    private static func target(_ key: String) -> URL {
        dir.appendingPathComponent(key)
    }

    static func keep(_ path: String, _ jpeg: Data) {
        lock.lock()
        defer { lock.unlock() }
        ensureLoaded()
        let dest = target(path)
        if let size = try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            total -= Int64(size)
        }
        do {
            try jpeg.write(to: dest, options: .atomic)
        } catch {
            return
        }
        total += Int64(jpeg.count)
        if total > maxBytes { evictOldest() }
    }

    /// A kept picture, by its key. The scheme handler asks by its `/thumbnail/` path; the store keeps plain keys.
    static func image(_ path: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        ensureLoaded()
        let key = path.hasPrefix("/thumbnail/") ? String(path.dropFirst("/thumbnail/".count)) : path
        let url = target(key)
        if let data = try? Data(contentsOf: url) { return data }
        return nil
    }

    /// A kept picture, by its key.
    static func has(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        ensureLoaded()
        return FileManager.default.fileExists(atPath: target(path).path)
    }

    /// Oldest first until the budget is met again; called with the lock held.
    private static func evictOldest() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        var files: [(url: URL, size: Int64, mtime: Date)] = []
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { continue }
            files.append((file, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast))
        }
        // From the truth on disk, not from the running total: the system purges `Caches` whenever it likes.
        var rest = files.reduce(Int64(0)) { $0 + $1.size }
        total = rest
        for file in files.sorted(by: { $0.mtime < $1.mtime }) {
            if rest <= maxBytes { break }
            try? FileManager.default.removeItem(at: file.url)
            rest -= file.size
        }
        total = max(rest, 0)
    }
}
