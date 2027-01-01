import Foundation

/// The sections of CHANGELOG.md: "## 0.1.2", then a line with "- " for each change.
public struct Release: Identifiable, Equatable, Sendable {
    public let version: String
    public var changes: [String] = []
    public var id: String { version }

    /// In the order of the file, newest first.
    public static func parse(_ text: String) -> [Release] {
        var releases: [Release] = []
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("## ") {
                releases.append(Release(version: line.dropFirst(3).trimmingCharacters(in: .whitespaces)))
            } else if let last = releases.indices.last {
                if line.hasPrefix("- ") {
                    releases[last].changes.append(line.dropFirst(2).trimmingCharacters(in: .whitespaces))
                } else if line.hasPrefix("  "), let change = releases[last].changes.indices.last {
                    releases[last].changes[change] += " " + line.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return releases
    }

    /// What came after `seen`, up to the installed version.
    public static func news(in releases: [Release], after seen: String, upTo current: String) -> [Release] {
        releases.filter { isNewer($0.version, than: seen) && !isNewer($0.version, than: current) && !$0.changes.isEmpty }
    }

    /// 0.1.10 is newer than 0.1.9.
    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
}
