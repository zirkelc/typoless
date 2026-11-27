import Foundation
import Testing
@testable import Typoless

/** A debug build keeps its history on disk, so a restart does not lose it. */
@MainActor
struct CorrectionHistoryTests {
    private func storeURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CorrectionHistoryTests-\(UUID().uuidString)")
            .appendingPathComponent("history.json")
    }

    @Test func `a restart reads back what was recorded`() {
        // Arrange
        let url = storeURL()
        let outcome = CorrectionOutcome(
            languages: [.english],
            notes: [
                CorrectionNote(before: "shoud", after: "should"),
                CorrectionNote(before: "chekc", after: nil, refusal: .languageNotCorrected(.dutch)),
            ]
        )
        let first = CorrectionHistory(storeURL: url)
        first.retention = .untilQuit
        first.record(
            before: "we shoud chekc",
            after: "we should chekc",
            bundleID: "com.apple.Mail",
            editCount: 1,
            models: ["Apple on-device"],
            outcome: outcome
        )

        // Act
        let second = CorrectionHistory(storeURL: url)

        // Assert
        #expect(second.entries.count == 1)
        #expect(second.entries.first?.before == "we shoud chekc")
        #expect(second.entries.first?.after == "we should chekc")
        #expect(second.entries.first?.bundleID == "com.apple.Mail")
        #expect(second.entries.first?.models == ["Apple on-device"])
        #expect(second.entries.first?.outcome == outcome)
    }

    @Test func `clearing the history clears the file`() {
        // Arrange
        let url = storeURL()
        let first = CorrectionHistory(storeURL: url)
        first.retention = .untilQuit
        first.record(before: "teh", after: "the", bundleID: nil, editCount: 1)

        // Act
        first.clear()

        // Assert
        #expect(CorrectionHistory(storeURL: url).entries.isEmpty)
    }
}
