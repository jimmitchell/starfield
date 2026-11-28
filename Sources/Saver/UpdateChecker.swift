import Foundation

/// Asks GitHub for Starfield's latest release, so the Options sheet can say
/// when a newer version is available. A screen saver has no updater of its own.
///
/// It checks only when asked (when Options opens), never while the screen
/// saver runs, and any failure, such as being offline, means "no update".
enum UpdateChecker {
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/jimmitchell/starfield/releases/latest")!

    struct Release: Equatable, Sendable {
        /// "1.3.0", without the tag's leading "v".
        var version: String
        /// The release's page on GitHub, with the download.
        var pageURL: URL

        /// Reads the GitHub API's JSON for a release.
        init?(json: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let tag = object["tag_name"] as? String,
                  let page = (object["html_url"] as? String).flatMap(URL.init(string:)),
                  object["draft"] as? Bool != true,
                  object["prerelease"] as? Bool != true else { return nil }
            version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            pageURL = page
        }
    }

    /// The latest release, if it's newer than `currentVersion`.
    static func newerRelease(than currentVersion: String) async -> Release? {
        var request = URLRequest(url: latestReleaseURL, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub's API requires a User-Agent.
        request.setValue("Starfield/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = Release(json: data),
              isVersion(release.version, newerThan: currentVersion) else { return nil }
        return release
    }

    /// Compares dotted version numbers part by part, so 1.10.0 is newer than
    /// 1.9.0, and 1.2 equals 1.2.0.
    static func isVersion(_ version: String, newerThan other: String) -> Bool {
        let a = parts(version)
        let b = parts(other)
        guard !a.isEmpty, !b.isEmpty else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func parts(_ version: String) -> [Int] {
        let numbers = version.split(separator: ".").map { Int($0) }
        return numbers.contains(nil) ? [] : numbers.compactMap { $0 }
    }
}
