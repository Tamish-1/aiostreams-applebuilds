import AVFoundation

/**
 * A YouTube trailer's original audio, picked on AVPlayer's item as it comes, before it plays. A trailer's playlist can
 * list dubs first and marks no default, and where AVPlayer reads the playlist itself the engine takes no audio choice
 * (`preferredAudioLanguages`, `selectAudioTrack`): AVPlayer goes by the system's language, or, where its choosing was
 * turned off for captions, which turns it off for sound too, takes the first track, a dub.
 *
 * Picked by the language YouTube gave with the address, else by a name saying it's the original, else by that language
 * in another region.
 */
@MainActor
final class TrailerAudio {
    /// The item last picked for, and that pick.
    private weak var item: AVPlayerItem?
    private var pick: Task<Void, Never>?

    /// - Parameters:
    ///   - next: the engine's current AVPlayer item, nil once it has none.
    ///   - address: the page's address for what plays, as the engine can open one of its own in its place.
    func follow(_ next: AVPlayerItem?, address: String?) {
        guard next == nil || next !== item else { return }
        item = next
        pick?.cancel()
        pick = nil
        guard let next, let url = address.flatMap({ URL(string: $0) }), YouTube.serves(url) else { return }
        let language = YouTube.originalLanguage(of: url)
        pick = Task { @MainActor in await Self.pickOriginal(on: next, language: language) }
    }

    private static func pickOriginal(on item: AVPlayerItem, language: String?) async {
        var group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        if group?.options.isEmpty ?? true {
            // Some systems list none until the item is ready (AE#154).
            for await status in item.publisher(for: \.status).values where status != .unknown { break }
            guard !Task.isCancelled else { return }
            group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        }
        guard !Task.isCancelled, let group, group.options.count > 1 else { return }
        var original = language.flatMap { option(in: group, language: $0) }
        if original == nil { original = await optionNamedOriginal(in: group) }
        if original == nil { original = language.flatMap { option(in: group, language: $0, anyRegion: true) } }
        guard !Task.isCancelled else { return }
        if let original { item.select(original, in: group) }
        let listed = group.options.map { $0.extendedLanguageTag ?? "no language" }.joined(separator: ",")
        YouTube.note("player: original audio \(language ?? "not given"), tracks [\(listed)], "
            + "picked \(original.map { $0.extendedLanguageTag ?? $0.displayName } ?? "none")")
    }

    /// The option in this language (`en-US`), or in any region's. YouTube's old codes (`iw`) count as today's (`he`).
    private static func option(in group: AVMediaSelectionGroup, language: String,
                               anyRegion: Bool = false) -> AVMediaSelectionOption? {
        func compared(_ tag: String) -> String {
            let tag = Locale.canonicalLanguageIdentifier(from: tag).lowercased()
            return anyRegion ? String(tag.prefix { $0 != "-" && $0 != "_" }) : tag
        }
        let wanted = compared(language)
        return group.options.first { $0.extendedLanguageTag.map(compared) == wanted }
    }

    /// The option whose name in the playlist, or as the system shows it, says it's the original.
    private static func optionNamedOriginal(in group: AVMediaSelectionGroup) async -> AVMediaSelectionOption? {
        for option in group.options {
            var names = [option.displayName]
            for entry in option.commonMetadata {
                if let name = try? await entry.load(.stringValue) { names.append(name) }
            }
            if names.contains(where: { $0.localizedCaseInsensitiveContains("original") }) { return option }
        }
        return nil
    }
}
