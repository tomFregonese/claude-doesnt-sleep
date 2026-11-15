import Foundation

/// GitHub releases, for the in-app update check. Pure: parsing and choosing, no network.
public enum Release {
    public static let repository = "tomFregonese/claude-doesnt-sleep"
    public static var listURL: URL { URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=20")! }
    /// Downloads are accepted only from this repository's release assets.
    public static let downloadPrefix = "https://github.com/\(repository)/releases/download/"

    public struct Available: Equatable, Sendable {
        public let version: String
        public let zipURL: URL
    }

    struct Entry: Decodable {
        let tag_name: String
        let draft: Bool
        let assets: [Asset]
        struct Asset: Decodable { let name: String; let browser_download_url: String }
    }

    /// "v0.10.2" -> [0, 10, 2]. nil when not a plain dotted version.
    public static func components(_ version: String) -> [Int]? {
        let trimmed = version.hasPrefix("v") ? String(version.dropFirst()) : version
        let parts = trimmed.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = components(candidate), let b = components(current) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The newest published release with a zip, if it is newer than `current`.
    public static func newest(in json: Data, current: String) -> Available? {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: json) else { return nil }
        var best: Available?
        for e in entries where !e.draft {
            guard let version = components(e.tag_name).map({ $0.map(String.init).joined(separator: ".") }),
                  let asset = e.assets.first(where: { $0.name.hasSuffix(".zip") }),
                  asset.browser_download_url.hasPrefix(downloadPrefix),
                  let url = URL(string: asset.browser_download_url) else { continue }
            if isNewer(version, than: best?.version ?? current) { best = Available(version: version, zipURL: url) }
        }
        return best
    }
}
