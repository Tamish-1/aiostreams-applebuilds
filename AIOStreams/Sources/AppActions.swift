import AppIntents

/// What Siri, the Shortcuts app, Spotlight and the Action button ask of the app, held until it has a window to do it in.
@MainActor
enum AppActions {
    enum Action {
        /// An `aiostreams://` link, which the page opens.
        case link(URL)
        case reloadWithoutCSS
    }

    /// The scene's, as it connects.
    static var perform: ((Action) -> Void)? {
        didSet {
            guard let perform else { return }
            let held = waiting
            waiting.removeAll()
            held.forEach(perform)
        }
    }
    private static var waiting: [Action] = []

    static func run(_ action: Action) {
        if let perform { perform(action) } else { waiting.append(action) }
    }

    /// The page's `to` a place it has a link for.
    static func open(_ place: String) {
        if let link = URL(string: "\(PageStart.linkScheme)://\(place)") { run(.link(link)) }
    }

    /// The page's own place of that name: Siri gives Search what no other action takes, "favorites" among it.
    nonisolated static func place(named said: String) -> String? {
        var name = said.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for start in ["my ", "the "] where name.hasPrefix(start) { name = String(name.dropFirst(start.count)) }
        switch name {
        case "favorites", "favourites", "favorite", "favourite": return "favourites"
        case "downloads": return "downloads"
        case "playlists": return "playlists"
        case "calendar": return "calendar"
        case "activity": return "activity"
        case "live tv", "live television", "live": return "live"
        default: return nil
        }
    }

    /// Search's link with the words in it, encoded whole: the page decodes them once.
    nonisolated static func searchPlace(_ term: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return "search?q=" + (term.addingPercentEncoding(withAllowedCharacters: plain) ?? "")
    }
}

private enum ActionProblem: Error, CustomLocalizedStringResourceConvertible {
    case nothingToContinue

    var localizedStringResource: LocalizedStringResource { "There's nothing to continue watching." }
}

struct ContinueWatchingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Watching"
    static let description = IntentDescription("Plays the last film or show you were watching, from where you stopped.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let link = Spotlight.continueLink else { throw ActionProblem.nothingToContinue }
        AppActions.run(.link(link))
        return .result()
    }
}

struct SearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search"
    static let description = IntentDescription("Searches for a film, a show or a person.")
    static let openAppWhenRun = true

    @Parameter(title: "Search for", requestValueDialog: "What do you want to search for?")
    var term: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search for \(\.$term)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open(AppActions.searchPlace(term))
        return .result()
    }
}

// Xcode 26, which the workflow can still be run with, has no such schema.
#if compiler(>=6.4)
/// The system's own search action, which gives Siri with Apple Intelligence the words said along with the app's name
/// ("Search AIOStreams for Dune"). `SearchIntent` asks for them, as a shortcut's phrase can't hold free text.
@available(iOS 27.0, *)
@AppIntent(schema: .system.searchInApp)
struct SearchInAppIntent: ShowInAppSearchResultsIntent {
    static let searchScopes: [StringSearchScope] = [.general]

    @Parameter
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open(AppActions.place(named: criteria.term) ?? AppActions.searchPlace(criteria.term))
        return .result()
    }
}
#endif

struct OpenLiveTVIntent: AppIntent {
    static let title: LocalizedStringResource = "Live TV"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open("live")
        return .result()
    }
}

struct OpenFavoritesIntent: AppIntent {
    static let title: LocalizedStringResource = "Favorites"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open("favourites")
        return .result()
    }
}

struct OpenDownloadsIntent: AppIntent {
    static let title: LocalizedStringResource = "Downloads"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open("downloads")
        return .result()
    }
}

struct OpenPlaylistsIntent: AppIntent {
    static let title: LocalizedStringResource = "Playlists"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open("playlists")
        return .result()
    }
}

struct OpenCalendarIntent: AppIntent {
    static let title: LocalizedStringResource = "Calendar"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open("calendar")
        return .result()
    }
}

struct OpenActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "Activity"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.open("activity")
        return .result()
    }
}

struct ReloadWithoutCSSIntent: AppIntent {
    static let title: LocalizedStringResource = "Reload without custom CSS"
    static let description = IntentDescription("Starts the app's page again with every theme off, for this visit.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppActions.run(.reloadWithoutCSS)
        return .result()
    }
}

/// Ready in Siri, Spotlight and the Shortcuts app without being set up. The phrases' translations are in each language's
/// AppShortcuts.strings. Siri AI takes "Open favorites in AIOStreams" for opening the app, so there are phrases without
/// Open. What else Siri hears the app's name as is in project.yml (`INAlternativeAppNames`).
struct SiriShortcuts: AppShortcutsProvider {
    /// Spotlight shows only the first few beside the app. iOS takes ten at most.
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueWatchingIntent(),
            phrases: ["Continue watching in \(.applicationName)", "Resume \(.applicationName)"],
            shortTitle: "Continue Watching",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: OpenFavoritesIntent(),
            phrases: [
                "Open favorites in \(.applicationName)", "Show favorites in \(.applicationName)",
                "Go to favorites in \(.applicationName)",
            ],
            shortTitle: "Favorites",
            systemImageName: "heart"
        )
        AppShortcut(
            intent: OpenDownloadsIntent(),
            phrases: [
                "Open downloads in \(.applicationName)", "Show downloads in \(.applicationName)",
                "Go to downloads in \(.applicationName)",
            ],
            shortTitle: "Downloads",
            systemImageName: "arrow.down.circle"
        )
        AppShortcut(
            intent: SearchIntent(),
            phrases: ["Search \(.applicationName)", "Search in \(.applicationName)"],
            shortTitle: "Search",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: OpenLiveTVIntent(),
            phrases: [
                "Open Live TV in \(.applicationName)", "Show Live TV in \(.applicationName)",
                "Go to Live TV in \(.applicationName)",
            ],
            shortTitle: "Live TV",
            systemImageName: "tv"
        )
        AppShortcut(
            intent: OpenPlaylistsIntent(),
            phrases: [
                "Open playlists in \(.applicationName)", "Show playlists in \(.applicationName)",
                "Go to playlists in \(.applicationName)",
            ],
            shortTitle: "Playlists",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: OpenCalendarIntent(),
            phrases: [
                "Open calendar in \(.applicationName)", "Show calendar in \(.applicationName)",
                "Go to calendar in \(.applicationName)",
            ],
            shortTitle: "Calendar",
            systemImageName: "calendar"
        )
        AppShortcut(
            intent: OpenActivityIntent(),
            phrases: [
                "Open activity in \(.applicationName)", "Show activity in \(.applicationName)",
                "Go to activity in \(.applicationName)",
            ],
            shortTitle: "Activity",
            systemImageName: "clock.arrow.circlepath"
        )
        AppShortcut(
            intent: ReloadWithoutCSSIntent(),
            phrases: ["Reload \(.applicationName) without custom CSS"],
            shortTitle: "Reload without custom CSS",
            systemImageName: "arrow.clockwise"
        )
    }
}
