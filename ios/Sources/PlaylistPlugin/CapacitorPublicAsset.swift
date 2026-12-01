import Foundation

/// Maps a WebView-relative path onto Capacitor's `public/` bundle tree so AVPlayer can open it.
/// Schemed URLs (`http`, `https`, `file`, `content`, `asset`, …) are left unchanged, including
/// `https://localhost/queued`. A relative path is rewritten only when that file exists under
/// `public/`; otherwise the original string is kept so a missing asset still fails visibly.
enum CapacitorPublicAsset {
    static func resolve(
        _ raw: String,
        publicRoot: URL? = Bundle.main.resourceURL?.appendingPathComponent("public", isDirectory: true),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let relative = bundledRelativePath(trimmed), let publicRoot {
            let fileURL = relative.split(separator: "/").reduce(publicRoot) {
                $0.appendingPathComponent(String($1))
            }
            if fileExists(fileURL.path) {
                return fileURL
            }
        }
        return URL(string: trimmed)
    }

    /// Path relative to Capacitor `public/`, or `nil` when `url` should play as given.
    static func bundledRelativePath(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || hasScheme(trimmed) {
            return nil
        }
        let path = stripLeadingPathPrefix(trimmed)
        if path.isEmpty || containsDotDotSegment(path) {
            return nil
        }
        return path
    }

    private static func hasScheme(_ url: String) -> Bool {
        guard let colon = url.firstIndex(of: ":") else { return false }
        let scheme = url[..<colon]
        guard let first = scheme.first, first.isLetter else { return false }
        return scheme.dropFirst().allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
    }

    private static func stripLeadingPathPrefix(_ path: String) -> String {
        var current = path
        while true {
            if current.hasPrefix("./") {
                current.removeFirst(2)
            } else if current.hasPrefix("/") {
                current.removeFirst()
            } else {
                return current
            }
        }
    }

    private static func containsDotDotSegment(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }
}
