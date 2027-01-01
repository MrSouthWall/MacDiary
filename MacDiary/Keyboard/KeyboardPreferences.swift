import SwiftUI

struct KeyboardPreferences: View {
    @ObservedObject var store: KeyDiaryStore
    @AppStorage(KeyDiaryTheme.appearanceStorageKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(KeyDiaryTheme.accentColorStorageKey) private var accent = KeyDiaryTheme.defaultAccentHex
    @AppStorage(KeySoundPreferences.isEnabledStorageKey) private var sound = false
    @AppStorage(KeySoundPreferences.styleStorageKey) private var style = KeySoundPreferences.defaultStyle.rawValue
    @AppStorage(KeySoundPreferences.volumeStorageKey) private var volume = KeySoundPreferences.defaultVolume

    var body: some View {
        let voice = KeySoundStyle(rawValue: style) ?? KeySoundPreferences.defaultStyle
        VStack(alignment: .leading, spacing: 13) {
            Label("键盘外观", systemImage: "keyboard").font(.headline)
            Picker("外观", selection: $appearance) {
                ForEach(AppAppearance.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                ColorPicker("高亮颜色", selection: Binding(
                    get: { KeyDiaryTheme.color(for: accent) },
                    set: { accent = KeyDiaryTheme.hexString(from: $0) }
                ), supportsOpacity: false)
                Spacer()
                Button("恢复默认") { accent = KeyDiaryTheme.defaultAccentHex }
            }
            Divider()
            SwiftUI.Toggle("实时、回放和视频使用按键音效", isOn: $sound)
            Picker("音色", selection: $style) {
                SwiftUI.Section(header: Text("机械键盘")) {
                    ForEach(KeySoundStyle.mechanicalStyles) { option in Text(option.title).tag(option.rawValue) }
                }
                SwiftUI.Section(header: Text("钢琴")) {
                    ForEach(KeySoundStyle.pianoStyles) { option in Text(option.title).tag(option.rawValue) }
                }
            }
            Text(voice.usageHint ?? voice.detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Slider(value: $volume, in: 0...1) { Text("音量") }
                Text("\(Int(volume * 100))%").monospacedDigit().frame(width: 40)
                Button("试听") { store.previewKeySound(styleRawValue: style, volume: volume) }
            }
            Divider()
            HStack {
                Link("kbsim · Thomas Lai", destination: URL(string: "https://github.com/tplai/kbsim")!)
                Spacer()
                Menu("开源许可") {
                    ForEach(["KeyDiary", "kbsim"], id: \.self) { name in
                        Button(name + " · MIT") {
                            if let url = Bundle.main.url(forResource: name + "-LICENSE", withExtension: "txt") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }.fixedSize()
            }.font(.caption)
        }
        .padding(18)
        .frame(width: 340)
    }
}
