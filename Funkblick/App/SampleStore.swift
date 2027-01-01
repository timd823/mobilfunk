import FunkCore
import Foundation

/// Samples on this iPhone, one file per day with one line per sample.
actor SampleStore {
    static let shared = SampleStore()

    private let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Samples", isDirectory: true)
    }()

    private static func day(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }

    private var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
    }

    var isEmpty: Bool { files.isEmpty }

    func append(_ samples: [Sample]) throws {
        // Readable while the iPhone is locked, recording goes on then.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let encoder = JSONEncoder()
        for (day, samples) in Dictionary(grouping: samples, by: { Self.day($0.start) }) {
            var data = Data()
            for sample in samples { data += try encoder.encode(sample) + Data("\n".utf8) }
            let url = folder.appendingPathComponent(day + ".jsonl")
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            }
        }
    }

    func load(since begin: Date?) -> [Sample] {
        let decoder = JSONDecoder()
        let first = begin.map { Self.day($0.addingTimeInterval(-Recorder.interval * 60)) }
        return files.filter { first == nil || $0.deletingPathExtension().lastPathComponent >= first! }.flatMap { url in
            // A line cut off by a crash must not take the others with it.
            ((try? Data(contentsOf: url)) ?? Data()).split(separator: 10).compactMap { try? decoder.decode(Sample.self, from: $0) }
        }
        .filter { begin == nil || $0.end >= begin! }
    }

    func removeAll() throws {
        for file in files { try FileManager.default.removeItem(at: file) }
    }
}
