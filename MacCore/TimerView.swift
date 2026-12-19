import SwiftUI
import AppKit

private struct MinuteSnapBehavior: ScrollTargetBehavior {
    let spacing: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard spacing > 0 else { return }
        let maxOffset = max(0, context.contentSize.width - context.containerSize.width)
        target.rect.origin.x = min(maxOffset, max(0, (target.rect.origin.x / spacing).rounded() * spacing))
    }
}

struct TimerView: View {
    @ObservedObject var model: TimerStore

    var body: some View {
        // Recreate scroll and drag state when switching between independent clocks.
        TimerControls(model: model, mode: model.timerMode).id(model.timerMode)
    }
}

private struct TimerControls: View {
    @ObservedObject var model: TimerStore
    let mode: TimerMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rulerMinute: Int?
    @State private var rulerDragStartMinute: Int?
    @State private var rulerHovered = false
    @State private var wheelMonitor: Any?
    @State private var wheelRemainder: CGFloat = 0
    private let tickSpacing: CGFloat = 12
    init(model: TimerStore, mode: TimerMode) {
        self.model = model
        self.mode = mode
        _rulerMinute = State(initialValue: mode == .pomodoro ? model.pomodoroFocusMinutes : max(1, model.timerSeconds / 60))
    }

    private var inProgress: Bool { model.regular.isRunning || model.regular.paused < model.regular.duration }
    private var selectedMinutes: Int { model.timerMode == .pomodoro ? model.pomodoroFocusMinutes : max(1, model.timerSeconds / 60) }
    private var timeIsRunning: Bool { model.timerMode == .stopwatch ? model.stopwatchRunning : model.countdown.isRunning }
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(TimerMode.allCases) { mode in
                    Button { model.timerMode = mode } label: {
                        Text(mode.rawValue).font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .foregroundStyle(model.timerMode == mode ? .white : .secondary)
                            .background(model.timerMode == mode ? .white.opacity(0.12) : .clear, in: Capsule())
                    }
                }
            }
            VStack(spacing: 6) {
                Text(displayTime)
                    .font(.system(size: 48, weight: .light, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.orange)
                    .contentTransition(.numericText(countsDown: model.timerMode != .stopwatch))
                    .animation(reduceMotion || !timeIsRunning ? nil : .smooth(duration: 0.32), value: displayTime)
                Text(statusText).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }.frame(height: 76)

            if model.timerMode == .timer || model.timerMode == .pomodoro {
                ruler
                if model.timerMode == .pomodoro { pomodoroSettings }
            } else {
                Text("시작한 뒤에도 계속 측정합니다")
                    .font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 76)
            }

            HStack(spacing: 12) {
                Button(action: model.resetCurrent) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 14, weight: .semibold))
                        .frame(width: 44, height: 44).background(.white.opacity(0.09), in: Circle()).contentShape(Rectangle())
                }.accessibilityLabel("초기화")
                Button(action: model.toggleCurrent) {
                    Label(primaryTitle, systemImage: primarySymbol)
                        .font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 44)
                        .foregroundStyle(.black).background(.orange, in: Capsule()).contentShape(Rectangle())
                }
            }
        }.buttonStyle(PanelButtonStyle()).padding(.vertical, 4)
            .onAppear { if mode != .stopwatch { installWheelMonitor() } }
            .onDisappear(perform: removeWheelMonitor)
    }

    private var ruler: some View {
        GeometryReader { geometry in
            let phaseIsActive = mode == .pomodoro ? model.pomodoroActive : inProgress
            if phaseIsActive {
                let duration = max(60, model.countdown.duration)
                let durationMinutes = max(1, Int(ceil(duration / 60)))
                let inset: CGFloat = 16
                let travel = max(0, geometry.size.width - inset * 2)
                let spacing = travel / CGFloat(durationMinutes)
                let labelStride = max(5, Int(ceil(32 / max(spacing, 1) / 5)) * 5)
                ZStack(alignment: .topLeading) {
                    // Batch the fixed marks in one drawing pass. Only the pointer needs a clock.
                    Canvas { context, _ in
                        let width = min(3, max(1, spacing * 0.4))
                        for minute in 0...durationMinutes {
                            let x = inset + spacing * CGFloat(minute)
                            let major = minute.isMultiple(of: 5)
                            let rect = CGRect(x: x - width / 2, y: major ? 5 : 10.5, width: width, height: major ? 30 : 19)
                            context.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                                         with: .color(.orange.opacity(major ? 1 : 0.58)))
                            let end = minute == durationMinutes
                            if end || (minute.isMultiple(of: labelStride) && (minute == 0 || travel + inset - x >= 26)) {
                                let label = Text(String(minute)).font(.system(size: 9, weight: .medium, design: .rounded))
                                    .foregroundColor(.orange.opacity(0.8))
                                context.draw(label, at: CGPoint(x: x, y: 47))
                            }
                        }
                    }.frame(height: 58).accessibilityHidden(true)
                    // At long durations even one pixel of movement takes several seconds.
                    let interval = min(1, max(1.0 / 30, duration / max(1, Double(travel) * 4)))
                    TimelineView(.animation(minimumInterval: interval, paused: !model.countdown.isRunning)) { _ in
                        let remaining = min(duration, model.countdown.remaining(at: ContinuousTime.now))
                        Image(systemName: "triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                            .position(x: inset + travel * remaining / duration, y: 66)
                    }
                }
            } else {
                VStack(spacing: 2) {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(1...180, id: \.self) { minute in
                            minuteTick(minute).id(minute)
                        }
                    }
                    .overlay(alignment: .leading) {
                        // Keep the zero mark visible without making it a selectable scroll target.
                        minuteTick(0).offset(x: -tickSpacing).allowsHitTesting(false)
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, max(0, (geometry.size.width - tickSpacing) / 2))
                }
                .scrollPosition(id: $rulerMinute, anchor: .center)
                .scrollTargetBehavior(MinuteSnapBehavior(spacing: tickSpacing))
                .scrollIndicators(.hidden)
                .gesture(DragGesture(minimumDistance: 5).onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    let start = rulerDragStartMinute ?? rulerMinute ?? selectedMinutes
                    rulerDragStartMinute = start
                    let minute = min(180, max(1, start + Int((value.translation.width / tickSpacing).rounded())))
                    guard rulerMinute != minute else { return }
                    rulerMinute = minute
                }.onEnded { _ in
                    rulerDragStartMinute = nil
                })
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                             .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
                .contentShape(Rectangle())
                .onHover { rulerHovered = $0 }
                .onAppear { rulerMinute = selectedMinutes }
                .onChange(of: rulerMinute) { _, minute in
                    guard let minute, mode == model.timerMode else { return }
                    guard minute > 0 else { rulerMinute = 1; return }
                    if mode == .pomodoro {
                        model.selectPomodoroFocusMinutes(minute)
                    } else {
                        guard !model.countdown.isRunning, minute * 60 != model.timerSeconds else { return }
                        model.selectTimerSeconds(minute * 60)
                    }
                }
                .frame(height: 58)
                Image(systemName: "triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                }
            }
        }.frame(height: 70)
    }

    private func minuteTick(_ minute: Int) -> some View {
        // Keep one fixed-width scroll target per minute without laying out 144 blank labels.
        ZStack {
            if minute.isMultiple(of: 5) {
                VStack(spacing: 7) {
                    Capsule().fill(.orange).frame(width: 3, height: 30)
                    Text("\(minute)")
                        .font(.system(size: 9, weight: .medium, design: .rounded)).foregroundStyle(.orange.opacity(0.8))
                        .frame(width: 28).fixedSize(horizontal: true, vertical: false)
                }
            } else {
                Capsule().fill(.orange.opacity(0.58)).frame(width: 3, height: 19).offset(y: -9)
            }
        }.frame(width: tickSpacing, height: 58)
    }

    private var pomodoroSettings: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(1...30, id: \.self) { minutes in
                    Button("\(minutes)분") { model.pomodoroBreakMinutes = minutes }
                }
            } label: {
                pomodoroSetting(title: "휴식 시간", value: "\(model.pomodoroBreakMinutes)분")
            }.accessibilityLabel("휴식 시간, \(model.pomodoroBreakMinutes)분")

            Menu {
                ForEach(1...12, id: \.self) { count in
                    Button("\(count)회") { model.pomodoroSessionCount = count }
                }
            } label: {
                pomodoroSetting(title: "총 세션 수", value: "\(model.pomodoroSessionCount)회")
            }.accessibilityLabel("총 세션 수, \(model.pomodoroSessionCount)회")
        }
    }

    private func pomodoroSetting(title: String, value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }

    private func installWheelMonitor() {
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak model] event in
            guard let model, rulerHovered, mode == model.timerMode,
                  (mode == .pomodoro ? !model.pomodoroActive : !inProgress),
                  !event.hasPreciseScrollingDeltas else { return event }
            let delta = event.scrollingDeltaY == 0 ? -event.scrollingDeltaX : event.scrollingDeltaY
            wheelRemainder += delta
            let steps = Int(wheelRemainder)
            guard steps != 0 else { return nil }
            wheelRemainder -= CGFloat(steps)
            let minute = min(180, max(1, (rulerMinute ?? selectedMinutes) + steps))
            rulerMinute = minute
            return nil
        }
    }

    private func removeWheelMonitor() {
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
        wheelRemainder = 0
    }

    private var displayTime: String {
        switch model.timerMode {
        case .timer: inProgress ? Countdown.display(model.remaining) : Countdown.display(Double((rulerMinute ?? selectedMinutes) * 60))
        case .stopwatch: Countdown.display(model.stopwatchElapsed)
        case .pomodoro: model.pomodoroActive ? Countdown.display(model.remaining) :
            (model.pomodoroCycles >= model.pomodoroSessionCount ? "00:00" : Countdown.display(Double(model.pomodoroOnBreak ? model.pomodoroBreakMinutes * 60 : model.pomodoroFocusMinutes * 60)))
        }
    }
    private var statusText: String {
        if model.timerMode == .stopwatch { return model.stopwatchRunning ? "측정 중" : "스톱워치" }
        if model.timerMode == .pomodoro {
            if !model.pomodoroActive && model.pomodoroCycles >= model.pomodoroSessionCount { return "포모도로 완료" }
            if model.pomodoroActive {
                let session = min(model.pomodoroSessionCount, model.pomodoroCycles + (model.pomodoroOnBreak ? 0 : 1))
                return "\(model.pomodoroOnBreak ? "휴식" : "집중") · \(session)/\(model.pomodoroSessionCount)회"
            }
            return "공부 시간 설정 · 총 \(model.pomodoroSessionCount)회"
        }
        return model.countdown.isRunning ? "남은 시간" : (model.remaining == 0 ? "타이머 완료" : (inProgress ? "일시 정지됨" : "드래그해서 시간 설정"))
    }
    private var primaryTitle: String {
        if model.timerMode == .stopwatch { return model.stopwatchRunning ? "일시 정지" : "시작" }
        if model.timerMode == .pomodoro {
            if model.pomodoroActive && model.countdown.isRunning { return "일시 정지" }
            if model.pomodoroActive && model.remaining > 0 { return "계속" }
            return "시작"
        }
        return model.countdown.isRunning ? "일시 정지" : (inProgress && model.remaining > 0 ? "계속" : "시작")
    }
    private var primarySymbol: String { primaryTitle == "일시 정지" ? "pause.fill" : "play.fill" }
}

struct CompactTimerView: View {
    @ObservedObject var model: TimerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = Countdown.display(model.compactRemaining)
        let symbol = model.compactMode == .pomodoro ? (model.pomodoroOnBreak ? "cup.and.saucer" : "brain.head.profile") : "timer"
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Spacer(minLength: 0)
            Text(text).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
                .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: text)
        }
        .foregroundStyle(.orange)
    }
}
