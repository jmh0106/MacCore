import Foundation
import Combine

enum TimerMode: String, CaseIterable, Identifiable {
    case timer = "타이머", stopwatch = "스톱워치", pomodoro = "포모도로"
    var id: String { rawValue }
}

@MainActor
final class TimerStore: ObservableObject {
    enum PhaseChange: Equatable { case focus, rest, finished }

    @Published var timerMode: TimerMode = .timer
    @Published private(set) var regular = Countdown()
    @Published private(set) var pomodoro = Countdown()
    @Published private(set) var pomodoroActive = false
    @Published private(set) var pomodoroOnBreak = false
    @Published private(set) var pomodoroCycles = 0
    @Published private(set) var pomodoroFocusMinutes: Int
    @Published var pomodoroBreakMinutes: Int {
        didSet { preferences?.set(pomodoroBreakMinutes, forKey: "pomodoroBreakMinutes") }
    }
    @Published var pomodoroSessionCount: Int {
        didSet { preferences?.set(pomodoroSessionCount, forKey: "pomodoroSessionCount") }
    }
    @Published private(set) var stopwatchRunning = false
    @Published private var now: TimeInterval
    private var stopwatchStart: TimeInterval = 0
    private var stopwatchAccumulated: TimeInterval = 0
    private var wakeup: Timer?
    private var selectionSave: Timer?
    private var monitoring = false
    private let preferences: UserDefaults?
    private let clock: () -> TimeInterval
    private let wallClock: () -> Date

    var onChange: (TimerMode?, Bool, PhaseChange?) -> Void = { _, _, _ in }

    var timerSeconds: Int { Int(regular.duration) }
    var countdown: Countdown { timerMode == .pomodoro ? pomodoro : regular }
    var remaining: TimeInterval { countdown.remaining(at: now) }
    var stopwatchElapsed: TimeInterval {
        stopwatchAccumulated + (stopwatchRunning ? max(0, now - stopwatchStart) : 0)
    }
    var compactMode: TimerMode? {
        switch (regular.deadline, pomodoro.deadline) {
        case let (a?, b?): a <= b ? .timer : .pomodoro
        case (_?, nil): .timer
        case (nil, _?): .pomodoro
        default: nil
        }
    }
    var compactRemaining: TimeInterval {
        (compactMode == .pomodoro ? pomodoro : regular).remaining(at: now)
    }

    init(preferences: UserDefaults? = .standard, clock: @escaping () -> TimeInterval = { ContinuousTime.now },
         wallClock: @escaping () -> Date = { Date() }) {
        self.preferences = preferences
        self.clock = clock
        self.wallClock = wallClock
        now = clock()
        pomodoroFocusMinutes = min(180, max(1, preferences?.object(forKey: "pomodoroFocusMinutes") as? Int ?? 25))
        pomodoroBreakMinutes = min(30, max(1, preferences?.object(forKey: "pomodoroBreakMinutes") as? Int ?? 5))
        pomodoroSessionCount = min(12, max(1, preferences?.object(forKey: "pomodoroSessionCount") as? Int ?? 4))
        resetPomodoro()
        if let preferences { restore(from: preferences) }
    }

    func start() {
        monitoring = true
        tick()
    }

    func stop() {
        monitoring = false
        flushSelection()
        wakeup?.invalidate()
        wakeup = nil
        let time = clock()
        saveRegular(at: time)
        savePomodoro(at: time)
    }

    func selectTimerSeconds(_ seconds: Int) {
        guard !regular.isRunning else { return }
        let value = TimeInterval(min(180 * 60, max(60, seconds)))
        guard regular.duration != value || regular.paused != value else { return }
        regular.restore(duration: value, remaining: value, running: false, at: now)
        scheduleSelectionSave()
    }

    func selectPomodoroFocusMinutes(_ minutes: Int) {
        guard !pomodoroActive else { return }
        let value = min(180, max(1, minutes))
        guard value != pomodoroFocusMinutes else { return }
        pomodoroFocusMinutes = value
        resetPomodoro()
        scheduleSelectionSave()
    }

    // A single scroll gesture can cross dozens of marks. Persist its final selection.
    private func scheduleSelectionSave() {
        guard preferences != nil else { return }
        if let selectionSave {
            selectionSave.fireDate = Date(timeIntervalSinceNow: 0.2)
            return
        }
        let timer = Timer(timeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushSelection() }
        }
        selectionSave = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func flushSelection() {
        guard let timer = selectionSave else { return }
        timer.invalidate()
        selectionSave = nil
        preferences?.set(pomodoroFocusMinutes, forKey: "pomodoroFocusMinutes")
        saveRegular(at: clock())
    }

    func toggleCurrent() {
        flushSelection()
        let time = clock()
        switch timerMode {
        case .timer:
            if regular.isRunning {
                guard regular.remaining(at: time) > 0 else { tick(); return }
                regular.pause(at: time)
            } else if regular.paused > 0 {
                regular.resume(at: time)
            } else {
                regular.start(seconds: regular.duration, at: time)
            }
        case .pomodoro:
            if pomodoro.isRunning {
                guard pomodoro.remaining(at: time) > 0 else { tick(); return }
                pomodoro.pause(at: time)
            } else if pomodoroActive {
                pomodoro.resume(at: time)
            } else {
                pomodoroCycles = 0
                pomodoroOnBreak = false
                pomodoroActive = true
                pomodoro.start(seconds: PomodoroCycle.focusDuration(minutes: pomodoroFocusMinutes), at: time)
            }
        case .stopwatch:
            if stopwatchRunning { stopwatchAccumulated += time - stopwatchStart }
            else { stopwatchStart = time }
            stopwatchRunning.toggle()
        }
        update(at: time, changed: timerMode)
    }

    func resetCurrent() {
        switch timerMode {
        case .timer: regular.reset()
        case .pomodoro: resetPomodoro()
        case .stopwatch:
            stopwatchRunning = false
            stopwatchAccumulated = 0
        }
        update(at: clock(), changed: timerMode)
    }

    private func resetPomodoro() {
        if pomodoroActive { pomodoroActive = false }
        if pomodoroOnBreak { pomodoroOnBreak = false }
        if pomodoroCycles != 0 { pomodoroCycles = 0 }
        let duration = PomodoroCycle.focusDuration(minutes: pomodoroFocusMinutes)
        pomodoro.restore(duration: duration, remaining: duration, running: false, at: now)
    }

    func tick() { update(at: clock(), changed: nil) }

    private func update(at time: TimeInterval, changed: TimerMode?) {
        now = time
        let finished = regular.isRunning && regular.remaining(at: time) == 0
        if finished { _ = regular.finishIfNeeded(at: time) }
        let phase = advancePomodoro(at: time)
        if changed == .timer || finished { saveRegular(at: time) }
        if changed == .pomodoro || phase != nil { savePomodoro(at: time) }
        onChange(compactMode, finished, phase)
        scheduleNextTick()
    }

    private func advancePomodoro(at time: TimeInterval) -> PhaseChange? {
        var phase: PhaseChange?
        // Anchor to the old deadline, including any phases elapsed during sleep or relaunch.
        while let end = pomodoro.deadline, end <= time {
            let next = PomodoroCycle.next(isOnBreak: pomodoroOnBreak, completedSessions: pomodoroCycles,
                                          sessionCount: pomodoroSessionCount)
            pomodoroCycles = next.completedSessions
            if next.finished {
                _ = pomodoro.finishIfNeeded(at: time)
                pomodoroActive = false
                pomodoroOnBreak = false
                return .finished
            }
            pomodoroOnBreak = next.isOnBreak
            let minutes = pomodoroOnBreak ? pomodoroBreakMinutes : pomodoroFocusMinutes
            pomodoro.start(seconds: TimeInterval(minutes * 60), at: end)
            phase = pomodoroOnBreak ? .rest : .focus
        }
        return phase
    }

    // Different start times can have different second boundaries. Only wake for an actual change.
    private func scheduleNextTick() {
        wakeup?.invalidate()
        wakeup = nil
        guard monitoring else { return }
        var delay: TimeInterval?
        for end in [regular.deadline, pomodoro.deadline].compactMap({ $0 }) {
            let left = end - now
            let untilChange = left - ceil(left) + 1
            delay = min(delay ?? 1, untilChange)
        }
        if stopwatchRunning {
            delay = min(delay ?? 1, floor(stopwatchElapsed) + 1 - stopwatchElapsed)
        }
        guard let delay else { return }
        let timer = Timer(timeInterval: max(0.005, now + delay - clock()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        wakeup = timer
    }

    private struct SavedPomodoro: Codable {
        let duration: TimeInterval
        let remaining: TimeInterval
        let deadline: Date?
        let onBreak: Bool
        let completed: Int
    }

    private func saveRegular(at time: TimeInterval) {
        guard let preferences else { return }
        preferences.set(regular.duration, forKey: "timerDuration")
        preferences.set(regular.remaining(at: time), forKey: "timerRemaining")
        preferences.set(regular.deadline.map { wallClock().addingTimeInterval($0 - time) }, forKey: "timerDeadline")
    }

    private func savePomodoro(at time: TimeInterval) {
        guard let preferences else { return }
        guard pomodoroActive else {
            preferences.removeObject(forKey: "pomodoroProgress")
            return
        }
        let saved = SavedPomodoro(duration: pomodoro.duration, remaining: pomodoro.remaining(at: time),
                                  deadline: pomodoro.deadline.map { wallClock().addingTimeInterval($0 - time) },
                                  onBreak: pomodoroOnBreak, completed: pomodoroCycles)
        if let data = try? JSONEncoder().encode(saved) { preferences.set(data, forKey: "pomodoroProgress") }
    }

    private func restore(from preferences: UserDefaults) {
        let date = wallClock()
        // The old format had no mode flag. Keep its countdown as the regular timer.
        let duration = preferences.double(forKey: "timerDuration")
        if duration.isFinite, duration > 0, duration <= 86400 {
            if let deadline = preferences.object(forKey: "timerDeadline") as? Date {
                let left = min(duration, deadline.timeIntervalSince(date))
                regular.start(seconds: duration, at: now + left - duration)
            } else {
                regular.restore(duration: duration, remaining: preferences.double(forKey: "timerRemaining"), running: false, at: now)
            }
        }
        guard let data = preferences.data(forKey: "pomodoroProgress"),
              let saved = try? JSONDecoder().decode(SavedPomodoro.self, from: data),
              (60...10800).contains(saved.duration), (0...12).contains(saved.completed),
              saved.remaining >= 0, saved.remaining <= saved.duration else { return }
        if let deadline = saved.deadline {
            let left = min(saved.duration, deadline.timeIntervalSince(date))
            pomodoro.start(seconds: saved.duration, at: now + left - saved.duration)
        } else {
            guard saved.remaining > 0 else { return }
            pomodoro.restore(duration: saved.duration, remaining: saved.remaining, running: false, at: now)
        }
        pomodoroActive = true
        pomodoroOnBreak = saved.onBreak
        pomodoroCycles = saved.completed
        timerMode = .pomodoro
    }
}
