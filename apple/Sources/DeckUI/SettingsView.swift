import SwiftUI
import DeckCore

struct SettingsView: View {
    @Bindable var store: DeckStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var tuning = false
    @State private var confirm = false
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—" }
    #if os(macOS)
    /// 不用 sheet（会抢焦点），由 ThorRoot 换页显示，关闭也交给它
    var close: () -> Void = {}
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if tuning {
                    Button { tuning = false } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                        .accessibilityLabel(tr("Back to Settings"))
                }
                Text(tuning ? tr("Motion tuning") : tr("Settings")).font(.system(size: 20, weight: .semibold)).padding(.leading, tuning ? 0 : 14)
                Spacer()
                Button(action: close) { Text(tr("Done")).font(.system(size: 15, weight: .medium)).frame(width: 72, height: 44) }
            }.buttonStyle(PressStyle())
            if tuning { TuningPanel(store: store) } else { form }
        }.preferredColorScheme(.dark).foregroundStyle(Theme.ink).tint(Theme.ink)
    }
    #else
    var body: some View {
        NavigationStack {
            form
                .navigationTitle(tr("Settings")).navigationDestination(isPresented: $tuning) { TuningPanel(store: store) }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
        }.preferredColorScheme(.dark).foregroundStyle(Theme.ink).tint(Theme.ink)
    }
    #endif

    private var form: some View {
            Form {
                Section(tr("Connection")) {
                    LabeledContent("Mac", value: store.host?.name ?? store.pairedHostName ?? "—")
                    LabeledContent(tr("Round trip"), value: store.rttMs.map { String(format: "%.0f ms", $0) } ?? "—")
                    #if os(macOS)
                    if !store.axGranted {
                        Text(tr("PocketDeck has no Accessibility permission yet, so the keyboard and trackpad do nothing. Tap Grant Access, then turn on PocketDeck in System Settings on the top screen.")).foregroundStyle(Theme.alert)
                        Button { store.requestAccess?() } label: {
                            Text(tr("Grant Access")).font(.system(size: 15, weight: .medium)).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(PressStyle())
                    }
                    #else
                    if !store.axGranted { Text(tr("The Mac has not allowed Accessibility for PocketDeck, so input does nothing. On the Mac, choose PocketDeck › Accessibility: Grant Access… in the menu bar, then turn on PocketDeck in System Settings.")).foregroundStyle(Theme.alert) }
                    #endif
                    #if os(iOS)   // 本机壳的凭据是自动领的，忘了也会马上再领，不放这个按钮
                    Button(tr("Forget This Mac")) { confirm = true }
                        .confirmationDialog(tr("You will need to scan a code to pair again"), isPresented: $confirm, titleVisibility: .visible) {
                            Button(tr("Forget"), role: .destructive) { store.unpair(); dismiss() }
                        }
                    #endif
                }
                Section {
                    Picker(tr("Language"), selection: Binding(get: { L10n.shared.language }, set: { store.setLanguage($0) })) {
                        ForEach(L10n.shared.available, id: \.code) { Text($0.name).tag($0.code) }
                    }
                }
                Section(tr("Gestures")) {
                    ForEach(DeckStore.gestureHelp) { row in
                        LabeledContent(row.how) { Text(row.does).foregroundStyle(Theme.dim) }
                    }
                }
                if let pad = store.pad {
                    Section(tr("Gamepad")) {
                        Toggle(tr("Control the Mac with the gamepad"), isOn: Binding(get: { pad.desktop }, set: { store.setPad(desktop: $0) }))
                        Picker(tr("A button in games"), selection: Binding(get: { pad.byPosition }, set: { store.setPad(byPosition: $0) })) {
                            Text(tr("Button labeled A (right)")).tag(false)
                            Text(tr("Bottom button (Xbox position)")).tag(true)
                        }
                        ForEach(DeckStore.padHelp) { row in
                            LabeledContent(row.how) { Text(row.does).foregroundStyle(Theme.dim) }
                        }
                    }
                }
                Section(tr("Trackpad")) {
                    LabeledContent(tr("Sensitivity"), value: String(format: "%.2f×", store.sensitivity))
                    Slider(value: $store.sensitivity, in: 0.5...2, step: 0.05).accessibilityLabel(tr("Sensitivity"))
                }
                #if os(macOS)
                Section(tr("Keyboard")) {
                    Toggle(tr("Show the keyboard when a text field is focused"), isOn: $store.followFocus).toggleStyle(.switch)
                    Text(tr("Returns to the previous page when you leave the field. Does not switch while a finger is down.")).font(.system(size: 13)).foregroundStyle(Theme.dim)
                }
                #endif
                Section(tr("Motion")) {
                    Picker(tr("Motion"), selection: Binding(get: { store.motion.tier }, set: { store.motion = .preset($0) })) {
                        Text(tr("Off")).tag(MotionSettings.Tier.off)
                        Text(tr("Calm")).tag(MotionSettings.Tier.calm)
                        Text(tr("Bold")).tag(MotionSettings.Tier.bold)
                        Text(tr("Wild")).tag(MotionSettings.Tier.wild)
                    }.pickerStyle(.segmented)
                    if reduce { Text(tr("Reduce Motion is on, so Calm is used.")).font(.footnote) }
                }
                LabeledContent("PocketDeck", value: version).contentShape(Rectangle())
                    .onLongPressGesture { tuning = true }
                    .accessibilityAction(named: tr("Motion tuning")) { tuning = true }
            }.formStyle(.grouped).scrollContentBackground(.hidden).background(.black)
    }
}
