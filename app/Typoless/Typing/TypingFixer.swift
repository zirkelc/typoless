import Foundation

/** One word the user often mistypes, and what to write in its place. */
struct TypingFix: Equatable, Hashable, Sendable {
    var typo: String
    var fix: String

    /**
     Whether the entry can ever match.

     The typo has to be one word, because a word is what the fixer collects
     between two spaces. The fix can be anything that is not empty, including
     two words for a typo that ran them together.
     */
    var isValid: Bool {
        !typo.isEmpty
            && typo.allSatisfy(TypingFixer.isWordCharacter)
            && !fix.trimmingCharacters(in: .whitespaces).isEmpty
            && fix != typo
    }
}

extension TypingFix: Identifiable {
    /** The typo, in lowercase, because a typo matches in any capitals. */
    var id: String { typo.lowercased() }
}

/** A key press, reduced to what it does to the text before the caret. */
enum TypedKey: Equatable, Sendable {
    /** Characters the key put into the field. */
    case text(String)
    /** Backspace, which removes one character. */
    case deleteBackward
    /** Any key that moves the caret or does something else: arrows, Return, shortcuts. */
    case other
}

/** A listed word that was just typed, and what replaces it. */
struct TypingMatch: Equatable, Sendable {
    /** The word as it was typed, in its own capitals. */
    let typed: String
    /** The character that ended the word, which is typed again after the fix. */
    let boundary: String
    /** The fix, in the capitals of the typed word. */
    let fix: String
    /** Keys typed after the boundary while the fix waited, which are typed again after it. */
    private(set) var trailing = ""

    init(typed: String, boundary: String, fix: String) {
        self.typed = typed
        self.boundary = boundary
        self.fix = fix
    }

    /** What the field shows just before the caret, before the fix. */
    var typedTail: String { typed + boundary + trailing }

    /** What is typed in place of the tail. */
    var replacement: String { fix + boundary + trailing }

    /** How many characters to delete before typing the replacement. */
    var deleteCount: Int { typedTail.count }

    /** The same match, with more text typed after it. */
    func followed(by text: String) -> TypingMatch {
        var next = self
        next.trailing += text
        return next
    }
}

/**
 Collects the word being typed and says when a listed typo is complete.

 Sees only key presses, never the field, so it keeps only the current word and
 forgets it at each space. That is also all it needs: a typo is replaced when the
 key after it ends the word, the way autocorrect does it.

 A word is replaced only when it is the whole word. Letters typed straight after
 a slash, an at sign or a full stop belong to a link, a handle or a file name,
 and those are left alone until a space starts a new word.
 */
struct TypingFixer {
    /** Longer than any word worth listing, and short enough that a pasted line is not kept. */
    static let wordLimit = 48

    /** What comes before the word being collected. */
    private enum Context {
        /** A space, a line break or an opening bracket. A word can start here. */
        case space
        /** Not seen: a click or an arrow key moved the caret. */
        case unknown
        /** Part of something that is not a word, such as a link or a handle. */
        case token
    }

    private let fixes: [String: TypingFix]
    private var word = ""
    private var context = Context.unknown

    init(fixes: [TypingFix]) {
        self.fixes = Dictionary(
            fixes.filter(\.isValid).map { ($0.typo.lowercased(), $0) },
            uniquingKeysWith: { _, last in last }
        )
    }

    var isEmpty: Bool { fixes.isEmpty }

    /** Forgets the word, because the caret has moved to a place this cannot see. */
    mutating func reset() {
        word = ""
        context = .unknown
    }

    /** Takes one key press, and returns a match when it completes a listed typo. */
    mutating func handle(_ key: TypedKey) -> TypingMatch? {
        switch key {
        case .other:
            reset()
            return nil

        case .deleteBackward:
            if word.isEmpty {
                /** The caret is now at the end of whatever was there, which was not collected. */
                context = .unknown
            } else {
                word.removeLast()
            }
            return nil

        case .text(let text):
            var match: TypingMatch?
            for character in text {
                match = handle(character) ?? match
            }
            return match
        }
    }

    private mutating func handle(_ character: Character) -> TypingMatch? {
        if Self.isWordCharacter(character) {
            guard context != .token else { return nil }

            word.append(character)

            if word.count > Self.wordLimit {
                word = ""
                context = .token
            }
            return nil
        }

        if character.isNewline {
            word = ""
            context = .space
            return nil
        }

        if character.isWhitespace {
            let match = finish(with: character)
            word = ""
            context = .space
            return match
        }

        /** A quote opens a word when nothing is collected, and closes one otherwise. */
        if Self.opening.contains(character), word.isEmpty, context == .space {
            return nil
        }

        if Self.closing.contains(character) {
            let match = finish(with: character)
            word = ""
            /** "end.Next" is a file name or a link, not two words. */
            context = .token
            return match
        }

        word = ""
        context = .token
        return nil
    }

    private func finish(with boundary: Character) -> TypingMatch? {
        guard !word.isEmpty, context != .token, let entry = fixes[word.lowercased()] else { return nil }

        let fix = Self.cased(entry.fix, like: word, listedAs: entry.typo)

        return TypingMatch(typed: word, boundary: String(boundary), fix: fix)
    }

    /**
     The fix in the capitals the typo was typed in.

     A typo listed in lowercase also matches at the start of a sentence and in
     a word typed in capitals, and the fix follows it there. A listed word that
     has its own capitals is written as listed.
     */
    static func cased(_ fix: String, like typed: String, listedAs typo: String) -> String {
        guard typed != typo else { return fix }

        let isShouting = typed.count > 1 && typed == typed.uppercased() && typed != typed.lowercased()
        if isShouting { return fix.uppercased() }

        if typed.first?.isUppercase == true, typo.first?.isUppercase == false, let first = fix.first {
            return first.uppercased() + fix.dropFirst()
        }

        return fix
    }

    /**
     Whether the field shows what the keys said, just before the caret.

     Checked after the app has taken the key, because the key presses are not
     the field. A click this could not see, a suggestion the app accepted, or
     the system's own autocorrect can all have changed the text since, and
     deleting characters on the word of the keys alone would then delete the
     wrong ones.
     */
    static func confirms(_ match: TypingMatch, before text: String) -> Bool {
        let tail = match.typedTail
        guard text.hasSuffix(tail) else { return false }

        guard let previous = text.dropLast(tail.count).last else { return true }

        return previous.isWhitespace || opening.contains(previous)
    }

    /**
     Where the fix sits in the field, once the field shows it.

     In UTF-16 offsets from the start of the field, which is what the
     accessibility API measures in. Nil while the field does not end in the
     replacement just before the caret: the app has not taken the typed keys
     yet, or the user has typed on.
     */
    static func fixedRange(of match: TypingMatch, before text: String) -> NSRange? {
        guard text.hasSuffix(match.replacement) else { return nil }

        let start = text.utf16.count - match.replacement.utf16.count
        return NSRange(location: start, length: match.fix.utf16.count)
    }

    /** Letters, digits and the apostrophe, which "dont" needs to become "don't". */
    static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "'" || character == "’"
    }

    private static let opening: Set<Character> = ["(", "[", "{", "\"", "“", "„", "«", "¿", "¡"]
    private static let closing: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "\"", "”", "»"]
}
