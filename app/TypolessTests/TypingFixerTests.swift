import Foundation
import Testing
@testable import Typoless

/** Which typed words are replaced as they are typed, and with what. */
struct TypingFixerTests {
    private static let fixes = [
        TypingFix(typo: "chnage", fix: "change"),
        TypingFix(typo: "imagechnage", fix: "image change"),
    ]

    /** Types the text one key at a time and returns the last match, if any. */
    private func type(_ keys: [TypedKey], into fixer: inout TypingFixer) -> TypingMatch? {
        var last: TypingMatch?
        for key in keys {
            last = fixer.handle(key)
        }
        return last
    }

    private func keys(_ text: String) -> [TypedKey] {
        text.map { .text(String($0)) }
    }

    @Test func `a listed word is replaced when a space follows it`() {
        // Arrange
        var fixer = TypingFixer(fixes: Self.fixes)

        // Act
        let match = type(keys("see chnage "), into: &fixer)

        // Assert
        #expect(match == TypingMatch(typed: "chnage", boundary: " ", fix: "change"))
        #expect(match?.deleteCount == 7)
    }

    @Test func `a fix can be more than one word`() {
        // Arrange
        var fixer = TypingFixer(fixes: Self.fixes)

        // Act
        let match = type(keys(" imagechnage,"), into: &fixer)

        // Assert
        #expect(match?.replacement == "image change,")
    }

    @Test(arguments: [
        (" Chnage.", "Change."),
        (" CHNAGE ", "CHANGE "),
    ])
    func `the fix keeps the capitals of the typed word`(typed: String, expected: String) {
        // Arrange
        var fixer = TypingFixer(fixes: Self.fixes)

        // Act
        let match = type(keys(typed), into: &fixer)

        // Assert
        #expect(match?.replacement == expected)
    }

    @Test(arguments: [" xchnage ", " chnages ", " foo/chnage ", " @chnage ", " chnage\n"])
    func `only the whole word is replaced`(typed: String) {
        // Arrange
        var fixer = TypingFixer(fixes: Self.fixes)

        // Act
        let match = type(keys(typed), into: &fixer)

        // Assert
        #expect(match == nil)
    }

    @Test func `a deleted letter is taken out of the word`() {
        // Arrange
        var fixer = TypingFixer(fixes: Self.fixes)

        // Act
        let match = type(keys(" chnagex") + [.deleteBackward] + keys(" "), into: &fixer)

        // Assert
        #expect(match?.replacement == "change ")
    }

    @Test func `a key that moves the caret ends the word`() {
        // Arrange
        var fixer = TypingFixer(fixes: Self.fixes)

        // Act
        let match = type(keys(" chnage") + [.other] + keys(" "), into: &fixer)

        // Assert
        #expect(match == nil)
    }

    @Test func `keys typed while the fix waits are typed again after it`() {
        // Arrange
        let match = TypingMatch(typed: "chnage", boundary: " ", fix: "change")

        // Act
        let later = match.followed(by: "th")

        // Assert
        #expect(later.replacement == "change th")
        #expect(later.deleteCount == 9)
        #expect(TypingFixer.confirms(later, before: "see chnage th"))
    }

    @Test(arguments: [
        ("see change ", NSRange(location: 4, length: 6)),
        ("👋 change ", NSRange(location: 3, length: 6)),
        ("see chnage ", nil),
        ("see change", nil),
    ])
    func `the fixed word is found just before the caret`(before: String, expected: NSRange?) {
        // Arrange
        let match = TypingMatch(typed: "chnage", boundary: " ", fix: "change")

        // Act
        let range = TypingFixer.fixedRange(of: match, before: before)

        // Assert
        #expect(range == expected)
    }

    @Test(arguments: [
        ("see chnage ", true),
        ("chnage ", true),
        ("(chnage ", true),
        ("xchnage ", false),
        ("see chnage", false),
        ("see change ", false),
    ])
    func `the field must show the typed word before it is replaced`(before: String, expected: Bool) {
        // Arrange
        let match = TypingMatch(typed: "chnage", boundary: " ", fix: "change")

        // Act
        let confirmed = TypingFixer.confirms(match, before: before)

        // Assert
        #expect(confirmed == expected)
    }
}

/** The list and its switch outlive a relaunch. */
@MainActor
struct StoredTypingFixesTests {
    private func defaults() -> UserDefaults {
        let name = "StoredTypingFixesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func `fixing as you type starts off`() {
        // Arrange
        let defaults = defaults()

        // Act
        let preferences = Preferences(defaults: defaults)

        // Assert
        #expect(preferences.isTypingFixEnabled == false)
    }

    @Test func `the flash after a fix starts on, and stays off once turned off`() {
        // Arrange
        let defaults = defaults()
        let fresh = Preferences(defaults: defaults).isTypingFixFlashEnabled
        Preferences(defaults: defaults).isTypingFixFlashEnabled = false

        // Act
        let stored = Preferences(defaults: defaults).isTypingFixFlashEnabled

        // Assert
        #expect(fresh == true)
        #expect(stored == false)
    }

    @Test func `the list is read back after a relaunch`() {
        // Arrange
        let defaults = defaults()
        let fixes = [TypingFix(typo: "chnage", fix: "change"), TypingFix(typo: "teh", fix: "the")]
        Preferences(defaults: defaults).typingFixes = fixes

        // Act
        let stored = Preferences(defaults: defaults).typingFixes

        // Assert
        #expect(stored == fixes)
    }
}
