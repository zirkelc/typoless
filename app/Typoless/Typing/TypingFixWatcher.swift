@preconcurrency import ApplicationServices
import AppKit
import Carbon.HIToolbox
import Observation

/**
 Replaces a listed typo as soon as the key after it is typed.

 The only part of the app that sees key presses before anybody asks for a
 correction. A global `NSEvent` monitor for key presses never fires without
 Input Monitoring, and neither does an event tap, so this needs that permission
 in addition to Accessibility. The tap is listen-only: it cannot change or
 swallow a key, and it is not slowed down by anything done here.

 What it keeps is the word being typed, in memory, until the next space. Nothing
 is logged or written to disk, and no text is read from the field until a key
 completes a listed typo.

 The fix is typed rather than written through the accessibility API, as
 backspaces and then the fix. That is the one way of writing that every app
 takes, Chromium and Electron included, and it puts the change in the app's own
 undo history.
 */
@MainActor
@Observable
final class TypingFixWatcher {
    /** Whether the tap is attached and seeing keys. */
    private(set) var isRunning = false

    /** Whether the system lets this app see key presses in other apps. */
    private(set) var hasInputMonitoring = CGPreflightListenEventAccess()

    /** Asked at the moment of a fix, so a change under Apps applies at once. */
    @ObservationIgnored var policy: () -> AppPolicy = { AppPolicy() }

    /** Whether to mark a fixed word, asked at each fix, so the field is not read for nothing. */
    @ObservationIgnored var showsFlash: () -> Bool = { false }

    /** Marks a fixed word, with its rects on screen in the top-left origin space. */
    @ObservationIgnored var flash: ([CGRect]) -> Void = { _ in }

    @ObservationIgnored private var fixer = TypingFixer(fixes: [])
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?

    /**
     A fix that waits for the field to catch up, with the keys typed since.

     Fast typing puts the next letter in the field before the fix is done.
     Those letters are deleted with the typo and typed again after the fix,
     which works only while they are plain text: a key that moves the caret or
     deletes something cancels the fix.
     */
    @ObservationIgnored private var pending: TypingMatch?
    @ObservationIgnored private var pendingID = 0

    /** Logged once per start, because a tap that gets no keys looks the same as one that matches nothing. */
    @ObservationIgnored private var hasSeenKey = false

    /**
     How long a fix waits before it reads the field.

     The tap sees a key before the app does, and the field has to show the
     typed word and the key after it before it can be checked.
     */
    private static let settleDelay: Duration = .milliseconds(40)

    /** How often, and how many times, the field is read for the fix to show. */
    private static let flashInterval: Duration = .milliseconds(30)
    private static let flashAttempts = 10

    /** More keys than this while a fix waits is not typing that can be retyped safely. */
    private static let trailingLimit = 8

    /**
     Marks the keys this app types, so the tap can tell them from the user's.
     The value is arbitrary, and only has to be one no other app uses.
     */
    private static let ownEventMarker: Int64 = 0x7479_706F

    /** Most characters one synthetic key press carries. */
    private static let charactersPerEvent = 20

    var fixes: [TypingFix] = [] {
        didSet { fixer = TypingFixer(fixes: fixes) }
    }

    /** Checks the permission again, because it is changed in System Settings. */
    func refreshAccess() {
        let current = CGPreflightListenEventAccess()
        if current != hasInputMonitoring { hasInputMonitoring = current }
    }

    /**
     Asks for Input Monitoring.

     The first request shows the system's dialog and adds this app to the list
     in System Settings, and the dialog has its own button to that list.
     Opening the list as well would put two windows on screen for one
     request. The system shows its dialog only once, so every later request
     opens the list instead.
     */
    func requestAccess() {
        refreshAccess()
        guard !hasInputMonitoring else { return }

        let defaults = UserDefaults.standard
        if defaults.bool(forKey: DefaultsKey.hasAskedForInputMonitoring) {
            open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent")
        } else {
            defaults.set(true, forKey: DefaultsKey.hasAskedForInputMonitoring)
            _ = CGRequestListenEventAccess()
        }

        refreshAccess()
    }

    /** Returns whether the tap is running, which it cannot be without Input Monitoring. */
    @discardableResult
    func start() -> Bool {
        refreshAccess()
        guard tap == nil else { return true }

        let mask = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }

                let watcher = Unmanaged<TypingFixWatcher>.fromOpaque(refcon).takeUnretainedValue()
                MainActor.assumeIsolated { watcher.handle(type, event) }

                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Log.app.info("Could not watch typing, because Input Monitoring is not allowed")
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.tap = tap
        self.source = source
        fixer.reset()
        hasSeenKey = false

        /** Another app has another field, and nothing collected belongs to it. */
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fixer.reset()
                self?.pending = nil
            }
        }

        isRunning = true
        Log.app.info("Watching typing for listed typos")
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }

        tap = nil
        source = nil
        activationObserver = nil
        fixer.reset()
        pending = nil

        if isRunning {
            isRunning = false
            Log.app.info("Stopped watching typing")
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            /** The system turns a tap off when it is slow, and it does not turn it back on. */
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            fixer.reset()
            pending = nil

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            fixer.reset()
            pending = nil

        case .keyDown:
            guard
                event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMarker,
                let key = Self.typedKey(from: event)
            else {
                return
            }

            if !hasSeenKey {
                hasSeenKey = true
                Log.app.info("Typing watch sees key presses")
            }

            let match = fixer.handle(key)

            if let waiting = pending {
                if case .text(let text) = key, match == nil, waiting.trailing.count < Self.trailingLimit {
                    pending = waiting.followed(by: text)
                    return
                }
                pending = nil
            }

            guard let match else { return }

            Log.app.info("A listed typo is complete, checking the field")
            pending = match
            pendingID += 1

            let id = pendingID
            Task { [weak self] in
                try? await Task.sleep(for: Self.settleDelay)
                self?.applyPending(id)
            }

        default:
            break
        }
    }

    private func applyPending(_ id: Int) {
        guard isRunning, id == pendingID, let match = pending else { return }

        pending = nil

        /** A password field turns this on, and nothing is typed into one. */
        guard !IsSecureEventInputEnabled() else {
            Log.app.info("Left a listed typo alone, because secure input is on")
            return
        }

        guard
            let frontmost = NSWorkspace.shared.frontmostApplication,
            frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            policy().permits(frontmost.bundleIdentifier)
        else {
            Log.app.info("Left a listed typo alone, because Typoless does not correct in this app")
            return
        }

        switch Self.textBeforeCaret() {
        case .secure:
            Log.app.info("Left a listed typo alone, because the field is a password field")
            return

        case .text(let before, _):
            guard TypingFixer.confirms(match, before: before) else {
                Log.app.info("Left a listed typo alone, because the field does not show it before the caret")
                return
            }

        case .unreadable:
            /**
             Trusted on the keys alone. These are mostly Electron apps and
             terminals, which have no autocorrect of their own to change the
             word in between. After a click the keys before the word are not
             known, and the caret can be right after letters that were there
             before. That is rare when a whole listed typo follows, and the
             fix is in view.
             */
            Log.app.info("The field cannot be read, so the typed keys are trusted")
        }

        typeFix(match)
        Log.app.info("Fixed a listed typo as it was typed")

        if showsFlash() {
            Task { [weak self] in await self?.flash(match) }
        }
    }

    /**
     Marks the fix once the field shows it.

     The app takes the typed keys in its own time, so the field is read again
     until it ends in the fix. A field that cannot be read cannot say where its
     text is either, and gets no mark.
     */
    private func flash(_ match: TypingMatch) async {
        for _ in 0..<Self.flashAttempts {
            try? await Task.sleep(for: Self.flashInterval)

            guard case .text(let before, let element) = Self.textBeforeCaret() else { return }
            guard let range = TypingFixer.fixedRange(of: match, before: before) else { continue }

            if let rect = element.boundsForRange(CFRange(location: range.location, length: range.length)),
               rect.width > 0, rect.height > 0 {
                flash([rect])
            }
            return
        }
    }

    /** What the focused field holds before the caret, as far as it says. */
    private enum FieldState {
        case text(String, AXUIElement)
        case secure
        case unreadable
    }

    private static func textBeforeCaret() -> FieldState {
        guard let focused = AXUIElementCreateSystemWide().element(kAXFocusedUIElementAttribute) else {
            return .unreadable
        }

        /** Short, because this runs on the main thread while the user types. */
        AXUIElementSetMessagingTimeout(focused, 0.25)

        if focused.string(kAXSubroleAttribute) == "AXSecureTextField" { return .secure }

        guard
            let value = focused.string(kAXValueAttribute),
            let caret = focused.range(kAXSelectedTextRangeAttribute),
            caret.length == 0,
            caret.location >= 0,
            caret.location <= (value as NSString).length
        else {
            return .unreadable
        }

        return .text((value as NSString).substring(to: caret.location), focused)
    }

    /** Deletes the typo and the key after it, then types the fix and that key again. */
    private func typeFix(_ match: TypingMatch) {
        guard let source = CGEventSource(stateID: .privateState) else { return }

        source.userData = Self.ownEventMarker

        for _ in 0..<match.deleteCount {
            press(CGKeyCode(kVK_Delete), source: source)
        }

        /** Split between characters, so no event carries half of one. */
        var chunk: [UniChar] = []
        for character in match.replacement {
            let units = Array(String(character).utf16)
            if chunk.count + units.count > Self.charactersPerEvent {
                press(text: chunk, source: source)
                chunk = []
            }
            chunk += units
        }
        if !chunk.isEmpty { press(text: chunk, source: source) }
    }

    private func press(_ keyCode: CGKeyCode, source: CGEventSource) {
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { continue }

            /** Without this, a modifier the user still holds would turn backspace into a word delete. */
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
    }

    private func press(text: [UniChar], source: CGEventSource) {
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown) else { continue }

            event.flags = []
            text.withUnsafeBufferPointer { buffer in
                event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
            }
            event.post(tap: .cghidEventTap)
        }
    }

    /** Keys that move the caret or act on the field, rather than put text into it. */
    private static let caretKeys: Set<Int> = [
        kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape, kVK_ForwardDelete,
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
    ]

    /** Nil for a key that changes nothing, such as the first half of a dead key. */
    private static func typedKey(from event: CGEvent) -> TypedKey? {
        let flags = event.flags

        /** A shortcut: it can select, paste or move by a word, and none of that is typing. */
        if flags.contains(.maskCommand) || flags.contains(.maskControl) { return .other }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))

        if keyCode == kVK_Delete {
            /** Option-backspace deletes a whole word, which leaves the caret somewhere unknown. */
            return flags.contains(.maskAlternate) ? .other : .deleteBackward
        }

        if caretKeys.contains(keyCode) { return .other }

        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(
            maxStringLength: characters.count,
            actualStringLength: &length,
            unicodeString: &characters
        )

        guard length > 0 else { return nil }

        let text = String(utf16CodeUnits: characters, count: length)

        /** Function keys arrive as private-use characters, and control keys as control characters. */
        let isTyping = text.unicodeScalars.allSatisfy {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .privateUse
        }

        return isTyping ? .text(text) : .other
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }
}
