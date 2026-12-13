import XCTest
@testable import Reader

private actor PersistenceGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var log: [String] = []

    func enterAndBlock(_ label: String) async {
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if !released {
            await withCheckedContinuation { cont in
                releaseWaiters.append(cont)
            }
        }
        log.append(label)
    }

    func record(_ label: String) {
        log.append(label)
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { cont in
            startWaiters.append(cont)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func snapshot() -> [String] {
        log
    }
}

private actor PersistenceFlag {
    private(set) var value = false

    func mark() {
        value = true
    }
}

final class BookProgressPersistenceTests: XCTestCase {
    func testAwaitPendingSavesWaitsForInFlightSaveToFinish() async {
        let coordinator = BookProgressPersistenceCoordinator()
        let gate = PersistenceGate()
        let finished = PersistenceFlag()

        coordinator.enqueueSave(bookId: "b1") {
            await gate.enterAndBlock("saved")
        }
        await gate.waitUntilStarted()

        let waiter = Task {
            await coordinator.awaitPendingSaves(for: "b1")
            await finished.mark()
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
        let earlyDone = await finished.value
        XCTAssertFalse(earlyDone)

        await gate.release()
        await waiter.value

        let finalDone = await finished.value
        let log = await gate.snapshot()
        XCTAssertTrue(finalDone)
        XCTAssertEqual(log, ["saved"])
    }

    func testEnqueueSaveExecutesSameBookSavesInFifoOrder() async {
        let coordinator = BookProgressPersistenceCoordinator()
        let gate = PersistenceGate()

        coordinator.enqueueSave(bookId: "b1") {
            await gate.enterAndBlock("first")
        }
        await gate.waitUntilStarted()

        coordinator.enqueueSave(bookId: "b1") {
            await gate.record("second")
        }
        coordinator.enqueueSave(bookId: "b1") {
            await gate.record("third")
        }

        await gate.release()
        await coordinator.awaitPendingSaves(for: "b1")

        let log = await gate.snapshot()
        XCTAssertEqual(log, ["first", "second", "third"])
    }

    func testDistinctBooksDoNotBlockEachOther() async {
        let coordinator = BookProgressPersistenceCoordinator()
        let blockedGate = PersistenceGate()
        let otherGate = PersistenceGate()

        coordinator.enqueueSave(bookId: "b1") {
            await blockedGate.enterAndBlock("b1")
        }
        await blockedGate.waitUntilStarted()

        coordinator.enqueueSave(bookId: "b2") {
            await otherGate.record("b2")
        }
        await coordinator.awaitPendingSaves(for: "b2")

        let otherLog = await otherGate.snapshot()
        let blockedLogBeforeRelease = await blockedGate.snapshot()
        XCTAssertEqual(otherLog, ["b2"])
        XCTAssertEqual(blockedLogBeforeRelease, [])

        await blockedGate.release()
        await coordinator.awaitPendingSaves(for: "b1")
        let blockedLogAfterRelease = await blockedGate.snapshot()
        XCTAssertEqual(blockedLogAfterRelease, ["b1"])
    }

    func testAwaitAllPendingSavesDrainsAllBooks() async {
        let coordinator = BookProgressPersistenceCoordinator()
        let gate1 = PersistenceGate()
        let gate2 = PersistenceGate()
        let finished = PersistenceFlag()

        coordinator.enqueueSave(bookId: "b1") {
            await gate1.enterAndBlock("b1")
        }
        coordinator.enqueueSave(bookId: "b2") {
            await gate2.enterAndBlock("b2")
        }
        await gate1.waitUntilStarted()
        await gate2.waitUntilStarted()

        let waitAll = Task {
            await coordinator.awaitAllPendingSaves()
            await finished.mark()
        }

        try? await Task.sleep(nanoseconds: 40_000_000)
        let earlyDone = await finished.value
        XCTAssertFalse(earlyDone)

        await gate1.release()
        await gate2.release()
        await waitAll.value

        let allDone = await finished.value
        let log1 = await gate1.snapshot()
        let log2 = await gate2.snapshot()
        XCTAssertTrue(allDone)
        XCTAssertEqual(log1, ["b1"])
        XCTAssertEqual(log2, ["b2"])
    }

    func testShouldRestoreUserNavigationAfterResignActiveWindow() {
        XCTAssertFalse(shouldRestoreUserNavigationAfterResignActive(lastUserNavUptime: nil, now: 10.0))
        XCTAssertTrue(shouldRestoreUserNavigationAfterResignActive(lastUserNavUptime: 10.0, now: 10.25))
        XCTAssertFalse(shouldRestoreUserNavigationAfterResignActive(lastUserNavUptime: 10.0, now: 11.5))
        XCTAssertFalse(shouldRestoreUserNavigationAfterResignActive(lastUserNavUptime: 10.0, now: 12.0))
        XCTAssertFalse(shouldRestoreUserNavigationAfterResignActive(lastUserNavUptime: 10.0, now: 9.5))
    }
}
