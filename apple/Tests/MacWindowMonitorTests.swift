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
        win.isReleasedWhenClosed = false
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

    @MainActor
    func testFrontmostReaderWindowReceivesArrowKeysWhenKeyWindowStuckOnLibraryOrSiblingStage() {
        let hub = MacWindowMonitorHub.shared
        defer { hub.resetForTesting() }

        let libraryWin = makeTestWindow()
        let readerA = makeTestWindow()
        let readerB = makeTestWindow()
        defer {
            libraryWin.close()
            readerA.close()
            readerB.close()
        }

        var countA = 0
        var countB = 0
        let bridgeA = MacWindowBridge(
            frameAutosaveKey: "test_stage_a",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            bookId: "book-a",
            onKeyDown: { event, _, _ in
                if event.keyCode == 124 {
                    countA += 1
                    return nil
                }
                return event
            }
        )
        let bridgeB = MacWindowBridge(
            frameAutosaveKey: "test_stage_b",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            bookId: "book-b",
            onKeyDown: { event, _, _ in
                if event.keyCode == 124 {
                    countB += 1
                    return nil
                }
                return event
            }
        )
        let coordA = bridgeA.makeCoordinator()
        let coordB = bridgeB.makeCoordinator()
        hub.register(window: readerA, coordinator: coordA)
        hub.register(window: readerB, coordinator: coordB)

        // Reader B comes to the front in Stage Manager, while NSEvent.window / keyWindow is still stuck on Library.
        hub.orderedWindowsProvider = { [readerB, libraryWin, readerA] }
        hub.keyWindowProvider = { libraryWin }
        let staleLibraryEvent = makeArrowKeyEvent(windowNumber: libraryWin.windowNumber, keyCode: 124, timestamp: 3001.0)
        XCTAssertNil(hub.dispatchKeyDown(staleLibraryEvent))
        XCTAssertEqual(countA, 0)
        XCTAssertEqual(countB, 1, "Frontmost Reader B must receive arrow keys even if keyWindow lagged on Library")

        // Switch to Reader A in front while NSEvent.window / keyWindow lagged on Reader B in Stage Manager strip.
        hub.orderedWindowsProvider = { [readerA, readerB, libraryWin] }
        hub.keyWindowProvider = { readerB }
        let staleSiblingEvent = makeArrowKeyEvent(windowNumber: readerB.windowNumber, keyCode: 124, timestamp: 3002.0)
        XCTAssertNil(hub.dispatchKeyDown(staleSiblingEvent))
        XCTAssertEqual(countA, 1, "Frontmost Reader A must receive arrow keys instead of background Reader B")
        XCTAssertEqual(countB, 1)

        // When Library is genuinely frontmost and key, arrow keys must pass through to Library untouched.
        hub.orderedWindowsProvider = { [libraryWin, readerA, readerB] }
        hub.keyWindowProvider = { libraryWin }
        let genuineLibraryEvent = makeArrowKeyEvent(windowNumber: libraryWin.windowNumber, keyCode: 124, timestamp: 3003.0)
        XCTAssertNotNil(hub.dispatchKeyDown(genuineLibraryEvent))
        XCTAssertEqual(countA, 1)
        XCTAssertEqual(countB, 1)
    }

    @MainActor
    func testChildPopoverWindowRoutesThroughOwningFrontmostReaderWindow() {
        let hub = MacWindowMonitorHub.shared
        defer { hub.resetForTesting() }

        let readerWin = makeTestWindow()
        let popoverWin = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 320, height: 420),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        popoverWin.isReleasedWhenClosed = false
        readerWin.addChildWindow(popoverWin, ordered: .above)
        defer {
            readerWin.removeChildWindow(popoverWin)
            popoverWin.orderOut(nil)
            readerWin.orderOut(nil)
        }

        var observedTarget: NSWindow?
        let bridge = MacWindowBridge(
            frameAutosaveKey: "test_popover_child",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            onKeyDown: { event, _, targetWin in
                observedTarget = targetWin
                if event.keyCode == 53 {
                    return nil
                }
                return event
            }
        )
        let coord = bridge.makeCoordinator()
        hub.register(window: readerWin, coordinator: coord)
        hub.orderedWindowsProvider = { [popoverWin, readerWin] }
        hub.keyWindowProvider = { popoverWin }

        let escEvent = makeArrowKeyEvent(windowNumber: popoverWin.windowNumber, keyCode: 53, timestamp: 4001.0)
        XCTAssertNil(hub.dispatchKeyDown(escEvent))
        XCTAssertTrue(observedTarget === popoverWin)
    }

    @MainActor
    func testTopBarHoverShowsOnlyInsideTopBandAndNeverSticksOnExitOrTeardown() {
        let hub = MacWindowMonitorHub.shared
        defer { hub.resetForTesting() }

        let readerA = makeTestWindow()
        let readerB = makeTestWindow()
        defer {
            readerA.close()
            readerB.close()
        }

        let holderA = MacWindowHolder()
        let holderB = MacWindowHolder()
        holderA.window = readerA
        holderB.window = readerB

        let bridgeA = MacWindowBridge(
            frameAutosaveKey: "test_hover_a",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            bookId: "book-a",
            windowHolder: holderA,
            tracksTopHover: true
        )
        let bridgeB = MacWindowBridge(
            frameAutosaveKey: "test_hover_b",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            bookId: "book-b",
            windowHolder: holderB,
            tracksTopHover: true
        )
        let coordA = bridgeA.makeCoordinator()
        let coordB = bridgeB.makeCoordinator()
        hub.register(window: readerA, coordinator: coordA)
        hub.register(window: readerB, coordinator: coordB)

        // Hover inside top 20pt of Reader A -> shows Reader A controls only.
        let frameA = readerA.frame
        hub.mouseLocationProvider = { NSPoint(x: frameA.midX, y: frameA.maxY - 20) }
        hub.topWindowNumberAtPoint = { _ in readerA.windowNumber }
        hub.evaluateAllTopHovers(forceSync: false)
        XCTAssertTrue(holderA.isTopBarHovered)
        XCTAssertFalse(holderB.isTopBarHovered)

        // Move cursor down into the reading body (distFromTop = 240pt) -> immediately hides.
        hub.mouseLocationProvider = { NSPoint(x: frameA.midX, y: frameA.maxY - 240) }
        hub.evaluateAllTopHovers(forceSync: false)
        XCTAssertFalse(holderA.isTopBarHovered)

        // Hover top of Reader A again, then switch Reader B in front covering that point -> Reader A hides, Reader B shows.
        hub.mouseLocationProvider = { NSPoint(x: frameA.midX, y: frameA.maxY - 20) }
        hub.topWindowNumberAtPoint = { _ in readerA.windowNumber }
        hub.evaluateAllTopHovers(forceSync: false)
        XCTAssertTrue(holderA.isTopBarHovered)

        hub.topWindowNumberAtPoint = { _ in readerB.windowNumber }
        hub.evaluateAllTopHovers(forceSync: false)
        XCTAssertFalse(holderA.isTopBarHovered, "Covered window must immediately clear top-bar hover")
        XCTAssertTrue(holderB.isTopBarHovered)

        // Transient SwiftUI coordinator dismantle must NOT kill a live MacWindowHolder's hover or key routing.
        coordB.teardown(fromDeinit: false)
        hub.mouseLocationProvider = { NSPoint(x: frameA.midX, y: frameA.maxY - 240) }
        hub.evaluateAllTopHovers(forceSync: false)
        XCTAssertFalse(holderB.isTopBarHovered, "Live holder must continue tracking hover exit after coordinator dismantle")

        hub.mouseLocationProvider = { NSPoint(x: frameA.midX, y: frameA.maxY - 20) }
        hub.topWindowNumberAtPoint = { _ in readerB.windowNumber }
        hub.evaluateAllTopHovers(forceSync: false)
        XCTAssertTrue(holderB.isTopBarHovered, "Live holder must continue tracking hover enter after coordinator dismantle")

        // Real window close teardown must immediately clear hover state and unregister.
        coordB.markClosingAndTeardown()
        XCTAssertFalse(holderB.isTopBarHovered)
    }

    @MainActor
    func testTransientCoordinatorDismantlePreservesHolderArrowKeyRoutingAndNeverHijacksWindowDelegate() {
        let hub = MacWindowMonitorHub.shared
        defer { hub.resetForTesting() }

        final class DummySwiftUIDelegate: NSObject, NSWindowDelegate {}
        let swiftUIDelegate = DummySwiftUIDelegate()

        let readerWin = makeTestWindow()
        readerWin.delegate = swiftUIDelegate
        defer {
            readerWin.delegate = nil
            readerWin.close()
        }

        var keyTurns = 0
        let holder = MacWindowHolder()
        let bridge = MacWindowBridge(
            frameAutosaveKey: "test_dismantle_survives",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            bookId: "book-survive",
            windowHolder: holder,
            tracksTopHover: true,
            onKeyDown: { event, _, _ in
                if event.keyCode == 124 {
                    keyTurns += 1
                    return nil
                }
                return event
            }
        )
        let coord = bridge.makeCoordinator()
        coord.attach(to: readerWin)

        XCTAssertTrue(readerWin.delegate === swiftUIDelegate, "MacWindowBridge must never overwrite SwiftUI's NSWindow.delegate")

        // Simulate transient SwiftUI dismantleNSView during multi-window switching.
        coord.teardown(fromDeinit: false)

        let arrowEvent = makeArrowKeyEvent(windowNumber: readerWin.windowNumber, keyCode: 124, timestamp: 5001.0)
        XCTAssertNil(hub.dispatchKeyDown(arrowEvent))
        XCTAssertEqual(keyTurns, 1, "Arrow keys must still route through live MacWindowHolder after coordinator dismantle")
    }

    @MainActor
    func testFocusReaderWindowByBookIdLocatesOpenWindow() {
        let hub = MacWindowMonitorHub.shared
        defer { hub.resetForTesting() }

        let readerWin = makeTestWindow()
        defer { readerWin.close() }

        let holder = MacWindowHolder()
        holder.window = readerWin
        holder.bookId = "target-book"
        let bridge = MacWindowBridge(
            frameAutosaveKey: "test_focus_book",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            bookId: "target-book",
            windowHolder: holder,
            tracksTopHover: true
        )
        let coord = bridge.makeCoordinator()
        hub.register(window: readerWin, coordinator: coord)

        XCTAssertTrue(hub.focusReaderWindow(forBookId: "target-book"))
        XCTAssertFalse(hub.focusReaderWindow(forBookId: "other-book"))

        coord.markClosingAndTeardown()
        XCTAssertFalse(hub.focusReaderWindow(forBookId: "target-book"))
    }

    @MainActor
    func testCommandCWithAndWithoutCapsLockDispatchesToKeyDownHandler() {
        let hub = MacWindowMonitorHub.shared
        defer { hub.resetForTesting() }

        let win = makeTestWindow()
        defer { win.close() }

        var copiedCount = 0
        let bridge = MacWindowBridge(
            frameAutosaveKey: "test_cmd_c",
            defaultSize: CGSize(width: 800, height: 600),
            minSize: CGSize(width: 400, height: 300),
            onKeyDown: { event, _, _ in
                let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
                let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
                if mods == .command && (chars == "c" || event.keyCode == 8) {
                    copiedCount += 1
                    return nil
                }
                return event
            }
        )
        let coord = bridge.makeCoordinator()
        hub.register(window: win, coordinator: coord)

        let cmdCEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 6001.0,
            windowNumber: win.windowNumber,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        )!
        XCTAssertNil(hub.dispatchKeyDown(cmdCEvent))
        XCTAssertEqual(copiedCount, 1)

        let cmdCWithCapsLock = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .capsLock],
            timestamp: 6002.0,
            windowNumber: win.windowNumber,
            context: nil,
            characters: "C",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: 8
        )!
        XCTAssertNil(hub.dispatchKeyDown(cmdCWithCapsLock))
        XCTAssertEqual(copiedCount, 2)
    }
}
#endif
