import AppKit
import CoreAudio

struct MixerSetting: Codable, Equatable {
    static let levelRange: ClosedRange<Float> = 0...2
    var level: Float = 1
    var muted = false
    var outputUID: String?
    var gain: Float { muted ? 0 : level }

    func output(in devices: [MixerDevice], defaultID: AudioDeviceID?) -> MixerDevice? {
        if let outputUID, let preferred = devices.first(where: { $0.output && $0.uid == outputUID }) {
            return preferred
        }
        return devices.first { $0.output && $0.id == defaultID }
    }
}

private struct MixRequest: Equatable {
    let sources: [AudioObjectID]
    let device: MixerDevice
    let gain: Float
}

// Serialise graph changes away from the main thread. The I/O callback never calls Swift.
@available(macOS 14.2, *)
private final class MixerGraph: @unchecked Sendable {
    private var routes: [String: MixerRoute] = [:]

    func apply(_ request: MixRequest?, to id: String) throws {
        guard let request else { routes[id] = nil; return }
        if let route = routes[id], route.device == request.device, route.sources == request.sources {
            route.setGain(request.gain)
            return
        }
        routes[id] = nil
        routes[id] = try MixerRoute(sources: request.sources, device: request.device, level: request.gain)
    }
}

@MainActor
final class AudioMixer: ObservableObject {
    @Published private(set) var devices: [MixerDevice] = []
    @Published private(set) var apps: [MixerApp] = []
    @Published private(set) var defaults: [AudioRole: AudioDeviceID] = [:]
    @Published private(set) var levels: [AudioRole: Float] = [:]
    @Published private(set) var muted: Set<AudioRole> = []
    private let preferences: UserDefaults
    private static let settingsKey = "mixer.appSettings.v1"
    @Published private(set) var settings: [String: MixerSetting] {
        didSet {
            if settings.isEmpty {
                preferences.removeObject(forKey: Self.settingsKey)
            } else if let data = try? PropertyListEncoder().encode(settings) {
                preferences.set(data, forKey: Self.settingsKey)
            }
        }
    }
    @Published private(set) var routeErrors: [String: String] = [:]
    @Published var error: String?
    private var visible = false
    private var timer: Timer?
    private var requested: [String: MixRequest] = [:]
    private var pending: [String: (token: UUID, work: DispatchWorkItem)] = [:]
    private let audioQueue = DispatchQueue(label: "com.maccore.mixer.routes", qos: .userInitiated)
    private var graph: AnyObject?
    private var savedLevels: [AudioDeviceID: Float] = [:]
    private let activity = MixerActivityMonitor()

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let saved = preferences.data(forKey: Self.settingsKey).flatMap {
            try? PropertyListDecoder().decode([String: MixerSetting].self, from: $0)
        }
        settings = saved?.filter { MixerSetting.levelRange.contains($0.value.level) && $0.value != MixerSetting() } ?? [:]
    }

    func start() {
        guard #available(macOS 14.2, *) else { return }
        activity.start { [weak self] owner in self?.refreshApps(outputChanged: owner) }
        refreshApps()
    }

    func setVisible(_ open: Bool) {
        visible = open
        if open { refresh() }
        schedule()
    }

    private func schedule() {
        let interval: TimeInterval = visible ? 1.5 : 3
        if !visible && !apps.contains(where: { !$0.processes.isEmpty && settings[$0.preferenceKey] != nil }) {
            timer?.invalidate()
            timer = nil
            return
        }
        if timer?.timeInterval == interval { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func devices(for role: AudioRole) -> [MixerDevice] {
        devices.filter { role == .input ? $0.input : role == .alerts ? $0.alerts : $0.output }
    }

    func select(_ id: AudioDeviceID, for role: AudioRole) {
        guard devices(for: role).contains(where: { $0.id == id }),
              MixerHAL.write(MixerHAL.system, MixerHAL.property(role.selector), id) else {
            error = "장치를 변경할 수 없습니다."
            return
        }
        error = nil
        refresh()
    }

    func setLevel(_ value: Float, for role: AudioRole) {
        guard let device = defaults[role] else { return }
        let controls = MixerHAL.volumeProperties(device, role)
        let scalar = min(1, max(0, value))
        guard !controls.isEmpty, controls.allSatisfy({ MixerHAL.write(device, $0, scalar) }) else {
            error = "이 장치에서 음량을 조절할 수 없습니다."
            return
        }
        if scalar > 0, muted.contains(role) {
            if MixerHAL.write(device, MixerHAL.property(kAudioDevicePropertyMute, role.scope), UInt32(0)) {
                muted.remove(role)
            }
        }
        levels[role] = scalar
    }

    func toggleMute(_ role: AudioRole) {
        guard let device = defaults[role] else { return }
        let mute = MixerHAL.property(kAudioDevicePropertyMute, role.scope)
        if MixerHAL.writable(device, mute) {
            let target = !muted.contains(role)
            guard MixerHAL.write(device, mute, UInt32(target ? 1 : 0)) else {
                error = "음소거를 변경할 수 없습니다."
                return
            }
            if target { muted.insert(role) } else { muted.remove(role) }
        } else if let level = levels[role] {
            if level > 0 { savedLevels[device] = level }
            setLevel(level > 0 ? 0 : savedLevels[device] ?? 0.25, for: role)
        }
    }

    func refresh() {
        refreshDevices()
        if #available(macOS 14.2, *) { refreshApps(devicesCurrent: true) }
    }

    func retryRoutes() {
        for id in routeErrors.keys { requested[id] = nil }
        routeErrors.removeAll()
        error = nil
        refresh()
    }

    private func refreshDevices() {
        let available = MixerHAL.devices()
        if devices != available { devices = available }
        var selected: [AudioRole: AudioDeviceID] = [:]
        var volumes: [AudioRole: Float] = [:]
        var silent = Set<AudioRole>()
        for role in AudioRole.allCases {
            let id = MixerHAL.number(MixerHAL.system, role.selector)
            guard id != 0 else { continue }
            selected[role] = id
            if visible && role != .alerts {
                volumes[role] = MixerHAL.volume(id, role)
                if MixerHAL.number(id, kAudioDevicePropertyMute, role.scope) != 0 { silent.insert(role) }
            }
        }
        if defaults != selected { defaults = selected }
        if visible {
            if levels != volumes { levels = volumes }
            if muted != silent { muted = silent }
        }
    }

    @available(macOS 14.2, *)
    private func refreshApps(outputChanged: String? = nil, devicesCurrent: Bool = false) {
        let running = MixerApp.readApps()
        activity.update(running)
        let clients = MixerApp.visibleApps(in: running, previous: apps, outputChanged: outputChanged,
                                          configured: Set(settings.keys))
        if clients != apps { apps = clients }
        let configured = clients.filter { settings[$0.preferenceKey] != nil }
        for id in Set(requested.keys).subtracting(configured.map(\.id)) {
            submit(nil, id: id)
        }
        // The app may start while the mixer is closed and the device cache is empty.
        if !devicesCurrent && configured.contains(where: { !$0.processes.isEmpty && requested[$0.id] == nil }) {
            refreshDevices()
        }
        for app in configured { reconcile(app) }
        schedule()
    }

    func change(_ app: MixerApp, update: (inout MixerSetting) -> Void) {
        let key = app.preferenceKey
        var value = settings[key] ?? MixerSetting()
        update(&value)
        guard value.level.isFinite else { return }
        value.level = min(MixerSetting.levelRange.upperBound, max(0, value.level))
        guard value != (settings[key] ?? MixerSetting()) else { return }
        error = nil
        settings[key] = value == MixerSetting() ? nil : value
        for client in apps where client.preferenceKey == key { reconcile(client) }
        schedule()
    }

    private func reconcile(_ app: MixerApp) {
        guard !app.processes.isEmpty, let setting = settings[app.preferenceKey] else {
            submit(nil, id: app.id)
            return
        }
        guard let output = setting.output(in: devices, defaultID: defaults[.output]) else {
            submit(nil, id: app.id)
            error = "사용 가능한 출력 장치가 없습니다."
            return
        }
        if setting.gain == 1 && setting.outputUID != output.uid {
            submit(nil, id: app.id)
            return
        }
        submit(MixRequest(sources: app.processes, device: output, gain: setting.gain), id: app.id)
    }

    private func submit(_ request: MixRequest?, id: String) {
        guard #available(macOS 14.2, *), requested[id] != request else { return }
        if routeErrors[id] != nil { routeErrors[id] = nil }
        let engine = graph as? MixerGraph ?? MixerGraph()
        graph = engine
        requested[id] = request
        // Keep only the latest slider value if device setup or a permission sheet is still pending.
        pending[id]?.work.cancel()
        let token = UUID()
        let work = DispatchWorkItem { [weak self] in
            let result = Result { try engine.apply(request, to: id) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pending[id]?.token == token else { return }
                self.pending[id] = nil
                if case .failure(let error) = result {
                    // Keep the preference, but don't retry the same failed tap each tick.
                    self.routeErrors[id] = error.localizedDescription
                }
            }
        }
        pending[id] = (token, work)
        audioQueue.async(execute: work)
    }

    func reset() {
        for id in Array(requested.keys) { submit(nil, id: id) }
        settings = [:]
        error = nil
        schedule()
    }

    func stop() {
        activity.stop()
        apps = []
        routeErrors.removeAll()
        requested.removeAll()
        timer?.invalidate()
        timer = nil
        pending.values.forEach { $0.work.cancel() }
        pending.removeAll()
        graph = nil
    }
}
