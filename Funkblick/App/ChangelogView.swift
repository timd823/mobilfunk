import FunkCore
import SwiftUI

/// CHANGELOG.md is part of the app, the release page on GitHub shows the same text.
enum Changelog {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let all: [Release] = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(Release.parse) ?? []

    /// What the person has not seen since the last update. Nothing after the first installation.
    static func unseen(isUpdate: Bool) -> [Release] {
        // Versions up to 0.1.2 did not remember what was seen.
        let seen = Settings.seenVersion ?? (isUpdate ? "0.1.1" : version)
        let news = Release.news(in: all, after: seen, upTo: version)
        if news.isEmpty { Settings.seenVersion = version }
        return news
    }
}

struct ChangelogList: View {
    let releases: [Release]

    var body: some View {
        List(releases) { release in
            Section {
                ForEach(release.changes, id: \.self) { Text($0) }
            } header: {
                Text("Version \(release.version)").textCase(nil)
            }
        }
    }
}

/// Comes up once after an update.
struct NewsView: View {
    let releases: [Release]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ChangelogList(releases: releases)
                .navigationTitle("Was ist neu")
                .safeAreaInset(edge: .bottom) {
                    Button { dismiss() } label: {
                        Text("Weiter").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding()
                    .background(.bar)
                }
        }
        .tint(Style.accent)
    }
}
