import SwiftUI

/// Uninstalling an app from the Home Screen. Same steps as Manage Apps, asked once instead of twice.
@MainActor enum StrataUninstall {
    /// Apps shared with other LiveContainers and Strata's own tiles can't be removed here, as in Manage Apps.
    static func allowed(_ app: LCAppModel) -> Bool {
        !(app.appInfo is StrataPhoneAppInfo) && !(app.appInfo is BuiltInSideStoreAppInfo) && !app.uiIsShared && !app.appInfo.isShared && app.appInfo.bundlePath() != nil
    }
    static func remove(_ app: LCAppModel, deleteData: Bool) throws {
        guard allowed(app), let bundle = app.appInfo.bundlePath() else { throw CocoaError(.fileNoSuchFile) }
        let containers = app.appInfo.containers
        if app.isAppRunning || app.isSigningInProgress || containers.contains(where: { MultitaskManager.isUsing(container: $0.folderName) }) {
            throw "“\(LiveBoardAppCustomization.shared.name(app))” is open. Close it, then uninstall it."
        }
        try FileManager.default.removeItem(atPath: bundle)
        let model = DataManager.shared.model
        model.apps.removeAll { $0 == app }
        model.hiddenApps.removeAll { $0 == app }
        model.arm32EmuApps.removeAll { $0 == app }
        guard deleteData else { return }
        for container in containers {
            let folder = container.folderName
            guard !folder.isEmpty else { continue }
            let url = LCPath.dataPath.appendingPathComponent(folder)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            LCUtils.removeAppKeychain(dataUUID: folder)
            model.appDataFolderNames.removeAll { $0 == folder }
        }
    }
}

struct StrataUninstallPrompt: ViewModifier {
    @Binding var app: LCAppModel?
    @State private var error: String?
    func body(content: Content) -> some View {
        content
            .alert("Uninstall “\(app.map { LiveBoardAppCustomization.shared.name($0) } ?? "")”?", isPresented: Binding(get: { app != nil }, set: { if !$0 { app = nil } }), presenting: app) { app in
                Button("Uninstall and Delete Data", role: .destructive) { remove(app, deleteData: true) }
                if !app.appInfo.containers.isEmpty { Button("Uninstall, Keep Data") { remove(app, deleteData: false) } }
                Button("Cancel", role: .cancel) { }
            } message: { _ in Text("Deleting its data also removes saved games and sign-ins. This can’t be undone.") }
            .background(Color.clear.alert("Uninstall", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") })
    }
    private func remove(_ app: LCAppModel, deleteData: Bool) {
        do { try StrataUninstall.remove(app, deleteData: deleteData) } catch { let text = error.localizedDescription; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.error = text } }
    }
}
