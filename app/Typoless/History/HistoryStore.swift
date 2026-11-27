import Foundation

/**
 Writes the correction history to a file, and reads it back at launch.

 Used only by debug builds. A release build keeps its history in memory and
 never writes it to disk, because the history holds the text that the user
 wrote. A debug build is restarted many times a day, and a history that a
 restart empties cannot show the correction that has to be looked at.

 The file has its own types rather than the history's, so that what is stored
 does not change when a view needs a new property on an entry.
 */
struct HistoryStore {
    let url: URL

    /** Where a debug build keeps its history, beside the recorded passes. */
    static var debugURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Typoless", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    private struct StoredNote: Codable {
        let before: String
        let after: String?
        let refusal: CorrectionRefusal?
    }

    private struct StoredEntry: Codable {
        let date: Date
        let bundleID: String?
        let before: String
        let after: String
        let editCount: Int
        let models: [String]
        let languages: [CorrectionLanguage]
        let notes: [StoredNote]
    }

    /** Empty when there is no file yet, and when the file cannot be read. */
    func load() -> [CorrectionHistory.Entry] {
        guard let data = try? Data(contentsOf: url) else { return [] }

        do {
            let stored = try Self.decoder.decode([StoredEntry].self, from: data)

            return stored.map { entry in
                CorrectionHistory.Entry(
                    date: entry.date,
                    bundleID: entry.bundleID,
                    before: entry.before,
                    after: entry.after,
                    editCount: entry.editCount,
                    models: entry.models,
                    outcome: CorrectionOutcome(
                        languages: entry.languages,
                        notes: entry.notes.map {
                            CorrectionNote(before: $0.before, after: $0.after, refusal: $0.refusal)
                        }
                    )
                )
            }
        } catch {
            Log.app.error("Could not read the stored history: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    func save(_ entries: [CorrectionHistory.Entry]) {
        let stored = entries.map { entry in
            StoredEntry(
                date: entry.date,
                bundleID: entry.bundleID,
                before: entry.before,
                after: entry.after,
                editCount: entry.editCount,
                models: entry.models,
                languages: entry.outcome.languages,
                notes: entry.outcome.notes.map {
                    StoredNote(before: $0.before, after: $0.after, refusal: $0.refusal)
                }
            )
        }

        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Self.encoder.encode(stored).write(to: url, options: [.atomic])
            /** Only the user can read it, because it holds what they wrote. */
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.app.error("Could not store the history: \(String(describing: error), privacy: .public)")
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
