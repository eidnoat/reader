import XCTest
@testable import Reader

private actor SyncRecorder {
    private var items: [String] = []
    private var gated = false
    private var enteredContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    func armGate() {
        gated = true
    }

    func waitUntilEntered() async {
        if !items.isEmpty {
            return
        }
        await withCheckedContinuation { cont in
            enteredContinuations.append(cont)
        }
    }

    func releaseGate() {
        gated = false
        let waiting = releaseContinuations
        releaseContinuations.removeAll()
        for cont in waiting {
            cont.resume()
        }
    }

    func record(_ bookId: String) async {
        items.append(bookId)
        let entered = enteredContinuations
        enteredContinuations.removeAll()
        for cont in entered {
            cont.resume()
        }
        if gated {
            await withCheckedContinuation { cont in
                releaseContinuations.append(cont)
            }
        }
    }

    func snapshot() -> [String] {
        items
    }
}

final class BookStateSyncCoalescerTests: XCTestCase {
    func testDebouncedEditsOnSameBookCoalesceIntoSingleSync() async {
        let recorder = SyncRecorder()
        let coalescer = BookStateSyncCoalescer(
            debounceNanoseconds: 250_000_000,
            useBackgroundTask: false
        ) { bookId in
            await recorder.record(bookId)
        }

        let exp = expectation(description: "coalesced sync completed")
        await coalescer.trigger(bookId: "b1", debounced: true)
        await coalescer.trigger(bookId: "b1", debounced: true)
        await coalescer.trigger(bookId: "b1", debounced: true) {
            exp.fulfill()
        }

        await fulfillment(of: [exp], timeout: 10.0)
        let recorded = await recorder.snapshot()
        XCTAssertEqual(recorded, ["b1"])
    }

    func testImmediateTriggerFlushesPendingDebounceWithoutWaitingFullDelay() async {
        let recorder = SyncRecorder()
        let coalescer = BookStateSyncCoalescer(
            debounceNanoseconds: 10_000_000_000,
            useBackgroundTask: false
        ) { bookId in
            await recorder.record(bookId)
        }

        await coalescer.trigger(bookId: "b1", debounced: true)
        try? await Task.sleep(nanoseconds: 30_000_000)

        let exp = expectation(description: "immediate flush completed")
        await coalescer.trigger(bookId: "b1", debounced: false) {
            exp.fulfill()
        }

        await fulfillment(of: [exp], timeout: 5.0)
        let recorded = await recorder.snapshot()
        XCTAssertEqual(recorded, ["b1"])
    }

    func testTriggerWhileSyncInFlightRunsFollowUpSync() async {
        let recorder = SyncRecorder()
        await recorder.armGate()
        let coalescer = BookStateSyncCoalescer(
            debounceNanoseconds: 30_000_000,
            useBackgroundTask: false
        ) { bookId in
            await recorder.record(bookId)
        }

        await coalescer.trigger(bookId: "b1", debounced: false)
        await recorder.waitUntilEntered()

        let exp = expectation(description: "follow-up sync completed")
        await coalescer.trigger(bookId: "b1", debounced: true) {
            exp.fulfill()
        }
        await recorder.releaseGate()

        await fulfillment(of: [exp], timeout: 10.0)
        let recorded = await recorder.snapshot()
        XCTAssertEqual(recorded, ["b1", "b1"])
    }

    func testDistinctBooksSyncIndependently() async {
        let recorder = SyncRecorder()
        let coalescer = BookStateSyncCoalescer(
            debounceNanoseconds: 40_000_000,
            useBackgroundTask: false
        ) { bookId in
            await recorder.record(bookId)
        }

        let exp1 = expectation(description: "b1 synced")
        let exp2 = expectation(description: "b2 synced")
        await coalescer.trigger(bookId: "b1", debounced: true) {
            exp1.fulfill()
        }
        await coalescer.trigger(bookId: "b2", debounced: true) {
            exp2.fulfill()
        }

        await fulfillment(of: [exp1, exp2], timeout: 10.0)
        let recorded = await recorder.snapshot()
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(Set(recorded), Set(["b1", "b2"]))
    }
}
