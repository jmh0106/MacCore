import AppKit
import CoreAudio

struct MixerApp: Identifiable, Equatable {
    let id: String
    let name: String
    let url: URL
    var bundleID: String?
    var preferenceKey: String {
        if let bundleID, !bundleID.isEmpty { return "bundle:\(bundleID)" }
        return "path:\(url.standardizedFileURL.path)"
    }
    var processes: [AudioObjectID] = []
    var processNames: [String] = []
    var playing = false

    // WebKit shares an executable across unrelated apps, so its bundle ID alone
    // cannot tell us which app is playing. Only use a unique, named owner.
    private static func helperOwner(name: String, identifier: String, apps: [NSRunningApplication]) -> NSRunningApplication? {
        let suffix: String
        switch identifier {
        case "com.apple.WebKit.GPU":
            guard let match = [" Graphics and Media", " 그래픽 및 미디어"].first(where: name.hasSuffix) else { return nil }
            suffix = match
        case "com.openai.sky.CUAService":
            suffix = " Computer Use"
        default:
            // Some Chromium audio services have a helper bundle ID but no app URL.
            guard let marker = identifier.range(of: ".helper", options: .caseInsensitive),
                  marker.upperBound == identifier.endIndex || identifier[marker.upperBound] == "." else { return nil }
            let parent = String(identifier[..<marker.lowerBound])
            let matches = apps.filter { $0.bundleIdentifier == parent }
            return matches.count == 1 ? matches.first : nil
        }
        guard name.hasSuffix(suffix) else { return nil }
        let title = String(name.dropLast(suffix.count))
        let matches = apps.filter { $0.localizedName == title }
        return matches.count == 1 ? matches.first : nil
    }

    private static func processName(_ pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var chars = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &chars, UInt32(chars.count)) > 0 else { return nil }
        return String(cString: chars)
    }

    @available(macOS 14.2, *)
    static func readApps() -> [MixerApp] {
        let candidates = NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated, app.processIdentifier != getpid(), let url = app.bundleURL,
                  url.pathExtension == "app", !url.path.contains(".app/") else { return false }
            if app.activationPolicy == .regular { return true }
            // Allow standalone menu-bar players, but not macOS agents such as ControlCenter.
            return app.activationPolicy == .accessory && !url.path.hasPrefix("/System/")
                && !url.path.hasPrefix("/usr/")
        }
        // Audio routes and playback history belong to this launch. Preferences belong
        // to the parent app, even when only a helper owns the audio stream.
        var groups: [pid_t: MixerApp] = [:]
        for app in candidates {
            guard let url = app.bundleURL else { continue }
            let pid = app.processIdentifier
            let name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
            groups[pid] = MixerApp(id: "\(pid):\(url.path)", name: name, url: url, bundleID: app.bundleIdentifier)
        }
        let objects = MixerHAL.objects(MixerHAL.system, kAudioHardwarePropertyProcessObjectList)
        for object in objects.sorted() {
            let pid = pid_t(bitPattern: MixerHAL.number(object, kAudioProcessPropertyPID))
            guard pid > 0, pid != getpid() else { continue }
            let process = NSRunningApplication(processIdentifier: pid)
            let identifier = MixerHAL.string(object, kAudioProcessPropertyBundleID) ?? process?.bundleIdentifier ?? ""
            let label = process?.localizedName ?? processName(pid) ?? (identifier.isEmpty ? "오디오 프로세스 #\(object)" : identifier)
            let playing = MixerHAL.number(object, kAudioProcessPropertyIsRunningOutput) != 0
            let helper = helperOwner(name: label, identifier: identifier, apps: candidates)
            let sourceURL = process?.bundleURL ?? process?.executableURL
            let root = sourceURL.flatMap { url -> URL? in
                if let range = url.path.range(of: ".app/") {
                    return URL(fileURLWithPath: String(url.path[..<range.upperBound]), isDirectory: true)
                }
                return url.pathExtension == "app" ? url : nil
            }
            let owner = helper ?? candidates.first { app in
                if app.processIdentifier == pid { return true }
                if let root, root.path == app.bundleURL?.path { return true }
                return root == nil && !identifier.isEmpty && app.bundleIdentifier == identifier
            }
            guard let key = owner?.processIdentifier else { continue }
            groups[key]?.processes.append(object)
            groups[key]?.processNames.append("\(label) · PID \(pid)")
            if playing { groups[key]?.playing = true }
        }
        return Array(groups.values)
    }

    static func visibleApps(in running: [MixerApp], previous: [MixerApp], outputChanged: String? = nil,
                            configured: Set<String> = []) -> [MixerApp] {
        var heard = Set(previous.map(\.id))
        // The start and stop of a short alert can both precede the main queue callback.
        if let outputChanged { heard.insert(outputChanged) }
        return running.filter { $0.playing || heard.contains($0.id) || configured.contains($0.preferenceKey) }.sorted {
            if $0.playing != $1.playing { return $0.playing }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

// Observe output state only. No process tap or audio capture is needed for discovery.
@MainActor
final class MixerActivityMonitor {
    private struct Listener {
        let owner: String?
        let selector: AudioObjectPropertySelector
        let block: AudioObjectPropertyListenerBlock
    }

    private var listeners: [AudioObjectID: Listener] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var onChange: ((String?) -> Void)?

    @available(macOS 14.2, *)
    func start(onChange: @escaping (String?) -> Void) {
        guard self.onChange == nil else { return }
        self.onChange = onChange
        observe(MixerHAL.system, kAudioHardwarePropertyProcessObjectList, owner: nil)
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange?(nil) }
            }
            workspaceObservers.append(token)
        }
    }

    @available(macOS 14.2, *)
    func update(_ running: [MixerApp]) {
        guard onChange != nil else { return }
        var active: Set<AudioObjectID> = [MixerHAL.system]
        for app in running {
            for object in app.processes {
                active.insert(object)
                observe(object, kAudioProcessPropertyIsRunningOutput, owner: app.id)
            }
        }
        for object in Set(listeners.keys).subtracting(active) { remove(object) }
    }

    private func observe(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, owner: String?) {
        if let existing = listeners[object] {
            if existing.owner == owner { return }
            remove(object)
        }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onChange?(owner) }
        }
        var address = MixerHAL.property(selector)
        if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
            listeners[object] = Listener(owner: owner, selector: selector, block: block)
        }
    }

    private func remove(_ object: AudioObjectID) {
        guard let listener = listeners.removeValue(forKey: object) else { return }
        var address = MixerHAL.property(listener.selector)
        AudioObjectRemovePropertyListenerBlock(object, &address, .main, listener.block)
    }

    func stop() {
        onChange = nil
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceObservers.removeAll()
        for object in Array(listeners.keys) { remove(object) }
    }
}
