import CoreSpotlight
import UniformTypeIdentifiers

/**
 * What's being watched, the favourites and the playlists' names, in the iPhone's own search, which opens a title's page in the app. The index
 * stays on the device. The page sends each list as it changes, and nothing as it signs out, which empties the index.
 */
@MainActor
final class Spotlight {
    static let shared = Spotlight()

    private static let batch = 10
    private static let continueKey = "continue.link"
    /// Not in backups, as the index isn't: a restored iPhone starts both again.
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("spotlight.json")

    private let index = CSSearchableIndex.default()
    private var titles: SpotlightTitles
    /// What the index holds isn't known, so it's emptied first.
    private var unknown: Bool
    private var running = false

    private init() {
        let kept = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(SpotlightTitles.self, from: $0) }
        titles = kept ?? SpotlightTitles()
        unknown = kept == nil
    }

    /// Plays the title last watched from where it stopped, for Siri's Continue Watching.
    static var continueLink: URL? {
        UserDefaults.standard.string(forKey: continueKey).flatMap { URL(string: $0) }
    }

    /// The page's `watch-next`: the home page's Continue watching, newest first. No rows at all once signed out.
    func watchNext(_ message: [String: Any]) {
        let items = message["items"] as? [[String: Any]]
        UserDefaults.standard.set(items?.first?["link"] as? String, forKey: Self.continueKey)
        titles.set(.watching, SpotlightTitles.titles(from: items))
        if JSON.strings(message["rows"]).isEmpty {
            titles.set(.favourites, [])
            titles.set(.playlists, [])
            LibraryAccountStore.keep(nil)
        }
        changed()
    }

    /// The page's `favourites`.
    func favourites(_ message: [String: Any]) {
        titles.set(.favourites, SpotlightTitles.titles(from: message["items"]))
        changed()
    }

    /// The page's `playlists`: their names alone.
    func playlists(_ message: [String: Any]) {
        titles.set(.playlists, SpotlightTitles.titles(from: message["items"]))
        changed()
    }

    private func changed() {
        // Not the demo server's (`DemoMode`).
        guard CSSearchableIndex.isIndexingAvailable(), DemoMode.address == nil, !running else { return }
        running = true
        Task {
            do {
                try await update()
            } catch {
                AppLog.warn("spotlight", error.localizedDescription)
            }
            running = false
        }
    }

    /// A few at a time, looking again after each, as the lists can change meanwhile.
    private func update() async throws {
        if unknown {
            try await index.deleteAllSearchableItems()
            unknown = false
        }
        while true {
            let (add, remove) = titles.changes
            guard !add.isEmpty || !remove.isEmpty else { return save() }
            if !remove.isEmpty {
                try await index.deleteSearchableItems(withIdentifiers: remove)
                titles.removed(remove)
            }
            let some = Array(add.prefix(Self.batch))
            if !some.isEmpty {
                let pictures = await Self.pictures(of: some)
                try await index.indexSearchableItems(some.map { Self.item($0, picture: pictures[$0.link]) })
                titles.added(some)
            }
            save()
        }
    }

    private func save() {
        try? JSONEncoder().encode(titles).write(to: Self.file, options: .atomic)
    }

    private static func item(_ title: SpotlightTitles.Title, picture: Data?) -> CSSearchableItem {
        let about = CSSearchableItemAttributeSet(contentType: .movie)
        about.title = title.title
        about.displayName = title.title
        about.contentDescription = title.detail
        about.thumbnailData = picture
        let item = CSSearchableItem(uniqueIdentifier: title.link, domainIdentifier: "titles", attributeSet: about)
        // It would go after a month otherwise.
        item.expirationDate = .distantFuture
        return item
    }

    private nonisolated static func pictures(of titles: [SpotlightTitles.Title]) async -> [String: Data] {
        await withTaskGroup(of: (String, Data?).self) { group in
            for title in titles {
                guard let url = title.image.flatMap({ URL(string: $0) }) else { continue }
                group.addTask {
                    let request = URLRequest(url: url, timeoutInterval: 10)
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return (title.link, nil) }
                    return (title.link, data)
                }
            }
            var pictures: [String: Data] = [:]
            for await (link, data) in group { pictures[link] = data }
            return pictures
        }
    }

    /// The link of a title picked in the search, or Search's with its words, from "Search in App" there.
    static func link(of activity: NSUserActivity) -> URL? {
        switch activity.activityType {
        case CSSearchableItemActionType:
            return (activity.userInfo?[CSSearchableItemActivityIdentifier] as? String).flatMap { URL(string: $0) }
        case CSQueryContinuationActionType:
            let words = activity.userInfo?[CSSearchQueryString] as? String ?? ""
            return URL(string: "\(PageStart.linkScheme)://\(AppActions.searchPlace(words))")
        default:
            return nil
        }
    }
}
