@preconcurrency import ApplicationServices
import AppKit
import SwiftUI

/**
 A short message in a pill, shown when something needs saying.

 A panel rather than a system notification. Notifications need a permission
 prompt, which is a poor thing to ask of someone installing an app whose whole
 pitch is that it touches as little as possible, and they are meant for things
 you can afford to read later. This says what happened to the text, while the
 user is still looking at it.

 It goes under the field the user is in, because that is where they look after
 a trigger. A message about the app itself, or one with no field to point at,
 goes under the menu bar icon.

 Non-activating, like the correction overlay, because taking focus would move
 the caret out of whatever they are typing in. That also means it cannot be
 clicked, so it says its piece and goes away on its own.
 */
@MainActor
final class MessagePanel {
    /** Long enough to read a sentence, short enough not to sit in the way. */
    private let duration: Duration = .seconds(3)

    private let panel: NSPanel
    private let hosting: NSHostingView<MessageView>
    private var dismissal: Task<Void, Never>?

    /** The latest message, so a fade that ends late does not hide a newer one. */
    private var shownID = 0

    init() {
        hosting = NSHostingView(rootView: MessageView(message: UserMessage(text: "")))

        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = hosting
    }

    /**
     Shows the message under the field the user is in, or under the status
     item button when there is no field or the message is not about one.
     */
    func show(_ message: UserMessage, under button: NSStatusBarButton) {
        hosting.rootView = MessageView(message: message)

        let size = hosting.fittingSize
        let field = message.isAboutField ? Self.focusedFrame() : nil

        guard let origin = field.flatMap({ origin(for: size, near: $0) }) ?? origin(for: size, under: button) else {
            return
        }

        shownID += 1
        let id = shownID

        /** Rises into place while it fades in, from a little lower. */
        panel.setFrame(NSRect(origin: NSPoint(x: origin.x, y: origin.y - 6), size: size), display: true)
        panel.invalidateShadow()
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(NSRect(origin: origin, size: size), display: true)
        }

        dismissal?.cancel()
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: self?.duration ?? .seconds(3))

            guard !Task.isCancelled else { return }

            self?.fadeOut(id)
        }
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        shownID += 1
        panel.orderOut(nil)
    }

    private func fadeOut(_ id: Int) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, id == self.shownID else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func origin(for size: CGSize, near field: CGRect) -> CGPoint? {
        let screen = NSScreen.screens.max { lhs, rhs in
            lhs.frame.intersection(field).area < rhs.frame.intersection(field).area
        }

        guard let screen, screen.frame.intersects(field) else { return nil }

        return MessagePlacement.origin(for: size, near: field, on: screen.visibleFrame)
    }

    /**
     Centred under the icon, then nudged inside the screen if that would hang
     off it. Anchored to the button rather than to a corner of the screen, so on
     a Mac with several displays it appears under the icon the user just used.
     */
    private func origin(for size: CGSize, under button: NSStatusBarButton) -> CGPoint? {
        guard let buttonWindow = button.window else { return nil }

        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))

        var origin = NSPoint(
            x: anchor.midX - size.width / 2,
            y: anchor.minY - size.height - 6
        )

        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) {
            let margin: CGFloat = 8
            origin.x = min(
                max(origin.x, screen.visibleFrame.minX + margin),
                screen.visibleFrame.maxX - size.width - margin
            )
        }

        return origin
    }

    /**
     The frame of the focused field in Cocoa coordinates, or of its window when
     the field does not say where it is. Nil in this app's own windows, whose
     messages belong under the icon.
     */
    private static func focusedFrame() -> CGRect? {
        guard
            let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else {
            return nil
        }

        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)

        let candidates = [
            element.element(kAXFocusedUIElementAttribute),
            element.element(kAXFocusedWindowAttribute),
        ]

        for candidate in candidates.compactMap(\.self) {
            guard
                let origin = candidate.point(kAXPositionAttribute),
                let size = candidate.size(kAXSizeAttribute),
                size.width > 0, size.height > 0
            else {
                continue
            }

            return ScreenGeometry.cocoaRect(fromTopLeft: CGRect(origin: origin, size: size))
        }

        return nil
    }
}

/** Where a message goes beside a field, in Cocoa coordinates. */
enum MessagePlacement {
    /** Between the field and the message. */
    static let gap: CGFloat = 12
    /** Between the message and the edge of the screen. */
    static let margin: CGFloat = 8
    /** Above the bottom of a field the message has to go inside of. */
    static let inset: CGFloat = 16

    /**
     Under the field, centred on it. Above it when the field is at the bottom
     of the screen, and inside it, at the bottom, when it fills the screen.
     */
    static func origin(for size: CGSize, near field: CGRect, on screen: CGRect) -> CGPoint {
        let x = min(
            max(field.midX - size.width / 2, screen.minX + margin),
            screen.maxX - margin - size.width
        )

        let below = field.minY - gap - size.height
        if below >= screen.minY + margin {
            return CGPoint(x: x, y: below)
        }

        let above = field.maxY + gap
        if above + size.height <= screen.maxY - margin {
            return CGPoint(x: x, y: above)
        }

        return CGPoint(x: x, y: max(field.minY, screen.minY + margin) + inset)
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/** The pill: the app icon with a dot for how it went, and one short line. */
private struct MessageView: View {
    let message: UserMessage

    private static let font = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let maxTextWidth: CGFloat = 340

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 26, height: 26)

                Circle()
                    .fill(dotColor)
                    .frame(width: 9, height: 9)
                    .overlay { Circle().stroke(.black.opacity(0.55), lineWidth: 1.5) }
                    .offset(x: 2, y: 2)
            }

            Text(message.toastText)
                .font(Font(Self.font))
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: textWidth, alignment: .leading)
        }
        .padding(.leading, 9)
        .padding(.trailing, 18)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .fill(Color(white: 0.13).opacity(0.92))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .strokeBorder(.white.opacity(0.12))
        }
        .environment(\.colorScheme, .dark)
    }

    /** One line when it fits, so a short message is a pill and not a box. */
    private var textWidth: CGFloat {
        let width = (message.toastText as NSString).size(withAttributes: [.font: Self.font]).width
        return min(ceil(width) + 2, Self.maxTextWidth)
    }

    private var dotColor: Color {
        switch message.tone {
        case .clean: .green
        case .refused: .orange
        case .failed: .red
        }
    }
}
