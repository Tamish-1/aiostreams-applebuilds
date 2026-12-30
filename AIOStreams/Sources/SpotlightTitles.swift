import Foundation

/// The titles the page has for the iPhone's own search, and which of them the search has already.
struct SpotlightTitles: Codable, Equatable {
    struct Title: Codable, Equatable {
        /// Opens its page; the search knows it by this.
        let link: String
        let title: String
        /// An episode's season and number, or a film's or show's year.
        let detail: String?
        let image: String?
    }

    enum List: String, Codable { case watching, favourites, playlists }

    private(set) var watching: [Title] = []
    private(set) var favourites: [Title] = []
    private(set) var playlists: [Title] = []
    /// By link, as the search was last given them.
    private(set) var indexed: [String: Title] = [:]

    mutating func set(_ list: List, _ titles: [Title]) {
        switch list {
        case .watching: watching = titles
        case .favourites: favourites = titles
        case .playlists: playlists = titles
        }
    }

    /// What the search lacks or has otherwise, and the links it has that are in none of the lists now.
    var changes: (add: [Title], remove: [String]) {
        var wanted: [String: Title] = [:], order: [Title] = []
        // One in both is told once, as what's being watched.
        for title in watching + favourites + playlists where wanted.updateValue(wanted[title.link] ?? title, forKey: title.link) == nil {
            order.append(title)
        }
        return (order.filter { indexed[$0.link] != $0 }, indexed.keys.filter { wanted[$0] == nil }.sorted())
    }

    mutating func added(_ titles: [Title]) {
        for title in titles { indexed[title.link] = title }
    }

    mutating func removed(_ links: [String]) {
        for link in links { indexed[link] = nil }
    }

    /// The page's items: its `watch-next` list's, as the Apple TV's Top Shelf gets, its `favourites` or its `playlists`.
    static func titles(from items: Any?) -> [Title] {
        ((items as? [[String: Any]]) ?? []).compactMap { item in
            guard let link = (item["pageLink"] ?? item["link"]) as? String, let title = item["title"] as? String,
                  !title.isEmpty else { return nil }
            var detail = item["detail"] as? String ?? (item["year"] as? NSNumber).map { "\($0.intValue)" }
            if let episode = (item["episode"] as? NSNumber)?.intValue {
                // Not its name, which can tell what happens.
                detail = "S\((item["season"] as? NSNumber)?.intValue ?? 0) E\(episode)"
            }
            return Title(link: link, title: title, detail: detail, image: item["poster"] as? String)
        }
    }
}
