// iOS and tvOS 27.3's SDKs have the video actions; scripts/siri-play.sh sets this where the build has them.
#if SIRI_VIDEO
import AppIntents
import Foundation
import MediaIntents

/*
 * "Play Dune in AIOStreams", for Siri with Apple Intelligence: Apple's video schemas, whose members the build checks.
 * Siri finds the film or show with the queries here, asks which where there are several, and hands it to
 * `PlayInAppIntent`, which opens it in the app as Play does, picker and all.
 */

private enum SiriProblem: Error, CustomLocalizedStringResourceConvertible {
    case signedOut

    var localizedStringResource: LocalizedStringResource { "Open AIOStreams and sign in first." }
}

private func lookup() throws -> TitleLookup {
    guard let account = LibraryAccountStore.current else { throw SiriProblem.signedOut }
    return TitleLookup(account: account, known: KnownTitlesStore.current)
}

/**
 * What each thing said can mean. Siri asks each kind's query, all at once, and each gives its own, so an answer is kept
 * for a moment.
 *
 * The Apple TV gives one answer or none. With several, tvOS 27.3's Siri shows them in a row of its own, whose Play opens
 * Apple's TV app on "bad request" rather than run `PlayInAppIntent`; so there Siri gets one that opens the app's Search.
 */
private actor Answers {
    static let shared = Answers()
    private var said = ""
    private var asked = Date.distantPast
    private var task: Task<[LibraryTitle], Error>?

    func all(for words: String) async throws -> [LibraryTitle] {
        if let task, said == words, Date().timeIntervalSince(asked) < 20 { return try await task.value }
        let new = Task {
            let look = try lookup()
            let found = try await look.matches(for: words)
            // Not what was asked for, which is the person's own.
            let kinds = found.map { $0.isPlaylist ? "playlist" : $0.isChannel ? "channel" : $0.isEpisode ? "episode" : $0.isShow ? "show" : "film" }
            AppLog.info("siri", "asked for \(TitleLookup.manner(of: words)); \(found.count) found\(kinds.isEmpty ? "" : ": " + kinds.joined(separator: ", "))\(look.list(of: found).map { ", in \($0)" } ?? "")")
            return found
        }
        (said, asked, task) = (words, Date(), new)
        return try await new.value
    }
}

@available(iOS 27.3, tvOS 27.3, *)
private func answers(_ said: String) async throws -> [SiriVideo] {
    let found = try await Answers.shared.all(for: said)
    #if os(tvOS)
    // Search doesn't have playlists, whose list opens instead.
    if found.count > 1, found.allSatisfy(\.isPlaylist), let all = TitleLookup.allPlaylists { return [.movie(SiriMovie(all))] }
    if found.count > 1 { return [.movie(SiriMovie(search: TitleLookup.searchWords(for: said, found: found)))] }
    #endif
    return found.map { $0.isEpisode ? .episode(SiriEpisode($0)) : $0.isShow ? .show(SiriShow($0)) : .movie(SiriMovie($0)) }
}

// MARK: - What the schemas are made of

@available(iOS 27.3, tvOS 27.3, *)
@AppEnum(schema: .video.imageType)
enum SiriImageType: String {
    case standardPoster, widePoster, hero, headshot, logo

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .standardPoster: "Poster", .widePoster: "Wide Poster", .hero: "Hero Image", .headshot: "Headshot", .logo: "Logo",
    ]
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.image)
struct SiriImage {
    static let defaultQuery = SiriImageQuery()

    /// The picture's address.
    let id: String

    var url: URL
    var type: SiriImageType
    var width: Int?
    var height: Int?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Poster", image: .init(url: url)) }

    init(poster: URL) {
        id = poster.absoluteString
        url = poster
        type = .standardPoster
        width = nil
        height = nil
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct SiriImageQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SiriImage] {
        identifiers.compactMap { URL(string: $0).map(SiriImage.init(poster:)) }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEnum(schema: .video.personRole)
enum SiriPersonRole: String {
    case actor, director, producer, writer, creator, executiveProducer, other

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .actor: "Actor", .director: "Director", .producer: "Producer", .writer: "Writer", .creator: "Creator",
        .executiveProducer: "Executive Producer", .other: "Other",
    ]
}

/// The schemas name it, but no title here has any: each one makes Siri's answer slower.
@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.person)
struct SiriPerson {
    static let defaultQuery = SiriPersonQuery()

    let id: String

    var name: String
    var roles: [SiriPersonRole]
    var image: SiriImage?
    var url: URL?
    var description: String?
    var characterNames: [String]

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

@available(iOS 27.3, tvOS 27.3, *)
struct SiriPersonQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SiriPerson] { [] }
}

// MARK: - Films and shows

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.movie)
struct SiriMovie {
    static let defaultQuery = SiriMovieQuery()

    let id: String
    /// Its year; for a live channel or a playlist, which the schemas have nothing for, its number or that it is one.
    let detail: String?

    var title: String
    var description: String?
    var genres: [String]
    var castAndCrew: [SiriPerson]
    var images: [SiriImage]
    var trailers: [URL]
    var contentRatingValue: String?
    var releaseDate: Date?
    var duration: Duration?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)", subtitle: detail.map { "\($0)" }, image: images.first.map { .init(url: $0.url) }
        )
    }

    /// Stands for the app's Search with these words (`TitleLookup.searchLink`).
    init(search words: String) { self.init(id: TitleLookup.searchId(words), title: words, detail: nil) }

    /// All an id says of itself.
    init(id: String, title words: String, detail: String?) {
        self.id = id
        self.detail = detail
        title = words
        description = nil
        genres = []
        castAndCrew = []
        images = []
        trailers = []
        contentRatingValue = nil
        releaseDate = nil
        duration = nil
    }

    init(_ found: LibraryTitle) {
        id = found.id
        detail = found.isPlaylist ? "Playlist" : found.isChannel ? found.channelNumber.map { "Live TV \($0)" } ?? "Live TV" : found.year.map(String.init)
        title = found.name
        description = found.overview
        genres = found.genres
        castAndCrew = []
        images = found.poster.map { [SiriImage(poster: $0)] } ?? []
        trailers = []
        contentRatingValue = found.rating
        releaseDate = found.released
        duration = found.runtime.map { .seconds($0) }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct SiriMovieQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SiriMovie] {
        let searches = identifiers.filter { TitleLookup.searchLink(id: $0) != nil }
        let playlists = identifiers.compactMap { id in
            TitleLookup.playlistName(id: id).map { SiriMovie(id: id, title: $0, detail: "Playlist") }
        }
        let titles = identifiers.filter { TitleLookup.searchLink(id: $0) == nil && TitleLookup.playlistName(id: $0) == nil }
        return try await searches.map { SiriMovie(search: String($0.dropFirst(7))) } + playlists + lookup().titles(ids: titles).map(SiriMovie.init)
    }

    func entities(matching string: String) async throws -> [SiriMovie] {
        try await answers(string).compactMap { if case .movie(let movie) = $0 { movie } else { nil } }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.tvShow)
struct SiriShow {
    static let defaultQuery = SiriShowQuery()

    let id: String
    let year: Int?

    var title: String
    var description: String?
    var genres: [String]
    var premiereDate: Date?
    var finaleDate: Date?
    var castAndCrew: [SiriPerson]
    var images: [SiriImage]
    var trailers: [URL]
    var seasonCount: Int?
    var contentRatingValue: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)", subtitle: year.map { "\(String($0))" }, image: images.first.map { .init(url: $0.url) }
        )
    }

    init(_ found: LibraryTitle) {
        id = found.id
        year = found.year
        title = found.name
        description = found.overview
        genres = found.genres
        premiereDate = found.released
        finaleDate = nil
        castAndCrew = []
        images = found.poster.map { [SiriImage(poster: $0)] } ?? []
        trailers = []
        seasonCount = nil
        contentRatingValue = found.rating
    }

    /// All an episode says of its show.
    init(id: String, title: String) {
        self.id = id
        year = nil
        self.title = title
        description = nil
        genres = []
        premiereDate = nil
        finaleDate = nil
        castAndCrew = []
        images = []
        trailers = []
        seasonCount = nil
        contentRatingValue = nil
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct SiriShowQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SiriShow] {
        try await lookup().titles(ids: identifiers).map(SiriShow.init)
    }

    func entities(matching string: String) async throws -> [SiriShow] {
        try await answers(string).compactMap { if case .show(let show) = $0 { show } else { nil } }
    }
}

// MARK: - Episodes

/// A season's own item isn't looked up, as only its number is needed: the id is the show's with that after it.
@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.tvSeason)
struct SiriSeason {
    static let defaultQuery = SiriSeasonQuery()

    let id: String

    var title: String
    var description: String?
    var premiereDate: Date?
    var castAndCrew: [SiriPerson]
    var images: [SiriImage]
    var trailers: [URL]
    var seasonNumber: String?
    var tvShow: SiriShow

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(tvShow.title)", subtitle: "S\(seasonNumber ?? "")")
    }

    init(show: SiriShow, number: Int) {
        id = "\(show.id)|\(number)"
        title = "\(show.title) S\(number)"
        description = nil
        premiereDate = nil
        castAndCrew = []
        images = show.images
        trailers = []
        seasonNumber = String(number)
        tvShow = show
    }

    static func parts(of id: String) -> (show: String, number: Int)? {
        let parts = id.split(separator: "|")
        guard parts.count == 2, let number = Int(parts[1]) else { return nil }
        return (String(parts[0]), number)
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct SiriSeasonQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SiriSeason] {
        var seasons: [SiriSeason] = []
        for (show, number) in identifiers.compactMap(SiriSeason.parts(of:)) {
            if let title = try await lookup().titles(ids: [show]).first {
                seasons.append(SiriSeason(show: SiriShow(title), number: number))
            }
        }
        return seasons
    }

    func entities(matching string: String) async throws -> [SiriSeason] {
        // A season said is the episode to go on with, from `SiriEpisodeQuery`.
        []
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppEntity(schema: .video.tvEpisode)
struct SiriEpisode {
    static let defaultQuery = SiriEpisodeQuery()

    let id: String

    var title: String
    var description: String?
    var premiereDate: Date?
    var castAndCrew: [SiriPerson]
    var images: [SiriImage]
    var trailers: [URL]
    var seasonNumber: String?
    var episodeNumber: String?
    var tvSeason: SiriSeason?
    var tvShow: SiriShow
    var duration: Duration?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(tvShow.title)", subtitle: "S\(seasonNumber ?? "") E\(episodeNumber ?? "")",
            image: images.first.map { .init(url: $0.url) }
        )
    }

    init(_ found: LibraryTitle) {
        id = found.id
        title = found.name
        // Not its description, which can tell what happens, and Siri could read out.
        description = nil
        premiereDate = found.released
        castAndCrew = []
        images = found.poster.map { [SiriImage(poster: $0)] } ?? []
        trailers = []
        seasonNumber = found.season.map(String.init)
        episodeNumber = found.episode.map(String.init)
        tvSeason = nil
        tvShow = SiriShow(id: found.showId ?? found.id, title: found.showName ?? found.name)
        duration = found.runtime.map { .seconds($0) }
    }
}

@available(iOS 27.3, tvOS 27.3, *)
struct SiriEpisodeQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SiriEpisode] {
        try await lookup().titles(ids: identifiers).map(SiriEpisode.init)
    }

    func entities(matching string: String) async throws -> [SiriEpisode] {
        try await answers(string).compactMap { if case .episode(let episode) = $0 { episode } else { nil } }
    }
}

// MARK: - Playing

@available(iOS 27.3, tvOS 27.3, *)
@UnionValue
enum SiriVideo {
    case movie(SiriMovie)
    case show(SiriShow)
    case season(SiriSeason)
    case episode(SiriEpisode)
}

/// The other half Apple asks for beside `playContent`: what to play for what was said.
@available(iOS 27.3, tvOS 27.3, *)
struct SiriVideoQuery: IntentValueQuery {
    func values(for input: VideoSearch) async throws -> [SiriVideo] {
        guard case .searchQuery(let said) = input.criteria else { return [] }
        return try await answers(said)
    }
}

private extension TitleLookup {
    @available(iOS 27.3, tvOS 27.3, *)
    func playLink(season id: String) async throws -> URL? {
        guard let (show, number) = SiriSeason.parts(of: id) else { return nil }
        guard let next = Self.next(in: try await episodes(ofShow: show, season: number)) else {
            return try await playLink(id: show, isShow: true)
        }
        return try await playLink(id: next.id, isShow: false)
    }
}

@available(iOS 27.3, tvOS 27.3, *)
@AppIntent(schema: .video.playContent)
struct PlayInAppIntent {
    var content: SiriVideo

    static var supportedModes: IntentModes { .foreground }

    @MainActor
    func perform() async throws -> some IntentResult {
        let link: URL?
        switch content {
        case .movie(let movie):
            if let search = TitleLookup.searchLink(id: movie.id) { link = search } else {
                link = try await lookup().playLink(id: movie.id, isShow: false)
            }
        case .show(let show): link = try await lookup().playLink(id: show.id, isShow: true)
        case .season(let season): link = try await lookup().playLink(season: season.id)
        case .episode(let episode): link = try await lookup().playLink(id: episode.id, isShow: false)
        }
        if let link { AppActions.run(.link(link)) }
        return .result()
    }
}
#endif
