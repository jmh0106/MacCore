import Foundation
import CoreGraphics
import Darwin

struct NotificationDelivery {
    // Retain only opaque, process-local identities, never titles or bodies.
    private var recent = Set<Int>()
    private var order: [Int] = []

    static func isHistoryMarker(_ value: String) -> Bool {
        switch value {
        case "AXShowHistoryButton", "AXNotificationListItems", "notificationHistoryHeader",
             "notificationGroupHeader", "historyHeader", "moreNotifications": true
        default: false
        }
    }

    mutating func shouldRead(_ identity: Int, baseline: Bool, region: Int, historyRegions: Set<Int>) -> Bool {
        guard !recent.contains(identity) else { return false }
        if baseline || historyRegions.contains(0) || historyRegions.contains(region) {
            remember(identity)
            return false
        }
        return true
    }

    mutating func remember(_ identity: Int) {
        guard recent.insert(identity).inserted else { return }
        order.append(identity)
        if order.count > 512 { recent.remove(order.removeFirst()) }
    }
}

enum AICompletionClassifier {
    static func normalizedProvider(_ value: String) -> String? {
        let value = value.lowercased()
        if value.contains("antigravity") { return "Antigravity" }
        if value.contains("claude code") || value.contains("claude-code") { return "Claude Code" }
        if value.contains("codex") { return "Codex" }
        return nil
    }

    static func provider(appName: String, bundleID: String?, title: String, detail: String) -> String? {
        let source = "\(appName) \(bundleID ?? "") \(title) \(detail)".lowercased()
        guard let provider = normalizedProvider(source) else { return nil }

        let message = "\(title) \(detail)".lowercased()
        let completionPhrases = ["task completed", "task complete", "turn completed", "turn complete",
                                 "agent completed", "work completed", "finished the task",
                                 "작업 완료", "작업을 완료", "작업이 끝났", "완료했습니다", "완료했어요"]
        return completionPhrases.contains(where: message.contains) ? provider : nil
    }
}

enum ContinuousTime {
    private static let scale: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()
    static var now: TimeInterval { Double(mach_continuous_time()) * scale }
}

struct Countdown {
    private(set) var duration: TimeInterval = 25 * 60
    private(set) var paused: TimeInterval = 25 * 60
    private(set) var deadline: TimeInterval?
    var isRunning: Bool { deadline != nil }

    func remaining(at now: TimeInterval) -> TimeInterval {
        max(0, deadline.map { $0 - now } ?? paused)
    }

    mutating func start(seconds: TimeInterval, at now: TimeInterval) {
        guard seconds.isFinite, seconds > 0 else { return }
        duration = seconds
        paused = seconds
        deadline = now + seconds
    }

    mutating func pause(at now: TimeInterval) {
        paused = remaining(at: now)
        deadline = nil
    }

    mutating func resume(at now: TimeInterval) {
        guard !isRunning, paused > 0 else { return }
        deadline = now + paused
    }

    mutating func reset() { deadline = nil; paused = duration }

    mutating func restore(duration: TimeInterval, remaining: TimeInterval, running: Bool, at now: TimeInterval) {
        guard duration.isFinite, duration > 0, duration <= 24 * 3600, remaining.isFinite else { return }
        self.duration = duration
        paused = min(duration, max(0, remaining))
        deadline = running && paused > 0 ? now + paused : nil
    }

    mutating func finishIfNeeded(at now: TimeInterval) -> Bool {
        guard isRunning, remaining(at: now) <= 0 else { return false }
        deadline = nil
        paused = 0
        return true
    }

    static func display(_ seconds: TimeInterval) -> String {
        let bounded = seconds.isFinite ? min(Double(Int32.max), max(0, seconds)) : 0
        let value = Int(ceil(bounded))
        if value >= 3600 {
            return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
        }
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

enum PomodoroCycle {
    static func focusDuration(minutes: Int) -> TimeInterval {
        TimeInterval(min(180, max(1, minutes)) * 60)
    }

    static func next(isOnBreak: Bool, completedSessions: Int, sessionCount: Int) -> (isOnBreak: Bool, completedSessions: Int, finished: Bool) {
        let completed = completedSessions + (isOnBreak ? 0 : 1)
        return (!isOnBreak, completed, completed >= max(1, sessionCount))
    }
}

enum ClipboardPolicy {
    static func mayRecord(source: String?, excludedApps: String, types: [String]) -> Bool {
        let excluded = Set(excludedApps.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        let sensitive: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
        return !excluded.contains(source ?? "") && sensitive.isDisjoint(with: types)
    }
}

enum NowPlayingTiming {
    static func position(elapsed: Double?, timestamp: Double?, rate: Double?, playing: Bool,
                         duration: Double, at now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        let snapshot = elapsed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        let speed = rate.flatMap { $0.isFinite ? min(16, max(0, $0)) : nil } ?? 1
        let delta = timestamp.flatMap { $0.isFinite && now.isFinite ? max(0, now - $0) : nil } ?? 0
        let estimate = snapshot + (playing ? delta * speed : 0)
        let position = estimate.isFinite ? estimate : snapshot
        return duration.isFinite && duration > 0 ? min(duration, position) : position
    }
}

enum SidebarMode: String {
    case off, left, right, both

    func allows(_ edge: SidebarEdge) -> Bool {
        self == .both || (edge == .left ? self == .left : self == .right)
    }

    func edge(at point: CGPoint, on screen: CGRect) -> SidebarEdge? {
        let side: SidebarEdge = point.x < screen.midX ? .left : .right
        return allows(side) ? side : nil
    }
}

enum SidebarEdge {
    case left, right

    var opposite: SidebarEdge { self == .left ? .right : .left }

    enum Depth {
        case shadow, pixel, point
    }

    struct Parking {
        let side: SidebarEdge
        let origin: CGPoint
        let slideEnd: CGPoint
    }

    // A left parking coordinate depends on window width. A right one stays fixed
    // even when an app adjusts its width after the user releases the title bar.
    func parking(for target: CGRect, in screen: CGRect, scale: CGFloat, others: [CGRect],
                 preferred: SidebarEdge?, depth: Depth) -> Parking? {
        // Keep the whole animation within the range accepted by ordinary windows.
        // Only the last write may request extra clearance for the shadow.
        guard let local = parkedFrame(for: target, in: screen, scale: scale, others: others,
                                      depth: self == .left ? .point : .pixel) else { return nil }
        let side = preferred ?? .right
        if side != self, let alternate = side.parkedFrame(for: target, in: screen, scale: scale, others: others, depth: depth) {
            // Don't cross the window owner's position constraint during interpolation.
            // The final frame is written directly to the offscreen destination.
            let inset = min(32, target.width / 4)
            let x = self == .left ? screen.minX - target.width + inset : screen.maxX - inset
            return Parking(side: side, origin: alternate.origin, slideEnd: CGPoint(x: x, y: local.minY))
        }
        let destination = parkedFrame(for: target, in: screen, scale: scale, others: others, depth: depth)
        return Parking(side: self, origin: destination?.origin ?? local.origin, slideEnd: local.origin)
    }

    static let shadowClearance: CGFloat = 96

    static func registrationDistance(scale: CGFloat) -> CGFloat {
        128 / max(1, scale)
    }

    func screen(at point: CGPoint, in screens: [CGRect], tolerance: CGFloat = 1) -> CGRect? {
        for frame in screens {
            let boundary = self == .left ? frame.minX : frame.maxX
            guard abs(point.x - boundary) <= tolerance,
                  point.x >= frame.minX, point.x <= frame.maxX,
                  point.y >= frame.minY + 48, point.y <= frame.maxY - 48 else { continue }
            // Only a physical edge can be pushed. Ignore seams between displays.
            let beyond = CGPoint(x: boundary + (self == .left ? -1 : 1), y: point.y)
            if !screens.contains(where: { $0.contains(beyond) }) { return frame }
        }
        return nil
    }

    func matchesDrag(from start: CGPoint, to end: CGPoint, initial: CGRect, current: CGRect) -> Bool {
        let direction: CGFloat = self == .left ? -1 : 1
        let dx = end.x - start.x
        let moved = current.minX - initial.minX
        return dx * direction >= 16 && moved * direction >= 10
            && abs(moved - dx) <= 32 && abs(current.width - initial.width) <= 2
            && abs(current.height - initial.height) <= 2
    }

    // AX coordinates increase downwards. Keep the title bar accessible for oversized windows.
    func revealedFrame(size: CGSize, in visible: CGRect, atTop: Bool) -> CGRect {
        let x = self == .left ? visible.minX : visible.maxX - size.width
        let y = atTop ? visible.minY : max(visible.minY, visible.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    // Use the physical screen boundary, even when a side Dock reduces the usable width.
    func parkedFrame(for target: CGRect, in screen: CGRect, scale: CGFloat, others: [CGRect], depth: Depth) -> CGRect? {
        guard !target.isEmpty else { return nil }
        let inset = depth == .point ? 1 : 1 / max(1, scale)
        var parked = target
        parked.origin.x = self == .left ? screen.minX - target.width + inset : screen.maxX - inset
        if depth == .point { parked.origin.x.round(.down) }
        guard !others.contains(where: { $0.intersects(parked) }) else { return nil }
        if depth == .shadow {
            let offset = (Self.shadowClearance + inset) * (self == .left ? -1 : 1)
            let distant = parked.offsetBy(dx: offset, dy: 0)
            let path = parked.union(distant).insetBy(dx: -Self.shadowClearance, dy: 0)
            if !others.contains(where: { $0.intersects(path) }) { return distant }
        }
        return parked
    }

    func gap(from actual: CGRect, in screen: CGRect) -> CGFloat {
        self == .left ? screen.minX - actual.maxX : actual.minX - screen.maxX
    }

    func isParked(_ actual: CGRect, in screen: CGRect, others: [CGRect]) -> Bool {
        // A window clamped to the edge is still hidden. AX can round a pixel to a full point.
        return !actual.isEmpty && gap(from: actual, in: screen) >= -1
            && actual.maxY > screen.minY && actual.minY < screen.maxY
            && !others.contains(where: { $0.intersects(actual) })
    }
}

struct SidebarPush {
    private var contact: CGRect?
    private var side: SidebarEdge?
    private var arrivedAt: TimeInterval = 0
    private var lastPush: TimeInterval = 0
    private var distance: CGFloat = 0

    mutating func update(screen: CGRect?, edge: SidebarEdge, outward: CGFloat, vertical: CGFloat, at time: TimeInterval) -> Bool {
        // The motion that first reaches the edge does not count towards the push.
        guard let screen, contact == screen, side == edge else {
            contact = screen
            side = edge
            arrivedAt = time
            distance = 0
            return false
        }
        if time - lastPush > 0.2 { distance = 0 }
        guard outward > 0, outward >= abs(vertical) else {
            if outward < 0 || abs(vertical) > 1 { distance = 0 }
            return false
        }
        lastPush = time
        distance += outward
        guard distance >= 18, time - arrivedAt >= 0.04 else { return false }
        self = SidebarPush()
        return true
    }
}

struct FileDragActivation {
    private var idleChangeCount: Int
    private(set) var active = false

    init(changeCount: Int) { idleChangeCount = changeCount }

    mutating func update(changeCount: Int, mouseDown: Bool, hasFiles: Bool, nearIsland: Bool) -> Bool {
        guard mouseDown else {
            idleChangeCount = changeCount
            active = false
            return false
        }
        guard !active, changeCount != idleChangeCount, hasFiles, nearIsland else { return false }
        active = true
        return true
    }

    mutating func dismiss(changeCount: Int) {
        if active { idleChangeCount = changeCount }
        active = false
    }
}

enum OverlayLayout {
    static func sidebarFrame(edge: SidebarEdge, pointerY: CGFloat, visible: CGRect, size: CGSize) -> CGRect {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let width = min(size.width, bounds.width)
        let height = min(size.height, bounds.height)
        let x = edge == .left ? bounds.minX : bounds.maxX - width
        let y = min(max(bounds.minY, (pointerY - height / 2).rounded()), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func fileDragActivationFrame(screen: CGRect, compactWidth: CGFloat) -> CGRect {
        let width = min(screen.width, max(360, compactWidth + 120))
        return CGRect(x: screen.midX - width / 2, y: screen.maxY - 180, width: width, height: 180)
    }

    static func compactSize(menuBarHeight: CGFloat, music: Bool, timer: Bool, noticeWidth: CGFloat?) -> CGSize {
        guard music || timer || noticeWidth != nil else { return CGSize(width: 44, height: menuBarHeight) }
        if noticeWidth != nil && (music || timer) {
            return CGSize(width: music ? 272 : 240, height: max(30, menuBarHeight) * 2 + 1)
        }
        let width = noticeWidth ?? (timer ? 152 : 272)
        return CGSize(width: width, height: max(30, menuBarHeight))
    }

    static func surfaceFrame(canvasWidth: CGFloat, size: CGSize, topInset: CGFloat) -> CGRect {
        CGRect(x: (canvasWidth - size.width) / 2, y: topInset, width: size.width, height: size.height)
    }

    static func menuBarHeight(screen: CGRect, visible: CGRect) -> CGFloat {
        min(64, max(24, screen.maxY - visible.maxY))
    }

    static func frame(in screen: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let width = min(size.width, visible.width - 16)
        let height = min(size.height, screen.maxY - visible.minY - 8)
        let centeredX = screen.midX - width / 2
        let originX = min(max(centeredX, visible.minX + 8), visible.maxX - width - 8)
        return CGRect(x: originX, y: screen.maxY - height, width: width, height: height)
    }

    static func menuPanelFrame(anchor: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let width = min(size.width, visible.width - 16)
        let top = min(anchor.minY - 6, visible.maxY - 6)
        let height = min(size.height, max(1, top - visible.minY - 8))
        let x = min(max(anchor.midX - width / 2, visible.minX + 8), visible.maxX - width - 8)
        return CGRect(x: x, y: max(visible.minY + 8, top - height), width: width, height: height)
    }
}

struct CPUSample {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    func breakdown(since previous: CPUSample) -> (user: Double, system: Double, idle: Double)? {
        let userTicks = Double(user &- previous.user) + Double(nice &- previous.nice)
        let kernel = Double(system &- previous.system)
        let waiting = Double(idle &- previous.idle)
        let total = userTicks + kernel + waiting
        guard total > 0 else { return nil }
        return (userTicks / total, kernel / total, waiting / total)
    }

    func utilization(since previous: CPUSample) -> Double? {
        breakdown(since: previous).map { min(1, $0.user + $0.system) }
    }
}

struct NetworkSample {
    let received: UInt64
    let sent: UInt64
    let time: TimeInterval
    let interfaces: Set<String>

    func rates(since previous: NetworkSample) -> (down: Double, up: Double)? {
        let elapsed = time - previous.time
        guard elapsed > 0, interfaces == previous.interfaces,
              received >= previous.received, sent >= previous.sent else { return nil }
        return (Double(received - previous.received) / elapsed, Double(sent - previous.sent) / elapsed)
    }
}

struct ReportedDiskCapacity {
    let total: Int64
    let available: Int64
    var used: Int64 { total - available }
    var fractionUsed: Double { Double(used) / Double(total) }

    init?(total: Int64, available: Int64) {
        guard total > 0, (0...total).contains(available) else { return nil }
        self.total = total
        self.available = available
    }

    static func formatted(_ bytes: Int64?) -> String {
        bytes.map { String(format: "%.1f GB", Double($0) / 1_000_000_000) } ?? "—"
    }
}

func speedString(_ bytes: Double?) -> String {
    guard let bytes else { return "측정 중" }
    if bytes < 1024 { return String(format: "%.0f B/s", bytes) }
    if bytes < 1024 * 1024 { return String(format: "%.1f KB/s", bytes / 1024) }
    return String(format: "%.1f MB/s", bytes / 1024 / 1024)
}
