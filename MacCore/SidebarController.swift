import AppKit
import ApplicationServices
import Combine
import SwiftUI

// Keep a reference to a specific window, never its title or the application's other windows.
// screen and dropY are AppKit coordinates. Window frames use AX's top-left origin.
private final class EdgeWindow {
    let element: AXUIElement
    let owner: NSRunningApplication
    let screen: CGRect
    let edge: SidebarEdge
    let dropY: CGFloat
    var target: CGRect
    var animation: DispatchWorkItem?
    var parkedSide: SidebarEdge?
    var canRevealAfter: TimeInterval = 0
    var preferredParkingSide: SidebarEdge?
    var depth = SidebarEdge.Depth.pixel
    var triedAlternate = false
    var lastCorrection: TimeInterval = 0
    private var observer: AXObserver?
    private var recheck: DispatchWorkItem?
    private var onGeometryChange: (() -> Void)?

    init(element: AXUIElement, owner: NSRunningApplication, screen: CGRect, edge: SidebarEdge, dropY: CGFloat, target: CGRect) {
        self.element = element
        self.owner = owner
        self.screen = screen
        self.edge = edge
        self.dropY = dropY
        self.target = target
    }

    static func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    static func at(_ point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        let window: AXUIElement
        if read(hit, kAXRoleAttribute) as? String == kAXWindowRole {
            window = hit
        } else {
            guard let value = read(hit, kAXWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            window = value as! AXUIElement
        }
        AXUIElementSetMessagingTimeout(window, 0.08)
        return window
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let position = read(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let dimensions = read(window, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func movableOwner(of window: AXUIElement) -> NSRunningApplication? {
        var pid: pid_t = 0
        var settable = DarwinBoolean(false)
        guard AXUIElementGetPid(window, &pid) == .success, pid != getpid(),
              read(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              read(window, "AXFullScreen") as? Bool != true,
              read(window, kAXMinimizedAttribute) as? Bool != true,
              AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }

    var isMinimized: Bool { Self.read(element, kAXMinimizedAttribute) as? Bool == true }

    var isClosed: Bool {
        var role: CFTypeRef?
        return owner.isTerminated || AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .invalidUIElement
    }

    @discardableResult
    func move(to point: CGPoint) -> Bool {
        var origin = point
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    func stopMoving() {
        animation?.cancel()
        animation = nil
    }

    // Only watch the specific parked window. Coalesce the AX events produced by a resize.
    func watchGeometry(_ action: @escaping () -> Void) {
        stopWatchingGeometry()
        onGeometryChange = action
        scheduleCheck(after: 0.5)
        var created: AXObserver?
        let result = AXObserverCreate(owner.processIdentifier, { _, _, _, context in
            guard let context else { return }
            let window = Unmanaged<EdgeWindow>.fromOpaque(context).takeUnretainedValue()
            window.scheduleCheck(after: 0.08)
        }, &created)
        guard result == .success, let created else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification] {
            AXObserverAddNotification(created, element, name as CFString, context)
        }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
    }

    private func scheduleCheck(after delay: TimeInterval) {
        recheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onGeometryChange?() }
        recheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stopWatchingGeometry() {
        recheck?.cancel()
        recheck = nil
        onGeometryChange = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
        }
    }

    deinit { stopWatchingGeometry() }

    func slide(from start: CGPoint, to end: CGPoint, landingAt destination: CGPoint? = nil,
               completion: @escaping (Bool) -> Void) {
        stopMoving()
        let began = ProcessInfo.processInfo.systemUptime
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func step(_ window: EdgeWindow) {
            let t = reduceMotion ? 1 : min(1, (ProcessInfo.processInfo.systemUptime - began) / 0.16)
            let progress = t * t * (3 - 2 * t)
            let x = start.x + (end.x - start.x) * progress
            let y = start.y + (end.y - start.y) * progress
            let moved = window.move(to: t == 1 ? (destination ?? end) : CGPoint(x: x, y: y))
            guard moved, t < 1 else {
                window.animation = nil
                completion(moved)
                return
            }
            let work = DispatchWorkItem { [weak window] in
                if let window { step(window) }
            }
            window.animation = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60, execute: work)
        }
        step(self)
    }
}

@MainActor
final class SidebarController {
    private struct Drag {
        let start: CGPoint
        let changeCount: Int
        var sampledAt: CGPoint?
        var window: AXUIElement?
        var initial: CGRect?
        var owner: NSRunningApplication?
    }

    private let model: AppModel
    private let canShow: () -> Bool
    private let cue = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
    private var cueScreen: CGRect?
    private var cueActive = false
    private var cueEdge: SidebarEdge?
    private var mode = SidebarMode.off
    private var screens = NSScreen.screens.map(\.frame)
    private var push = SidebarPush()
    private var monitors: [Any] = []
    private var subscriptions = Set<AnyCancellable>()
    private var sessionActive = true
    private var drag: Drag?
    private var dragTimer: Timer?
    private var registered: [EdgeWindow] = [] {
        didSet { model.sidebarWindowCount = registered.count }
    }
    private var revealed: EdgeWindow?
    private var watch: Timer?
    private var outsideSince: TimeInterval?

    init(model: AppModel, canShow: @escaping () -> Bool) {
        self.model = model
        self.canShow = canShow
        cue.isOpaque = false
        cue.backgroundColor = .clear
        cue.level = .popUpMenu
        cue.hidesOnDeactivate = false
        cue.ignoresMouseEvents = true
        cue.animationBehavior = .none
        cue.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        model.releaseSidebarWindows = { [weak self] in self?.releaseAll() }
        model.$sidebarMode.removeDuplicates().sink { [weak self] mode in
            guard let self else { return }
            self.mode = mode
            for window in self.registered where !mode.allows(window.edge) { self.restore(window) }
            self.updateMonitoring()
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                let frames = NSScreen.screens.map(\.frame)
                if frames != self.screens {
                    self.screens = frames
                    self.releaseAll()
                }
            }.store(in: &subscriptions)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .sink { [weak self] _ in self?.hide() }.store(in: &subscriptions)
        workspace.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                for window in self.registered where window.owner.isTerminated { self.forget(window) }
            }.store(in: &subscriptions)
    }

    func setSessionActive(_ active: Bool) {
        sessionActive = active
        updateMonitoring()
    }

    func stop() {
        subscriptions.removeAll()
        releaseAll()
        setSessionActive(false)
    }

    func hide() {
        push = SidebarPush()
        cancelDrag()
        if let window = revealed, window.animation == nil { park(window) }
    }

    private func updateMonitoring() {
        hide()
        guard sessionActive, mode != .off else {
            monitors.forEach { NSEvent.removeMonitor($0) }
            monitors.removeAll()
            return
        }
        guard monitors.isEmpty else { return }
        let mouse: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: { [weak self] event in
            self?.handleMouse(event)
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            self?.handleMouse(event)
            return event
        }) { monitors.append(local) }
    }

    private var available: Bool {
        sessionActive && mode != .off && !model.capturing && !model.expanded && canShow() && NSApp.modalWindow == nil
    }

    private func axPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (screens.first?.maxY ?? 0) - point.y)
    }

    private func axFrame(_ frame: CGRect) -> CGRect {
        CGRect(origin: axPoint(CGPoint(x: frame.minX, y: frame.maxY)), size: frame.size)
    }

    private func handleMouse(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            push = SidebarPush()
            cancelDrag()
            guard available else { return }
            drag = Drag(start: event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation,
                        changeCount: NSPasteboard(name: .drag).changeCount)
            scheduleDragTimer()
        case .leftMouseDragged:
            guard drag != nil else { return }
            if cue.isVisible {
                followCue(at: NSEvent.mouseLocation)
            } else if drag?.window == nil {
                trackDrag(released: false)
            }
        case .leftMouseUp:
            trackDrag(released: true)
        case .mouseMoved:
            guard !registered.isEmpty, revealed == nil, NSEvent.pressedMouseButtons == 0 else { return }
            let point = event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation
            guard let frame = screens.first(where: { $0.contains(point) }),
                  let edge = mode.edge(at: point, on: frame),
                  edge.screen(at: point, in: screens) == frame else { push = SidebarPush(); return }
            let dx = event.deltaX != 0 ? event.deltaX : CGFloat(event.cgEvent?.getIntegerValueField(.mouseEventDeltaX) ?? 0)
            if push.update(screen: frame, edge: edge, outward: edge == .left ? -dx : dx, vertical: event.deltaY, at: event.timestamp),
               available, AXIsProcessTrusted() { reveal(at: point, screen: frame, edge: edge) }
        default: break
        }
    }

    // Native window moves can consume drag and mouse-up events. In that case keep the
    // cue moving between AX checks without querying the other app on every frame.
    private func scheduleDragTimer() {
        dragTimer?.invalidate()
        let timer = Timer(timeInterval: cue.isVisible ? 1.0 / 60 : 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackDrag(released: NSEvent.pressedMouseButtons & 1 == 0) }
        }
        dragTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelDrag() {
        dragTimer?.invalidate()
        dragTimer = nil
        drag = nil
        hideCue()
    }

    private func hideCue() {
        cueScreen = nil
        cueEdge = nil
        cueActive = false
        if cue.isVisible {
            cue.orderOut(nil)
            if drag != nil { scheduleDragTimer() }
        }
    }

    private func trackDrag(released: Bool) {
        guard var drag else { return }
        defer { if released { cancelDrag() } }
        let point = NSEvent.mouseLocation
        guard available, NSPasteboard(name: .drag).changeCount == drag.changeCount else { cancelDrag(); return }
        if !released, cue.isVisible {
            followCue(at: point)
            return
        }
        if drag.window == nil {
            guard !released, abs(point.x - drag.start.x) >= 2 else { return }
            // Accept custom title bars but don't start tracking a drag in the window body.
            guard AXIsProcessTrusted(), let window = EdgeWindow.at(axPoint(point)),
                  let initial = EdgeWindow.frame(of: window),
                  (0...90).contains(axPoint(point).y - initial.minY) else { cancelDrag(); return }
            drag.sampledAt = point
            drag.window = window
            drag.initial = initial
            self.drag = drag
            return
        }
        guard let window = drag.window, let initial = drag.initial, let sampledAt = drag.sampledAt else { return }
        // A fast drag may have already moved the window by the time the first AX read completes.
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let edge = mode.edge(at: point, on: screen.frame),
              isNearCue(point, on: screen, edge: edge),
              let current = EdgeWindow.frame(of: window),
              (edge.matchesDrag(from: sampledAt, to: point, initial: initial, current: current)
                || edge.matchesDrag(from: drag.start, to: point, initial: initial, current: current)),
              let owner = drag.owner ?? EdgeWindow.movableOwner(of: window) else {
            hideCue()
            if released, let shown = revealed, CFEqual(shown.element, window),
               let actual = EdgeWindow.frame(of: window), abs(actual.minX - initial.minX) > 12 {
                forget(shown)
            }
            return
        }
        self.drag?.owner = owner
        if !released {
            showCue(at: point, on: screen, edge: edge)
            return
        }
        // A fast vertical flick can end between two drag events.
        guard cueScreen == screen.frame, cueEdge == edge, cue.isVisible,
              cueContains(point, in: cueFrame(at: point, on: screen, edge: edge, active: cueActive)) else { return }
        for old in registered where CFEqual(old.element, window) { forget(old) }
        let entry = EdgeWindow(element: window, owner: owner, screen: screen.frame, edge: edge, dropY: point.y, target: current)
        registered.append(entry)
        park(entry)
    }

    private func isNearCue(_ point: CGPoint, on screen: NSScreen, edge: SidebarEdge) -> Bool {
        var distance = SidebarEdge.registrationDistance(scale: screen.backingScaleFactor)
        if cueScreen == screen.frame, cueEdge == edge, cue.isVisible {
            // Keep the entire expanded label reachable, including across a side Dock.
            distance = max(distance, edge == .left ? cue.frame.maxX - screen.frame.minX : screen.frame.maxX - cue.frame.minX)
        }
        return edge.screen(at: point, in: screens, tolerance: distance) == screen.frame
    }

    private func followCue(at point: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame == cueScreen }),
              let edge = cueEdge, isNearCue(point, on: screen, edge: edge) else { hideCue(); return }
        showCue(at: point, on: screen, edge: edge)
    }

    private func cueFrame(at point: CGPoint, on screen: NSScreen, edge: SidebarEdge, active: Bool) -> CGRect {
        OverlayLayout.sidebarFrame(edge: edge, pointerY: point.y, visible: screen.visibleFrame,
                                   size: CGSize(width: active ? 214 : 44, height: 44))
    }

    private func cueContains(_ point: CGPoint, in rect: CGRect) -> Bool {
        NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).contains(point)
    }

    private func showCue(at point: CGPoint, on screen: NSScreen, edge: SidebarEdge) {
        // Hit-test at the new height so vertical motion alone never collapses the label.
        let entering = !cue.isVisible || cueScreen != screen.frame || cueEdge != edge
        let proposed = cueFrame(at: point, on: screen, edge: edge, active: !entering && cueActive)
        let active = cueContains(point, in: proposed)
        if !entering, active == cueActive {
            if cue.frame.origin != proposed.origin { cue.setFrameOrigin(proposed.origin) }
            return
        }
        cueScreen = screen.frame
        cueEdge = edge
        cueActive = active
        let rect = cueFrame(at: point, on: screen, edge: edge, active: active)
        let icon = Image(systemName: edge == .left ? "sidebar.left" : "sidebar.right")
            .font(.system(size: 17, weight: .medium))
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let view = HStack(spacing: 8) {
            if edge == .left { icon }
            if active { Text("놓아서 사이드 패널 등록하기") }
            if edge == .right { icon }
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .foregroundStyle(active ? Color.black : Color.white)
        .frame(width: rect.width, height: rect.height)
        .background(active ? Color.orange : Color.black.opacity(0.88), in: shape)
        .overlay {
            if !active { shape.strokeBorder(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
        }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        cue.contentView = host
        cue.setFrame(rect, display: true)
        if !cue.isVisible {
            cue.orderFrontRegardless()
            scheduleDragTimer()
        }
    }

    private func alignTarget(_ window: EdgeWindow, size: CGSize, on screen: NSScreen) {
        // The drop point uses AppKit coordinates, with the origin at the bottom left.
        window.target = window.edge.revealedFrame(size: size, in: axFrame(screen.visibleFrame),
                                           atTop: window.dropY >= window.screen.midY)
    }

    private func park(_ window: EdgeWindow) {
        if revealed === window { stopWatching() }
        guard !window.isMinimized, let frame = EdgeWindow.frame(of: window.element),
              let display = NSScreen.screens.first(where: { $0.frame == window.screen }) else {
            restore(window)
            return
        }
        alignTarget(window, size: frame.size, on: display)
        let others = screens.filter { $0 != display.frame }.map(axFrame)
        let bounds = axFrame(display.frame)
        let scale = display.backingScaleFactor
        guard let plan = window.edge.parking(for: window.target, in: bounds, scale: scale, others: others,
                                            preferred: window.preferredParkingSide, depth: window.depth) else {
            restore(window)
            model.notify("다른 모니터와 겹쳐 이쪽에는 창을 숨길 수 없습니다")
            return
        }
        push = SidebarPush()
        window.lastCorrection = 0
        window.triedAlternate = false
        window.canRevealAfter = ProcessInfo.processInfo.systemUptime + 0.55
        // A window dragged almost entirely out of view must never move back inward to the slide endpoint.
        var end = plan.slideEnd
        end.x = window.edge == .left ? min(frame.minX, end.x) : max(frame.minX, end.x)
        window.slide(from: frame.origin, to: end, landingAt: plan.origin) { [weak self, weak window] moved in
            guard let self, let window else { return }
            if !moved, let safe = plan.side.parkedFrame(for: window.target, in: bounds, scale: scale,
                                                        others: others, depth: .pixel) {
                window.depth = .pixel
                window.move(to: safe.origin)
            }
            self.verifyParking(window, side: plan.side, attempt: 0)
        }
    }

    // Never infer the final position from a single AX write or an intermediate animation frame.
    private func verifyParking(_ window: EdgeWindow, side: SidebarEdge, attempt: Int) {
        let verify = DispatchWorkItem { [weak self, weak window] in
            guard let self, let window else { return }
            window.animation = nil
            self.checkParking(window, side: side, attempt: attempt)
        }
        window.animation = verify
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.08 : 0.14), execute: verify)
    }

    private func checkParking(_ window: EdgeWindow, side: SidebarEdge, attempt: Int) {
        guard let display = NSScreen.screens.first(where: { $0.frame == window.screen }) else {
            restore(window)
            return
        }
        let bounds = axFrame(display.frame)
        let others = screens.filter { $0 != display.frame }.map(axFrame)
        guard let actual = EdgeWindow.frame(of: window.element) else {
            if window.isClosed { forget(window) }
            else if attempt < 2 { verifyParking(window, side: side, attempt: attempt + 1) }
            else if window.parkedSide == nil { restore(window) }
            return
        }
        if side.isParked(actual, in: bounds, others: others) {
            if window.depth == .shadow, side.gap(from: actual, in: bounds) < 0 {
                window.depth = .pixel
            }
            if window.parkedSide != nil { return }
            window.parkedSide = side
            window.preferredParkingSide = side
            push = SidebarPush()
            window.watchGeometry { [weak self, weak window] in
                guard let self, let window, self.sessionActive, window.parkedSide == side,
                      window.animation == nil, self.revealed !== window else { return }
                self.checkParking(window, side: side, attempt: 0)
            }
            return
        }
        if window.isMinimized || EdgeWindow.read(window.element, "AXFullScreen") as? Bool == true {
            forget(window)
            return
        }
        var repeatedDrift = false
        if window.parkedSide != nil {
            // Don't fight an intentional drag or a window manager repeatedly repositioning the window.
            if NSEvent.pressedMouseButtons != 0 { verifyParking(window, side: side, attempt: 0); return }
            let now = ProcessInfo.processInfo.systemUptime
            repeatedDrift = window.lastCorrection > 0 && now - window.lastCorrection < 2
            if repeatedDrift && window.triedAlternate {
                restore(window)
                model.notify("앱이 창 위치를 계속 변경해 숨김을 해제했습니다")
                return
            }
            window.lastCorrection = now
            window.stopWatchingGeometry()
            window.parkedSide = nil
        }
        alignTarget(window, size: actual.size, on: display)
        // A rejected full offscreen move must not be repeated. Retry at the known
        // one-pixel position, then a whole point, before trying the other free side.
        let fallback = (repeatedDrift || attempt >= 2) && !window.triedAlternate
        if fallback { window.triedAlternate = true }
        let next = fallback ? side.opposite : side
        let nextAttempt = fallback ? 0 : attempt + 1
        window.depth = nextAttempt == 2 ? .point : .pixel
        guard nextAttempt <= 2,
              let destination = next.parkedFrame(for: window.target, in: bounds, scale: display.backingScaleFactor,
                                                 others: others, depth: window.depth) else {
            restore(window)
            model.notify("이 앱이 창의 화면 밖 이동을 제한합니다")
            return
        }
        window.move(to: destination.origin)
        verifyParking(window, side: next, attempt: nextAttempt)
    }

    private func reveal(at point: CGPoint, screen: CGRect, edge: SidebarEdge) {
        guard let display = NSScreen.screens.first(where: { $0.frame == screen }) else { return }
        let candidates = registered.filter { $0.screen == screen && $0.edge == edge }.reversed()
            .sorted { abs($0.dropY - point.y) < abs($1.dropY - point.y) }
        for window in candidates {
            // A push left over from dropping a window must not open it (or another one below it).
            guard window.animation == nil, ProcessInfo.processInfo.systemUptime >= window.canRevealAfter else { return }
            guard !window.isMinimized, let actual = EdgeWindow.frame(of: window.element) else {
                restore(window)
                continue
            }
            window.stopWatchingGeometry()
            window.parkedSide = nil
            alignTarget(window, size: actual.size, on: display)
            let plan = edge.parking(for: window.target, in: axFrame(display.frame),
                                    scale: display.backingScaleFactor,
                                    others: screens.filter { $0 != display.frame }.map(axFrame),
                                    preferred: window.preferredParkingSide, depth: window.depth)
            revealed = window
            window.owner.activate(options: [])
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            window.slide(from: plan?.slideEnd ?? window.target.origin, to: window.target.origin) { [weak self, weak window] moved in
                guard let self, let window else { return }
                if moved { self.startWatching() } else { self.restore(window) }
            }
            return
        }
    }

    private func startWatching() {
        guard revealed != nil else { return }
        // Allow time to travel from a side Dock or the physical edge into the window.
        outsideSince = ProcessInfo.processInfo.systemUptime + 0.45
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer() }
        }
        watch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkPointer() {
        guard sessionActive, let window = revealed, NSEvent.pressedMouseButtons == 0 else {
            outsideSince = nil
            return
        }
        let point = axPoint(NSEvent.mouseLocation)
        if window.target.contains(point), window.owner.isActive { outsideSince = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let since = outsideSince else { outsideSince = now; return }
        guard now - since >= 0.35 else { return }
        guard let actual = EdgeWindow.frame(of: window.element), !window.isMinimized else {
            forget(window)
            return
        }
        if actual.contains(point) && (window.owner.isActive || EdgeWindow.at(point).map({ CFEqual($0, window.element) }) == true) {
            window.target = actual
            outsideSince = nil
            return
        }
        park(window)
    }

    private func stopWatching() {
        watch?.invalidate()
        watch = nil
        revealed = nil
        outsideSince = nil
    }

    private func forget(_ window: EdgeWindow) {
        window.stopWatchingGeometry()
        window.stopMoving()
        if revealed === window { stopWatching() }
        registered.removeAll { $0 === window }
    }

    private func restore(_ window: EdgeWindow) {
        window.stopWatchingGeometry()
        window.stopMoving()
        if revealed === window { stopWatching() }
        // A disconnected display's old coordinates may no longer be on any screen.
        if let screen = NSScreen.screens.first(where: { $0.frame == window.screen }) ?? NSScreen.screens.first {
            alignTarget(window, size: window.target.size, on: screen)
        }
        // Retain the recovery action if the owner is only temporarily unresponsive.
        if window.move(to: window.target.origin) || window.isClosed {
            forget(window)
        }
    }

    private func releaseAll() {
        cancelDrag()
        stopWatching()
        for window in registered { restore(window) }
    }
}
