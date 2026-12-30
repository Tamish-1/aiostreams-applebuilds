import Foundation

/**
 * Which of AetherEngine's log lines a problem report keeps, and under what, for both apps' reports to have the same.
 * Of the hundreds the engine writes, these say how a video, its sound, its subtitles and its upscaling went.
 */
enum EngineLines {
    /// What a line is about. More than one can hold.
    struct About {
        /// How the video loaded, or its sound.
        var audioOrLoading = false
        var upscaling = false
        /// The line to keep with the subtitles', or the part of it that is about them.
        var subtitle: String?
        /// The engine's segment producer ran below real time (`producerSlowWords`).
        var slowProducer = false
    }

    static func about(_ line: String) -> About {
        let lower = line.lowercased()
        var about = About()
        about.slowProducer = lower.contains(producerSlowWords)
        about.upscaling = upscaleWords.contains { lower.contains($0) }
        if subtitleWords.contains(where: { lower.contains($0) }) {
            about.subtitle = line
        } else if lower.contains("memprobe"), let tail = line.range(of: "subCues=") {
            // The subtitle half of the memprobe (cues, the video reader's window and the forward
            // reader's, `pref…` and `prefetch=`), which the length a line is kept to cuts off.
            about.subtitle = "[AetherEngine] memprobe " + line[tail.lowerBound...]
        }
        about.audioOrLoading = !noiseWords.contains { lower.contains($0) }
            && (isAudioLine(lower) || loadWords.contains { lower.contains($0) })
        return about
    }

    /// `passthrough` keeps the engine's `[Passthrough]` lines (the MAT detour, the eight-channel check, `output ready`
    /// with the rate and channels it got), which name no other word here.
    private static let audioWords = ["atmos", "eac3", "e-ac-3", "joc", "truehd", "audio", "mat ", "apac", "bridge", "spatial",
                                     "passthrough"]
    /// DTS, the audio format (`dts`, `dts-hd`, `dts:x`), but not a packet's decode time (`dts: 48247200`,
    /// `dts=41040000`): FFmpeg's muxer warnings, one a second on some channels, filled the audio and
    /// loading lines with it, and pushed the player's out.
    private static let dtsFormat = try! NSRegularExpression(pattern: #"dts(?!\s*[:=]?\s*-?[0-9])"#)
    private static func isAudioLine(_ lower: String) -> Bool {
        audioWords.contains(where: { lower.contains($0) })
            || dtsFormat.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
    }
    /// The lines that say which way a video went and why it failed: the probe, the HLS reroutes
    /// (AE#154 and AE#246 to AVPlayer, AE#363 and AE#678 to the engine's live reader) and AVPlayer giving up.
    /// Also an added subtitle that failed: the engine's sidecar fetch and decode (AE#984's whole-body GET
    /// since engine 7.59) says why only here, and the app's own `[subtitles]` lines say what was added.
    private static let loadWords = ["probe failed", "ae#154", "ae#246", "ae#363", "ae#678", "failedtoplaytoend",
                                    "hls playlist body", "[player]", "[subtitles]", "sidecar decode failed", "ae#984",
                                    Self.producerSlowWords]
    /// The engine's AE#850 line only: "pump qos: utility produced at 0.42x real time, below 1.00x, staying
    /// userInitiated for this session". Its everyday `pump qos -> utility` and `-> userInitiated` lines are
    /// the producer relaxing once it's far ahead, a sign it keeps up, and must not count.
    private static let producerSlowWords = "staying userinitiated for this session"
    /// The subtitle reader and drain: its forward reader, each drain outcome, how far the track is read, and the pick.
    private static let subtitleWords = ["#151 forward prefetch", "#357 subtitle-delivery", "#250 subtitle-resolution",
                                        "packet-store drainer", "subtitle drain", "#416", "#100 ", "[subtitles]"]
    /// The upscaling stage: the route it took or why not, its timing against the frame budget, and a disable.
    private static let upscaleWords = ["[upscale]", "[player] upscaling"]
    /// Every 30 s, so they'd fill the audio lines on their own; they say nothing a stall needs.
    private static let noiseWords = ["bed levels"]
}
