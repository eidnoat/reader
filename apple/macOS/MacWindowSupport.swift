import AppKit
import Combine
import QuartzCore
import SwiftUI

enum MacSceneID {
    static let library = "library"
    static let reader = "reader"
    static let vocabularyBook = "vocabularyBook"
}

enum MacWindowFrameKey {
    static let library = "mac_window_frame_library"
    static let reader = "mac_window_frame_reader"
}

extension Notification.Name {
    static let readerBookDeleted = Notification.Name("com.eidnoat.reader.bookDeleted")
}

final class MacWindowStateTracker {
    static let shared = MacWindowStateTracker()
    private let lock = NSLock()
    private var readerTokens: Set<UUID> = []
    private var settingsTokens: Set<UUID> = []

    private init() {}

    var hasOpenReaderWindows: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !readerTokens.isEmpty
    }

    var isSettingsWindowOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !settingsTokens.isEmpty
    }

    func readerWindowOpened(_ token: UUID) {
        lock.lock()
        readerTokens.insert(token)
        lock.unlock()
    }

    func readerWindowClosed(_ token: UUID) {
        lock.lock()
        readerTokens.remove(token)
        lock.unlock()
    }

    func settingsWindowOpened(_ token: UUID) {
        lock.lock()
        settingsTokens.insert(token)
        lock.unlock()
    }

    func settingsWindowClosed(_ token: UUID) {
        lock.lock()
        settingsTokens.remove(token)
        lock.unlock()
    }
}

final class MacOpenBookCache {
    static let shared = MacOpenBookCache()
    private let lock = NSLock()
    private var books: [String: BookSummaryDto] = [:]

    private init() {}

    func store(_ book: BookSummaryDto) {
        lock.lock()
        books[book.bookId] = book
        lock.unlock()
    }

    func book(for bookId: String) -> BookSummaryDto? {
        lock.lock()
        defer { lock.unlock() }
        return books[bookId]
    }

    func remove(_ bookId: String) {
        lock.lock()
        books.removeValue(forKey: bookId)
        lock.unlock()
    }
}

final class MacWindowHolder: ObservableObject {
    weak var window: NSWindow?
    @Published private(set) var isTopBarHovered: Bool = false
    @Published private(set) var isWindowKey: Bool = true
    @Published private(set) var isFullscreen: Bool = false

    var bookId: String?
    var tracksTopHover: Bool = false
    var onTopHoverChanged: ((Bool) -> Void)?
    var onKeyDown: ((NSEvent, NSWindow, NSWindow) -> NSEvent?)?
    var onWindowWillClose: (() -> Void)?
    var hideSystemTrafficLights: Bool = false

    var didFlushOnClose: Bool = false
    var isWindowClosing: Bool = false
    var lastRepeatPageTurnTime: TimeInterval = 0

    private weak var observedWindow: NSWindow?
    private weak var closedWindow: NSWindow?
    private var lifecycleObservers: [NSObjectProtocol] = []
    fileprivate var lastReportedTopHover: Bool? = nil

    var wantsTopHover: Bool {
        tracksTopHover || onTopHoverChanged != nil
    }

    func setTopBarHovered(_ hovered: Bool) {
        let apply = { [weak self] in
            guard let self else { return }
            let next = self.isWindowClosing ? false : hovered
            if self.isTopBarHovered != next {
                self.isTopBarHovered = next
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func setWindowKey(_ key: Bool) {
        let apply = { [weak self] in
            guard let self, !self.isWindowClosing else { return }
            if self.isWindowKey != key {
                self.isWindowKey = key
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func setFullscreen(_ fullscreen: Bool) {
        let apply = { [weak self] in
            guard let self, !self.isWindowClosing else { return }
            if self.isFullscreen != fullscreen {
                self.isFullscreen = fullscreen
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func syncKeyState(for win: NSWindow) {
        guard !isWindowClosing else { return }
        let currentKey = MacWindowMonitorHub.shared.keyWindowProvider()
        let effectivelyKey = win.isKeyWindow
            || (currentKey != nil && (currentKey?.parent === win || currentKey?.sheetParent === win))
        setWindowKey(effectivelyKey)
    }

    func isWindowMarkedClosed(_ win: NSWindow) -> Bool {
        closedWindow === win
    }

    /// Binds this `@StateObject` holder directly to `NSWindow` so keyboard & hover tracking
    /// survive any transient SwiftUI `NSViewRepresentable` dismantle across `WindowGroup` switches.
    func bindWindow(_ win: NSWindow) {
        guard !isWindowMarkedClosed(win) else { return }
        window = win
        isWindowClosing = false
        if wantsTopHover {
            win.acceptsMouseMovedEvents = true
        }
        MacWindowMonitorHub.shared.register(window: win, holder: self)

        guard observedWindow !== win else { return }
        removeLifecycleObservers()
        observedWindow = win
        lastReportedTopHover = nil

        let nc = NotificationCenter.default
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win, !self.isWindowClosing else { return }
                self.window = win
                if self.hideSystemTrafficLights {
                    MacWindowStyleHelper.applySystemTrafficLightsHidden(on: win, hide: true)
                }
                MacWindowMonitorHub.shared.register(window: win, holder: self)
                self.syncKeyState(for: win)
                if self.wantsTopHover {
                    MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: true)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: win, queue: .main) { [weak self, weak win] _ in
                DispatchQueue.main.async { [weak self, weak win] in
                    guard let self, let win, !self.isWindowClosing, win.isVisible else { return }
                    self.syncKeyState(for: win)
                    if self.wantsTopHover {
                        MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: true)
                    }
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didBecomeMainNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win, !self.isWindowClosing else { return }
                self.window = win
                if self.hideSystemTrafficLights {
                    MacWindowStyleHelper.applySystemTrafficLightsHidden(on: win, hide: true)
                }
                MacWindowMonitorHub.shared.register(window: win, holder: self)
                if self.onKeyDown != nil {
                    if !(NSApp?.isActive ?? true) {
                        NSApp?.activate(ignoringOtherApps: true)
                    }
                    if !win.isKeyWindow && MacWindowMonitorHub.shared.canPromoteReaderWindowToKey(win) {
                        win.makeKeyAndOrderFront(nil)
                    }
                    MacWindowMonitorHub.shared.scheduleKeyWindowAssertion(for: win)
                }
                self.syncKeyState(for: win)
                if self.wantsTopHover {
                    MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: true)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didResignMainNotification, object: win, queue: .main) { [weak self, weak win] _ in
                DispatchQueue.main.async { [weak self, weak win] in
                    guard let self, let win, !self.isWindowClosing, win.isVisible else { return }
                    self.syncKeyState(for: win)
                    if self.wantsTopHover {
                        MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: true)
                    }
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win, !self.isWindowClosing else { return }
                if win.occlusionState.contains(.visible) {
                    if self.onKeyDown != nil {
                        MacWindowMonitorHub.shared.scheduleKeyWindowAssertion(for: win)
                    }
                    if self.wantsTopHover {
                        MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: true)
                    }
                } else if self.wantsTopHover {
                    MacWindowMonitorHub.shared.forceClearTopHover(for: win)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win, !self.isWindowClosing else { return }
                self.setFullscreen(true)
                if self.hideSystemTrafficLights {
                    MacWindowStyleHelper.applySystemTrafficLightsHidden(on: win, hide: true, isFullscreenOverride: true)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win, !self.isWindowClosing else { return }
                self.setFullscreen(true)
                if self.hideSystemTrafficLights {
                    MacWindowStyleHelper.applySystemTrafficLightsHidden(on: win, hide: true, isFullscreenOverride: true)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win, !self.isWindowClosing else { return }
                MacWindowStyleHelper.applyToolbarStyling(to: win)
                self.setFullscreen(false)
                if self.hideSystemTrafficLights {
                    MacWindowStyleHelper.applySystemTrafficLightsHidden(on: win, hide: true, isFullscreenOverride: false)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self else { return }
                if let win {
                    self.closedWindow = win
                }
                self.onWindowWillClose?()
                self.markClosing()
                self.teardownMonitors()
            }
        )
    }

    private func removeLifecycleObservers() {
        let obs = lifecycleObservers
        lifecycleObservers.removeAll()
        observedWindow = nil
        let nc = NotificationCenter.default
        for o in obs {
            nc.removeObserver(o)
        }
    }

    func markClosing() {
        isWindowClosing = true
        setTopBarHovered(false)
    }

    func reevaluateTopHover(forceSync: Bool = true) {
        guard let win = window, !isWindowClosing else {
            setTopBarHovered(false)
            return
        }
        if Thread.isMainThread {
            MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: forceSync)
        } else {
            DispatchQueue.main.async { [weak win] in
                guard let win else { return }
                MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: forceSync)
            }
        }
    }

    func requestClose(fallback: (() -> Void)? = nil) {
        if let fallback {
            fallback()
        } else {
            window?.close()
        }
    }

    func teardownMonitors() {
        let winRef = window ?? observedWindow
        let holderId = ObjectIdentifier(self)
        removeLifecycleObservers()
        window = nil
        setTopBarHovered(false)
        let cleanup = {
            if let winRef {
                MacWindowMonitorHub.shared.unregisterHolder(window: winRef, holderId: holderId)
            } else {
                MacWindowMonitorHub.shared.unregisterHolder(id: holderId)
            }
        }
        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    deinit {
        let obs = lifecycleObservers
        let holderId = ObjectIdentifier(self)
        let cleanup = {
            MacWindowMonitorHub.shared.unregisterHolder(id: holderId)
            let nc = NotificationCenter.default
            for o in obs {
                nc.removeObserver(o)
            }
        }
        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }
}

private enum MacWindowStyleHelper {
    static func applyToolbarStyling(to window: NSWindow) {
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar?.showsBaselineSeparator = false
    }

    /// Hides AppKit's `NSTitlebarContainerView` in windowed mode so custom SwiftUI traffic lights and
    /// top-bar buttons (`y = 0..28pt`) receive clicks without touching `NSWindow.delegate`.
    static func applySystemTrafficLightsHidden(on window: NSWindow, hide: Bool, isFullscreenOverride: Bool? = nil) {
        guard hide else { return }
        let isFs = isFullscreenOverride ?? window.styleMask.contains(.fullScreen)
        if let closeBtn = window.standardWindowButton(.closeButton),
           let titlebarView = closeBtn.superview
        {
            let themeFrame = window.contentView?.superview
            if let container = titlebarView.superview, container !== themeFrame {
                container.isHidden = !isFs
            } else {
                titlebarView.isHidden = !isFs
            }
        }
        let buttons: [NSButton] = [
            window.standardWindowButton(.closeButton),
            window.standardWindowButton(.miniaturizeButton),
            window.standardWindowButton(.zoomButton),
        ].compactMap { $0 }
        for btn in buttons {
            btn.isHidden = !isFs
            if isFs {
                btn.alphaValue = 1.0
            }
        }
    }
}

final class MacWindowMonitorHub {
    static let shared = MacWindowMonitorHub()

    private struct Entry {
        weak var window: NSWindow?
        weak var holder: MacWindowHolder?
        let holderId: ObjectIdentifier?
        weak var coordinator: MacWindowBridge.Coordinator?
        let coordinatorId: ObjectIdentifier?

        var isAlive: Bool {
            guard window != nil else { return false }
            if holderId != nil {
                return holder != nil
            }
            return coordinator != nil
        }

        var isClosing: Bool {
            if let holder {
                return holder.isWindowClosing
            }
            return coordinator?.isClosing ?? true
        }

        var bookId: String? {
            holder?.bookId ?? coordinator?.parent.bookId ?? coordinator?.parent.windowHolder?.bookId
        }

        var wantsTopHover: Bool {
            if let holder, holder.wantsTopHover { return true }
            return coordinator?.wantsTopHover ?? false
        }

        var isTopHoverActive: Bool {
            if let holder, (holder.isTopBarHovered || holder.lastReportedTopHover == true) {
                return true
            }
            return coordinator?.isTopHoverActive ?? false
        }

        var keyDownHandler: ((NSEvent, NSWindow, NSWindow) -> NSEvent?)? {
            holder?.onKeyDown ?? coordinator?.parent.onKeyDown
        }

        func syncKeyState(for win: NSWindow) {
            holder?.syncKeyState(for: win)
            coordinator?.syncKeyState(for: win)
        }
    }

    private struct KeyEventSignature: Equatable {
        let windowNumber: Int
        let keyCode: UInt16
        let timestamp: TimeInterval
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var mouseMonitor: Any?
    private var keyMonitor: Any?
    private var hoverWatchdogTimer: Timer?
    private var appObservers: [NSObjectProtocol] = []
    private var lastConsumedKey: KeyEventSignature?

    // Injectable environment providers for deterministic multi-window / Stage Manager unit testing.
    var orderedWindowsProvider: () -> [NSWindow] = { NSApp?.orderedWindows ?? [] }
    var keyWindowProvider: () -> NSWindow? = { NSApp?.keyWindow }
    var mainWindowProvider: () -> NSWindow? = { NSApp?.mainWindow }
    var modalWindowProvider: () -> NSWindow? = { NSApp?.modalWindow }
    var isAppActiveProvider: () -> Bool = { NSApp?.isActive ?? false }
    var mouseLocationProvider: () -> NSPoint = { NSEvent.mouseLocation }
    var topWindowNumberAtPoint: (NSPoint) -> Int = { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) }

    private init() {}

    func register(window: NSWindow, holder: MacWindowHolder) {
        let key = ObjectIdentifier(window)
        let existing = entries[key]
        entries[key] = Entry(
            window: window,
            holder: holder,
            holderId: ObjectIdentifier(holder),
            coordinator: existing?.coordinator,
            coordinatorId: existing?.coordinatorId
        )
        if holder.wantsTopHover {
            window.acceptsMouseMovedEvents = true
        }
        installGlobalMonitorsIfNeeded()
        syncHoverWatchdog()
    }

    func register(window: NSWindow, coordinator: MacWindowBridge.Coordinator) {
        let key = ObjectIdentifier(window)
        let resolvedHolder = coordinator.parent.windowHolder ?? entries[key]?.holder
        entries[key] = Entry(
            window: window,
            holder: resolvedHolder,
            holderId: resolvedHolder.map { ObjectIdentifier($0) },
            coordinator: coordinator,
            coordinatorId: ObjectIdentifier(coordinator)
        )
        if coordinator.wantsTopHover || resolvedHolder?.wantsTopHover == true {
            window.acceptsMouseMovedEvents = true
        }
        installGlobalMonitorsIfNeeded()
        syncHoverWatchdog()
    }

    func unregisterHolder(window: NSWindow, holderId: ObjectIdentifier) {
        let key = ObjectIdentifier(window)
        if let existing = entries[key], existing.holder == nil || existing.holderId == holderId {
            entries.removeValue(forKey: key)
        }
        pruneDeadEntries()
        syncHoverWatchdog()
    }

    func unregisterHolder(id holderId: ObjectIdentifier) {
        entries = entries.filter { _, entry in
            guard entry.isAlive else { return false }
            return entry.holderId != holderId
        }
        syncHoverWatchdog()
    }

    func unregister(window: NSWindow, coordinatorId: ObjectIdentifier) {
        let key = ObjectIdentifier(window)
        if let existing = entries[key] {
            // Never remove a live MacWindowHolder registration during a transient SwiftUI NSView dismantle!
            if let liveHolder = existing.holder, !liveHolder.isWindowClosing {
                if existing.coordinatorId == coordinatorId {
                    entries[key] = Entry(
                        window: existing.window,
                        holder: liveHolder,
                        holderId: existing.holderId,
                        coordinator: nil,
                        coordinatorId: nil
                    )
                }
            } else if existing.coordinator == nil || existing.coordinatorId == coordinatorId {
                entries.removeValue(forKey: key)
            }
        }
        pruneDeadEntries()
        syncHoverWatchdog()
    }

    func unregister(window: NSWindow, coordinator: MacWindowBridge.Coordinator) {
        unregister(window: window, coordinatorId: ObjectIdentifier(coordinator))
    }

    func unregisterCoordinator(id coordinatorId: ObjectIdentifier) {
        var updated: [ObjectIdentifier: Entry] = [:]
        for (k, entry) in entries {
            guard entry.window != nil else { continue }
            if entry.coordinatorId == coordinatorId {
                if let liveHolder = entry.holder, !liveHolder.isWindowClosing {
                    updated[k] = Entry(
                        window: entry.window,
                        holder: liveHolder,
                        holderId: entry.holderId,
                        coordinator: nil,
                        coordinatorId: nil
                    )
                }
            } else if entry.isAlive {
                updated[k] = entry
            }
        }
        entries = updated
        syncHoverWatchdog()
    }

    /// Brings an already-open reader window for `bookId` to the front and forces it to become `keyWindow`,
    /// working reliably across macOS Stage Manager piles, minimized windows, and secondary Spaces.
    @discardableResult
    func focusReaderWindow(forBookId bookId: String) -> Bool {
        pruneDeadEntries()
        guard !bookId.isEmpty else { return false }
        guard let match = entries.values.first(where: { entry in
            guard let win = entry.window, !entry.isClosing else { return false }
            return entry.bookId == bookId && (win.isVisible || win.isMiniaturized)
        }), let win = match.window else {
            return false
        }

        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        NSApp?.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        scheduleKeyWindowAssertion(for: win)
        evaluateAllTopHovers(forceSync: true)
        return true
    }

    func scheduleKeyWindowAssertion(for window: NSWindow) {
        for delay in [0.0, 0.08, 0.22] {
            if delay == 0.0 {
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.assertKeyWindowIfFrontmost(window)
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.assertKeyWindowIfFrontmost(window)
                }
            }
        }
    }

    func assertKeyWindowIfFrontmost(_ window: NSWindow) {
        pruneDeadEntries()
        guard let entry = entries[ObjectIdentifier(window)],
              let win = entry.window,
              !entry.isClosing,
              entry.keyDownHandler != nil,
              win.isVisible,
              !win.isMiniaturized,
              isAppActiveProvider()
        else { return }

        if win.styleMask.contains(.fullScreen) && !win.isOnActiveSpace {
            return
        }

        if let frontmost = frontmostNormalWindow(), frontmost !== win {
            entry.syncKeyState(for: win)
            if entry.wantsTopHover {
                evaluateEntryTopHover(entry, for: win, forceSync: true)
            }
            return
        }

        if !win.isKeyWindow && canPromoteReaderWindowToKey(win) {
            win.makeKeyAndOrderFront(nil)
        }
        entry.syncKeyState(for: win)
        if entry.wantsTopHover {
            evaluateEntryTopHover(entry, for: win, forceSync: true)
        }
    }

    func canPromoteReaderWindowToKey(_ window: NSWindow) -> Bool {
        guard window.canBecomeKey,
              window.attachedSheet == nil,
              modalWindowProvider() == nil
        else { return false }
        if let currentKey = keyWindowProvider() {
            if currentKey === window { return false }
            if currentKey.parent === window || currentKey.sheetParent === window {
                return false
            }
            if (window.childWindows ?? []).contains(where: { $0 === currentKey && $0.isVisible }) {
                return false
            }
            if currentKey is NSPanel && currentKey.isVisible && currentKey.parent == nil {
                return false
            }
        }
        return true
    }

    /// Resolves the frontmost normal app window without relying on `window.isOnActiveSpace` for windowed mode,
    /// because Stage Manager can report stale `isOnActiveSpace == false` when swapping a stage forward.
    func frontmostNormalWindow() -> NSWindow? {
        let candidates = orderedWindowsProvider().filter { win in
            guard win.isVisible,
                  !win.isMiniaturized,
                  win.level == .normal,
                  !(win is NSPanel),
                  win.parent == nil,
                  win.sheetParent == nil
            else { return false }
            if win.styleMask.contains(.fullScreen) {
                return win.isOnActiveSpace
            }
            return true
        }
        if let unoccluded = candidates.first(where: { $0.occlusionState.contains(.visible) }) {
            return unoccluded
        }
        return candidates.first
    }

    func forceClearTopHover(for window: NSWindow) {
        guard let entry = entries[ObjectIdentifier(window)] else { return }
        applyTopHover(false, to: entry, forceSync: true)
    }

    func reevaluateTopHover(for window: NSWindow, forceSync: Bool = false) {
        pruneDeadEntries()
        guard let entry = entries[ObjectIdentifier(window)],
              let win = entry.window,
              !entry.isClosing,
              entry.wantsTopHover
        else { return }
        evaluateEntryTopHover(entry, for: win, forceSync: forceSync)
        syncHoverWatchdog()
    }

    func evaluateAllTopHovers(forceSync: Bool = false) {
        pruneDeadEntries()
        let snapshot = Array(entries.values)
        for entry in snapshot {
            guard let win = entry.window,
                  !entry.isClosing,
                  entry.wantsTopHover
            else { continue }
            evaluateEntryTopHover(entry, for: win, forceSync: forceSync)
        }
        syncHoverWatchdog()
    }

    private func evaluateEntryTopHover(_ entry: Entry, for window: NSWindow, forceSync: Bool) {
        let isActiveTab = window.tabGroup == nil || window.tabGroup?.selectedWindow === window
        guard !entry.isClosing, window.isVisible, !window.isMiniaturized, isActiveTab else {
            applyTopHover(false, to: entry, forceSync: forceSync)
            return
        }
        if window.styleMask.contains(.fullScreen) && !window.isOnActiveSpace {
            applyTopHover(false, to: entry, forceSync: forceSync)
            return
        }

        let screenPt = mouseLocationProvider()
        let frame = window.frame
        let distFromTop = frame.maxY - screenPt.y
        let threshold: CGFloat = entry.isTopHoverActive ? 68 : 48
        let inRect = screenPt.x >= frame.minX
            && screenPt.x <= frame.maxX
            && distFromTop >= 0
            && distFromTop <= threshold

        var inBand = false
        if inRect {
            if window.styleMask.contains(.fullScreen) {
                inBand = true
            } else {
                // Probe WindowServer's real-time visible topmost window at `probePt` (1pt inside window bounds).
                let probePt = NSPoint(
                    x: min(max(screenPt.x, frame.minX + 1), max(frame.minX + 1, frame.maxX - 1)),
                    y: min(max(screenPt.y, frame.minY + 1), max(frame.minY + 1, frame.maxY - 1))
                )
                let topWinNum = topWindowNumberAtPoint(probePt)
                inBand = topWinNum == window.windowNumber
                    || (window.childWindows ?? []).contains { $0.isVisible && $0.windowNumber == topWinNum }

                // Auto-heal Stage Manager non-key frontmost reader window as soon as user interacts with it.
                if inBand,
                   isAppActiveProvider(),
                   !window.isKeyWindow,
                   entry.keyDownHandler != nil,
                   frontmostNormalWindow() === window,
                   canPromoteReaderWindowToKey(window)
                {
                    window.makeKey()
                    entry.syncKeyState(for: window)
                }
            }
        }
        applyTopHover(inBand, to: entry, forceSync: forceSync)
    }

    private func applyTopHover(_ hovering: Bool, to entry: Entry, forceSync: Bool) {
        if entry.isClosing {
            entry.holder?.lastReportedTopHover = false
            entry.holder?.setTopBarHovered(false)
            entry.coordinator?.clearReportedTopHover()
            return
        }
        if let holder = entry.holder {
            holder.setTopBarHovered(hovering)
            if forceSync || hovering != holder.lastReportedTopHover {
                holder.lastReportedTopHover = hovering
                holder.onTopHoverChanged?(hovering)
            }
        }
        entry.coordinator?.reportTopHoverIfNeeded(hovering, forceSync: forceSync)
    }

    func syncHoverWatchdog() {
        pruneDeadEntries()
        let needsWatchdog = entries.values.contains { entry in
            guard let win = entry.window, !entry.isClosing, entry.wantsTopHover else { return false }
            return entry.isTopHoverActive && win.isVisible
        }
        if needsWatchdog {
            if hoverWatchdogTimer == nil {
                let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
                    self?.evaluateAllTopHovers(forceSync: false)
                }
                RunLoop.main.add(timer, forMode: .common)
                hoverWatchdogTimer = timer
            }
        } else {
            hoverWatchdogTimer?.invalidate()
            hoverWatchdogTimer = nil
        }
    }

    func dispatchKeyDown(_ event: NSEvent) -> NSEvent? {
        pruneDeadEntries()
        guard modalWindowProvider() == nil else { return event }

        let rawTarget = event.window ?? keyWindowProvider() ?? mainWindowProvider()

        // Standalone utility/open/save panels keep their own keyboard handling.
        if let rawTarget, rawTarget is NSPanel, rawTarget.isVisible, rawTarget.parent == nil, rawTarget.sheetParent == nil {
            return event
        }

        let frontNormal = frontmostNormalWindow()

        let matched: (hostWin: NSWindow, targetWin: NSWindow, entry: Entry)? = {
            // 1. Child popovers / sheets attached to a registered reader window (e.g. Search popover TextField).
            if let rawTarget,
               let parentWin = rawTarget.parent ?? rawTarget.sheetParent,
               let e = entries[ObjectIdentifier(parentWin)],
               let w = e.window,
               !e.isClosing,
               e.keyDownHandler != nil
            {
                if frontNormal == nil || frontNormal === w {
                    return (w, rawTarget, e)
                }
            }

            // 2. If the frontmost visible normal window is a registered reader window, always route to it
            //    even when Stage Manager / hiddenTitleBar left keyWindow nil or on a background window.
            if let frontNormal,
               let e = entries[ObjectIdentifier(frontNormal)],
               let w = e.window,
               !e.isClosing,
               e.keyDownHandler != nil
            {
                if isAppActiveProvider() && !w.isKeyWindow && canPromoteReaderWindowToKey(w) {
                    w.makeKey()
                    e.syncKeyState(for: w)
                }
                return (w, w, e)
            }

            // 3. Direct match on rawTarget when no other reader window supersedes it.
            if let rawTarget,
               let e = entries[ObjectIdentifier(rawTarget)],
               let w = e.window,
               !e.isClosing,
               e.keyDownHandler != nil
            {
                return (w, rawTarget, e)
            }

            return nil
        }()

        guard let (hostWin, targetWin, entry) = matched,
              !entry.isClosing,
              hostWin.isVisible,
              let handler = entry.keyDownHandler
        else {
            return event
        }

        // Guard against duplicate delivery of the exact same NSEvent (e.g. if localMonitor + WKWebView both see it).
        let sig = KeyEventSignature(windowNumber: hostWin.windowNumber, keyCode: event.keyCode, timestamp: event.timestamp)
        if sig == lastConsumedKey {
            return nil
        }

        if let passThrough = handler(event, hostWin, targetWin) {
            return passThrough
        }
        lastConsumedKey = sig
        return nil
    }

    func pruneIfNeeded() {
        pruneDeadEntries()
        syncHoverWatchdog()
    }

    func resetForTesting() {
        entries.removeAll()
        lastConsumedKey = nil
        hoverWatchdogTimer?.invalidate()
        hoverWatchdogTimer = nil
        orderedWindowsProvider = { NSApp?.orderedWindows ?? [] }
        keyWindowProvider = { NSApp?.keyWindow }
        mainWindowProvider = { NSApp?.mainWindow }
        modalWindowProvider = { NSApp?.modalWindow }
        isAppActiveProvider = { NSApp?.isActive ?? false }
        mouseLocationProvider = { NSEvent.mouseLocation }
        topWindowNumberAtPoint = { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: 0) }
    }

    private func handleMouseActivityEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if let clickedWin = event.window,
               let entry = entries[ObjectIdentifier(clickedWin)],
               let win = entry.window,
               !entry.isClosing,
               entry.keyDownHandler != nil
            {
                if !(NSApp?.isActive ?? true) {
                    NSApp?.activate(ignoringOtherApps: true)
                }
                if !win.isKeyWindow && canPromoteReaderWindowToKey(win) {
                    win.makeKeyAndOrderFront(nil)
                    entry.syncKeyState(for: win)
                }
            }
        }
        evaluateAllTopHovers(forceSync: false)
    }

    private func installGlobalMonitorsIfNeeded() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [
                    .mouseMoved,
                    .mouseEntered,
                    .mouseExited,
                    .leftMouseDown,
                    .leftMouseUp,
                    .rightMouseDown,
                    .otherMouseDown,
                    .scrollWheel,
                    .cursorUpdate,
                ]
            ) { [weak self] event in
                self?.handleMouseActivityEvent(event)
                return event
            }
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.dispatchKeyDown(event)
            }
        }
        if appObservers.isEmpty {
            let nc = NotificationCenter.default
            appObservers.append(
                nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    guard let self else { return }
                    if let front = self.frontmostNormalWindow() {
                        self.assertKeyWindowIfFrontmost(front)
                    }
                    self.evaluateAllTopHovers(forceSync: true)
                }
            )
            appObservers.append(
                nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.evaluateAllTopHovers(forceSync: true)
                }
            )
            let wsNc = NSWorkspace.shared.notificationCenter
            appObservers.append(
                wsNc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                    guard let self else { return }
                    if let front = self.frontmostNormalWindow() {
                        self.scheduleKeyWindowAssertion(for: front)
                    }
                    self.evaluateAllTopHovers(forceSync: true)
                }
            )
        }
    }

    private func pruneDeadEntries() {
        entries = entries.filter { _, entry in
            entry.isAlive
        }
    }
}

/// Top-most pass-through `NSView` placed directly inside `MacReaderTopBarOverlay` (`zIndex(30)`),
/// guaranteeing AppKit `mouseEntered` / `mouseExited` tracking on the 48pt top bar even when the
/// window is not yet `keyWindow` or `WKWebView` occupies the reading body below.
struct MacTopHoverTrackingStrip: NSViewRepresentable {
    let windowHolder: MacWindowHolder

    func makeNSView(context: Context) -> StripView {
        let view = StripView()
        view.windowHolder = windowHolder
        return view
    }

    func updateNSView(_ nsView: StripView, context: Context) {
        nsView.windowHolder = windowHolder
        if let win = nsView.window, !windowHolder.isWindowMarkedClosed(win) {
            windowHolder.bindWindow(win)
        }
    }

    final class StripView: NSView {
        weak var windowHolder: MacWindowHolder?
        private var trackingAreaRef: NSTrackingArea?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let win = window, let holder = windowHolder, !holder.isWindowMarkedClosed(win) {
                holder.bindWindow(win)
            }
            updateTrackingAreas()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingAreaRef {
                removeTrackingArea(existing)
                trackingAreaRef = nil
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingAreaRef = area
        }

        override func mouseEntered(with event: NSEvent) {
            if let win = window {
                MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: false)
            }
            super.mouseEntered(with: event)
        }

        override func mouseMoved(with event: NSEvent) {
            if let win = window {
                MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: false)
            }
            super.mouseMoved(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            if let win = window {
                MacWindowMonitorHub.shared.reevaluateTopHover(for: win, forceSync: false)
            }
            super.mouseExited(with: event)
        }
    }
}

struct MacTitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView {
        DragNSView()
    }

    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let win = window else {
                super.mouseDown(with: event)
                return
            }
            if !(NSApp?.isActive ?? true) {
                NSApp?.activate(ignoringOtherApps: true)
            }
            if !win.isKeyWindow {
                win.makeKeyAndOrderFront(nil)
            }
            if event.clickCount == 2 {
                win.zoom(nil)
            } else {
                win.performDrag(with: event)
            }
        }
    }
}

struct MacSidebarVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct MacWindowBridge: NSViewRepresentable {
    let frameAutosaveKey: String
    let defaultSize: CGSize
    let minSize: CGSize
    var bookId: String? = nil
    var cascadeMultipleWindows: Bool = false
    var trafficLightsVisible: Bool = true
    var hideSystemTrafficLights: Bool = false
    var windowAppearanceOverride: ColorScheme? = nil
    var windowHolder: MacWindowHolder? = nil
    var tracksTopHover: Bool = false
    var onTopHoverChanged: ((Bool) -> Void)? = nil
    var onKeyDown: ((NSEvent, NSWindow, NSWindow) -> NSEvent?)? = nil
    var onFullscreenChanged: ((Bool) -> Void)? = nil
    var onKeyStateChanged: ((Bool) -> Void)? = nil
    var onWindowWillClose: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        syncHolderCallbacks()
        return Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        let coord = context.coordinator
        syncHolderCallbacks()
        view.onWindowChange = { [weak coord] win in
            coord?.attach(to: win)
        }
        if tracksTopHover || onTopHoverChanged != nil {
            view.onMouseActivity = { [weak coord, weak view] in
                guard let win = view?.window else { return }
                coord?.evaluateTopHover(for: win)
            }
            view.updateTrackingAreas()
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        syncHolderCallbacks()
        if let win = nsView.window, !coord.isWindowMarkedClosed(win) {
            if coord.isClosing {
                guard win.isVisible else { return }
                coord.recoverForLiveWindow()
            }
            let wantsHover = tracksTopHover || onTopHoverChanged != nil
            if wantsHover && nsView.onMouseActivity == nil {
                nsView.onMouseActivity = { [weak coord, weak nsView] in
                    guard let win = nsView?.window else { return }
                    coord?.evaluateTopHover(for: win)
                }
                nsView.updateTrackingAreas()
            } else if !wantsHover && nsView.onMouseActivity != nil {
                nsView.onMouseActivity = nil
                nsView.updateTrackingAreas()
            }
            coord.attach(to: win)
            coord.applyWindowAppearance(on: win, override: windowAppearanceOverride)
            if win.isVisible {
                coord.updateTrafficLights(on: win, visible: trafficLightsVisible, animated: true)
            }
        }
    }

    private func syncHolderCallbacks() {
        guard let holder = windowHolder else { return }
        if let bookId {
            holder.bookId = bookId
        }
        holder.tracksTopHover = tracksTopHover
        holder.hideSystemTrafficLights = hideSystemTrafficLights
        if onTopHoverChanged != nil {
            holder.onTopHoverChanged = onTopHoverChanged
        }
        if onKeyDown != nil {
            holder.onKeyDown = onKeyDown
        }
        if onWindowWillClose != nil {
            holder.onWindowWillClose = onWindowWillClose
        }
    }

    static func dismantleNSView(_ nsView: BridgeView, coordinator: Coordinator) {
        nsView.onWindowChange = nil
        nsView.onMouseActivity = nil
        coordinator.teardown(fromDeinit: false)
    }

    final class BridgeView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        var onMouseActivity: (() -> Void)?
        private var fullTrackingAreaRef: NSTrackingArea?
        private var topBandTrackingAreaRef: NSTrackingArea?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
            updateTrackingAreas()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            updateTrackingAreas()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = fullTrackingAreaRef {
                removeTrackingArea(existing)
                fullTrackingAreaRef = nil
            }
            if let existingBand = topBandTrackingAreaRef {
                removeTrackingArea(existingBand)
                topBandTrackingAreaRef = nil
            }
            guard onMouseActivity != nil else { return }
            let fullArea = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(fullArea)
            fullTrackingAreaRef = fullArea

            if bounds.width > 0 && bounds.height > 0 {
                let topRect = NSRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, 72))
                let topArea = NSTrackingArea(
                    rect: topRect,
                    options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                    owner: self,
                    userInfo: nil
                )
                addTrackingArea(topArea)
                topBandTrackingAreaRef = topArea
            }
        }

        override func mouseEntered(with event: NSEvent) {
            onMouseActivity?()
            super.mouseEntered(with: event)
        }

        override func mouseMoved(with event: NSEvent) {
            onMouseActivity?()
            super.mouseMoved(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            onMouseActivity?()
            super.mouseExited(with: event)
        }
    }

    final class Coordinator {
        var parent: MacWindowBridge
        private weak var attachedWindow: NSWindow?
        private weak var closedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var didRestoreFrame = false
        private var isTrackingUserChanges = false
        private(set) var isClosing = false
        private var lastTrafficLightsVisible: Bool?
        private var lastReportedTopHover: Bool? = nil

        var wantsTopHover: Bool {
            parent.tracksTopHover || parent.onTopHoverChanged != nil
        }

        var isTopHoverActive: Bool {
            parent.windowHolder?.isTopBarHovered == true || lastReportedTopHover == true
        }

        init(parent: MacWindowBridge) {
            self.parent = parent
        }

        deinit {
            teardown(fromDeinit: true)
        }

        func isWindowMarkedClosed(_ window: NSWindow) -> Bool {
            if closedWindow === window { return true }
            return parent.windowHolder?.isWindowMarkedClosed(window) ?? false
        }

        func recoverForLiveWindow() {
            isClosing = false
            closedWindow = nil
            parent.windowHolder?.isWindowClosing = false
        }

        func markClosingAndTeardown() {
            isClosing = true
            lastReportedTopHover = false
            parent.windowHolder?.markClosing()
            parent.windowHolder?.teardownMonitors()
            teardown(fromDeinit: false)
        }

        fileprivate func clearReportedTopHover() {
            lastReportedTopHover = false
        }

        fileprivate func reportTopHoverIfNeeded(_ hovering: Bool, forceSync: Bool) {
            guard !isClosing else {
                lastReportedTopHover = false
                return
            }
            if parent.windowHolder == nil && (forceSync || hovering != lastReportedTopHover) {
                lastReportedTopHover = hovering
                parent.onTopHoverChanged?(hovering)
            } else {
                lastReportedTopHover = hovering
            }
        }

        func syncKeyState(for window: NSWindow) {
            guard !isClosing else { return }
            let currentKey = MacWindowMonitorHub.shared.keyWindowProvider()
            let effectivelyKey = window.isKeyWindow
                || (currentKey != nil && (currentKey?.parent === window || currentKey?.sheetParent === window))
            parent.windowHolder?.setWindowKey(effectivelyKey)
            parent.onKeyStateChanged?(effectivelyKey)
        }

        func syncFullscreenState(_ isFullscreen: Bool) {
            guard !isClosing else { return }
            parent.windowHolder?.setFullscreen(isFullscreen)
            parent.onFullscreenChanged?(isFullscreen)
        }

        func applyWindowAppearance(on window: NSWindow, override: ColorScheme?) {
            let targetName: NSAppearance.Name?
            switch override {
            case .some(.dark):
                targetName = .darkAqua
            case .some(.light):
                targetName = .aqua
            default:
                targetName = nil
            }
            if window.appearance?.name != targetName {
                window.appearance = targetName.flatMap { NSAppearance(named: $0) }
            }
        }

        func attach(to window: NSWindow?) {
            guard let window else { return }
            if isClosing {
                guard window.isVisible && !isWindowMarkedClosed(window) else { return }
                isClosing = false
                closedWindow = nil
            }

            if let holder = parent.windowHolder {
                if let bookId = parent.bookId {
                    holder.bookId = bookId
                }
                holder.tracksTopHover = parent.tracksTopHover
                holder.hideSystemTrafficLights = parent.hideSystemTrafficLights
                if parent.onTopHoverChanged != nil {
                    holder.onTopHoverChanged = parent.onTopHoverChanged
                }
                if parent.onKeyDown != nil {
                    holder.onKeyDown = parent.onKeyDown
                }
                if parent.onWindowWillClose != nil {
                    holder.onWindowWillClose = parent.onWindowWillClose
                }
                holder.bindWindow(window)
            }

            if attachedWindow === window {
                registerInHubIfNeeded(window)
                return
            }

            teardown(fromDeinit: false)
            attachedWindow = window
            closedWindow = nil
            isClosing = false
            didRestoreFrame = false
            isTrackingUserChanges = false
            lastTrafficLightsVisible = nil
            lastReportedTopHover = nil

            MacWindowStyleHelper.applyToolbarStyling(to: window)
            applyWindowAppearance(on: window, override: parent.windowAppearanceOverride)
            MacWindowStyleHelper.applySystemTrafficLightsHidden(on: window, hide: parent.hideSystemTrafficLights)
            window.isRestorable = false
            window.minSize = parent.minSize

            let restoredFrame = restoreInitialFrame(on: window)
            didRestoreFrame = true

            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, !self.isClosing, self.attachedWindow === window else { return }
                MacWindowStyleHelper.applyToolbarStyling(to: window)
                if let restoredFrame, !window.styleMask.contains(.fullScreen) {
                    let cur = window.frame
                    if abs(cur.width - restoredFrame.width) > 2 || abs(cur.height - restoredFrame.height) > 2 {
                        window.setFrame(restoredFrame, display: true)
                    }
                }
                self.isTrackingUserChanges = true
                self.updateTrafficLights(on: window, visible: self.parent.trafficLightsVisible, animated: false)
                self.syncFullscreenState(window.styleMask.contains(.fullScreen))
                self.syncKeyState(for: window)
                if self.wantsTopHover {
                    self.evaluateTopHover(for: window, forceSync: true)
                }
                if self.parent.onKeyDown != nil {
                    MacWindowMonitorHub.shared.scheduleKeyWindowAssertion(for: window)
                }
            }

            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    MacWindowStyleHelper.applySystemTrafficLightsHidden(on: window, hide: self.parent.hideSystemTrafficLights)
                    self.persistFrameIfReady(window)
                    if self.wantsTopHover {
                        self.evaluateTopHover(for: window, forceSync: false)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.persistFrameIfReady(window)
                    if self.wantsTopHover {
                        self.evaluateTopHover(for: window, forceSync: false)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self else { return }
                    if let window {
                        self.closedWindow = window
                        self.persistFrameIfReady(window)
                    }
                    if self.parent.windowHolder == nil {
                        self.parent.onWindowWillClose?()
                    }
                    self.markClosingAndTeardown()
                }
            )
            observers.append(
                nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.persistFrameIfReady(window)
                }
            )

            // When no MacWindowHolder is provided (e.g. Library window), observe fullscreen/key on Coordinator.
            if parent.windowHolder == nil {
                observers.append(
                    nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                        guard let self, let window, !self.isClosing else { return }
                        self.syncFullscreenState(true)
                        self.updateTrafficLights(on: window, visible: true, animated: false)
                    }
                )
                observers.append(
                    nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                        guard let self, let window, !self.isClosing else { return }
                        MacWindowStyleHelper.applyToolbarStyling(to: window)
                        self.syncFullscreenState(false)
                        self.updateTrafficLights(on: window, visible: self.parent.trafficLightsVisible, animated: false)
                    }
                )
            }

            registerInHubIfNeeded(window)
        }

        private func registerInHubIfNeeded(_ window: NSWindow) {
            guard !isClosing else { return }
            if let holder = parent.windowHolder {
                holder.bindWindow(window)
            }
            if wantsTopHover || parent.onKeyDown != nil || parent.bookId != nil {
                MacWindowMonitorHub.shared.register(window: window, coordinator: self)
            }
        }

        func evaluateTopHover(for window: NSWindow, forceSync: Bool = false) {
            MacWindowMonitorHub.shared.reevaluateTopHover(for: window, forceSync: forceSync)
        }

        func updateTrafficLights(on window: NSWindow, visible: Bool, animated: Bool) {
            guard !isClosing, window.isVisible else { return }
            if parent.hideSystemTrafficLights {
                MacWindowStyleHelper.applySystemTrafficLightsHidden(on: window, hide: true)
                return
            }
            let effectiveVisible = window.styleMask.contains(.fullScreen) ? true : visible
            if lastTrafficLightsVisible == effectiveVisible {
                return
            }
            lastTrafficLightsVisible = effectiveVisible
            let alpha: CGFloat = effectiveVisible ? 1.0 : 0.0
            let buttons: [NSButton] = [
                window.standardWindowButton(.closeButton),
                window.standardWindowButton(.miniaturizeButton),
                window.standardWindowButton(.zoomButton),
            ].compactMap { $0 }

            for btn in buttons {
                if !btn.wantsLayer {
                    btn.wantsLayer = true
                }
            }

            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.16
                    ctx.allowsImplicitAnimation = true
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.58, 1.0)
                    for btn in buttons {
                        btn.animator().alphaValue = alpha
                    }
                }
            } else {
                for btn in buttons {
                    btn.alphaValue = alpha
                }
            }
        }

        private func restoreInitialFrame(on window: NSWindow) -> NSRect? {
            guard !didRestoreFrame, !window.styleMask.contains(.fullScreen) else { return nil }
            let key = parent.frameAutosaveKey
            let savedRaw = UserDefaults.standard.string(forKey: key)
            let targetScreen = bestScreen(for: savedRaw.map { NSRectFromString($0) }, fallback: window.screen ?? NSScreen.main)
            let visibleBounds = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

            var target: NSRect
            if let savedRaw {
                let parsed = NSRectFromString(savedRaw)
                if parsed.width >= parent.minSize.width && parsed.height >= parent.minSize.height {
                    target = clampedRect(parsed, into: visibleBounds, minSize: parent.minSize)
                } else {
                    target = centeredRect(size: parent.defaultSize, in: visibleBounds, minSize: parent.minSize)
                }
            } else {
                target = centeredRect(size: parent.defaultSize, in: visibleBounds, minSize: parent.minSize)
            }

            if parent.cascadeMultipleWindows {
                target = cascadedIfOverlapping(target, excluding: window, in: visibleBounds)
            }

            window.setFrame(target, display: true)
            return target
        }

        private func persistFrameIfReady(_ window: NSWindow) {
            guard isTrackingUserChanges, !window.styleMask.contains(.fullScreen) else { return }
            let frame = window.frame
            guard frame.width >= parent.minSize.width && frame.height >= parent.minSize.height else { return }
            UserDefaults.standard.set(NSStringFromRect(frame), forKey: parent.frameAutosaveKey)
        }

        private func bestScreen(for rect: NSRect?, fallback: NSScreen?) -> NSScreen? {
            guard let rect, rect.width > 0, rect.height > 0 else { return fallback }
            var best: NSScreen?
            var bestArea: CGFloat = 0
            for screen in NSScreen.screens {
                let inter = screen.visibleFrame.intersection(rect)
                let area = inter.isNull ? 0 : inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    best = screen
                }
            }
            return best ?? fallback
        }

        private func clampedRect(_ rect: NSRect, into bounds: NSRect, minSize: CGSize) -> NSRect {
            let w = min(max(rect.width, minSize.width), max(minSize.width, bounds.width))
            let h = min(max(rect.height, minSize.height), max(minSize.height, bounds.height))
            let x = min(max(rect.origin.x, bounds.minX), max(bounds.minX, bounds.maxX - w))
            let y = min(max(rect.origin.y, bounds.minY), max(bounds.minY, bounds.maxY - h))
            return NSRect(x: x, y: y, width: w, height: h)
        }

        private func centeredRect(size: CGSize, in bounds: NSRect, minSize: CGSize) -> NSRect {
            let w = min(max(size.width, minSize.width), max(minSize.width, bounds.width))
            let h = min(max(size.height, minSize.height), max(minSize.height, bounds.height))
            let x = bounds.minX + (bounds.width - w) / 2
            let y = bounds.minY + (bounds.height - h) / 2
            return NSRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
        }

        private func cascadedIfOverlapping(_ rect: NSRect, excluding current: NSWindow, in bounds: NSRect) -> NSRect {
            var candidate = rect
            let otherOrigins = NSApp.windows
                .filter { $0 !== current && $0.isVisible && !$0.isMiniaturized }
                .map { $0.frame.origin }
            for _ in 0..<8 {
                let collides = otherOrigins.contains { o in
                    abs(o.x - candidate.origin.x) < 16 && abs(o.y - candidate.origin.y) < 16
                }
                if !collides { break }
                candidate.origin.x += 26
                candidate.origin.y -= 26
                if candidate.maxX > bounds.maxX || candidate.minY < bounds.minY {
                    candidate.origin.x = bounds.minX + 36
                    candidate.origin.y = bounds.maxY - candidate.height - 36
                }
            }
            return clampedRect(candidate, into: bounds, minSize: parent.minSize)
        }

        func teardown(fromDeinit: Bool = false) {
            let obsList = observers
            observers.removeAll()
            let windowRef = attachedWindow
            let coordId = ObjectIdentifier(self)
            let wasHovering = lastReportedTopHover == true
            let hasLiveHolder = !fromDeinit && parent.windowHolder != nil && parent.windowHolder?.isWindowClosing != true
            let onHoverRef = (!fromDeinit && !hasLiveHolder) ? parent.onTopHoverChanged : nil
            attachedWindow = nil
            lastReportedTopHover = false

            let cleanup: () -> Void = {
                if wasHovering {
                    onHoverRef?(false)
                }
                if let win = windowRef {
                    MacWindowMonitorHub.shared.unregister(window: win, coordinatorId: coordId)
                } else {
                    MacWindowMonitorHub.shared.unregisterCoordinator(id: coordId)
                }
                let nc = NotificationCenter.default
                for obs in obsList {
                    nc.removeObserver(obs)
                }
            }
            if Thread.isMainThread {
                cleanup()
            } else {
                DispatchQueue.main.async(execute: cleanup)
            }
        }
    }
}
