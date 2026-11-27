import Foundation
import NaturalLanguage

/**
 A language the app knows how to correct.

 All seven have a dataset and have been scored against every model the app can
 run, which is what `bestModel` reports. Two of them, English and German, have
 also had their wording swept candidate by candidate; the other five use
 instructions built from the same template, so they are measured but not tuned.
 */
enum CorrectionLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case english
    case german
    case french
    case spanish
    case italian
    case dutch
    case portuguese

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .german: return "German"
        case .french: return "French"
        case .spanish: return "Spanish"
        case .italian: return "Italian"
        case .dutch: return "Dutch"
        case .portuguese: return "Portuguese"
        }
    }

    var nlLanguage: NLLanguage {
        switch self {
        case .english: return .english
        case .german: return .german
        case .french: return .french
        case .spanish: return .spanish
        case .italian: return .italian
        case .dutch: return .dutch
        case .portuguese: return .portuguese
        }
    }

    /**
     The model that measured best for this language, and by how much.

     Measured over this language's dataset with the guardrail on, which is how
     the app runs, comparing Apple's on-device model against both downloadable
     ones. `margin` is the points of exact match over the next best model, so 0
     means nothing else came close enough to matter.

     Exact match rather than fixes found, because a model that finds every
     error and keeps going is worse here than one that finds slightly fewer and
     stops. That is not hypothetical: the Gemma this app used to ship led fix
     recall in English, 92 per cent against 90, and produced 66 unrequested
     changes across 127 cases against 10, which exact match reports as 43 per
     cent against 80.

     Measured over all seven datasets on one day, with the shipping wording and
     the guardrail on. The downloaded model wins five of the seven, by 24 to 27
     points in Spanish, Italian and Portuguese. English is a tie, and a tie goes
     to the model with nothing to download.
     */
    var bestModel: (choice: ModelChoice, margin: Int) {
        switch self {
        /** Apple 80%, Gemma 80%, Qwen 41%. Level, so the one already here wins. */
        case .english: return (.appleOnDevice, 0)
        /** Apple 72%, Gemma 71%, Qwen 36%. Gemma finds more, 88% of the fixes against 69%. */
        case .german: return (.appleOnDevice, 1)
        /** Gemma 79%, Apple 70%. */
        case .french: return (.local(.gemma4_e2b), 9)
        /** Gemma 79%, Apple 52%, and Gemma made one unrequested change in 60 cases. */
        case .spanish: return (.local(.gemma4_e2b), 27)
        /** Gemma 81%, Apple 57%. */
        case .italian: return (.local(.gemma4_e2b), 24)
        /** Gemma 79%, Apple 75%. The closest of the five it wins. */
        case .dutch: return (.local(.gemma4_e2b), 4)
        /** Gemma 81%, Apple 54%. */
        case .portuguese: return (.local(.gemma4_e2b), 27)
        }
    }

    /**
     Which languages a fresh install starts with, read from the Mac.

     The languages somebody writes in are already in System Settings, so asking
     them to tick the same list again is asking a question the machine can
     answer. Every preferred language the app knows is on; the order the Mac
     lists them in does not matter here, since all of them are detected per line
     anyway. English is the fallback when the Mac names none of the seven,
     because a default with nothing in it would correct nothing.

     Read once, since a language added in System Settings takes effect for the
     next install rather than for a user who has already made their choice.
     */
    static let systemDefaults: Set<CorrectionLanguage> = {
        let preferred = Locale.preferredLanguages.compactMap {
            Locale(identifier: $0).language.languageCode?.identifier
        }

        let known = preferred.compactMap { code in
            allCases.first { $0.nlLanguage.rawValue == code }
        }

        return known.isEmpty ? [.english] : Set(known)
    }()

    /** On unless the user says otherwise, so the app works out of the box. */
    var isEnabledByDefault: Bool {
        Self.systemDefaults.contains(self)
    }

    /**
     The rules that mean anything in this language, in the order they are shown.

     An apostrophe is mostly an English problem, umlauts and capitalised nouns
     are German ones, and offering either where it does not apply is a row the
     user has to read and dismiss for the life of the app.
     */
    var rules: [RuleExample] {
        switch self {
        case .english:
            return [
                RuleExample(rule: .typos, before: "teh meeting", after: "the meeting"),
                RuleExample(rule: .grammar, before: "she go home", after: "she goes home"),
                RuleExample(rule: .capitalisation, before: "hello there", after: "Hello there"),
                /**
                 English does not capitalise nouns as a class, so this was left
                 out. But the classifier judges a capital by *where* it sits,
                 not by knowing what the word is, and every mid-sentence capital
                 lands under this rule. Without it English could never capitalise
                 a name, a weekday, a month or a place.
                 */
                RuleExample(rule: .nounCapitalisation, before: "i work at google", after: "I work at Google"),
                RuleExample(rule: .apostrophes, before: "its ready", after: "it's ready"),
                RuleExample(rule: .commas, before: "well done everyone", after: "well done, everyone"),
                RuleExample(rule: .sentenceEndings, before: "see you tomorrow", after: "see you tomorrow."),
                RuleExample(rule: .otherPunctuation, before: "really?!", after: "really?"),
                RuleExample(rule: .spacing, before: "hello  world", after: "hello world"),
            ]
        case .german:
            return [
                RuleExample(rule: .typos, before: "der Termn", after: "der Termin"),
                RuleExample(rule: .grammar, before: "wegen dem Termin", after: "wegen des Termins"),
                RuleExample(rule: .umlauts, before: "gruesse", after: "grüße"),
                RuleExample(rule: .capitalisation, before: "hallo zusammen", after: "Hallo zusammen"),
                RuleExample(rule: .nounCapitalisation, before: "ein test", after: "ein Test"),
                RuleExample(rule: .commas, before: "ich hoffe dass es passt", after: "ich hoffe, dass es passt"),
                RuleExample(rule: .sentenceEndings, before: "bis morgen", after: "bis morgen."),
                RuleExample(rule: .otherPunctuation, before: "wirklich?!", after: "wirklich?"),
                RuleExample(rule: .spacing, before: "hallo  welt", after: "hallo welt"),
            ]
        case .french:
            return [
                RuleExample(rule: .typos, before: "le rendez-vus", after: "le rendez-vous"),
                RuleExample(rule: .grammar, before: "ils mange", after: "ils mangent"),
                RuleExample(rule: .nounCapitalisation, before: "je travaille chez google", after: "je travaille chez Google"),
                RuleExample(rule: .capitalisation, before: "bonjour à tous", after: "Bonjour à tous"),
                RuleExample(rule: .apostrophes, before: "j ai compris", after: "j'ai compris"),
                RuleExample(rule: .commas, before: "si tu peux dis-moi", after: "si tu peux, dis-moi"),
                RuleExample(rule: .sentenceEndings, before: "à demain", after: "à demain."),
                RuleExample(rule: .otherPunctuation, before: "vraiment?!", after: "vraiment ?"),
                RuleExample(rule: .spacing, before: "bonjour  à tous", after: "bonjour à tous"),
            ]
        case .spanish:
            return [
                RuleExample(rule: .typos, before: "la reunon", after: "la reunión"),
                RuleExample(rule: .grammar, before: "ellos come", after: "ellos comen"),
                RuleExample(rule: .nounCapitalisation, before: "trabajo en google", after: "trabajo en Google"),
                RuleExample(rule: .capitalisation, before: "hola a todos", after: "Hola a todos"),
                RuleExample(rule: .commas, before: "si puedes avísame", after: "si puedes, avísame"),
                RuleExample(rule: .sentenceEndings, before: "hasta mañana", after: "hasta mañana."),
                RuleExample(rule: .otherPunctuation, before: "de verdad?", after: "¿de verdad?"),
                RuleExample(rule: .spacing, before: "hola  a todos", after: "hola a todos"),
            ]
        case .italian:
            return [
                RuleExample(rule: .typos, before: "la riunone", after: "la riunione"),
                RuleExample(rule: .grammar, before: "loro mangia", after: "loro mangiano"),
                RuleExample(rule: .nounCapitalisation, before: "lavoro in google", after: "lavoro in Google"),
                RuleExample(rule: .capitalisation, before: "ciao a tutti", after: "Ciao a tutti"),
                RuleExample(rule: .apostrophes, before: "l idea", after: "l'idea"),
                RuleExample(rule: .commas, before: "se puoi fammi sapere", after: "se puoi, fammi sapere"),
                RuleExample(rule: .sentenceEndings, before: "a domani", after: "a domani."),
                RuleExample(rule: .otherPunctuation, before: "davvero?!", after: "davvero?"),
                RuleExample(rule: .spacing, before: "ciao  a tutti", after: "ciao a tutti"),
            ]
        case .dutch:
            return [
                RuleExample(rule: .typos, before: "de vergaderng", after: "de vergadering"),
                RuleExample(rule: .grammar, before: "zij loop", after: "zij lopen"),
                RuleExample(rule: .nounCapitalisation, before: "ik werk bij google", after: "ik werk bij Google"),
                RuleExample(rule: .capitalisation, before: "hallo allemaal", after: "Hallo allemaal"),
                RuleExample(rule: .apostrophes, before: "s morgens", after: "'s morgens"),
                RuleExample(rule: .commas, before: "als je kunt laat het weten", after: "als je kunt, laat het weten"),
                RuleExample(rule: .sentenceEndings, before: "tot morgen", after: "tot morgen."),
                RuleExample(rule: .otherPunctuation, before: "echt?!", after: "echt?"),
                RuleExample(rule: .spacing, before: "hallo  allemaal", after: "hallo allemaal"),
            ]
        case .portuguese:
            return [
                RuleExample(rule: .typos, before: "a reunio", after: "a reunião"),
                RuleExample(rule: .grammar, before: "eles come", after: "eles comem"),
                RuleExample(rule: .nounCapitalisation, before: "trabalho na google", after: "trabalho na Google"),
                RuleExample(rule: .capitalisation, before: "olá a todos", after: "Olá a todos"),
                RuleExample(rule: .commas, before: "se puderes avisa-me", after: "se puderes, avisa-me"),
                RuleExample(rule: .sentenceEndings, before: "até amanhã", after: "até amanhã."),
                RuleExample(rule: .otherPunctuation, before: "a sério?!", after: "a sério?"),
                RuleExample(rule: .spacing, before: "olá  a todos", after: "olá a todos"),
            ]
        }
    }

    /** The rules this language has anything to say about. */
    /**
     What a rule is called in this language.

     The same test answers a different question depending on the language. A
     capital in the middle of a German sentence is usually an ordinary noun,
     which is a rule German has and some people do not want applied. In English
     it is almost always a name or a place. Calling both "noun capitals" was
     accurate for German and meaningless everywhere else.

     Asked of the language rather than of the rule, so the rule does not have to
     know every language there is.
     */
    func label(for rule: CorrectionRule) -> String {
        switch (rule, self) {
        case (.nounCapitalisation, .german): return "Noun capitals"
        case (.nounCapitalisation, _): return "Names and places"
        default: return rule.displayName
        }
    }

    /**
     Words that differ only in grammar, where the ending alone cannot show it.

     "was" to "were" or "der" to "dem" change more than an ending, so the
     ending test refuses them, yet each is the same word agreeing with the
     sentence around it. A change within one group is grammar; a change from
     one group to another is a different word and stays refused.

     Grouped by tense, never by verb, since "is" to "was" changes when
     something happened rather than how the sentence is built. Only the two
     languages with datasets have groups; the others rely on the ending test
     until they can be measured.
     */
    var grammarGroups: [Set<String>] {
        switch self {
        case .english:
            return [
                ["am", "is", "are"],
                ["was", "were"],
                ["have", "has"],
                ["do", "does"],
                ["a", "an"],
                ["this", "these"],
                ["that", "those"],
            ]
        case .german:
            return [
                ["bin", "bist", "ist", "sind", "seid"],
                ["war", "warst", "waren", "wart"],
                ["habe", "hast", "hat", "haben", "habt"],
                ["hatte", "hattest", "hatten", "hattet"],
                ["werde", "wirst", "wird", "werden", "werdet"],
                ["der", "die", "das", "den", "dem", "des"],
                ["ein", "eine", "einen", "einem", "einer", "eines"],
                ["kein", "keine", "keinen", "keinem", "keiner", "keines"],
                ["mein", "meine", "meinen", "meinem", "meiner", "meines"],
                ["dein", "deine", "deinen", "deinem", "deiner", "deines"],
                ["unser", "unsere", "unseren", "unserem", "unserer", "unseres"],
                ["dieser", "diese", "dieses", "diesen", "diesem"],
                ["welcher", "welche", "welches", "welchen", "welchem"],
            ]
        /**
         The same shape as the two above, and built from the same test: a word
         the ending rule cannot reach, because the stem changes too, yet which
         is the same word agreeing with the sentence around it. Grouped by
         tense, never by verb.

         Written from the grammar rather than from measurement, since these
         languages have datasets but no sweep behind them yet. Each group is
         what a form of "to be", "to have" or an article does, and nothing else
         has been added on a hunch.
         */
        case .french:
            return [
                ["suis", "es", "est", "sommes", "êtes", "sont"],
                ["étais", "était", "étions", "étiez", "étaient"],
                ["ai", "as", "a", "avons", "avez", "ont"],
                ["avais", "avait", "avions", "aviez", "avaient"],
                ["le", "la", "les", "l'"],
                ["un", "une", "des"],
                ["ce", "cet", "cette", "ces"],
                ["mon", "ma", "mes"],
                ["ton", "ta", "tes"],
                ["son", "sa", "ses"],
                ["notre", "nos"],
                ["votre", "vos"],
                ["leur", "leurs"],
            ]
        case .spanish:
            return [
                ["soy", "eres", "es", "somos", "sois", "son"],
                ["era", "eras", "éramos", "erais", "eran"],
                ["estoy", "estás", "está", "estamos", "estáis", "están"],
                ["he", "has", "ha", "hemos", "habéis", "han"],
                ["el", "la", "los", "las"],
                ["un", "una", "unos", "unas"],
                ["este", "esta", "estos", "estas"],
                ["ese", "esa", "esos", "esas"],
                ["mi", "mis"],
                ["tu", "tus"],
                ["su", "sus"],
                ["nuestro", "nuestra", "nuestros", "nuestras"],
            ]
        case .italian:
            return [
                ["sono", "sei", "è", "siamo", "siete"],
                ["ero", "eri", "era", "eravamo", "eravate", "erano"],
                ["ho", "hai", "ha", "abbiamo", "avete", "hanno"],
                ["il", "lo", "la", "i", "gli", "le", "l'"],
                ["un", "uno", "una", "un'"],
                ["questo", "questa", "questi", "queste"],
                ["quello", "quella", "quelli", "quelle"],
                ["mio", "mia", "miei", "mie"],
                ["tuo", "tua", "tuoi", "tue"],
                ["suo", "sua", "suoi", "sue"],
                ["del", "della", "dei", "delle", "dello", "degli"],
            ]
        case .dutch:
            return [
                ["ben", "bent", "is", "zijn"],
                ["was", "waren"],
                ["heb", "hebt", "heeft", "hebben"],
                ["had", "hadden"],
                ["de", "het"],
                ["een", "één"],
                ["deze", "dit", "die", "dat"],
                ["mijn", "mijne"],
                ["jouw", "je"],
                ["ons", "onze"],
            ]
        case .portuguese:
            return [
                ["sou", "és", "é", "somos", "sois", "são"],
                ["era", "eras", "éramos", "éreis", "eram"],
                ["estou", "estás", "está", "estamos", "estais", "estão"],
                ["tenho", "tens", "tem", "temos", "tendes", "têm"],
                ["o", "a", "os", "as"],
                ["um", "uma", "uns", "umas"],
                ["este", "esta", "estes", "estas"],
                ["esse", "essa", "esses", "essas"],
                ["meu", "minha", "meus", "minhas"],
                ["teu", "tua", "teus", "tuas"],
                ["seu", "sua", "seus", "suas"],
                ["do", "da", "dos", "das"],
            ]
        }
    }

    var applicableRules: Set<CorrectionRule> {
        Set(rules.map(\.rule))
    }

    /**
     What the model is told before it sees the text, in the language of the text.

     Instructing the model in English about German text makes it noticeably
     shy: it fixes the obvious misspellings and then leaves sentence
     capitalisation, missing umlauts and missing commas alone. The same request
     written in German, naming the rules that language actually has, recovers
     all three.

     The exception comes first and the rules come last, which is not
     presentation. Measured over the eval datasets, the same exception moved to
     the end costs the on-device model most of its sentence-initial capitals in
     German: it reads "leave this exactly as it is" as advice about the whole
     text rather than about the spans named, and whatever is said last is what
     it does. Restating the capitalisation rule after the exception did not
     recover it; moving the exception above the rules did.

     The exception is worth having even though the guardrail already vetoes
     edits inside those spans. A refused edit counts against the chunk, and a
     chunk that has more refused than accepted is dropped whole, so a model that
     never proposes the edit keeps the corrections around it.

     English and German are tuned by measurement rather than taste. Changing
     either is fine, but re-run `Eval/` afterwards, because small edits here move
     the model's behaviour more than they look like they should. The rest are
     built from the English wording and have never been scored.
     */
    /**
     What the model is told before it sees the text.

     Short on purpose, and the shortness is the finding rather than a matter of
     taste. Fourteen wordings were scored against 168 real messages: the two
     briefest came first and second, and the wording this replaces came last of
     the fourteen. Every long rule list did worse at the very rule it spelled
     out most carefully. One candidate gave a whole bullet to capitalising the
     opening word and managed it four times in forty-one, half of what the old
     wording achieved without mentioning it at all. For a model this small a
     rule buried among thirty others is worse than no rule, so anything added
     here has to earn its place against `Eval/`, not against intuition.

     Nothing is said about links, handles or code any more. `MaskedText`
     replaces them with markers before the model is asked, so there is nothing
     left for an instruction to protect.

     - Parameter startsText: Whether this chunk opens the field. A long message
       is corrected chunk by chunk, and the opening-capital rule read as true of
       every chunk, so the second paragraph of a German letter had `anbei`
       capitalised mid-sentence. Only the chunk that really is the beginning is
       told about the beginning.
     */
    /**
     English opens with an order rather than a description of the result.

     "Start the text with a capital letter" against "Capitalise the first word of
     the text" is worth 4 English cases of 86, 64 to 68, with German untouched.
     The gain is specific to that sentence rather than to imperatives: the
     equally imperative "Capitalise the first word." gains nothing, which is
     reason to hold it loosely.

     It costs a negative, knowingly. The model that capitalises more openings
     also capitalises `cc @sarah` into `CC @sarah` and starts a new capital after
     an emoji. Three attempts to keep the gain without the cost all failed, and
     the one that told it to leave the other capitals alone lost 5 cases and
     raised unrequested changes by half, which is what naming a second rule keeps
     doing to this model. Chris took the trade: four corrections against one
     message altered that was already right.
     */
    /**
     German names the ae/oe/ue/ss substitution on purpose.

     Writing the instructions with real umlauts instead of ASCII changes nothing
     at all, 48 of 82 either way, which is what an earlier sweep found and what
     three separate proposals to do it predicted wrongly. What works is one
     sentence saying what to do with the substitution: 48 to 54, and 112 to 118
     over both languages, with negatives held at 36 of 36 and fewer unrequested
     changes. The gains land exactly on the failures it names.

     That is not a general licence to name rules. The same sweep tried naming
     the German noun-capital rule and it lost 16 cases and four negatives, by
     capitalising everything in sight. A mechanical substitution the model can
     simply apply is worth naming; a judgement it has to exercise is not.
     */
    func instructions(startsText: Bool = true) -> String {
        switch self {
        case .english:
            return """
            Fix spelling, punctuation, capitalisation and spacing. Change \
            nothing else.
            """ + (startsText ? " Start the text with a capital letter." : "")
        case .german:
            return """
            Korrigiere Rechtschreibung, Satzzeichen, Groß- und \
            Kleinschreibung und Abstände. Schreibe ae, oe, ue und ss als ä, ö, \
            ü und ß. Ändere sonst nichts.
            """ + (startsText ? " Das erste Wort des Textes wird großgeschrieben." : "")
        /**
         Built from the English wording and never scored, since only English and
         German have datasets. Naming the language is worth several points in
         German, so the same is assumed here.
         */
        case .french, .spanish, .italian, .dutch, .portuguese:
            return """
            Fix spelling, accents, punctuation, capitalisation and spacing in \
            this \(displayName) text. Change nothing else.
            """ + (startsText ? " Start the text with a capital letter." : "")
        }
    }

    /**
     The turn that carries the text.

     The two languages want opposite things here, which is why they no longer
     share a shape. German gains seven cases from the bare imperative and
     English loses four from it, measured twice: once on the tuning set and
     again on all 168 with the same size and sign. Naming the language in the
     turn buys nothing once the instructions are already in that language,
     which is where German gets the signal from.

     Anything that is not a plain imperative is best avoided. A field label, a
     fenced block and a "here is a message" framing were all tried, and all
     three sent the model into a runaway generation on some inputs, taking p95
     from under two seconds to about fifty.

     - Parameter quoted: Puts the text in quotation marks, followed by a line
       break, which Apple's model needs and a downloaded one does not. Guided
       generation appends its own instructions straight after the prompt, and
       a text that stops mid-sentence ran into them: the model took them for
       more of the text and wrote "response format in json" into its answer, on
       17 of the 182 dataset cases. Quoted, it did so on none, with the score
       unchanged under the guardrail and 14 cases better without it. Gemma,
       which has nothing appended, lost 13 cases to the quotes.
     */
    func prompt(for text: String, quoted: Bool = false) -> String {
        let text = quoted ? "\"\(text)\"\n" : text

        switch self {
        case .german:
            return "Korrigiere:\n\n\(text)"
        case .english:
            return "Correct this English text, keeping every word:\n\n\(text)"
        default:
            return "Correct this \(displayName) text, keeping every word:\n\n\(text)"
        }
    }
}

/**
 Works out which language a passage is in.

 Constrained to the languages the user has enabled rather than open-ended, since
 a short message is easy to mistake for a neighbouring language and the only
 cost of a wrong answer is a worse correction. Detection runs per chunk because
 mixing languages inside one message is normal for the people this app is for.
 */
struct LanguageDetector: Sendable {
    let enabled: [CorrectionLanguage]

    init(enabled: [CorrectionLanguage] = CorrectionLanguage.allCases.filter(\.isEnabledByDefault)) {
        self.enabled = enabled.isEmpty ? [.english] : enabled
    }

    /**
     How sure the recogniser has to be before its answer may drop the text.

     Seven languages are offered to it, so a guess is worth about 0.14 and
     anything under a half is the recogniser saying it does not know. Measured
     over the datasets cut to their first three words, which is what a short
     message looks like: this rescues four texts that were dropped and wrongly
     keeps one. A higher floor trades worse, 0.60 rescues six and wrongly keeps
     seven, and on whole sentences every floor scores the same, because there
     the recogniser is certain either way.
     */
    private static let certainty = 0.5

    /**
     Which language this text is in, or nil if it is not one being corrected.

     Detection deliberately ranges over every language the app knows rather than
     only the enabled ones. Constraining it to the enabled set did not make
     Typoless ignore the others, it made it mislabel them: with only English
     added, a German line came back as English and was corrected under English
     rules by an app the user believed was not set up for German. Worse, with a
     single language enabled the recogniser was skipped entirely and everything
     was declared to be that language without being read at all.

     Only a confident answer is allowed to drop the text, though. "chekc this
     todo" reads as Portuguese at 0.36, with Spanish at 0.32 and English at
     0.30, and was silently ignored by an app whose whole purpose is the typo
     that confused it: the misspelling costs the recogniser the very letters it
     judges a language by, and the shorter the text, the less is left. Under the
     floor, the likeliest language the user does correct is used instead.
     */
    /**
     What to do with a piece of text, and what was read in it either way.

     The language is worth keeping even when the answer is to leave the text
     alone: "not one of your languages" is an answer a user can act on, and
     "read as Portuguese" tells them which switch to look at.
     */
    enum Choice: Sendable, Equatable {
        case correct(CorrectionLanguage)
        case leave(detected: CorrectionLanguage?)
    }

    /** The answer without its reasons, for callers that only need the language. */
    func detect(_ text: String) -> CorrectionLanguage? {
        switch choose(text) {
        case .correct(let language): return language
        case .leave: return nil
        }
    }

    /**
     - Parameter preferred: The language of the text this one sits in, used when
       the piece on its own is too short to have a language of its own. A
       signature, a name or a greeting carries almost no signal, and the field
       around it usually carries plenty.
     */
    func choose(_ text: String, preferring preferred: CorrectionLanguage? = nil) -> Choice {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = CorrectionLanguage.allCases.map(\.nlLanguage)
        recognizer.processString(text)

        guard
            let dominant = recognizer.dominantLanguage,
            let match = CorrectionLanguage.allCases.first(where: { $0.nlLanguage == dominant })
        else {
            /** Nothing recognisable, so the text around it, or the first language asked for. */
            let fallback = preferred.flatMap { enabled.contains($0) ? $0 : nil } ?? enabled.first

            return fallback.map(Choice.correct) ?? .leave(detected: nil)
        }

        let hypotheses = recognizer.languageHypotheses(withMaximum: CorrectionLanguage.allCases.count)

        /**
         Sure of itself, so its answer stands, unless the dictionaries disagree
         before the text is dropped.

         Sure is not the same as right when the text has typos. "create teh
         draft in X, here is teh enw image:" reads as Dutch at 0.69 and was
         dropped four times in a row, while two thirds of its words are English
         and fewer than half are Dutch. A line that really is Dutch is known
         to the Dutch dictionary at least as well as to any other, so it is
         still left alone.
         */
        if hypotheses[dominant, default: 0] >= Self.certainty {
            if enabled.contains(match) { return .correct(match) }

            guard let written = writtenIn(text, ratherThan: match) else { return .leave(detected: match) }

            Log.app.info(
                "Read as \(match.rawValue, privacy: .public), but more of its words are \(written.rawValue, privacy: .public)"
            )

            return .correct(written)
        }

        /**
         Not sure, so the text this sits in decides.

         An all-German message signed with a name reads as English on that line
         alone, at a confidence barely above a guess, and the line was then
         corrected under English rules inside a German message. The field scores
         German at 1.00, which is the better evidence and the one a person would
         use.
         */
        if let preferred, enabled.contains(preferred) { return .correct(preferred) }

        if enabled.contains(match) { return .correct(match) }

        let likeliest = enabled.max {
            hypotheses[$0.nlLanguage, default: 0] < hypotheses[$1.nlLanguage, default: 0]
        } ?? enabled.first

        return likeliest.map(Choice.correct) ?? .leave(detected: match)
    }

    /**
     The enabled language whose dictionary knows more of the words than the
     detected language's does, or nil if none does.

     Strictly more, so a tie keeps the recogniser's answer. Nil as well where
     the Mac has no dictionary for the detected language, since a missing word
     list would otherwise count as a language with no words at all.
     */
    private func writtenIn(_ text: String, ratherThan detected: CorrectionLanguage) -> CorrectionLanguage? {
        guard let detectedShare = WordList.share(of: text, in: detected) else { return nil }

        let best = enabled
            .compactMap { language in WordList.share(of: text, in: language).map { (language, $0) } }
            .max { $0.1 < $1.1 }

        guard let best, best.1 > detectedShare else { return nil }

        return best.0
    }
}
