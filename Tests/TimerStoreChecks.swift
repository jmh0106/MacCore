import Foundation

@main enum TimerStoreChecks {
    @MainActor static func main() {
        let suite = "MacCore.TimerChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var seconds = 0.0
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        @MainActor func restore() -> TimerStore {
            let store = TimerStore(preferences: defaults, clock: { seconds },
                                   wallClock: { base.addingTimeInterval(seconds) })
            store.tick()
            return store
        }

        defaults.set(600, forKey: "timerDuration")
        defaults.set(base.addingTimeInterval(600), forKey: "timerDeadline")
        let first = restore()
        assert(first.regular.isRunning && first.compactRemaining == 600 && !first.pomodoroActive)
        first.timerMode = .pomodoro
        first.selectPomodoroFocusMinutes(1)
        first.pomodoroSessionCount = 3
        first.pomodoroBreakMinutes = 1
        first.toggleCurrent()
        assert(first.compactMode == .pomodoro && first.regular.deadline == 600)
        seconds = 70
        first.tick()
        assert(first.pomodoroOnBreak && first.pomodoroCycles == 1 && first.remaining == 50)
        first.toggleCurrent()
        first.stop()

        seconds = 90
        let paused = restore()
        assert(paused.timerMode == .pomodoro && paused.pomodoroActive && !paused.pomodoro.isRunning)
        assert(paused.pomodoroOnBreak && paused.pomodoroCycles == 1 && paused.remaining == 50)
        assert(paused.compactMode == .timer && paused.compactRemaining == 510)
        paused.toggleCurrent()
        paused.timerMode = .timer
        paused.toggleCurrent()
        assert(paused.remaining == 510 && paused.compactMode == .pomodoro)
        paused.stop()

        // 140 begins focus 2, 200 begins break 2, 260 begins focus 3.
        seconds = 270
        let caughtUp = restore()
        assert(caughtUp.pomodoro.isRunning && !caughtUp.pomodoroOnBreak && caughtUp.pomodoroCycles == 2)
        assert(caughtUp.remaining == 50 && caughtUp.regular.paused == 510 && !caughtUp.regular.isRunning)
        var completions = 0
        caughtUp.onChange = { _, _, phase in if phase == .finished { completions += 1 } }
        seconds = 321
        caughtUp.tick()
        caughtUp.tick()
        assert(completions == 1 && !caughtUp.pomodoroActive && caughtUp.pomodoroCycles == 3)
        assert(defaults.data(forKey: "pomodoroProgress") == nil)
        caughtUp.toggleCurrent()
        assert(caughtUp.pomodoroCycles == 0 && caughtUp.remaining == 60)
        caughtUp.timerMode = .timer
        caughtUp.resetCurrent()
        assert(caughtUp.pomodoro.isRunning && caughtUp.remaining == 600)
        caughtUp.selectTimerSeconds(60)
        caughtUp.toggleCurrent()
        assert(caughtUp.compactMode == .timer)
        var simultaneous = false
        caughtUp.onChange = { _, finished, phase in simultaneous = finished && phase == .rest }
        seconds += 60
        caughtUp.tick()
        assert(simultaneous && caughtUp.compactMode == .pomodoro && caughtUp.regular.paused == 0)
        caughtUp.toggleCurrent()
        caughtUp.timerMode = .pomodoro
        caughtUp.resetCurrent()
        assert(caughtUp.regular.isRunning && !caughtUp.pomodoroActive && caughtUp.compactMode == .timer)
        print("PASS: independent countdowns, paused break, elapsed phases, reset and simultaneous completion")
    }
}
