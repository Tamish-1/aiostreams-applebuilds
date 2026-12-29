import Foundation

/// Who is signed in, as the page tells it (`library-account`): Siri asks for titles with no page to ask.
struct LibraryAccount: Codable, Equatable {
    let server: String
    let user: String
    /// The `Authorization` header the page's own requests carry.
    let authorization: String

    init(server: String, user: String, authorization: String) {
        self.server = server
        self.user = user
        self.authorization = authorization
    }

    init?(_ message: [String: Any]) {
        guard let server = message["server"] as? String, let user = message["user"] as? String,
              let authorization = message["authorization"] as? String, URL(string: server)?.host != nil, !user.isEmpty
        else { return nil }
        self.init(server: server, user: user, authorization: authorization)
    }
}

/// A film, a show or an episode as the server lists it.
struct LibraryTitle: Equatable {
    let id: String
    let name: String
    let isShow: Bool
    let year: Int?
    let overview: String?
    let genres: [String]
    let rating: String?
    let released: Date?
    let runtime: TimeInterval?
    let poster: URL?
    /// Where it was stopped.
    let resumeMs: Int

    init?(_ item: [String: Any], server: String) {
        guard let id = item["Id"] as? String, !id.isEmpty, let name = item["Name"] as? String, !name.isEmpty else { return nil }
        self.id = id
        self.name = name
        isShow = item["Type"] as? String == "Series"
        year = (item["ProductionYear"] as? NSNumber)?.intValue
        overview = (item["Overview"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        genres = item["Genres"] as? [String] ?? []
        rating = item["OfficialRating"] as? String
        released = (item["PremiereDate"] as? String).flatMap(Self.date)
        runtime = (item["RunTimeTicks"] as? NSNumber).map { $0.doubleValue / 10_000_000 }.flatMap { $0 > 0 ? $0 : nil }
        let tag = (item["ImageTags"] as? [String: Any])?["Primary"] as? String
        poster = tag.flatMap {
            URL(string: "\(server)/Items/\(TitleLookup.encoded(id))/Images/Primary?maxWidth=200&tag=\(TitleLookup.encoded($0))")
        }
        let ticks = ((item["UserData"] as? [String: Any])?["PlaybackPositionTicks"] as? NSNumber)?.int64Value ?? 0
        resumeMs = Int(max(0, ticks / 10_000))
    }

    /// The day alone: servers write the time with more digits than the system's reader takes.
    private static func date(_ text: String) -> Date? {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: String(text.prefix(10)))
    }
}

/// Finds titles on the signed-in server for Siri, as the page's Search does.
struct TitleLookup {
    enum Kind: String { case film = "Movie", show = "Series" }

    /// Siri gives up on more, which it takes in one at a time with their posters.
    static let most = 4

    let account: LibraryAccount
    var load: (URLRequest) async throws -> Data = TitleLookup.fetch

    /// What was asked for by name: the titles called just that, else the server's first few.
    func titles(named said: String, of kinds: [Kind]) async throws -> [LibraryTitle] {
        let name = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // As the page's Search, which asks for nothing shorter.
        guard name.count >= 2 else { return [] }
        let found = try await search(name, kinds)
        let exact = Self.called(name, in: found)
        if !exact.isEmpty { return Array(exact.prefix(Self.most)) }
        // "Dune 1984", which no title is called; "Blade Runner 2049" is one, and found above.
        if let (rest, year) = Self.splitYear(name) {
            let dated = try await search(rest, kinds).filter { $0.year == year }
            let exact = Self.called(rest, in: dated)
            if !dated.isEmpty { return Array((exact.isEmpty ? dated : exact).prefix(Self.most)) }
        }
        return Array(found.prefix(Self.most))
    }

    func titles(ids: [String]) async throws -> [LibraryTitle] {
        guard !ids.isEmpty else { return [] }
        let found = try await items("/Items", ["Ids": ids.joined(separator: ","), "Fields": Self.fields])
        return ids.compactMap { id in found.first { $0.id == id } }
    }

    /// The page's link that plays a title from where it was stopped: a show's next episode, or its page where it has none.
    func playLink(id: String, isShow: Bool) async throws -> URL? {
        guard isShow else {
            let title = try await titles(ids: [id]).first
            return link("play", id, startMs: title?.resumeMs ?? 0)
        }
        // AIOMetadata's server can take 10 seconds to work it out.
        let next = try await items("/Shows/NextUp", ["SeriesId": id, "Limit": "1"], within: 20).first
        return next.map { link("play", $0.id, startMs: $0.resumeMs) } ?? link("item", id, startMs: 0)
    }

    private static let fields = "Overview,Genres"

    private func search(_ name: String, _ kinds: [Kind]) async throws -> [LibraryTitle] {
        try await items("/Items", [
            "SearchTerm": name, "Recursive": "true", "IncludeItemTypes": kinds.map(\.rawValue).joined(separator: ","),
            "Limit": "24", "Fields": Self.fields,
        ])
    }

    private func items(_ path: String, _ query: [String: String], within seconds: TimeInterval = 10) async throws -> [LibraryTitle] {
        let all = query.merging(["userId": account.user]) { mine, _ in mine }
        let text = all.sorted { $0.key < $1.key }.map { "\($0.key)=\(Self.encoded($0.value))" }.joined(separator: "&")
        guard let url = URL(string: "\(account.server)\(path)?\(text)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: seconds)
        request.setValue(account.authorization, forHTTPHeaderField: "Authorization")
        let answer = try JSONSerialization.jsonObject(with: try await load(request)) as? [String: Any]
        return ((answer?["Items"] as? [[String: Any]]) ?? []).compactMap { LibraryTitle($0, server: account.server) }
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func link(_ route: String, _ id: String, startMs: Int) -> URL? {
        let start = startMs > 0 ? "&start=\(startMs)" : ""
        return URL(string: "aiostreams://\(route)/\(Self.encoded(id))?server=\(Self.encoded(account.server))\(start)")
    }

    private static func called(_ name: String, in titles: [LibraryTitle]) -> [LibraryTitle] {
        let wanted = plain(name)
        return wanted.isEmpty ? [] : titles.filter { plain($0.name) == wanted }
    }

    /// Without case, accents or punctuation, which speech doesn't give.
    static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    static func splitYear(_ name: String) -> (rest: String, year: Int)? {
        let words = name.split(separator: " ")
        guard words.count > 1, let last = words.last?.trimmingCharacters(in: CharacterSet(charactersIn: "()")),
              last.count == 4, let year = Int(last), (1880...2100).contains(year) else { return nil }
        return (words.dropLast().joined(separator: " "), year)
    }

    static func encoded(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
}
