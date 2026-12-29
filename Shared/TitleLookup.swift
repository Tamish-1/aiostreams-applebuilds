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
    let isEpisode: Bool
    let isChannel: Bool
    let year: Int?
    let overview: String?
    let genres: [String]
    let rating: String?
    let released: Date?
    let runtime: TimeInterval?
    let poster: URL?
    /// Where it was stopped.
    let resumeMs: Int
    let watched: Bool
    /// An episode's season, and its number in it; a season's own number is the second.
    let season: Int?
    let episode: Int?
    let showId: String?
    let showName: String?
    /// A live channel's, as its list numbers it.
    let channelNumber: String?
    let favourite: Bool

    init?(_ item: [String: Any], server: String) {
        guard let id = item["Id"] as? String, !id.isEmpty, let name = item["Name"] as? String, !name.isEmpty else { return nil }
        self.id = id
        self.name = name
        isShow = item["Type"] as? String == "Series"
        isEpisode = item["Type"] as? String == "Episode"
        isChannel = item["Type"] as? String == "TvChannel"
        channelNumber = item["ChannelNumber"] as? String
        favourite = ((item["UserData"] as? [String: Any])?["IsFavorite"] as? NSNumber)?.boolValue ?? false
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
        watched = ((item["UserData"] as? [String: Any])?["Played"] as? NSNumber)?.boolValue ?? false
        season = (item["ParentIndexNumber"] as? NSNumber)?.intValue
        episode = (item["IndexNumber"] as? NSNumber)?.intValue
        showId = item["SeriesId"] as? String
        showName = item["SeriesName"] as? String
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

/// "Smallville season 2 episode 1", "S2E1 of Smallville" or "season two of Smallville", taken apart.
struct EpisodeRequest: Equatable {
    let show: String
    /// Nil where only the episode was said, which says enough for a show with one season.
    let season: Int?
    /// Nil for a whole season.
    let episode: Int?

    static let words = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
        "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
    ]
    private static let number = "(\\d{1,4}|" + words.sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    // English, and what Spanish, Portuguese, Italian, French and German say.
    private static let seasonWord = "(?:season|series|temporada|stagione|saison|staffel)"
    private static let episodeWord = "(?:episode|ep|episodio|episódio|épisode|folge|capítulo|capitulo)"

    init?(_ said: String) {
        var rest = said
        var season: Int?, episode: Int?
        if let short = Self.take("\\bs(\\d{1,3})\\s*e(\\d{1,4})\\b", from: &rest) {
            (season, episode) = (short.first, short.last)
        } else {
            season = Self.take("\\b\(Self.seasonWord)\\s+\(Self.number)\\b", from: &rest)?.first
                ?? Self.take("\\b(?:the\\s+)?\(Ordinal.pattern)\\s+season\\b", from: &rest)?.first
            episode = Self.take("\\b\(Self.episodeWord)\\s+\(Self.number)\\b", from: &rest)?.first
            if episode == nil, let first = Self.take("\\b(?:the\\s+)?(?:very\\s+)?\(Ordinal.pattern)\\s+episode\\b", from: &rest)?.first {
                episode = first
                // A show's very first; another without its season needs the show to have only one.
                if season == nil, first == 1 { season = 1 }
            }
        }
        guard season != nil || episode != nil else { return nil }
        // What joined them to the show's name: "episode 1 of season 2 of Smallville".
        let joins: Set<String> = ["of", "from", "in", "and", "de", "di", "da", "do", "von", "the"]
        var name = rest.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init).filter { $0 != "-" }
        // "the" only after another: The Office keeps its own.
        while let first = name.first?.lowercased(), joins.contains(first), first != "the" { name.removeFirst() }
        while let last = name.last?.lowercased(), joins.contains(last) { name.removeLast() }
        guard !name.isEmpty else { return nil }
        show = name.joined(separator: " ")
        self.season = season
        self.episode = episode
    }

    /// The numbers the pattern finds, taking it out of the text.
    private static func take(_ pattern: String, from text: inout String) -> [Int]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text) else { return nil }
        let numbers = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text) }.compactMap { range -> Int? in
            let said = text[range].lowercased()
            return Int(said) ?? words.firstIndex(of: said).map { $0 + 1 } ?? Ordinal.number(said)
        }
        text.replaceSubrange(whole, with: " ")
        return numbers.isEmpty ? nil : numbers
    }
}

/// "First", "2nd" and the like.
enum Ordinal {
    private static let words = [
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth",
    ]
    static let pattern = "(\\d{1,2}(?:st|nd|rd|th)|" + words.joined(separator: "|") + ")"

    static func number(_ said: String) -> Int? {
        words.firstIndex(of: said.lowercased()).map { $0 + 1 } ?? Int(said.prefix { $0.isNumber })
    }
}

/// "The first Scream movie", "the second film in the Dune series" and "the latest Scream movie", taken apart.
struct SequelRequest: Equatable {
    let series: String
    /// Nil for the latest.
    let number: Int?

    init(series: String, number: Int?) {
        self.series = series
        self.number = number
    }

    init?(_ said: String) {
        let which = "(?:the\\s+)?(?:very\\s+)?(?:\(Ordinal.pattern)|(original)|(latest|newest|last|new|most recent))"
        for pattern in [
            "^\(which)\\s+(\\S.*?)\\s+(?:movie|film)$",
            "^\(which)\\s+(?:movie|film)\\s+(?:of|in|from)\\s+(?:the\\s+)?(\\S.*?)(?:\\s+(?:series|franchise|movies|films|saga|trilogy))?$",
        ] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)) else { continue }
            let part = { (at: Int) in Range(match.range(at: at), in: said).map { String(said[$0]) } }
            guard let name = part(4) else { continue }
            series = name
            number = part(1).flatMap(Ordinal.number) ?? (part(2) == nil ? nil : 1)
            return
        }
        return nil
    }
}

/// "Channel 7", "channel ABC" and "ABC channel", taken apart.
struct ChannelRequest: Equatable {
    /// A number or a name.
    let channel: String
    let isNumber: Bool

    init?(_ said: String) {
        let words = said.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        let lower = words.map { $0.lowercased() }
        let from = lower.first == "the" ? 1 : 0
        guard words.count - from >= 2 else { return nil }
        let rest: [String]
        if lower[from] == "channel" {
            rest = Array(words[(from + (lower[from + 1] == "number" ? 2 : 1))...])
        } else if lower.last == "channel" {
            rest = Array(words[from..<(words.count - 1)])
        } else { return nil }
        guard !rest.isEmpty else { return nil }
        let name = rest.joined(separator: " ")
        let number = rest.count == 1 ? EpisodeRequest.words.firstIndex(of: name.lowercased()).map { String($0 + 1) } ?? name : name
        isNumber = number.range(of: "^\\d+([.-]\\d+)?$", options: .regularExpression) != nil
        channel = isNumber ? number : name
    }
}

/// Finds titles on the signed-in server for Siri, as the page's Search does.
struct TitleLookup {
    enum Kind: String { case film = "Movie", show = "Series", channel = "TvChannel" }

    /// Siri gives up on more, which it takes in one at a time with their posters.
    static let most = 4

    let account: LibraryAccount
    var load: (URLRequest) async throws -> Data = TitleLookup.fetch

    /// What was asked for by name: the titles called just that, else the server's first few.
    func titles(named said: String, of kinds: [Kind]) async throws -> [LibraryTitle] {
        Array(try await all(named: said, of: kinds).prefix(Self.most))
    }

    private func all(named said: String, of kinds: [Kind]) async throws -> [LibraryTitle] {
        let name = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // As the page's Search, which asks for nothing shorter.
        guard name.count >= 2 else { return [] }
        let found = try await search(name, kinds)
        // First, as "The Lego Movie", "The Truman Show" and "Blade Runner 2049" are called just that.
        let exact = Self.called(name, in: found)
        if !exact.isEmpty { return exact }
        // An episode's words, which `episodes(for:)` is for: whatever else the server finds isn't it.
        if let asked = EpisodeRequest(name) {
            // But for a film with an episode's number and no season's, as "Star Wars Episode 4".
            return asked.season != nil ? [] : found.filter { !$0.isShow && Self.plain($0.name).contains("episode") }
        }
        // "The Fargo movie", "the show Fargo".
        if let (rest, kind) = Self.splitKind(name) {
            let ofKind = kinds.contains(kind) ? try await all(named: rest, of: [kind]) : []
            if !ofKind.isEmpty || !kinds.contains(kind) { return ofKind }
        }
        // "Dune 1984".
        if let (rest, year) = Self.splitYear(name) {
            let dated = try await all(named: rest, of: kinds).filter { $0.year == year }
            if !dated.isEmpty { return dated }
        }
        return found
    }

    /// The episode asked for, in each show called that; for a whole season, the one to go on with.
    func episodes(for asked: EpisodeRequest) async throws -> [LibraryTitle] {
        var found: [LibraryTitle] = []
        // Without a season, only a show called just that: "Star Wars Episode 4" is no show's.
        let shows = try await shows(named: asked.show, exactly: asked.season == nil)
        for show in shows {
            var number = asked.season
            if number == nil { number = try await onlySeason(ofShow: show.id) }
            guard let number else { continue }
            let season = try await episodes(ofShow: show.id, season: number)
            let one = asked.episode.map { number in season.first { $0.episode == number } } ?? Self.next(in: season)
            if let one { found.append(one) }
        }
        return found
    }

    /// The shows called that, or the server's first where none is; "Smallville's season 2" is Smallville's too.
    func shows(named name: String, exactly: Bool = false) async throws -> [LibraryTitle] {
        let found = try await titles(named: name, of: [.show])
        let exact = Self.called(name, in: found)
        if !exact.isEmpty { return exact }
        if let (rest, kind) = Self.splitKind(name), kind == .show { return try await shows(named: rest, exactly: exactly) }
        for end in ["'s", "’s"] where name.lowercased().hasSuffix(end) {
            return try await shows(named: String(name.dropLast(2)), exactly: exactly)
        }
        return exactly ? [] : Array(found.prefix(1))
    }

    /// The show's season where it has one alone, its specials aside.
    private func onlySeason(ofShow id: String) async throws -> Int? {
        let seasons = try await items("/Shows/\(Self.encoded(id))/Seasons", [:], within: 20).compactMap(\.episode).filter { $0 > 0 }
        return seasons.count == 1 ? seasons[0] : nil
    }

    func episodes(ofShow id: String, season: Int) async throws -> [LibraryTitle] {
        try await items("/Shows/\(Self.encoded(id))/Episodes", ["Season": String(season)], within: 20)
            .filter { $0.season == nil || $0.season == season }
    }

    /// The first one not watched, else the first.
    static func next(in season: [LibraryTitle]) -> LibraryTitle? {
        season.first { !$0.watched } ?? season.first
    }

    /**
     * Everything that what was said can mean, a few at most: a film, a show, an episode or a live channel. With
     * `firstOfSeries`, a name several films have is the first of their series, where they are one: Scream is 1996's.
     */
    func matches(for said: String, firstOfSeries: Bool = false) async throws -> [LibraryTitle] {
        let name = said.trimmingCharacters(in: .whitespacesAndNewlines)
        if let asked = EpisodeRequest(name) {
            let found = try await episodes(for: asked)
            return found.isEmpty ? try await titles(named: name, of: [.film]) : Array(found.prefix(Self.most))
        }
        if let asked = SequelRequest(name) {
            let found = try await films(for: asked, said: name)
            if !found.isEmpty { return Array(found.prefix(Self.most)) }
            // Nor is it whatever else the server finds.
            return Array(Self.called(name, in: try await all(named: name, of: [.film, .show])).prefix(Self.most))
        }
        // At once, so a channel list doesn't hold a film up; and a server without one, or a slow one, only has none.
        async let live = try? channels(named: name)
        let named = try await all(named: name, of: [.film, .show])
        let (channel, sure) = await live ?? (nil, false)
        let exact = Self.called(name, in: named)
        if firstOfSeries, channel == nil, named.count > 1 {
            let kind = Self.splitKind(name)
            let series = exact.isEmpty && kind?.kind == .film ? kind?.rest ?? name : name
            // A show of that name doesn't matter where the films are a series, as Scream's; one film and a show are a choice.
            if Self.called(series, in: named).filter({ !$0.isShow }).count > 1 {
                let first = try await films(for: SequelRequest(series: series, number: 1), said: series)
                if first.count == 1 { return first }
            }
        }
        guard let channel else {
            // A channel that isn't there isn't whatever else the server finds, but may be a title: Channel Zero.
            return Array((ChannelRequest(name) == nil ? named : exact).prefix(Self.most))
        }
        // "Channel 7", and a network's name: films are called ABC and Fox too, though not many ask for those.
        if sure || (exact.isEmpty && Self.splitKind(name) == nil) || Self.isNetwork(name) { return [channel] }
        return exact.isEmpty ? Array(named.prefix(Self.most)) : Array((exact + [channel]).prefix(Self.most))
    }

    /// The film asked for in a series. More than one where it isn't sure, for the person to pick.
    private func films(for asked: SequelRequest, said: String) async throws -> [LibraryTitle] {
        var found = try await search(asked.series, [.film])
        // What tells the first film from others of its name, where a full page left it out.
        if !found.contains(where: { Self.part(of: $0.name, in: asked.series) == .number(2) }) {
            found += try await search("\(asked.series) 2", [.film]).filter { film in !found.contains { $0.id == film.id } }
        }
        let one = Self.sequels(of: asked.series, number: asked.number, in: found)
        // "The Last Starfighter movie" is a film called that, and "the first Purge movie" may be The First Purge.
        guard let (rest, _) = Self.splitKind(said) else { return one }
        let named = Self.called(rest, in: found.isEmpty ? try await search(rest, [.film]) : found)
        return one + named.filter { film in !one.contains { $0.id == film.id } }
    }

    /**
     * The films of a series, by name and year, as the servers don't say which are: a film has the series' name, alone, with a
     * number or with a subtitle. Of those with the name alone, as Scream is from 1981, 1996 and 2022, the first is the last
     * before the second film.
     */
    static func sequels(of series: String, number: Int?, in found: [LibraryTitle], today: Date = Date()) -> [LibraryTitle] {
        let films = found.compactMap { film in
            film.isShow || film.year == nil ? nil : part(of: film.name, in: series).map { (film: film, part: $0, year: film.year ?? 0) }
        }.filter { $0.film.released.map { $0 <= today } ?? true }
        let alone = films.filter { $0.part == .alone }
        let second = films.filter { $0.part == .number(2) }.map(\.year).min()
        // Where films have numbers, one with other words after the name is another film: Scream Queen.
        let numbered = films.contains { if case .number = $0.part { true } else { false } }
        let after = films.filter { $0.part != .alone && !(numbered && $0.part == .words) }
        let next = second ?? after.map(\.year).min()
        let first = alone.filter { film in next.map { film.year <= $0 } ?? true }.max { $0.year < $1.year }
        // Two of one name with no second film to tell them by, as The Avengers and Fast & Furious.
        if number == 1, second == nil, alone.count > 1 { return alone.sorted { $0.year < $1.year }.map(\.film) }
        let start = first?.year ?? after.map(\.year).min() ?? 0
        let all = (alone + after).filter { $0.year >= start }.sorted { $0.year < $1.year }
        guard let number else { return all.last.map { [$0.film] } ?? [] }
        if number == 1 { return (first ?? all.first).map { [$0.film] } ?? [] }
        if let one = all.first(where: { $0.part == .number(number) }) { return [one.film] }
        return all.count >= number ? [all[number - 1].film] : []
    }

    enum SeriesPart: Equatable { case alone, number(Int), subtitle, words }

    /// What a film's name has after its series'; nil for one of another name.
    static func part(of film: String, in series: String) -> SeriesPart? {
        let words = { (text: String) in
            text.replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: ":", with: " : ")
                .split { $0.isWhitespace || $0 == "-" || $0 == "–" }.map(String.init)
                .filter { $0.lowercased() != "the" && ($0 == ":" || !plain($0).isEmpty) }
        }
        var rest = words(film)
        let wanted = words(series).filter { $0 != ":" }
        guard !wanted.isEmpty else { return nil }
        for word in wanted {
            // The series' own, as in Mission: Impossible.
            if rest.first == ":" { rest.removeFirst() }
            guard let next = rest.first, plain(next) == plain(word) else { return nil }
            rest.removeFirst()
        }
        guard !rest.isEmpty else { return .alone }
        let subtitle = rest[0] == ":"
        rest.removeAll { $0 == ":" }
        if let first = rest.first?.lowercased(), ["part", "chapter", "volume", "vol."].contains(first), rest.count > 1 { rest.removeFirst() }
        let romans = ["ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi", "xii"]
        if let said = rest.first?.lowercased() {
            if let digits = Int(said), digits < 30 { return .number(digits) }
            if let roman = romans.firstIndex(of: said) { return .number(roman + 2) }
            if let word = EpisodeRequest.words.firstIndex(of: said), rest.count == 1 { return .number(word + 1) }
        }
        return subtitle ? .subtitle : .words
    }

    /// The channel of that name or number, and whether a channel was asked for in so many words.
    func channels(named name: String) async throws -> (LibraryTitle?, sure: Bool) {
        let asked = ChannelRequest(name)
        // One that is called that comes first: Channel 4, Disney Channel. Without "the", which a server would look for too.
        async let byName = search(Self.withoutThe(name), [.channel])
        let other = asked == nil ? [] : try await search(asked!.channel, [.channel]).filter(\.isChannel)
        let found = try await byName.filter(\.isChannel)
        if let one = Self.best(of: found.filter { Self.isChannel($0, called: name) }) { return (one, asked != nil) }
        guard let asked else { return (nil, false) }
        let meant = asked.isNumber
            ? other.filter { $0.channelNumber == asked.channel }
            : other.filter { Self.isChannel($0, called: asked.channel) }
        return (Self.best(of: meant), true)
    }

    /// Of the same channel listed more than once, as in HD and 4K: a favourite, else the first.
    private static func best(of channels: [LibraryTitle]) -> LibraryTitle? {
        channels.first { $0.favourite } ?? channels.first
    }

    /// As it's listed, or without what lists put around a name: "US: ABC HD" is ABC.
    static func isChannel(_ channel: LibraryTitle, called name: String) -> Bool {
        let wanted = plain(withoutThe(name))
        guard !wanted.isEmpty else { return false }
        if plain(withoutThe(channel.name)) == wanted { return true }
        var bare = channel.name.replacingOccurrences(
            of: "^\\s*(?:[\\[(|]\\s*[A-Za-z]{2,3}\\s*[\\])|]|[A-Za-z]{2,3}\\s*[:|]|[A-Z]{2,3}\\s+[-–]\\s)\\s*", with: "", options: .regularExpression)
        bare = bare.replacingOccurrences(
            of: "(?i)[\\[(]?\\b(?:fhd|uhd|hd|sd|4k|8k|hevc|h\\.?26[45]|raw|1080[pi]|720p|2160p|50 ?fps|60 ?fps)\\b[\\])]?", with: " ",
            options: .regularExpression)
        return plain(withoutThe(bare.trimmingCharacters(in: .whitespaces))) == wanted
    }

    private static let networks: Set<String> = [
        "abc", "nbc", "cbs", "fox", "pbs", "cw", "cnn", "msnbc", "cnbc", "espn", "tnt", "tbs", "hbo", "amc", "usa", "fx", "tlc", "mtv",
        "bet", "bravo", "syfy", "showtime", "starz", "bbc", "itv", "sky", "dazn", "cbc", "ctv", "tsn", "tf1", "rtl", "zdf", "ard", "rai",
    ]

    /// By its first word, as "ESPN 2" and "Fox News"; it's asked only of a name some channel has.
    private static func isNetwork(_ name: String) -> Bool {
        withoutThe(name).lowercased().split(separator: " ").first.map { networks.contains(String($0)) } ?? false
    }

    /// What was said beside a title, for the log, which has no titles: a year, "movie", "the first" and the like.
    static func manner(of said: String) -> String {
        let words = said.trimmingCharacters(in: .whitespacesAndNewlines)
        var manner: [String] = []
        if let asked = EpisodeRequest(words) { manner.append(asked.episode == nil ? "a season" : "an episode") }
        if let asked = SequelRequest(words) { manner.append(asked.number.map { "number \($0) of a series" } ?? "the latest of a series") }
        if ChannelRequest(words) != nil { manner.append("a channel") }
        if let (_, kind) = splitKind(words) { manner.append(kind == .film ? "a film" : "a show") }
        if splitYear(words) != nil { manner.append("a year") }
        return manner.isEmpty ? "a name alone" : manner.joined(separator: ", ")
    }

    /// The words to search the app for where several are meant: a title alone, without "the movie".
    static func searchWords(for said: String, found: [LibraryTitle]) -> String {
        let words = said.trimmingCharacters(in: .whitespacesAndNewlines)
        if let asked = EpisodeRequest(words) { return asked.show }
        if let asked = SequelRequest(words) { return asked.series }
        return called(words, in: found).isEmpty ? splitKind(words)?.rest ?? words : words
    }

    /// The id of what stands for those words, as Siri asks for one.
    static func searchId(_ words: String) -> String { "search|" + words }

    /// The link to the app's Search with the words such an id has; nil for a title's.
    static func searchLink(id: String) -> URL? {
        guard id.hasPrefix("search|") else { return nil }
        return URL(string: "aiostreams://search?q=\(encoded(String(id.dropFirst(7))))")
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
            "Limit": kinds == [.channel] ? "100" : "24", "Fields": Self.fields,
        ])
    }

    private func items(_ path: String, _ query: [String: String], within seconds: TimeInterval = 10) async throws -> [LibraryTitle] {
        let all = query.merging(["userId": account.user]) { mine, _ in mine }
        let text = all.sorted { $0.key < $1.key }.map { "\($0.key)=\(Self.encoded($0.value))" }.joined(separator: "&")
        guard let url = URL(string: "\(account.server)\(path)?\(text)") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: seconds)
        request.setValue(account.authorization, forHTTPHeaderField: "Authorization")
        let answer = try JSONSerialization.jsonObject(with: try await load(request)) as? [String: Any]
        let titles = ((answer?["Items"] as? [[String: Any]]) ?? []).compactMap { LibraryTitle($0, server: account.server) }
        // A film or show two catalogs have under ids of their own is one, not two to choose from.
        var known = Set<String>()
        return titles.filter { title in
            guard !title.isEpisode, !title.isChannel, let year = title.year, query["Ids"] == nil else { return true }
            return known.insert("\(title.isShow)|\(Self.plain(title.name))|\(year)").inserted
        }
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
        let wanted = plain(withoutThe(name))
        return wanted.isEmpty ? [] : titles.filter { plain(withoutThe($0.name)) == wanted }
    }

    /// Without case, accents or punctuation, which speech doesn't give.
    static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    /// People leave it out of a title, and put it before one: "the Fargo movie".
    private static func withoutThe(_ name: String) -> String {
        name.lowercased().hasPrefix("the ") ? String(name.dropFirst(4)) : name
    }

    /// "the Fargo movie", "Fargo the TV show" and "the film Fargo": the title, and which kind was said.
    static func splitKind(_ name: String) -> (rest: String, kind: Kind)? {
        // English, and what Spanish, Portuguese, Italian, French and German say.
        let kinds: [(Kind, String)] = [
            (.film, "movie|film|filme|pel[ií]cula"),
            (.show, "(?:tv |television )?(?:show|series)|s[eé]rie|serie tv"),
        ]
        for (kind, words) in kinds {
            for pattern in ["^(.*\\S),?\\s+(?:the\\s+)?(?:\(words))$", "^(?:the\\s+)?(?:\(words))\\s+(?:called\\s+|named\\s+)?(\\S.*)$"] {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                      let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
                      let title = Range(match.range(at: 1), in: name) else { continue }
                let rest = withoutThe(String(name[title]))
                if !rest.isEmpty, rest.lowercased() != "the" { return (rest, kind) }
            }
        }
        return nil
    }

    /// The year said last, or first: "Dune 1984", "the 1984 Dune".
    static func splitYear(_ name: String) -> (rest: String, year: Int)? {
        let words = withoutThe(name).split(separator: " ")
        guard words.count > 1 else { return nil }
        for (word, rest) in [(words[words.count - 1], words.dropLast()), (words[0], words.dropFirst())] {
            let said = word.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            if said.count == 4, let year = Int(said), (1880...2100).contains(year) { return (rest.joined(separator: " "), year) }
        }
        return nil
    }

    static func encoded(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
}
