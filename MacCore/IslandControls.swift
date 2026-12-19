import SwiftUI

struct IslandSurface: Shape {
    var radius: CGFloat
    var attachment: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(radius, attachment) }
        set { radius = newValue.first; attachment = newValue.second }
    }
    func path(in rect: CGRect) -> Path {
        let attached = min(1, max(0, attachment))
        let wing = 6 * attached
        let top = min(radius, rect.height / 2) * (1 - attached)
        let corner = max(top, wing)
        let bottom = min(radius, (rect.width - wing * 2) / 2, rect.height / 2)
        let width = rect.width, height = rect.height
        var path = Path()
        path.move(to: CGPoint(x: top, y: 0))
        path.addLine(to: CGPoint(x: width - top, y: 0))
        path.addCurve(to: CGPoint(x: width - wing, y: corner),
                      control1: CGPoint(x: width - top * 0.45 - wing * 0.55, y: 0),
                      control2: CGPoint(x: width - wing, y: corner * 0.45))
        path.addLine(to: CGPoint(x: width - wing, y: height - bottom))
        path.addQuadCurve(to: CGPoint(x: width - wing - bottom, y: height), control: CGPoint(x: width - wing, y: height))
        path.addLine(to: CGPoint(x: wing + bottom, y: height))
        path.addQuadCurve(to: CGPoint(x: wing, y: height - bottom), control: CGPoint(x: wing, y: height))
        path.addLine(to: CGPoint(x: wing, y: corner))
        path.addCurve(to: CGPoint(x: top, y: 0), control1: CGPoint(x: wing, y: corner * 0.45),
                      control2: CGPoint(x: top * 0.45 + wing * 0.55, y: 0))
        path.closeSubpath()
        return path
    }
}

struct IslandMorph: AnimatableModifier {
    var width: CGFloat
    var height: CGFloat
    var radius: CGFloat
    var topInset: CGFloat
    var attachment: CGFloat

    typealias Dimensions = AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>
    var animatableData: AnimatablePair<Dimensions, CGFloat> {
        get { AnimatablePair(Dimensions(AnimatablePair(width, height), AnimatablePair(radius, topInset)), attachment) }
        set {
            width = newValue.first.first.first
            height = newValue.first.first.second
            radius = newValue.first.second.first
            topInset = newValue.first.second.second
            attachment = newValue.second
        }
    }

    func body(content: Content) -> some View {
        GeometryReader { canvas in
            let frame = OverlayLayout.surfaceFrame(canvasWidth: canvas.size.width, size: CGSize(width: width, height: height), topInset: topInset)
            let shape = IslandSurface(radius: radius, attachment: attachment)
            content
                .frame(width: width, height: height, alignment: .top)
                .background(.black, in: shape)
                .clipShape(shape)
                .position(x: frame.midX, y: frame.midY)
        }
    }
}

struct IslandNoticeView: View {
    let notice: IslandNotice
    var stacked = false
    var body: some View {
        let tint: Color = notice.kind == .power ? .orange : .white
        HStack(spacing: 9) {
            Group {
                if let image = notice.image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: notice.symbol).font(.system(size: 12, weight: .semibold)).padding(3).foregroundStyle(tint) }
            }.frame(width: 20, height: 20).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            Text(notice.title).font(.system(size: stacked ? 10 : 11, weight: .semibold)).lineLimit(1).layoutPriority(1).foregroundStyle(tint)
            Spacer(minLength: 12)
            Text(notice.detail).font(.system(size: stacked ? 9 : 10, weight: .medium))
                .foregroundStyle(notice.kind == .power ? Color.orange.opacity(0.75) : Color.white.opacity(0.55))
                .lineLimit(1).frame(maxWidth: stacked ? 96 : (notice.kind == .notification ? 260 : 110), alignment: .trailing)
        }.padding(.horizontal, 20).foregroundStyle(.white)
    }
}

struct PanelButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let size: CGFloat
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { ZStack { Color(white: 0.14); Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.white.opacity(0.65)) } }
        }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
    }
}

struct PlaybackIndicator: View {
    let playing: Bool
    let color: NSColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if playing && !reduceMotion {
            PlaybackBars(color: color)
        } else {
            Canvas { context, _ in
                for (index, height) in [4.0, 8, 14, 8, 4].enumerated() {
                    let rect = CGRect(x: Double(index * 4), y: 9 - height / 2, width: 2, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Color(nsColor: color)))
                }
            }
        }
    }
}

// Animate five fixed layers on the compositor without laying out the island each frame.
private struct PlaybackBars: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        view.wantsLayer = true
        for index in 0..<5 {
            let bar = CALayer()
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: 14)
            bar.position = CGPoint(x: 1 + 4 * index, y: 9)
            bar.cornerRadius = 1
            view.layer?.addSublayer(bar)
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let bars = view.layer?.sublayers else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, bar) in bars.prefix(5).enumerated() {
            bar.backgroundColor = color.cgColor
            guard bar.animation(forKey: "pulse") == nil else { continue }
            let animation = CABasicAnimation(keyPath: "transform.scale.y")
            animation.fromValue = 0.22
            animation.toValue = 1
            animation.duration = 0.48 + 0.04 * Double(index)
            animation.timeOffset = Double(index) * 0.32
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.autoreverses = true
            animation.repeatCount = .infinity
            bar.add(animation, forKey: "pulse")
        }
    }
}

struct CompactSystemView: View {
    @ObservedObject var model: AppModel
    private var snapshot: SystemSnapshot { model.snapshot }
    private let blue = Color(red: 0.42, green: 0.68, blue: 0.91)

    private func percent(_ fraction: Double?) -> String {
        fraction.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
    }

    private func memory(_ bytes: Int64?) -> String {
        bytes.map { String(format: "%.1f", Double($0) / 1_073_741_824) } ?? "—"
    }

    private var powerDetail: String {
        guard snapshot.charging else { return snapshot.onAC ? "전원 어댑터" : "배터리 사용 중" }
        guard let minutes = snapshot.timeToFullChargeMinutes else { return "충전 시간 계산 중" }
        if minutes == 0 { return "충전 완료 임박" }
        return minutes < 60 ? "약 \(minutes)분 후 완료" : "약 \(minutes / 60)시간 \(minutes % 60)분 후 완료"
    }

    var body: some View {
        let s = snapshot
        let usage = s.usedMemory.map { Double($0) / Double(max(1, s.totalMemory)) }
        let disk = ReportedDiskCapacity.formatted
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                card("CPU", "cpu", percent(s.cpu)) {
                    Canvas { context, size in
                        let points = s.cpuHistory
                        var path = Path()
                        for (index, point) in points.enumerated() {
                            let x = size.width * CGFloat(45 - points.count + index) / 44
                            let position = CGPoint(x: x, y: size.height * (1 - point))
                            if index == 0 { path.move(to: position) } else { path.addLine(to: position) }
                        }
                        context.stroke(path, with: .color(blue), lineWidth: 1.5)
                    }.frame(height: 18).clipped()
                    row("사용자", percent(s.cpuParts?.user))
                    row("시스템", percent(s.cpuParts?.system))
                    row("대기", percent(s.cpuParts?.idle))
                }
                card("메모리", "memorychip", percent(usage)) {
                    bar(usage, color: .mint.opacity(0.72))
                    row("앱", memory(s.appMemory) + " GiB")
                    row("와이어드", memory(s.wiredMemory) + " GiB")
                    row("압축", memory(s.compressedMemory) + " GiB")
                    row("압력", s.pressure ?? "—")
                }.help("사용 중 " + memory(s.usedMemory) + " / " + memory(s.totalMemory) + " GiB · 앱 메모리는 추정치입니다.")
            }
            VStack(spacing: 7) {
                HStack {
                    Label("디스크", systemImage: "internaldrive").foregroundStyle(.secondary)
                    Spacer()
                    Text(disk(s.disk?.available) + " 사용 가능").font(.system(size: 13, weight: .semibold))
                }
                bar(s.disk?.fractionUsed, color: Color(red: 0.65, green: 0.55, blue: 0.82))
                row("사용량  " + percent(s.disk?.fractionUsed), disk(s.disk?.used) + " / " + disk(s.disk?.total))
            }.help("사용 가능 용량은 macOS가 필요한 경우 확보할 수 있는 공간을 포함합니다.")
                .padding(11).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
            HStack(spacing: 8) {
                card("전원", "battery.75percent", s.battery.map { "\($0)%" } ?? "") {
                    Text(powerDetail).foregroundStyle(.secondary)
                    if let capacity = s.capacity { row("최대 용량 추정", "\(capacity)%") }
                    if let cycles = s.cycles { row("사이클", "\(cycles)회") }
                    if let temp = s.temperature { row("온도", String(format: "%.1f°C", temp)) }
                }
                card("네트워크", "network", "") {
                    row("↓", speedString(s.download))
                    row("↑", speedString(s.upload))
                    if let name = s.networkName { Text(name).foregroundStyle(.secondary) }
                    if let ip = s.localAddress { Text(ip).foregroundStyle(.secondary).textSelection(.enabled) }
                }
            }
        }.font(.system(size: 10, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
    }

    private func card<Content: View>(_ title: String, _ symbol: String, _ value: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                Label(title, systemImage: symbol).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(value).font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            content()
        }.padding(11).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
    }

    private func bar(_ progress: Double?, color: Color) -> some View {
        GeometryReader { proxy in
            Capsule().fill(.white.opacity(0.1))
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: proxy.size.width * min(1, max(0, progress ?? 0)))
                }
        }.frame(height: 5)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value)
        }
    }
}
