import AppKit
import SwiftUI
import MediaRemoteAdapter

// Synthetic data only. No global keyboard hooks, user clipboard, audio playback or device changes.
@main enum StressChecks {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let suite = "MacCore.Stress.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            try? FileManager.default.removeItem(at: temp)
            prefs.removePersistentDomain(forName: suite)
        }
        func measure(_ label: String, _ count: Int, _ work: (Int) -> Void) {
            let start = clock()
            for i in 0..<count { autoreleasepool { work(i) } }
            let cpu = Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC)
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print(label, count, "CPU ms", Int(cpu), "peak RSS MiB", usage.ru_maxrss / 1048576)
        }
        let timer = TimerStore(preferences: prefs)
        measure("timer+focus selection", 5000) { i in
            timer.selectTimerSeconds((i % 180 + 1) * 60)
            timer.selectPomodoroFocusMinutes(180 - i % 180)
        }
        timer.stop()
        let restored = TimerStore(preferences: prefs)
        precondition(restored.timerSeconds == timer.timerSeconds && restored.pomodoroFocusMinutes == timer.pomodoroFocusMinutes)
        let monitor = SystemMonitor()
        measure("system snapshots", 200) { i in
            let snapshot = monitor.sample(detailed: i.isMultiple(of: 2))
            precondition(snapshot.cpuHistory.count <= 45)
        }
        if #available(macOS 14.2, *) {
            measure("mixer enumeration", 60) { _ in
                let apps = MixerApp.readApps()
                precondition(Set(apps.map(\.id)).count == apps.count)
            }
        }
        let model = AppModel(startMonitoring: false, clipboardPreferences: prefs)
        model.expanded = true
        model.tab = .timer
        let host = NSHostingView(rootView: OverlayView(model: model).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        let panel = NSPanel(contentRect: CGRect(x: -20000, y: -20000, width: 360, height: 480),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.contentView = host
        func layout() {
            host.layoutSubtreeIfNeeded()
            _ = host.fittingSize
        }
        layout()
        measure("timer/pomodoro layout", 80) { i in
            model.timers.timerMode = i.isMultiple(of: 2) ? .pomodoro : .timer
            model.timers.selectTimerSeconds(10800)
            model.timers.selectPomodoroFocusMinutes(180)
            model.timers.toggleCurrent()
            layout()
            model.timers.resetCurrent()
            layout()
        }
        measure("panel changes", 160) { i in
            model.tab = [.files, .clipboard, .music, .timer][i % 4]
            layout()
        }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2048, pixelsHigh: 1280,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(bitmap.bitmapData!, 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
        let png = bitmap.representation(using: .png, properties: [:])!
        var history = ClipboardHistory(directory: temp)
        measure("clipboard text", 300) { i in history.record(.text("item-\(i)")) }
        measure("repeated screenshot", 30) { _ in history.record(.image(png)) }
        precondition(history.items.count == 100 && history.items.filter { $0.imageURL != nil }.count == 1)
        precondition(ClipboardHistory(directory: temp).items.count == history.items.count)
        measure("repeated artwork", 40) { _ in
            let track = TrackInfo.Payload(title: "Fixture", isPlaying: true, artwork: NSImage(data: png))
            model.music = MusicState(payload: track, previous: model.music)
        }
        print("Stress checks passed")
    }
}
