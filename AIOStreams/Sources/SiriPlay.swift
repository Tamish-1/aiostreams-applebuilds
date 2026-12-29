// iOS 27.3's SDK has the video actions; scripts/make-ipa.sh sets this where the build has it.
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

// MARK: - What the schemas are made of

@available(iOS 27.3, *)
@AppEnum(schema: .video.imageType)
enum SiriImageType: String {
    case standardPoster, widePoster, hero, headshot, logo

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .standardPoster: "Poster", .widePoster: "Wide Poster", .hero: "Hero Image", .headshot: "Headshot", .logo: "Logo",
    ]
}

@available(iOS 27.3, *)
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

@available(iOS 27.3, *)
struct SiriImageQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SiriImage] {
        identifiers.compactMap { URL(string: $0).map(SiriImage.init(poster:)) }
    }
}

@available(iOS 27.3, *)
@AppEnum(schema: .video.personRole)
enum SiriPersonRole: String {
    case actor, director, producer, writer, creator, executiveProducer, other

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .actor: "Actor", .director: "Director", .producer: "Producer", .writer: "Writer", .creator: "Creator",
        .executiveProducer: "Executive Producer", .other: "Other",
    ]
}

/// The schemas name it, but no title here has any: each one makes Siri's answer slower.
@available(iOS 27.3, *)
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

@available(iOS 27.3, *)
struct SiriPersonQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SiriPerson] { [] }
}

// MARK: - Films and shows

@available(iOS 27.3, *)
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

@available(iOS 27.3, *)
struct SiriMovieQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SiriMovie] {
        try await lookup().titles(ids: identifiers).map(SiriMovie.init)
    }

    func entities(matching string: String) async throws -> [SiriMovie] {
        try await find(string, [.film]).map(SiriMovie.init)
    }
}

@available(iOS 27.3, *)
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
}

@available(iOS 27.3, *)
struct SiriShowQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [SiriShow] {
        try await lookup().titles(ids: identifiers).map(SiriShow.init)
    }

    func entities(matching string: String) async throws -> [SiriShow] {
        try await find(string, [.show]).map(SiriShow.init)
    }
}

// MARK: - Playing

@available(iOS 27.3, *)
@UnionValue
enum SiriVideo {
    case movie(SiriMovie)
    case show(SiriShow)
}

/// The other half Apple asks for beside `playContent`: what to play for what was said.
@available(iOS 27.3, *)
struct SiriVideoQuery: IntentValueQuery {
    func values(for input: VideoSearch) async throws -> [SiriVideo] {
        guard case .searchQuery(let said) = input.criteria else { return [] }
        return try await find(said, [.film, .show]).map { $0.isShow ? .show(SiriShow($0)) : .movie(SiriMovie($0)) }
    }
}

@available(iOS 27.3, *)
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
        }
        if let link { AppActions.run(.link(link)) }
        return .result()
    }
}
#endif
