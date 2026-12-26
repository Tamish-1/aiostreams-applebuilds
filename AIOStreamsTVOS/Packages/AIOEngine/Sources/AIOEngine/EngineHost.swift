import AIOEngineFFI
import Foundation
import os

/// AIOStreams' torrent and usenet engine (native/engine, which the iPhone and iPad app is built with too), run inside the app as the Android and desktop apps run it:
/// the page's `stream-open` and the rest go in with `send`, and the engine's answers come back to the
/// `onMessage` given to `setUp`, as JSON, with a loopback address for the player once a stream is ready.
public enum EngineHost {
    /// Sizes the engine's memory, peers and upload.
    public enum Profile: String, Sendable {
        /// Android TV's sticks and boxes: 48 MB of pieces, 40 then 20 peers.
        case tv
        /// For a device short of memory.
        case lite
        /// The desktop app's: 128 MB of pieces, 100 then 40 peers, 64 dials at once.
        case desktop
        /// The engine's largest: 512 MB of pieces, 120 then 50 peers, 96 dials at once.
        case server
    }

    /// The engine's release, such as 1.2.2.
    public static var version: String { String(cString: aio_engine_version()) }

    /// Sends the engine's log lines (Info and above) to `onLine`, on its threads. Once per process.
    @discardableResult
    public static func log(to onLine: @escaping @Sendable (String) -> Void) -> Bool {
        let sink = Unmanaged.passRetained(Sink(onLine)).toOpaque()
        let set = aio_engine_set_logger({ context, text in
            guard let context, let text else { return }
            Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue().call(String(cString: text))
        }, sink)
        if !set { Unmanaged<Sink>.fromOpaque(sink).release() }
        return set
    }

    /// Sets up the engine's host, which keeps its state and disk cache in `directory` and passes each
    /// message for the page to `onMessage`, as JSON, on its own threads. The host starts with the first
    /// message that needs it, and again after a `stop` or once it has ended by itself, which it says with
    /// `engine-ended`. Later calls change nothing, and their `onMessage` is never called.
    public static func setUp(
        directory: URL,
        profile: Profile,
        onMessage: @escaping @Sendable (String) -> Void
    ) {
        kept.withLock {
            guard $0.place == nil else { return }
            $0.place = Place(directory: directory.path, profile: profile, sink: Sink(onMessage))
        }
    }

    /// Stops the host and both engines, with every stream they serve: tvOS takes a suspended app's
    /// sockets, the host's loopback listener among them. The next `send` that needs one starts a host
    /// again, on a new address, with the last `engine-settings` sent. Whether a host was running.
    @discardableResult
    public static func stop() -> Bool {
        aio_engine_stop()
    }

    /// A page message as JSON, starting the host where it needs one (`engine-settings` are kept for it,
    /// and a `stream-close` needs none); false when it can't start or the message is none of its.
    /// Starting can wait seconds on a host that's stopping, so not on the main thread, and from one queue,
    /// for the messages to keep their order.
    @discardableResult
    public static func send(_ json: String) -> Bool {
        let type = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["type"] as? String
        if type == "engine-settings" {
            // A new host has none but these.
            kept.withLock { $0.settings = json }
            return aio_engine_is_running() ? pass(json) : true
        }
        if !aio_engine_is_running() {
            if type == "stream-close" { return true }
            guard start() else { return false }
        }
        return pass(json)
    }

    private static func start() -> Bool {
        let (place, settings) = kept.withLock { ($0.place, $0.settings) }
        guard let place else { return false }
        // The sink stays for the process (`kept`): the host may call it from any of its threads.
        let failed = aio_engine_start(place.directory, place.profile.rawValue, { context, text in
            guard let context, let text else { return }
            Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue().call(String(cString: text))
        }, Unmanaged.passUnretained(place.sink).toOpaque())
        if let failed {
            // Why is in the engine's log lines (`log`).
            aio_engine_free(failed)
            return false
        }
        if let settings { _ = pass(settings) }
        return true
    }

    private static func pass(_ json: String) -> Bool { aio_engine_send(json) }

    private struct Place: Sendable {
        let directory: String
        let profile: Profile
        let sink: Sink
    }

    /// Where the hosts keep their files and send their messages, and the last settings, for the next to start with.
    private static let kept = OSAllocatedUnfairLock(initialState: (place: Place?.none, settings: String?.none))
}

/// What the engine's C callbacks reach through their context pointer.
private final class Sink: Sendable {
    let call: @Sendable (String) -> Void
    init(_ call: @escaping @Sendable (String) -> Void) { self.call = call }
}
