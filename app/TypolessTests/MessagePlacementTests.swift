import CoreGraphics
import Testing
@testable import Typoless

/** Where a message goes, in Cocoa coordinates: the origin is the bottom left corner. */
struct MessagePlacementTests {
    private static let screen = CGRect(x: 0, y: 0, width: 1_440, height: 900)
    private static let size = CGSize(width: 200, height: 44)

    @Test func `a message goes centred under the field`() {
        // Arrange
        let field = CGRect(x: 400, y: 500, width: 600, height: 100)

        // Act
        let origin = MessagePlacement.origin(for: Self.size, near: field, on: Self.screen)

        // Assert
        #expect(origin == CGPoint(x: 600, y: 444))
    }

    @Test func `a field at the bottom of the screen gets its message above it`() {
        // Arrange
        let field = CGRect(x: 400, y: 10, width: 600, height: 100)

        // Act
        let origin = MessagePlacement.origin(for: Self.size, near: field, on: Self.screen)

        // Assert
        #expect(origin == CGPoint(x: 600, y: 122))
    }

    @Test func `a field that fills the screen gets its message inside, at the bottom`() {
        // Arrange
        let field = CGRect(x: 0, y: 0, width: 1_440, height: 900)

        // Act
        let origin = MessagePlacement.origin(for: Self.size, near: field, on: Self.screen)

        // Assert
        #expect(origin == CGPoint(x: 620, y: 24))
    }

    @Test func `a message near the edge of the screen stays on it`() {
        // Arrange
        let field = CGRect(x: 1_380, y: 500, width: 60, height: 20)

        // Act
        let origin = MessagePlacement.origin(for: Self.size, near: field, on: Self.screen)

        // Assert
        #expect(origin == CGPoint(x: 1_232, y: 444))
    }
}
