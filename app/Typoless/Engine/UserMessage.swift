/** Something the app tells the user after a trigger, in a short toast. */
struct UserMessage: Equatable, Sendable {
    /** What the message says about the text, which sets the colour of its dot. */
    enum Tone: Sendable {
        /** The text needed nothing. */
        case clean
        /** There was something to fix, and the app did not change it. */
        case refused
        /** The app could not do what was asked. */
        case failed
    }

    let text: String
    var tone = Tone.failed

    /**
     Whether the message is about the field the user is in. It then goes under
     that field. A message about the app itself goes under the menu bar icon.
     */
    var isAboutField = true

    /**
     The text as a toast or the menu shows it: a short label, which takes no
     full stop at the end. The full stop between two sentences stays.
     */
    var toastText: String {
        text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text
    }
}

extension CorrectionOutcome {
    /**
     What to say when the field did not move, which is not always the same thing.

     "Nothing to fix" is a claim about the text, and it is false whenever
     something was refused: the user who hears it reads their own sentence
     again, finds the mistake still in it, and presses the key a second time.
     The refusal already carries a sentence of its own, written for the history
     window, and saying the same thing in both places means there is only one
     wording to keep true.

     Where several different reasons apply, none of them is the answer, so the
     line says where all of them are instead.
     */
    var messageWhenNothingChanged: UserMessage {
        if let reason = sharedRefusal { return UserMessage(text: reason, tone: .refused) }

        guard notes.contains(where: { !$0.isApplied }) else {
            return UserMessage(text: "Nothing to fix.", tone: .clean)
        }

        return UserMessage(text: "Nothing was corrected. Open History to see why.", tone: .refused)
    }
}
