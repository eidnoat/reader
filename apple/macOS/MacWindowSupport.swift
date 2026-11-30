import AppKit
import QuartzCore
import SwiftUI

enum MacSceneID {
    static let library = "library"
    static let reader = "reader"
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

final class MacWindowHolder {
    weak var window: NSWindow?
    var initialTopBarWorkItem: DispatchWorkItem?
    var didFlushOnClose: Bool = false
    var isWindowClosing: Bool = false
    var lastRepeatPageTurnTime: TimeInterval = 0

    func markClosing() {
        isWindowClosing = true
        let work = initialTopBarWorkItem
        initialTopBarWorkItem = nil
        if Thread.isMainThread {
            work?.cancel()
        } else {
            DispatchQueue.main.async {
                work?.cancel()
            }
        }
    }

    func reevaluateTopHover(forceSync: Bool = true) {
        guard let win = window, !isWindowClosing else { return }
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
        guard let win = window else {
            fallback?()
            return
        }
        if win.delegate?.windowShouldClose?(win) ?? true {
            win.close()
        }
    }

    func teardownMonitors() {
        let work = initialTopBarWorkItem
        initialTopBarWorkItem = nil
        window = nil

        let cleanup: () -> Void = {
            work?.cancel()
        }
        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    deinit {
        teardownMonitors()
    }
}

final class MacWindowMonitorHub {
    static let shared = MacWindowMonitorHub()

    private struct Entry {
        weak var window: NSWindow?
        weak var coordinator: MacWindowBridge.Coordinator?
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

    private init() {}

    func register(window: NSWindow, coordinator: MacWindowBridge.Coordinator) {
        let key = ObjectIdentifier(window)
        entries[key] = Entry(window: window, coordinator: coordinator)
        if coordinator.parent.onTopHoverChanged != nil {
            window.acceptsMouseMovedEvents = true
        }
        installGlobalMonitorsIfNeeded()
        syncHoverWatchdog()
    }

    func unregister(window: NSWindow, coordinator: MacWindowBridge.Coordinator) {
        let key = ObjectIdentifier(window)
        if let existing = entries[key], existing.coordinator == nil || existing.coordinator === coordinator {
            entries.removeValue(forKey: key)
        }
        pruneDeadEntries()
        syncHoverWatchdog()
    }

    func unregisterCoordinator(_ coordinator: MacWindowBridge.Coordinator) {
        entries = entries.filter { _, entry in
            guard let w = entry.window, let c = entry.coordinator else { return false }
            _ = w
            return c !== coordinator
        }
        syncHoverWatchdog()
    }

    func reevaluateTopHover(for window: NSWindow, forceSync: Bool = false) {
        pruneDeadEntries()
        guard let entry = entries[ObjectIdentifier(window)],
              let win = entry.window,
              let coord = entry.coordinator,
              !coord.isClosing,
              coord.parent.onTopHoverChanged != nil
        else { return }
        coord.evaluateTopHover(for: win, forceSync: forceSync)
        syncHoverWatchdog()
    }

    func evaluateAllTopHovers(forceSync: Bool = false) {
        pruneDeadEntries()
        let snapshot = Array(entries.values)
        for entry in snapshot {
            guard let win = entry.window,
                  let coord = entry.coordinator,
                  !coord.isClosing,
                  coord.parent.onTopHoverChanged != nil
            else { continue }
            coord.evaluateTopHover(for: win, forceSync: forceSync)
        }
        syncHoverWatchdog()
    }

    func syncHoverWatchdog() {
        pruneDeadEntries()
        let needsWatchdog = entries.values.contains { entry in
            guard let win = entry.window,
                  let coord = entry.coordinator,
                  !coord.isClosing,
                  coord.parent.onTopHoverChanged != nil
            else { return false }
            return coord.isTopHoverActive && win.isVisible
        }
        if needsWatchdog {
            if hoverWatchdogTimer == nil {
                let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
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
        let targetWin = event.window ?? NSApp.keyWindow ?? NSApp.mainWindow
        guard let targetWin else { return event }

        let matched: (NSWindow, MacWindowBridge.Coordinator)? = {
            if let e = entries[ObjectIdentifier(targetWin)], let w = e.window, let c = e.coordinator {
                return (w, c)
            }
            if let parentWin = targetWin.parent,
               let e = entries[ObjectIdentifier(parentWin)],
               let w = e.window,
               let c = e.coordinator
            {
                return (w, c)
            }
            return nil
        }()

        guard let (hostWin, coord) = matched,
              !coord.isClosing,
              hostWin.isVisible,
              let handler = coord.parent.onKeyDown
        else {
            return event
        }

        // Guard against duplicate delivery of the exact same NSEvent (e.g. if any responder re-posts it).
        let sig = KeyEventSignature(windowNumber: hostWin.windowNumber, keyCode: event.keyCode, timestamp: event.timestamp)
        if sig == lastConsumedKey {
            return nil
        }

        // Explicitly inspect the optional result without `?? event`, because Swift optional chaining
        // flattens `((...) -> NSEvent?)?` and `nil ?? event` would turn a consumed `nil` back into `event`.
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
    }

    private func installGlobalMonitorsIfNeeded() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .mouseEntered, .mouseExited, .leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                self?.evaluateAllTopHovers(forceSync: false)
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
                    self?.evaluateAllTopHovers(forceSync: true)
                }
            )
            appObservers.append(
                nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.evaluateAllTopHovers(forceSync: false)
                }
            )
            let wsNc = NSWorkspace.shared.notificationCenter
            appObservers.append(
                wsNc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.evaluateAllTopHovers(forceSync: true)
                }
            )
        }
    }

    private func pruneDeadEntries() {
        entries = entries.filter { _, entry in
            entry.window != nil && entry.coordinator != nil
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
    var cascadeMultipleWindows: Bool = false
    var trafficLightsVisible: Bool = true
    var hideSystemTrafficLights: Bool = false
    var windowAppearanceOverride: ColorScheme? = nil
    var windowHolder: MacWindowHolder? = nil
    var onTopHoverChanged: ((Bool) -> Void)? = nil
    var onKeyDown: ((NSEvent, NSWindow, NSWindow) -> NSEvent?)? = nil
    var onFullscreenChanged: ((Bool) -> Void)? = nil
    var onKeyStateChanged: ((Bool) -> Void)? = nil
    var onWindowWillClose: (() -> Void)? = nil
    var shouldConfirmClose: (() -> Bool)? = nil
    var closeConfirmTitle: String = ""
    var closeConfirmMessage: String = ""
    var closeConfirmActionTitle: String = ""
    var closeCancelTitle: String = ""
    var onConfirmedClose: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        let coord = context.coordinator
        view.onWindowChange = { [weak coord] win in
            coord?.attach(to: win)
        }
        if onTopHoverChanged != nil {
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
        if let win = nsView.window, win.isVisible {
            if coord.isClosing && !coord.isWindowMarkedClosed(win) {
                coord.recoverForLiveWindow()
            }
            guard !coord.isClosing else { return }
            let wantsHover = onTopHoverChanged != nil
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
            coord.updateTrafficLights(on: win, visible: trafficLightsVisible, animated: true)
        }
    }

    static func dismantleNSView(_ nsView: BridgeView, coordinator: Coordinator) {
        nsView.onWindowChange = nil
        nsView.onMouseActivity = nil
        // Only mark closing when AppKit actually posted willCloseNotification for this window;
        // transient SwiftUI dismantles while a sibling window closes must never poison a live windowHolder.
        coordinator.teardown()
    }

    final class BridgeView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        var onMouseActivity: (() -> Void)?
        private var trackingAreaRef: NSTrackingArea?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
            updateTrackingAreas()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingAreaRef {
                removeTrackingArea(existing)
                trackingAreaRef = nil
            }
            guard onMouseActivity != nil else { return }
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
        private var closeDelegateProxy: MacWindowCloseDelegateProxy?
        private var observers: [NSObjectProtocol] = []
        private var didRestoreFrame = false
        private var isTrackingUserChanges = false
        private(set) var isClosing = false
        private var lastTrafficLightsVisible: Bool?
        private var lastTopHover: Bool? = nil

        var isTopHoverActive: Bool {
            lastTopHover == true
        }

        init(parent: MacWindowBridge) {
            self.parent = parent
        }

        deinit {
            teardown()
        }

        func isWindowMarkedClosed(_ window: NSWindow) -> Bool {
            closedWindow === window
        }

        func recoverForLiveWindow() {
            isClosing = false
            closedWindow = nil
            parent.windowHolder?.isWindowClosing = false
        }

        func markClosingAndTeardown() {
            isClosing = true
            lastTopHover = false
            parent.windowHolder?.markClosing()
            parent.windowHolder?.teardownMonitors()
            teardown()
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

        private func installCloseDelegateProxyIfNeeded(on window: NSWindow) {
            guard !isClosing, parent.shouldConfirmClose != nil else { return }
            if let existing = closeDelegateProxy, window.delegate === existing {
                updateCloseDelegateClosures(existing)
                return
            }
            let proxy = MacWindowCloseDelegateProxy()
            if let current = window.delegate, !(current is MacWindowCloseDelegateProxy) {
                proxy.originalDelegate = current
            }
            updateCloseDelegateClosures(proxy)
            closeDelegateProxy = proxy
            window.delegate = proxy
        }

        private func updateCloseDelegateClosures(_ proxy: MacWindowCloseDelegateProxy) {
            proxy.shouldConfirmClose = { [weak self] in
                guard let self, !self.isClosing else { return false }
                return self.parent.shouldConfirmClose?() ?? false
            }
            proxy.alertTitle = { [weak self] in self?.parent.closeConfirmTitle ?? "" }
            proxy.alertMessage = { [weak self] in self?.parent.closeConfirmMessage ?? "" }
            proxy.confirmButtonTitle = { [weak self] in self?.parent.closeConfirmActionTitle ?? "" }
            proxy.cancelButtonTitle = { [weak self] in self?.parent.closeCancelTitle ?? "" }
            proxy.onConfirmedClose = { [weak self] in
                self?.parent.onConfirmedClose?()
            }
        }

        func attach(to window: NSWindow?) {
            guard let window else { return }
            if isClosing {
                guard window.isVisible && closedWindow !== window else { return }
                isClosing = false
                closedWindow = nil
            }
            parent.windowHolder?.window = window
            parent.windowHolder?.isWindowClosing = false

            if attachedWindow === window {
                installCloseDelegateProxyIfNeeded(on: window)
                registerInHubIfNeeded(window)
                return
            }

            teardown()
            attachedWindow = window
            closedWindow = nil
            isClosing = false
            didRestoreFrame = false
            isTrackingUserChanges = false
            lastTrafficLightsVisible = nil
            lastTopHover = nil

            applyToolbarStyling(to: window)
            applyWindowAppearance(on: window, override: parent.windowAppearanceOverride)
            applySystemTrafficLightsHiddenIfNeeded(on: window)
            window.isRestorable = false
            window.minSize = parent.minSize

            let restoredFrame = restoreInitialFrame(on: window)
            didRestoreFrame = true

            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, !self.isClosing, self.attachedWindow === window else { return }
                self.applyToolbarStyling(to: window)
                self.installCloseDelegateProxyIfNeeded(on: window)
                if let restoredFrame, !window.styleMask.contains(.fullScreen) {
                    let cur = window.frame
                    if abs(cur.width - restoredFrame.width) > 2 || abs(cur.height - restoredFrame.height) > 2 {
                        window.setFrame(restoredFrame, display: true)
                    }
                }
                self.isTrackingUserChanges = true
                self.updateTrafficLights(on: window, visible: self.parent.trafficLightsVisible, animated: false)
                self.parent.onFullscreenChanged?(window.styleMask.contains(.fullScreen))
                self.parent.onKeyStateChanged?(window.isKeyWindow)
                if self.parent.onTopHoverChanged != nil {
                    self.evaluateTopHover(for: window)
                }
            }

            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.applySystemTrafficLightsHiddenIfNeeded(on: window)
                    self.persistFrameIfReady(window)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.persistFrameIfReady(window)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self else { return }
                    if let window {
                        self.closedWindow = window
                        self.persistFrameIfReady(window)
                    }
                    self.parent.onWindowWillClose?()
                    self.markClosingAndTeardown()
                }
            )
            observers.append(
                nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.persistFrameIfReady(window)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.parent.onFullscreenChanged?(true)
                    self.applySystemTrafficLightsHiddenIfNeeded(on: window, isFullscreenOverride: true)
                    self.updateTrafficLights(on: window, visible: true, animated: false)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.parent.onFullscreenChanged?(true)
                    self.applySystemTrafficLightsHiddenIfNeeded(on: window, isFullscreenOverride: true)
                    self.updateTrafficLights(on: window, visible: true, animated: false)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing else { return }
                    self.applyToolbarStyling(to: window)
                    self.parent.onFullscreenChanged?(false)
                    self.applySystemTrafficLightsHiddenIfNeeded(on: window, isFullscreenOverride: false)
                    self.updateTrafficLights(on: window, visible: self.parent.trafficLightsVisible, animated: false)
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window, !self.isClosing, window.isVisible else { return }
                    self.parent.windowHolder?.window = window
                    self.parent.windowHolder?.isWindowClosing = false
                    self.applySystemTrafficLightsHiddenIfNeeded(on: window)
                    self.registerInHubIfNeeded(window)
                    self.parent.onKeyStateChanged?(true)
                    if self.parent.onTopHoverChanged != nil {
                        self.evaluateTopHover(for: window, forceSync: true)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    // Defer one runloop tick so closing a window (which fires didResignKey right before willClose)
                    // sets isClosing = true and never triggers a SwiftUI redraw on a dying window.
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, let window, !self.isClosing, window.isVisible else { return }
                        self.parent.onKeyStateChanged?(window.isKeyWindow)
                        if self.parent.onTopHoverChanged != nil {
                            self.evaluateTopHover(for: window, forceSync: false)
                        }
                    }
                }
            )

            registerInHubIfNeeded(window)
        }

        private func registerInHubIfNeeded(_ window: NSWindow) {
            guard !isClosing else { return }
            if parent.onTopHoverChanged != nil || parent.onKeyDown != nil {
                MacWindowMonitorHub.shared.register(window: window, coordinator: self)
            }
        }

        func evaluateTopHover(for window: NSWindow, forceSync: Bool = false) {
            let isActiveTab = window.tabGroup == nil || window.tabGroup?.selectedWindow === window
            guard !isClosing, window.isVisible, !window.isMiniaturized, window.isOnActiveSpace, isActiveTab else {
                setTopHover(false, forceSync: forceSync)
                return
            }
            let screenPt = NSEvent.mouseLocation
            let frame = window.frame
            let distFromTop = frame.maxY - screenPt.y
            let threshold: CGFloat = (lastTopHover == true) ? 68 : 48
            let inRect = screenPt.x >= frame.minX
                && screenPt.x <= frame.maxX
                && distFromTop >= 0
                && distFromTop <= threshold
            var inBand = false
            if inRect {
                if window.styleMask.contains(.fullScreen) {
                    inBand = true
                } else {
                    // Clamp 1pt inside the window bounds so probing the exact top/side pixel still hits this window,
                    // while rejecting false triggers when another window covers our top bar.
                    let probePt = NSPoint(
                        x: min(max(screenPt.x, frame.minX + 1), max(frame.minX + 1, frame.maxX - 1)),
                        y: min(max(screenPt.y, frame.minY + 1), max(frame.minY + 1, frame.maxY - 1))
                    )
                    let topWinNum = NSWindow.windowNumber(at: probePt, belowWindowWithWindowNumber: 0)
                    inBand = topWinNum == window.windowNumber
                        || (window.childWindows ?? []).contains { $0.isVisible && $0.windowNumber == topWinNum }
                }
            }
            setTopHover(inBand, forceSync: forceSync)
        }

        private func setTopHover(_ hovering: Bool, forceSync: Bool = false) {
            guard !isClosing else {
                lastTopHover = false
                MacWindowMonitorHub.shared.syncHoverWatchdog()
                return
            }
            if forceSync || hovering != lastTopHover {
                lastTopHover = hovering
                parent.onTopHoverChanged?(hovering)
            }
            MacWindowMonitorHub.shared.syncHoverWatchdog()
        }

        func applyToolbarStyling(to window: NSWindow) {
            guard !isClosing else { return }
            if !window.styleMask.contains(.fullSizeContentView) {
                window.styleMask.insert(.fullSizeContentView)
            }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.toolbar?.showsBaselineSeparator = false
        }

        /// When the reader window renders unified SwiftUI traffic lights inside `MacReaderTopBarOverlay`,
        /// hide AppKit's `NSTitlebarContainerView` (or `NSTitlebarView`) in windowed mode so it never
        /// intercepts `mouseDown:` clicks over our top-bar buttons or traffic lights (`y = 0..28pt`).
        /// Restored automatically when entering macOS fullscreen so the native fullscreen bar works.
        func applySystemTrafficLightsHiddenIfNeeded(on window: NSWindow, isFullscreenOverride: Bool? = nil) {
            guard !isClosing, parent.hideSystemTrafficLights else { return }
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

        func updateTrafficLights(on window: NSWindow, visible: Bool, animated: Bool) {
            guard !isClosing, window.isVisible else { return }
            if parent.hideSystemTrafficLights {
                applySystemTrafficLightsHiddenIfNeeded(on: window)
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

        func teardown() {
            let obsList = observers
            observers.removeAll()
            let windowRef = attachedWindow
            let proxyRef = closeDelegateProxy
            closeDelegateProxy = nil
            attachedWindow = nil
            lastTopHover = false

            let cleanup: () -> Void = { [weak self] in
                if let win = windowRef {
                    if let self {
                        MacWindowMonitorHub.shared.unregister(window: win, coordinator: self)
                    } else {
                        MacWindowMonitorHub.shared.pruneIfNeeded()
                    }
                    if let proxy = proxyRef, win.delegate === proxy {
                        win.delegate = proxy.originalDelegate
                    }
                } else if let self {
                    MacWindowMonitorHub.shared.unregisterCoordinator(self)
                } else {
                    MacWindowMonitorHub.shared.pruneIfNeeded()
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

private final class MacWindowCloseDelegateProxy: NSObject, NSWindowDelegate {
    weak var originalDelegate: NSWindowDelegate?
    var shouldConfirmClose: () -> Bool = { false }
    var alertTitle: () -> String = { "" }
    var alertMessage: () -> String = { "" }
    var confirmButtonTitle: () -> String = { "" }
    var cancelButtonTitle: () -> String = { "" }
    var onConfirmedClose: () -> Void = {}
    private var isConfirmingClose = false
    private var bypassNextCloseCheck = false

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if super.responds(to: aSelector) { return self }
        return originalDelegate
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if bypassNextCloseCheck {
            bypassNextCloseCheck = false
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
        guard shouldConfirmClose() else {
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
        guard !isConfirmingClose else { return false }
        isConfirmingClose = true

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = alertTitle()
        alert.informativeText = alertMessage()
        let confirmBtn = alert.addButton(withTitle: confirmButtonTitle())
        confirmBtn.hasDestructiveAction = true
        alert.addButton(withTitle: cancelButtonTitle())

        alert.beginSheetModal(for: sender) { [weak self, weak sender] response in
            guard let self else { return }
            self.isConfirmingClose = false
            if response == .alertFirstButtonReturn {
                self.onConfirmedClose()
                self.bypassNextCloseCheck = true
                sender?.close()
            }
        }
        return false
    }
}
