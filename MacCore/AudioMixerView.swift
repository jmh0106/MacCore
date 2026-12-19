import AppKit
import SwiftUI

struct AudioMixerView: View {
    @ObservedObject var mixer: AudioMixer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 10) {
                deviceRow("출력", "speaker.wave.2.fill", .output)
                levelRow(.output)
                Divider()
                deviceRow("시스템 사운드", "bell.fill", .alerts)
                Divider()
                deviceRow("마이크", "mic.fill", .input)
                levelRow(.input)
            }.padding(12)
                .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
            HStack {
                Text("앱별 음량").font(.system(size: 12, weight: .semibold))
                if !mixer.apps.isEmpty {
                    Text("\(mixer.apps.count)").monospacedDigit().foregroundStyle(.secondary)
                        .help("오디오 프로세스 \(mixer.apps.reduce(0) { $0 + $1.processes.count })개")
                }
                Spacer()
                if !mixer.settings.isEmpty {
                    Button("모두 초기화", action: mixer.reset).buttonStyle(.plain).foregroundStyle(.orange)
                }
                Button(action: mixer.retryRoutes) { Image(systemName: "arrow.clockwise").frame(width: 22, height: 22) }
                    .buttonStyle(.plain).help("장치 및 앱 새로고침 · 실패한 설정 다시 적용").accessibilityLabel("새로고침")
            }
            if let error = mixer.error {
                HStack(alignment: .top) {
                    Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { mixer.error = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("오류 닫기")
                }
            }
            if #available(macOS 14.2, *) {
                if mixer.apps.isEmpty {
                    Text("앱에서 소리가 나면 여기에 표시됩니다.")
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(mixer.apps) { app in
                            AppVolumeRow(mixer: mixer, app: app)
                                .frame(height: 68)
                                .overlay(alignment: .bottom) {
                                    if app.id != mixer.apps.last?.id { Divider().padding(.leading, 38) }
                                }
                        }
                    }.padding(.horizontal, 12)
                    .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))
                }
                Text("앱별 조절에는 시스템 오디오 녹음 권한이 필요합니다. 소리는 기기에서만 처리하며 저장하지 않습니다.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("앱별 음량 조절은 macOS 14.2 이상에서 지원합니다.").foregroundStyle(.secondary)
            }
        }.font(.system(size: 11, weight: .medium)).controlSize(.small).tint(.orange)
    }

    private func deviceRow(_ name: String, _ icon: String, _ role: AudioRole) -> some View {
        let choices = mixer.devices(for: role)
        let current = choices.first { $0.id == mixer.defaults[role] }
        return HStack(spacing: 6) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(.secondary)
            Text(name).fixedSize()
            Spacer(minLength: 0)
            DeviceMenu(name: current?.name ?? "장치 없음", label: name, devices: choices, selected: current?.uid,
                       allowDefault: false) { uid in
                if let device = choices.first(where: { $0.uid == uid }) { mixer.select(device.id, for: role) }
            }.frame(maxWidth: 177)
        }
    }

    @ViewBuilder private func levelRow(_ role: AudioRole) -> some View {
        if let level = mixer.levels[role] {
            let muted = mixer.muted.contains(role)
            let icon = role == .input ? (muted || level == 0 ? "mic.slash.fill" : "mic.fill")
                                      : (muted || level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
            HStack(spacing: 8) {
                Button { mixer.toggleMute(role) } label: { Image(systemName: icon).frame(width: 16) }
                    .buttonStyle(.plain).foregroundStyle(muted ? Color.orange : .secondary)
                    .accessibilityLabel(role == .input ? "마이크 음소거 전환" : "출력 음소거 전환")
                Slider(value: Binding(get: { level }, set: { mixer.setLevel($0, for: role) }), in: 0...1)
                    .accessibilityLabel(role == .input ? "마이크 입력 음량" : "출력 음량")
                VolumePercent(level: muted ? 0 : level)
            }
        } else {
            Text("장치에서 직접 음량을 조절하세요.").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct VolumePercent: View {
    let level: Float
    var body: some View {
        Text("\(Int((level * 100).rounded()))%").monospacedDigit().foregroundStyle(level > 1 ? Color.orange : Color.secondary)
            .frame(width: 36, alignment: .trailing)
    }
}

private struct DeviceMenu: View {
    let name: String
    let label: String
    let devices: [MixerDevice]
    let selected: String?
    let allowDefault: Bool
    let select: (String?) -> Void

    var body: some View {
        Menu {
            if allowDefault {
                Button { select(nil) } label: {
                    if selected == nil { Label("기본값", systemImage: "checkmark") } else { Text("기본값") }
                }
                Divider()
            }
            ForEach(devices) { device in
                Button { select(device.uid) } label: {
                    if selected == device.uid { Label(device.name, systemImage: "checkmark") }
                    else { Text(device.name) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
            }.padding(.horizontal, 8).frame(height: 22)
                .background(.white.opacity(0.095), in: RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).disabled(devices.isEmpty)
        .help(name).accessibilityLabel(label + " 장치").accessibilityValue(name)
    }
}

private struct AppVolumeRow: View {
    @ObservedObject var mixer: AudioMixer
    let app: MixerApp
    @State private var icon: NSImage?

    var body: some View {
        let setting = mixer.settings[app.preferenceKey] ?? MixerSetting()
        let outputs = mixer.devices(for: .output)
        let device = outputs.first { $0.uid == setting.outputUID }
        HStack(spacing: 10) {
            Group {
                if let icon { Image(nsImage: icon).resizable() }
                else { Image(systemName: "app").resizable() }
            }.frame(width: 28, height: 28)
                .onAppear {
                    if icon == nil { icon = NSWorkspace.shared.icon(forFile: app.url.path) }
                }
            VStack(spacing: 6) {
                HStack(spacing: 5) {
                    Text(app.name).fontWeight(.semibold).lineLimit(1)
                    if let message = mixer.routeErrors[app.id] {
                        Button(action: mixer.retryRoutes) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }.buttonStyle(.plain).help("\(message) 클릭하여 다시 적용합니다.")
                            .accessibilityLabel("설정 적용 실패, 다시 시도")
                    } else if app.playing {
                        Image(systemName: "waveform").font(.system(size: 10)).foregroundStyle(.orange)
                    }
                    Spacer(minLength: 2)
                    DeviceMenu(name: device?.name ?? (setting.outputUID == nil ? "기본값" : "임시 기본값"),
                               label: app.name + " 출력", devices: outputs,
                               selected: setting.outputUID, allowDefault: true) { uid in
                        mixer.change(app) { $0.outputUID = uid }
                    }.frame(width: 103)
                }
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { setting.level }, set: { level in
                        mixer.change(app) { $0.level = level; $0.muted = false }
                        }), in: MixerSetting.levelRange, step: 0.01)
                            .accessibilityLabel(app.name + " 음량")
                            .accessibilityValue("\(Int((setting.level * 100).rounded()))%")
                            .help("가운데가 원음 100%입니다. 최대 200%까지 증폭할 수 있습니다.")
                    VolumePercent(level: setting.gain)
                    Button {
                        mixer.change(app) {
                            if $0.level == 0 { $0.level = 1; $0.muted = false }
                            else { $0.muted.toggle() }
                        }
                    } label: {
                        Image(systemName: setting.gain == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 19, height: 18)
                    }.foregroundStyle(setting.gain == 0 ? Color.orange : .secondary)
                        .buttonStyle(.plain).accessibilityLabel(app.name + " 음소거 전환")
                }
            }
        }
        .help(([app.name] + app.processNames).joined(separator: "\n"))
        .contextMenu {
            if setting.level != 1 || setting.muted {
                Button("원음 100%") { mixer.change(app) { $0.level = 1; $0.muted = false } }
            }
            if mixer.settings[app.preferenceKey] != nil {
                Button("이 앱 초기화") { mixer.change(app) { $0 = MixerSetting() } }
            }
            ForEach(app.processNames.indices, id: \.self) { index in
                Text(app.processNames[index])
            }
        }
    }
}
