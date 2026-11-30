#if os(macOS)
import AppKit
import XCTest
@testable import Reader

final class MacWindowMonitorTests: XCTestCase {
    private func makeTestWindow() -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.orderBack(nil)
        return win
    }

    private func makeArrowKeyEvent(windowNumber: Int, keyCode: UInt16, timestamp: TimeInterval) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.numericPad, .function],
            timestamp: timestamp,
            windowNumber: windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @MainActor
    func testConsumedArrowKeyReturnsNilWithoutLeakingAndDeduplicatesRepost() {
        defer { MacWindowMonitorHub.shared.resetForTesting() }
        let win = makeTestWindow()
        defer { win.close() }

        var handledCount = 0
        let bridge = MacWindowBridge(
            frameAutosaveKey: "test_reader_key",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            onKeyDown: { event, _, _ in
                if event.keyCode == 124 {
                    handledCount += 1
                    return nil
                }
                return event
            }
        )
        let coord = bridge.makeCoordinator()
        MacWindowMonitorHub.shared.register(window: win, coordinator: coord)

        let event = makeArrowKeyEvent(windowNumber: win.windowNumber, keyCode: 124, timestamp: 1234.5)
        let firstResult = MacWindowMonitorHub.shared.dispatchKeyDown(event)
        XCTAssertNil(firstResult, "Handled key event must return nil so AppKit does not beep or forward to WKWebView")
        XCTAssertEqual(handledCount, 1)

        // Simulates a duplicate/re-posted identical NSEvent — must be dropped without turning a second page.
        let duplicateResult = MacWindowMonitorHub.shared.dispatchKeyDown(event)
        XCTAssertNil(duplicateResult)
        XCTAssertEqual(handledCount, 1)

        // Unhandled key must still pass through cleanly.
        let otherEvent = makeArrowKeyEvent(windowNumber: win.windowNumber, keyCode: 0, timestamp: 1235.0)
        let otherResult = MacWindowMonitorHub.shared.dispatchKeyDown(otherEvent)
        XCTAssertNotNil(otherResult)
        XCTAssertEqual(handledCount, 1)
    }

    @MainActor
    func testClosingSiblingWindowKeepsSurvivingWindowKeyDispatchAlive() {
        defer { MacWindowMonitorHub.shared.resetForTesting() }
        let winA = makeTestWindow()
        let winB = makeTestWindow()
        defer {
            winA.close()
            winB.close()
        }

        var countA = 0
        var countB = 0
        let bridgeA = MacWindowBridge(
            frameAutosaveKey: "test_a",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            onKeyDown: { event, _, _ in
                if event.keyCode == 123 {
                    countA += 1
                    return nil
                }
                return event
            }
        )
        let bridgeB = MacWindowBridge(
            frameAutosaveKey: "test_b",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            onKeyDown: { event, _, _ in
                if event.keyCode == 123 {
                    countB += 1
                    return nil
                }
                return event
            }
        )
        let coordA = bridgeA.makeCoordinator()
        let coordB = bridgeB.makeCoordinator()

        MacWindowMonitorHub.shared.register(window: winA, coordinator: coordA)
        MacWindowMonitorHub.shared.register(window: winB, coordinator: coordB)

        // Close & unregister Window B.
        MacWindowMonitorHub.shared.unregister(window: winB, coordinator: coordB)
        winB.close()

        // Window A must still receive and consume arrow key events cleanly.
        let evA = makeArrowKeyEvent(windowNumber: winA.windowNumber, keyCode: 123, timestamp: 2000.0)
        let resA = MacWindowMonitorHub.shared.dispatchKeyDown(evA)
        XCTAssertNil(resA)
        XCTAssertEqual(countA, 1)
        XCTAssertEqual(countB, 0)
    }
}
#endif
