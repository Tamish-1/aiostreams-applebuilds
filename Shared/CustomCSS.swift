import Foundation

/**
 * Custom CSS off, by the web app's own `?safe`: every theme, community CSS item and the server's CSS. Reload without
 * custom CSS, in the Apple TV's app menu and on the iPhone's Home Screen icon, is for the visit alone, as in the official
 * app (MainViewController, RootViewController). What's kept here is for a theme that ends the app as the page starts, as
 * the page's process can be ended before the app ever got a word in: the launch after starts without it, and so do the
 * next ones, until Reload with custom CSS, or a reset of the app's data.
 */
enum CustomCSS {
    private static let offKey = "css.off", startingKey = "css.pageStarting"
    /// How long a page must have run, once it has the bridge, to count as started: its first screens drawn, theme and all.
    static let settles: TimeInterval = 20

    static var off: Bool {
        get { UserDefaults.standard.bool(forKey: offKey) }
        set { UserDefaults.standard.set(newValue, forKey: offKey) }
    }

    /// Once a launch, before its first page. True when the last launch ended as a page started with custom CSS: it's
    /// off from now.
    static func endedLastLaunch() -> Bool {
        guard UserDefaults.standard.bool(forKey: startingKey) else { return false }
        settled()
        guard !off else { return false }
        off = true
        return true
    }

    /// Before a page starts with custom CSS.
    static func starting() {
        UserDefaults.standard.set(true, forKey: startingKey)
        // Written now, as a page that ends the app gives no later chance.
        UserDefaults.standard.synchronize()
    }

    /// The page has started, was stopped, or the user left the app first: this launch's end says nothing of the theme.
    static func settled() {
        UserDefaults.standard.set(false, forKey: startingKey)
    }
}
