import Foundation

/**
 * A Swift trap (a forced nil, an index out of range, `fatalError`), or a system library's failed check, raises
 * SIGTRAP, which neither the renderer's handler nor WebKit's (the web process is not the app's) takes, so both apps write it to their log here, with its frames,
 * for the next launch's crash report.
 */
enum SwiftTraps {
    /// How the line starts, which no time goes before.
    static let start = "[app] crashed: "

    private static var file: Int32 = -1
    private static let frameCount: Int32 = 16
    private static let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 16)
    private static let line = strdup(start + "SIGTRAP, a failed check in Swift or a system library\n")!
    private static let lineLength = strlen(line)

    /// Writes one to `descriptor`, which has to stay open. Once a launch.
    static func log(to descriptor: Int32) {
        guard file < 0 else { return }
        // Made now, as the handler may not: it may ask for no memory and take no lock.
        _ = (frameCount, frames, line, lineLength)
        file = descriptor
        // The trap happens again once the handler returns, and ends the app as it would have.
        signal(SIGTRAP) { _ in
            _ = write(SwiftTraps.file, SwiftTraps.line, SwiftTraps.lineLength)
            let count = backtrace(SwiftTraps.frames, SwiftTraps.frameCount)
            backtrace_symbols_fd(SwiftTraps.frames, count, SwiftTraps.file)
            signal(SIGTRAP, SIG_DFL)
        }
    }
}
