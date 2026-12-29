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
    return TitleLookup(account: account)
}

private func find(_ said: String, _ kinds: [TitleLookup.Kind]) async throws -> [LibraryTitle] {
    let titles = try await lookup().titles(named: said, of: kinds)
    // Not what was asked for, which is the person's own.
    AppLog.info("siri", "looked for \(kinds.map(\.rawValue).joined(separator: " and ")): \(titles.count) found")
    return titles
}

private func findEpisodes(_ said: String) async throws -> [LibraryTitle] {
    guard let asked = EpisodeRequest(said) else { return [] }
    let found = try await lookup().episodes(for: asked)
    AppLog.info("siri", "looked for \(asked.episode == nil ? "a season" : "an episode"): \(found.count) found")
    return found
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
    let year: Int?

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
            title: "\(title)", subtitle: year.map { "\(String($0))" }, image: images.first.map { .init(url: $0.url) }
        )
    }

    init(_ found: LibraryTitle) {
        id = found.id
        year = found.year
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
        try await lookup().titles(ids: identifiers).map(SiriMovie.init)
    }

    func entities(matching string: String) async throws -> [SiriMovie] {
        try await find(string, [.film]).map(SiriMovie.init)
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
        try await find(string, [.show]).map(SiriShow.init)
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
        guard let asked = EpisodeRequest(string), asked.episode == nil, let number = asked.season else { return [] }
        return try await lookup().shows(named: asked.show).map { SiriSeason(show: SiriShow($0), number: number) }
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
        guard EpisodeRequest(string)?.episode != nil else { return [] }
        return try await findEpisodes(string).map(SiriEpisode.init)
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
        // A season is the episode to go on with, as `PlayInAppIntent` plays it.
        let episodes = try await findEpisodes(said)
        if !episodes.isEmpty { return episodes.map { .episode(SiriEpisode($0)) } }
        return try await find(said, [.film, .show]).map { $0.isShow ? .show(SiriShow($0)) : .movie(SiriMovie($0)) }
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
        case .movie(let movie): link = try await lookup().playLink(id: movie.id, isShow: false)
        case .show(let show): link = try await lookup().playLink(id: show.id, isShow: true)
        case .season(let season): link = try await lookup().playLink(season: season.id)
        case .episode(let episode): link = try await lookup().playLink(id: episode.id, isShow: false)
        }
        if let link { AppActions.run(.link(link)) }
        return .result()
    }
}
#endif
