import Foundation

@main enum MixerClientChecks {
    @MainActor static func main() {
        let chatURL = URL(fileURLWithPath: "/Applications/Chat.app")
        let chat = MixerApp(id: "1:Chat", name: "Chat", url: chatURL, processes: [10])
        var music = MixerApp(id: "2:Music", name: "Music",
                             url: URL(fileURLWithPath: "/Applications/Music.app"), processes: [11, 12])
        let running = [chat, music]
        assert(MixerApp.visibleApps(in: running, previous: []).isEmpty)

        // A notification can finish before the main queue gets the output event.
        let alerted = MixerApp.visibleApps(in: running, previous: [], outputChanged: chat.id)
        assert(alerted == [chat])
        music.playing = true
        let playing = MixerApp.visibleApps(in: [chat, music], previous: alerted)
        assert(playing == [music, chat])

        // The helper may disappear and be replaced while its owner stays alive.
        music.playing = false
        music.processes = []
        let idle = MixerApp.visibleApps(in: [music, chat], previous: playing)
        assert(idle == [chat, music])
        music.processes = [20]
        assert(MixerApp.visibleApps(in: [music], previous: idle) == [music])

        let relaunched = MixerApp(id: "3:Chat", name: chat.name, url: chatURL)
        assert(MixerApp.visibleApps(in: [relaunched], previous: idle, outputChanged: chat.id).isEmpty)
        assert(MixerApp.visibleApps(in: [], previous: idle).isEmpty)
        assert(chat.preferenceKey == relaunched.preferenceKey)
        checkPreferences()
        print("Mixer client checks passed")
    }

    @MainActor private static func checkPreferences() {
        let suite = "MacCore.MixerChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let chat = MixerApp(id: "1:Chat", name: "Chat", url: URL(fileURLWithPath: "/Applications/Chat.app"),
                            bundleID: "test.chat")
        let updated = MixerApp(id: "9:Chat", name: "Chat", url: URL(fileURLWithPath: "/Apps/Chat.app"),
                               bundleID: "test.chat")
        let other = MixerApp(id: "2:Chat", name: "Chat", url: chat.url, bundleID: "other.chat")
        let first = AudioMixer(preferences: defaults)
        first.change(chat) { $0.level = 0.27; $0.muted = true; $0.outputUID = "headphones" }
        first.change(other) { $0.level = 0.8 }
        first.stop()

        let second = AudioMixer(preferences: UserDefaults(suiteName: suite)!)
        let setting = second.settings[updated.preferenceKey]!
        assert(setting == MixerSetting(level: 0.27, muted: true, outputUID: "headphones"))
        assert(setting.gain == 0 && second.settings[other.preferenceKey]?.level == 0.8)
        let configured = Set(second.settings.keys)
        assert(MixerApp.visibleApps(in: [], previous: [chat], configured: configured).isEmpty)
        assert(MixerApp.visibleApps(in: [updated], previous: [], configured: configured) == [updated])
        let speakers = MixerDevice(id: 1, uid: "speakers", name: "Speakers", input: false, output: true, alerts: true)
        let headphones = MixerDevice(id: 2, uid: "headphones", name: "Headphones", input: false, output: true, alerts: true)
        assert(setting.output(in: [speakers], defaultID: 1) == speakers)
        assert(setting.output(in: [speakers, headphones], defaultID: 1) == headphones)
        second.change(updated) { $0.muted = false }
        assert(second.settings[chat.preferenceKey]?.gain == 0.27)
        second.change(updated) { $0 = MixerSetting() }
        let third = AudioMixer(preferences: defaults)
        assert(third.settings.count == 1 && third.settings[other.preferenceKey]?.level == 0.8)
        third.change(chat) { $0.level = 2.5 }
        assert(AudioMixer(preferences: defaults).settings[chat.preferenceKey]?.gain == 2)
        third.change(chat) { $0.muted = true }
        assert(third.settings[chat.preferenceKey]?.gain == 0)
        third.change(chat) { $0.muted = false }
        assert(third.settings[chat.preferenceKey]?.gain == 2)
        third.change(chat) { $0.level = .nan }
        assert(third.settings[chat.preferenceKey]?.gain == 2)
        third.change(chat) { $0.level = 1 }
        assert(third.settings[chat.preferenceKey] == nil)
        third.reset()
        assert(AudioMixer(preferences: defaults).settings.isEmpty)
    }
}
