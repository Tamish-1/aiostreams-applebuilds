import AppIntents
import Foundation

/// What Siri asks of the app (`PlayInAppIntent`), held until it has a window to do it in.
@MainActor
enum AppActions {
    enum Action {
        /// An `aiostreams://` link, which the page opens.
        case link(URL)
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
}

/// The iPhone and iPad app's name for the log, which the files both apps share write to: this app's run log.
enum AppLog {
    static func info(_ area: String, _ text: String) { RunLog.write("[\(area)] \(text)") }
    static func warn(_ area: String, _ text: String) { RunLog.write("[\(area)] warning: \(text)") }
}

/// "Search AIOStreams for ABC", and Siri's search with the app on screen, where tvOS gives it: the app's Search opens on
/// the words. Apple's schema for it, which the iPhone app has, isn't on tvOS.
struct SearchInAppIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search"
    static let description = IntentDescription("Searches for a film, a show, a channel or a person.")
    static let searchScopes: [StringSearchScope] = [.general, .movies, .tv]

    @Parameter(title: "Search for", requestValueDialog: "What do you want to search for?")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        if let link = TitleLookup.searchLink(id: TitleLookup.searchId(criteria.term)) { AppActions.run(.link(link)) }
        return .result()
    }
}
