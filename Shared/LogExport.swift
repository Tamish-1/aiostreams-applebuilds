import Foundation

/// A log as it leaves the device: debrid links and the page's server addresses carry tokens in their paths and queries.
enum LogExport {
    /// `text` with every address cut to `scheme://host/…/file`, without its path, query or credentials.
    static func redacted(_ text: String) -> String {
        guard let pattern = try? NSRegularExpression(pattern: "\\b[A-Za-z][A-Za-z0-9+.-]*://[^\\s\"'<>()\\[\\]]+")
        else { return text }
        let source = text as NSString
        var out = ""
        var last = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            out += shortened(source.substring(with: match.range))
            last = match.range.location + match.range.length
        }
        out += source.substring(from: last)
        return out
    }

    private static func shortened(_ address: String) -> String {
        guard let url = URL(string: address), let scheme = url.scheme, let host = url.host else {
            // Something URL can't read as an address: only its scheme is kept.
            return (address.components(separatedBy: "://").first ?? "") + "://…"
        }
        let port = url.port.map { ":\($0)" } ?? ""
        let file = url.lastPathComponent
        let path = file.isEmpty || file == "/" ? "" : (url.pathComponents.count > 2 ? "/…/" : "/") + file
        let more = url.query != nil || url.fragment != nil ? "?…" : ""
        return "\(scheme)://\(host)\(port)\(path)\(more)"
    }
}
