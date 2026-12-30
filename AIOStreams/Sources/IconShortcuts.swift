import UIKit

/// What holding the app's icon on the Home Screen offers. iOS shows four.
enum IconShortcut: String {
    case search, favourites, downloads
    /// Custom CSS off for the visit, or on again (`CustomCSS`): from outside the page, as a theme can leave it unusable.
    case withoutCSS, withCSS

    /// The page it opens, as a link the page takes; nil for one that isn't a page's.
    var link: URL? {
        switch self {
        case .search, .favourites, .downloads: return URL(string: "\(PageStart.linkScheme)://\(rawValue)")
        case .withoutCSS, .withCSS: return nil
        }
    }

    /// iOS keeps them once the app has quit, in the language they were given in, so each launch gives them again.
    @MainActor
    static func offer(cssOff: Bool) {
        let offered: [IconShortcut] = [.search, .favourites, .downloads, cssOff ? .withCSS : .withoutCSS]
        UIApplication.shared.shortcutItems = offered.map { $0.item }
    }

    @MainActor
    private var item: UIApplicationShortcutItem {
        let title: String, symbol: String
        switch self {
        case .search: (title, symbol) = (String(localized: "Search"), "magnifyingglass")
        case .favourites: (title, symbol) = (String(localized: "Favorites"), "heart")
        case .downloads: (title, symbol) = (String(localized: "Downloads"), "arrow.down.circle")
        case .withoutCSS: (title, symbol) = (String(localized: "Reload without custom CSS"), "arrow.clockwise")
        case .withCSS: (title, symbol) = (String(localized: "Reload with custom CSS"), "arrow.clockwise")
        }
        return UIApplicationShortcutItem(type: rawValue, localizedTitle: title, localizedSubtitle: nil,
                                         icon: UIApplicationShortcutIcon(systemImageName: symbol))
    }
}
