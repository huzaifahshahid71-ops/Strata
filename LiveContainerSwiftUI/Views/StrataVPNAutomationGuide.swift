import SwiftUI

/// Adds the Shortcut that refreshes Strata on its own: it connects the VPN, and on mobile data turns that off for
/// the few seconds iOS needs.
struct StrataVPNAutomationGuide: View {
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            Form {
                Section {
                    if #available(iOS 16, *), !StrataVPN.usesWireGuard, let url = premadeURL {
                        ShareLink(item: url) { Label("Add “\(StrataAutoRefresh.shortcutName)”", systemImage: "plus.app") }.accessibilityIdentifier("vpn.setup.premade")
                        Text("Choose Shortcuts in the share sheet, then Add Shortcut.").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("In the Shortcuts app, tap +\(Self.builtIn ? ", then Edit," : "") and add these actions in this order. Then name it exactly “\(StrataAutoRefresh.shortcutName)”.").font(.subheadline)
                        ForEach(Array(recipe.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(index + 1)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(step.action).font(.subheadline)
                                    if let note = step.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                                }
                            }.padding(.leading, CGFloat(step.level) * 16)
                        }
                        Button { UIPasteboard.general.string = StrataAutoRefresh.shortcutName } label: { Label("Copy the name", systemImage: "doc.on.doc") }
                    }
                } header: { Text("1. Add the Shortcut") }
                Section {
                    Button { run() } label: { Label("Run it now", systemImage: "play.circle") }.accessibilityIdentifier("vpn.setup.run")
                    Text("Allow everything it asks for, with Always Allow where offered. The automation can't ask while the iPhone is locked." + (StrataVPN.usesWireGuard ? "" : " Then do it once more with Wi-Fi off, so that it can also ask to change mobile data.")).font(.footnote).foregroundStyle(.secondary)
                } header: { Text("2. Run it once") }
                if Self.builtIn {
                    Section {
                        Link(destination: URL(string: "shortcuts://")!) { Label("Open Shortcuts", systemImage: "arrow.up.forward.app") }
                        Text("Open “\(StrataAutoRefresh.shortcutName)” to edit it and choose Automation above the list of actions. Add Time of Day and pick a time when you don't use the iPhone, such as 4:00, Every Day.").font(.footnote).foregroundStyle(.secondary)
                        if StrataVPN.usesWireGuard { Text("Then add Wi-Fi from the same list and leave it at “When Any Network is Joined”.").font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("vpn.setup.wifi") }
                    } header: { Text("3. Run it by itself") } footer: { Text("It stops at once when no refresh is due." + wifiReason) }
                } else {
                    Section {
                        Link(destination: URL(string: "shortcuts://create-automation")!) { Label("Open Shortcuts", systemImage: "arrow.up.forward.app") }
                        Text("Automation tab › + › Time of Day. Pick a time when you don't use the iPhone, such as 4:00, then Daily and Run Immediately. Choose “\(StrataAutoRefresh.shortcutName)”.").font(.footnote).foregroundStyle(.secondary)
                        if StrataVPN.usesWireGuard { Text("Then once more: Automation tab › + › Wi-Fi, Any Network, When Joining and Run Immediately, with the same Shortcut.").font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("vpn.setup.wifi") }
                    } header: { Text("3. Run it by itself") } footer: { Text("It stops at once when no refresh is due." + wifiReason) }
                }
                Section { Button("Done, I added it") { confirm() }.accessibilityIdentifier("vpn.setup.enable") } footer: {
                    if !StrataVPN.usesWireGuard { Text("An older “Set VPN” Shortcut keeps working on Wi-Fi. Turn its automation off so that you don't have two.") }
                }
                Section { EmptyView()
                } footer: {
                    Text(StrataVPN.usesWireGuard ? "WireGuard is only turned off again if the Shortcut turned it on and no JIT app uses it." : "The VPN is only turned off again if the Shortcut turned it on and no JIT app uses it. If something stops the Shortcut while mobile data is off, Strata reminds you to turn it on.")
                }
            }
            .navigationTitle("Daily Automation").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
    /// From iOS 27 on, automations are part of a Shortcut instead of having their own tab.
    static var builtIn: Bool { if #available(iOS 27, *) { true } else { false } }
    private var wifiReason: String { StrataVPN.usesWireGuard ? " On mobile data Strata can only get a refresh ready; joining Wi-Fi then finishes it." : "" }
    private struct Step { let action: String; var note: String? = nil; var level = 0 }
    private var recipe: [Step] { StrataVPN.usesWireGuard ? wireGuardRecipe : localDevRecipe }
    /// Without the steps that turn mobile data off: WireGuard pauses then.
    private let wireGuardRecipe = [
        Step(action: "Strata Refresh Gate (Text)", note: "Search for “Strata” to find this and the other Strata actions."),
        Step(action: "If", note: "Refresh Gate result · is · RUN"),
        Step(action: "Set VPN", note: "Connect · “Strata”", level: 1),
        Step(action: "Wait 4 seconds", level: 1),
        Step(action: "Get Strata Refresh Ready", note: "Add it three times in a row.", level: 1),
        Step(action: "Strata Disconnect Gate (Text)", level: 1),
        Step(action: "If", note: "Disconnect Gate result · is · RUN", level: 1),
        Step(action: "Set VPN", note: "Disconnect · “Strata”", level: 2),
        Step(action: "End If", note: "Delete the “Otherwise” that Shortcuts adds.", level: 1),
        Step(action: "End If")
    ]
    private let localDevRecipe = [
        Step(action: "Strata Refresh Gate (Text)", note: "Search for “Strata” to find this and the other Strata actions."),
        Step(action: "If", note: "Refresh Gate result · is · RUN"),
        Step(action: "LocalDevVPN: Enable", level: 1),
        Step(action: "Wait 4 seconds", level: 1),
        Step(action: "Get Strata Refresh Ready", note: "Add it three times in a row. The next step uses the last one.", level: 1),
        Step(action: "If", note: "Last Refresh Ready result · is · MOBILE", level: 1),
        Step(action: "Set Mobile Data: Off", level: 2),
        Step(action: "Wait 3 seconds", level: 2),
        Step(action: "Finish Strata Refresh", level: 2),
        Step(action: "Set Mobile Data: On", level: 2),
        Step(action: "End If", note: "Delete the “Otherwise” that Shortcuts adds.", level: 1),
        Step(action: "Strata Disconnect Gate (Text)", level: 1),
        Step(action: "If", note: "Disconnect Gate result · is · RUN", level: 1),
        Step(action: "LocalDevVPN: Disable", level: 2),
        Step(action: "End If", level: 1),
        Step(action: "End If")
    ]
    private func run() {
        LCUtils.appGroupUserDefault.set(Date().timeIntervalSince1970 + 120, forKey: "StrataRefreshRequestedUntil")
        var link = URLComponents(string: "shortcuts://run-shortcut")!
        link.queryItems = [URLQueryItem(name: "name", value: StrataAutoRefresh.shortcutName)]
        UIApplication.shared.open(link.url!)
    }
    /// A Shortcut names the app its actions come from, so the premade one only fits a Strata with the bundle ID it was made for.
    private var premadeURL: URL? {
        let folder = Bundle.main.bundleURL.appendingPathComponent("Automation"), url = folder.appendingPathComponent("Strata Auto Refresh.shortcut")
        let made = try? String(contentsOf: folder.appendingPathComponent("Strata Auto Refresh.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        return made == Bundle.main.bundleIdentifier && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
