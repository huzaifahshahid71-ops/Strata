import SwiftUI
struct StrataSwitcherSettings: View {
    @AppStorage("StrataSwitcherStyle", store: LCUtils.appGroupUserDefault) private var style = "cards"
    @AppStorage("StrataSwitcherEnabled", store: LCUtils.appGroupUserDefault) private var enabled = true
    let apps: [LCAppModel]
    @State private var pinned: [String] = []
    var body: some View {
        Form {
            Section {
                Toggle("App Switcher", isOn: $enabled).accessibilityIdentifier("strata.switcher.enabled")
            } footer: { Text(enabled ? "Three-finger tap shows running apps and your pinned shortcuts, in Strata and inside apps." : "Off: a three-finger tap goes to the app, as without Strata.") }
            if enabled {
            Section {
                Picker("Style", selection: $style) { Text("Cards").tag("cards"); Text("Compact strip").tag("strip") }.pickerStyle(.segmented)
            } header: { Text("Style") } footer: { Text(style == "cards" ? "Cards: tap to switch, swipe a card up to close it." : "Compact strip: a small bar of app icons at the side of the screen.") }
            Section("Pinned apps") {
                ForEach(apps, id: \.self) { app in
                    Toggle(LiveBoardAppCustomization.shared.name(app), isOn: Binding(get: { pinned.contains(liveBoardAppKey(app)) }, set: { enabled in
                        let key = liveBoardAppKey(app)
                        pinned.removeAll { $0 == key }; if enabled { pinned.append(key) }
                        LCUtils.appGroupUserDefault.set(pinned, forKey: "StrataSwitcherPinnedApps")
                    }))
                }
            }
            }
        }.navigationTitle("App Switcher").navigationBarTitleDisplayMode(.inline)
            .onAppear { pinned = LCUtils.appGroupUserDefault.stringArray(forKey: "StrataSwitcherPinnedApps") ?? [] }
    }
}

@MainActor extension LCAppModel {
    var strataSwitcherPinned: Bool {
        get { (LCUtils.appGroupUserDefault.stringArray(forKey: "StrataSwitcherPinnedApps") ?? []).contains(liveBoardAppKey(self)) }
        set {
            var values = LCUtils.appGroupUserDefault.stringArray(forKey: "StrataSwitcherPinnedApps") ?? []
            let key = liveBoardAppKey(self); values.removeAll { $0 == key }; if newValue { values.append(key) }
            LCUtils.appGroupUserDefault.set(values, forKey: "StrataSwitcherPinnedApps"); objectWillChange.send()
        }
    }
}
