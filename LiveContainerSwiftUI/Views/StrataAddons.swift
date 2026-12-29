import SwiftUI
import CryptoKit

// MARK: - Manifest

/// One Strata addon. The catalog ships inside Strata (covered by Strata's own signature), so only addons listed
/// here can be installed. A "guestApp" addon is an app that Strata downloads from its publisher's GitHub release,
/// checks against the release's SHA-256, signs with the user's certificate and runs inside Strata. It then behaves
/// like a built-in app: it is managed here, not in the app list, and is updated from its release.
struct StrataAddonManifest: Identifiable, Hashable {
    enum Kind: String { case guestApp }
    let id: String
    let name: String
    let subtitle: String
    let summary: String
    let category: String
    let developer: String
    let license: String
    let symbol: String
    let tint: Color
    let kind: Kind
    let bundleIdentifier: String
    /// GitHub "owner/repo"; the newest release must carry an asset whose name matches `assetPrefix` … `.ipa` and a SHA-256 digest.
    let githubRepository: String
    let assetPrefix: String
    let minimumOS: OperatingSystemVersion
    let permissions: [String]
    let warnings: [String]
    /// Game builders: Strata prepares signing for them and offers the IPAs they export (in these Documents subfolders) for the library.
    var builderExportFolders: [String]? = nil
    var requirements: String? = nil
    var isBuilder: Bool { builderExportFolders != nil }
    var sourceURL: URL { URL(string: "https://github.com/" + githubRepository)! }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum StrataAddonCatalog {
    static let all: [StrataAddonManifest] = [
        StrataAddonManifest(
            id: "wqfiles", name: "WQ Files", subtitle: "Files, app data and cache cleaner",
            summary: "Browse every app's data and shared folders, back up and restore app data, clean caches, and edit plists and SQLite files. It reaches other apps' folders with worse_query, a sandbox technique that works on iOS 26.0 to 26.7.2 and iOS 27 up to 27.3 beta 1 (Apple patched it in 27.3 beta 2).",
            category: "Utilities", developer: "kolbicz", license: "GPL-3.0", symbol: "folder.fill", tint: .blue, kind: .guestApp,
            bundleIdentifier: "cz.kolbi.wqfiles", githubRepository: "kolbicz/WQFiles", assetPrefix: "WQFiles",
            minimumOS: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
            permissions: ["Reads other apps' containers through worse_query", "Can delete files you choose; it shows what it removes first"],
            warnings: ["Uses a sandbox exploit. Apple patched it in iOS 27.3 beta 2, so it stops working after that update.", "Deleting app data can't be undone unless you made a backup in WQ Files."]
        ),
        StrataAddonManifest(
            id: "ryp0", name: "ryP0", subtitle: "App library and update tracker",
            summary: "Discover and download apps from GitHub releases and AltStore/SideStore sources, with update tracking and download progress. Installed apps open in Strata. You choose the sources you add; Strata adds none.",
            category: "Utilities", developer: "ry0 (Sami-Wali)", license: "No license published", symbol: "square.stack.3d.down.right.fill", tint: .orange, kind: .guestApp,
            bundleIdentifier: "com.ry0.ryP0", githubRepository: "Sami-Wali/ryP0", assetPrefix: "ryP0",
            minimumOS: OperatingSystemVersion(majorVersion: 17, minorVersion: 0, patchVersion: 0),
            permissions: ["Downloads files from the sources you add"],
            warnings: ["Closed source. Only add sources you trust and only install apps you're allowed to use."]
        ),
        StrataAddonManifest(
            id: "ibuilder", name: "Switch Builder", subtitle: "Build your Switch games into iPhone games, on the iPhone",
            summary: "iBuilder (by Absenti, MIT) turns a game you dumped from your own Switch (.nsp, .xci, .nsz, or .nup for Switch 2) into a native iOS game on this iPhone: it extracts the game, rewrites its ARM64 code, translates its shaders to Metal and links it with the nxnative engine. No Mac needed. Built games play inside the builder, or export as an IPA that Strata adds to your library.",
            category: "Game development", developer: "Absenti · nxnative engine by seedds", license: "MIT", symbol: "hammer.fill", tint: .red, kind: .guestApp,
            bundleIdentifier: "dev.ibuilder.app", githubRepository: "Absenti/iBuilder", assetPrefix: "GameApp",
            minimumOS: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
            permissions: ["Reads the game files and prod.keys you import into it", "Uses your signing certificate (you import it into the builder) to sign the games it builds"],
            warnings: ["Bring your own games and prod.keys dumped from your own Switch. Strata and the builder never download games, keys or firmware.", "Experimental: results differ per game. The first start of each game prepares its shaders on the phone and can take minutes.", "Large games need a lot of free storage while building."],
            builderExportFolders: ["Exports"], requirements: "iPhone 12 or later (A14+). iPhone 15 Pro or later runs BC textures natively; older chips use the slower no-BC path."
        ),
        StrataAddonManifest(
            id: "nusanx", name: "NusaNX", subtitle: "On-device Switch to iOS converter (beta)",
            summary: "NusaNX converts Switch game dumps (.nsp, .xci, .nup) into standalone iOS apps on the device, with on-device Metal shader translation. Closed beta: an alternative to Switch Builder for comparing results.",
            category: "Game development", developer: "optimalabsistem", license: "Closed source", symbol: "cpu.fill", tint: .teal, kind: .guestApp,
            bundleIdentifier: "com.nusanx.studio", githubRepository: "optimalabsistem/NusaNX", assetPrefix: "NusaNX",
            minimumOS: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
            permissions: ["Reads the game files and prod.keys you import into it"],
            warnings: ["Closed source beta: some shaders and textures may appear black.", "Bring your own games and prod.keys."],
            builderExportFolders: ["", "Exports", "Output"], requirements: "iPhone 15 Pro or later (A17 Pro+)."
        ),
    ]
    static func manifest(forBundleID id: String?) -> StrataAddonManifest? { all.first { $0.bundleIdentifier == id } }
}

// MARK: - Manager

struct StrataAddonRelease: Equatable {
    let version: String
    let downloadURL: URL
    let sha256: String
    let size: Int64
}

@MainActor final class StrataAddonManager: ObservableObject {
    static let shared = StrataAddonManager()
    private static let registryKey = "StrataAddons"

    enum Phase: Equatable { case idle, checking, downloading(Double), verifying, installing, removing }
    @Published private(set) var phase: [String: Phase] = [:]
    @Published private(set) var latest: [String: StrataAddonRelease] = [:]
    @Published var message: [String: String] = [:]
    @Published private(set) var registry: [String: [String: String]] = (LCUtils.appGroupUserDefault.dictionary(forKey: registryKey) as? [String: [String: String]]) ?? [:]

    /// Bundle IDs of installed addons; the classic app list hides them because they live in Addons.
    nonisolated static func installedBundleIDs() -> Set<String> {
        let registry = (LCUtils.appGroupUserDefault.dictionary(forKey: registryKey) as? [String: [String: String]]) ?? [:]
        return Set(registry.values.compactMap { $0["bundleID"] })
    }
    nonisolated static func isAddon(_ app: LCAppModel) -> Bool {
        guard let id = app.appInfo.bundleIdentifier() else { return false }
        return installedBundleIDs().contains(id) && StrataAddonCatalog.manifest(forBundleID: id) != nil
    }

    func app(for addon: StrataAddonManifest) -> LCAppModel? {
        let model = DataManager.shared.model
        return (model.apps + model.hiddenApps).first { $0.appInfo.bundleIdentifier() == addon.bundleIdentifier }
    }
    func installedVersion(_ addon: StrataAddonManifest) -> String? {
        guard app(for: addon) != nil else { return nil }
        return registry[addon.id]?["version"] ?? app(for: addon)?.appInfo.version()
    }
    func updateAvailable(_ addon: StrataAddonManifest) -> Bool {
        guard let installed = installedVersion(addon), let release = latest[addon.id] else { return false }
        return release.version != installed && release.sha256 != registry[addon.id]?["sha256"]
    }
    func isCompatible(_ addon: StrataAddonManifest) -> Bool { ProcessInfo.processInfo.isOperatingSystemAtLeast(addon.minimumOS) }

    func checkForUpdates() async {
        for addon in StrataAddonCatalog.all { await fetchLatest(addon) }
    }

    @discardableResult private func fetchLatest(_ addon: StrataAddonManifest) async -> StrataAddonRelease? {
        if phase[addon.id] == nil || phase[addon.id] == .idle { phase[addon.id] = .checking }
        defer { if phase[addon.id] == .checking { phase[addon.id] = .idle } }
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(addon.githubRepository)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Strata", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let assets = json["assets"] as? [[String: Any]] else {
                throw StrataAddonError("GitHub didn't return a release for \(addon.name).")
            }
            guard let asset = assets.first(where: { ($0["name"] as? String).map { $0.hasPrefix(addon.assetPrefix) && $0.hasSuffix(".ipa") } ?? false }),
                  let link = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)), link.scheme == "https",
                  let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") else {
                throw StrataAddonError("The latest \(addon.name) release has no IPA with a SHA-256 checksum, so Strata won't install it.")
            }
            let release = StrataAddonRelease(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV")), downloadURL: link,
                                             sha256: String(digest.dropFirst(7)).lowercased(), size: (asset["size"] as? NSNumber)?.int64Value ?? 0)
            latest[addon.id] = release
            return release
        } catch {
            message[addon.id] = error.localizedDescription
            return nil
        }
    }

    func install(_ addon: StrataAddonManifest) async {
        guard phase[addon.id] == nil || phase[addon.id] == .idle || phase[addon.id] == .checking else { return }
        message[addon.id] = nil
        guard isCompatible(addon) else { message[addon.id] = "\(addon.name) needs iOS \(addon.minimumOS.majorVersion) or later."; return }
        guard LCSharedUtils.certificatePassword() != nil else {
            message[addon.id] = "Sign in first (Settings → Apple Account & Signing), so Strata has a signing certificate. Strata signs addons with it."; return
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("StrataAddon-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: work); phase[addon.id] = .idle }
        do {
            guard let release = await fetchLatest(addon) else { return }
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            phase[addon.id] = .downloading(0)
            let ipa = try await download(release.downloadURL, to: work.appendingPathComponent("addon.ipa")) { [weak self] fraction in
                Task { @MainActor in self?.phase[addon.id] = .downloading(fraction) }
            }
            phase[addon.id] = .verifying
            let hash = try Self.sha256(of: ipa)
            guard hash == release.sha256 else {
                throw StrataAddonError("The download doesn't match the release's SHA-256 checksum, so it wasn't installed.")
            }
            phase[addon.id] = .installing
            try await installIPA(ipa, addon: addon, work: work)
            var entry = ["bundleID": addon.bundleIdentifier, "version": release.version, "sha256": release.sha256]
            entry["installedAt"] = ISO8601DateFormatter().string(from: Date())
            registry[addon.id] = entry
            LCUtils.appGroupUserDefault.set(registry, forKey: Self.registryKey)
            message[addon.id] = "\(addon.name) \(release.version) installed."
        } catch {
            message[addon.id] = error.localizedDescription
        }
    }

    private func installIPA(_ ipa: URL, addon: StrataAddonManifest, work: URL) async throws {
        let warning = try await Self.installGuestIPA(ipa, expectedBundleID: addon.bundleIdentifier, label: addon.name, work: work)
        if addon.isBuilder, let app = app(for: addon) { _ = Self.installProvisioningProfile(into: app) }
        if let warning { message[addon.id] = warning }
    }

    /// Installs (or replaces, keeping its data) a guest app from an IPA. Returns a signing warning, if any.
    @discardableResult static func installGuestIPA(_ ipa: URL, expectedBundleID: String?, label: String, work: URL) async throws -> String? {
        let fm = FileManager.default
        let addon = (name: label, bundleIdentifier: expectedBundleID ?? "")
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let progress = Progress.discreteProgress(totalUnitCount: 100)
        let status = await Task.detached { extract(ipa.path, unpacked.path, progress) }.value
        guard status == 0 else { throw StrataAddonError("The \(addon.name) IPA couldn't be unpacked.") }
        let payload = unpacked.appendingPathComponent("Payload", isDirectory: true)
        guard let bundleName = try fm.contentsOfDirectory(atPath: payload.path).first(where: { $0.hasSuffix(".app") }),
              let candidate = LCAppInfo(bundlePath: payload.appendingPathComponent(bundleName).path) else {
            throw StrataAddonError("The \(addon.name) IPA has no app inside.")
        }
        guard let bundleID = candidate.bundleIdentifier(), expectedBundleID == nil || bundleID == expectedBundleID else {
            throw StrataAddonError("The IPA is \(candidate.bundleIdentifier() ?? "unknown"), not \(addon.bundleIdentifier). Nothing was installed.")
        }
        let shared = DataManager.shared.model
        let previous = (shared.apps + shared.hiddenApps).first { $0.appInfo.bundleIdentifier() == bundleID }
        let relative = previous?.appInfo.relativeBundlePath ?? "\(bundleID.sanitizeNonACSII()).app"
        let destination = (previous?.uiIsShared == true ? LCPath.lcGroupBundlePath : LCPath.bundlePath).appendingPathComponent(relative)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: payload.appendingPathComponent(bundleName), to: destination)
        guard let info = LCAppInfo(bundlePath: destination.path) else { throw StrataAddonError("Strata couldn't read the installed \(addon.name).") }
        info.relativeBundlePath = relative
        var signError: String?
        var signed = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            info.patchExecAndSignIfNeed(completionHandler: { success, error in
                signed = success; signError = error; continuation.resume()
            }, progressHandler: { _ in }, forceSign: false)
        }
        if !signed { try? fm.removeItem(at: destination); throw StrataAddonError(signError ?? "Signing \(addon.name) failed.") }
        if let previous { LCAppModel.copy(fromApp: previous, toAppInfo: info) } else { info.spoofSDKVersion = true }
        info.installationDate = Date.now
        let model = LCAppModel(appInfo: info)
        if let previous {
            shared.apps.removeAll { $0 == previous }; shared.hiddenApps.removeAll { $0 == previous }
        }
        shared.apps.append(model)
        if previous == nil, let schemes = info.urlSchemes(), schemes.count > 0 {
            UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes").addObjects(from: schemes as! [Any])
        }
        return signError
    }

    /// Builders sign the games they build with the certificate the user imports into them, which also needs the
    /// provisioning profile of the app they run in. Inside Strata that is Strata's own profile (same team and certificate).
    @discardableResult static func installProvisioningProfile(into app: LCAppModel) -> Bool {
        guard let source = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let bundle = app.appInfo.bundlePath() else { return false }
        let destination = URL(fileURLWithPath: bundle).appendingPathComponent("embedded.mobileprovision")
        try? FileManager.default.removeItem(at: destination)
        return (try? FileManager.default.copyItem(at: source, to: destination)) != nil
    }

    /// The addon's Documents folder (its selected data container inside Strata).
    func documents(of addon: StrataAddonManifest) -> URL? {
        guard let app = app(for: addon), let folder = app.uiSelectedContainer?.folderName ?? app.appInfo.containers.first?.folderName else { return nil }
        return LCPath.dataPath.appendingPathComponent(folder).appendingPathComponent("Documents", isDirectory: true)
    }

    func remove(_ addon: StrataAddonManifest, deleteData: Bool) {
        guard let app = app(for: addon) else { registry[addon.id] = nil; LCUtils.appGroupUserDefault.set(registry, forKey: Self.registryKey); return }
        phase[addon.id] = .removing
        defer { phase[addon.id] = .idle }
        do {
            let containers = app.appInfo.containers
            if let path = app.appInfo.bundlePath() { try FileManager.default.removeItem(atPath: path) }
            let shared = DataManager.shared.model
            shared.apps.removeAll { $0 == app }; shared.hiddenApps.removeAll { $0 == app }
            if deleteData {
                for container in containers {
                    try? FileManager.default.removeItem(at: LCPath.dataPath.appendingPathComponent(container.folderName))
                    LCUtils.removeAppKeychain(dataUUID: container.folderName)
                    shared.appDataFolderNames.removeAll { $0 == container.folderName }
                }
            }
            registry[addon.id] = nil
            LCUtils.appGroupUserDefault.set(registry, forKey: Self.registryKey)
            message[addon.id] = deleteData ? "\(addon.name) and its data were removed." : "\(addon.name) was removed. Its data is kept for a reinstall."
        } catch { message[addon.id] = error.localizedDescription }
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func download(_ url: URL, to destination: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var observation: NSKeyValueObservation?
            let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                observation?.invalidate()
                if let error { continuation.resume(throwing: error); return }
                guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    continuation.resume(throwing: StrataAddonError("The download failed.")); return
                }
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: location, to: destination)
                    continuation.resume(returning: destination)
                } catch { continuation.resume(throwing: error) }
            }
            observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
            task.resume()
        }
    }
}

struct StrataAddonError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

// MARK: - Views

struct StrataAddonsView: View {
    @ObservedObject private var manager = StrataAddonManager.shared
    @ObservedObject private var sharedModel = DataManager.shared.model
    var body: some View {
        List {
            Section {
                Text("Addons add tools to Strata. Each one comes from its publisher's GitHub release, is checked against the release's SHA-256, signed with your certificate and runs inside Strata like a built-in app.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            let installed = StrataAddonCatalog.all.filter { manager.installedVersion($0) != nil }
            if !installed.isEmpty {
                Section("Installed") { ForEach(installed) { row($0) } }
            }
            let available = StrataAddonCatalog.all.filter { manager.installedVersion($0) == nil }
            if !available.isEmpty {
                Section("Available") { ForEach(available) { row($0) } }
            }
        }
        .navigationTitle("Addons")
        .task { await manager.checkForUpdates() }
        .refreshable { await manager.checkForUpdates() }
    }
    private func row(_ addon: StrataAddonManifest) -> some View {
        NavigationLink { StrataAddonDetailView(addon: addon) } label: {
            HStack(spacing: 12) {
                StrataAddonIcon(addon: addon, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(addon.name).font(.headline)
                    Text(addon.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    StrataAddonStatus(addon: addon).font(.caption)
                }
            }.padding(.vertical, 4)
        }.accessibilityIdentifier("addon.row." + addon.id)
    }
}

struct StrataAddonIcon: View {
    let addon: StrataAddonManifest
    let size: CGFloat
    @ObservedObject private var manager = StrataAddonManager.shared
    var body: some View {
        Group {
            if let icon = manager.app(for: addon)?.appInfo.iconIsDarkIcon(false) {
                Image(uiImage: icon).resizable()
            } else {
                ZStack {
                    LinearGradient(colors: [addon.tint.opacity(0.75), addon.tint], startPoint: .top, endPoint: .bottom)
                    Image(systemName: addon.symbol).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }
}

struct StrataAddonStatus: View {
    let addon: StrataAddonManifest
    @ObservedObject private var manager = StrataAddonManager.shared
    var body: some View {
        switch manager.phase[addon.id] ?? .idle {
        case .downloading(let fraction): Text("Downloading \(Int(fraction * 100))%").foregroundStyle(.blue)
        case .verifying: Text("Checking SHA-256…").foregroundStyle(.blue)
        case .installing: Text("Signing and installing…").foregroundStyle(.blue)
        case .removing: Text("Removing…").foregroundStyle(.secondary)
        case .checking, .idle:
            if let version = manager.installedVersion(addon) {
                if manager.updateAvailable(addon), let latest = manager.latest[addon.id] { Text("Update available: \(latest.version)").foregroundStyle(.orange) }
                else { Text("Installed · \(version)").foregroundStyle(.green) }
            } else if !manager.isCompatible(addon) {
                Text("Needs iOS \(addon.minimumOS.majorVersion)+").foregroundStyle(.secondary)
            } else if let latest = manager.latest[addon.id] {
                Text("\(latest.version) · \(ByteCountFormatter.string(fromByteCount: latest.size, countStyle: .file))").foregroundStyle(.secondary)
            } else { Text(addon.category).foregroundStyle(.secondary) }
        }
    }
}

struct StrataAddonDetailView: View {
    let addon: StrataAddonManifest
    @ObservedObject private var manager = StrataAddonManager.shared
    @State private var confirmRemove = false
    private var busy: Bool { switch manager.phase[addon.id] ?? .idle { case .idle, .checking: return false; default: return true } }
    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    StrataAddonIcon(addon: addon, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(addon.name).font(.title2.bold())
                        Text(addon.developer).foregroundStyle(.secondary)
                        StrataAddonStatus(addon: addon).font(.footnote)
                    }
                }.padding(.vertical, 6)
                actions
                if let text = manager.message[addon.id] { Text(text).font(.footnote).textSelection(.enabled) }
            }
            Section("About") { Text(addon.summary) }
            if addon.isBuilder && manager.installedVersion(addon) != nil { StrataBuilderTools(addon: addon) }
            if !addon.warnings.isEmpty {
                Section("Before you install") {
                    ForEach(addon.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.subheadline) }
                }
            }
            Section("Access") { ForEach(addon.permissions, id: \.self) { Label($0, systemImage: "lock.open") .font(.subheadline) } }
            Section("Information") {
                info("Category", addon.category)
                if let requirements = addon.requirements { info("Needs", requirements) }
                info("License", addon.license)
                info("Bundle ID", addon.bundleIdentifier)
                if let latest = manager.latest[addon.id] {
                    info("Latest release", latest.version)
                    info("SHA-256", String(latest.sha256.prefix(16)) + "…")
                }
                Link(destination: addon.sourceURL) { Label("Publisher's page", systemImage: "arrow.up.right.square") }
            }
        }
        .navigationTitle(addon.name).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove \(addon.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove, keep its data") { manager.remove(addon, deleteData: false) }
            Button("Remove with its data", role: .destructive) { manager.remove(addon, deleteData: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Deleting its data can't be undone.") }
    }
    @ViewBuilder private var actions: some View {
        if manager.installedVersion(addon) != nil {
            if let app = manager.app(for: addon) {
                Button { Task { try? await app.runApp() } } label: { Label("Open", systemImage: "play.fill") }.disabled(busy).accessibilityIdentifier("addon.open")
            }
            if manager.updateAvailable(addon) {
                Button { Task { await manager.install(addon) } } label: { Label("Update to \(manager.latest[addon.id]?.version ?? "")", systemImage: "arrow.down.circle") }.disabled(busy)
            }
            Button(role: .destructive) { confirmRemove = true } label: { Label("Remove", systemImage: "trash") }.disabled(busy).accessibilityIdentifier("addon.remove")
        } else {
            Button { Task { await manager.install(addon) } } label: { Label("Install", systemImage: "arrow.down.circle.fill") }
                .disabled(busy || !manager.isCompatible(addon)).accessibilityIdentifier("addon.install")
        }
    }
    private func info(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled) }
    }
}

// MARK: - Builder tools

/// What Strata does for a game builder: lets it sign games for playing inside it, and adds the games it exports
/// to Strata's library as apps that run inside Strata (no separate install, no extra App ID).
struct StrataBuilderTools: View {
    let addon: StrataAddonManifest
    @ObservedObject private var manager = StrataAddonManager.shared
    @State private var exports: [URL] = []
    @State private var status = ""
    @State private var busy: URL?
    @State private var certificateFile = false
    var body: some View {
        Section {
            Button { prepareSigning() } label: { Label("Prepare signing for Play", systemImage: "signature") }.accessibilityIdentifier("builder.signing")
            if certificateFile {
                Button(role: .destructive) { removeCertificateFile() } label: { Label("Delete the certificate file", systemImage: "trash") }
            }
        } header: { Text("Play inside the builder") } footer: {
            Text("Copies Strata's provisioning profile into the builder and puts your certificate in its Documents as Strata-Certificate.p12, with the password on the clipboard for 2 minutes. In the builder: Settings → Certificate (.p12) → choose Strata-Certificate.p12 and paste the password. Then delete the file here. Builds are then signed to play inside the builder.")
        }
        Section {
            if exports.isEmpty {
                Text("No exported games yet. In the builder, open a built game and choose Export as .ipa (Full). It appears here.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(exports, id: \.self) { file in
                HStack {
                    VStack(alignment: .leading) {
                        Text(file.deletingPathExtension().lastPathComponent).lineLimit(2)
                        Text(ByteCountFormatter.string(fromByteCount: Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if busy == file { ProgressView() } else {
                        Button("Add") { Task { await add(file) } }.buttonStyle(.bordered).disabled(busy != nil)
                    }
                }
            }
            Button { scan() } label: { Label("Look again", systemImage: "arrow.clockwise") }
            if !status.isEmpty { Text(status).font(.footnote).textSelection(.enabled) }
        } header: { Text("Built games") } footer: {
            Text("Adding a game installs it into Strata like your other apps: it runs inside Strata with Strata's memory, JIT and switcher, needs no App ID and is refreshed with Strata. A Light export keeps its game files beside the IPA; export Full to add it here.")
        }
        .onAppear { scan() }
    }

    private func scan() {
        guard let documents = manager.documents(of: addon) else { exports = []; return }
        let fm = FileManager.default
        var found: [URL] = []
        for folder in addon.builderExportFolders ?? [] {
            let dir = folder.isEmpty ? documents : documents.appendingPathComponent(folder, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.lowercased().hasSuffix(".ipa") {
                found.append(dir.appendingPathComponent(name))
            }
        }
        exports = Array(Set(found)).sorted { $0.lastPathComponent < $1.lastPathComponent }
        certificateFile = fm.fileExists(atPath: documents.appendingPathComponent("Strata-Certificate.p12").path)
    }

    private func prepareSigning() {
        guard let app = manager.app(for: addon), let documents = manager.documents(of: addon) else { status = "Open the builder once first so Strata can find its Documents."; return }
        guard let data = LCUtils.certificateData(), let password = LCSharedUtils.certificatePassword() else {
            status = "Strata has no signing certificate yet. Settings → Run Setup Again → Apple Account."; return
        }
        guard StrataAddonManager.installProvisioningProfile(into: app) else { status = "This Strata install has no provisioning profile to share."; return }
        do {
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            try data.write(to: documents.appendingPathComponent("Strata-Certificate.p12"), options: [.atomic, .completeFileProtection])
            UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: password]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            status = password.isEmpty ? "Ready. The certificate has no password: leave the password empty in the builder." : "Ready. The password is on the clipboard for 2 minutes."
        } catch { status = error.localizedDescription }
        scan()
    }

    private func removeCertificateFile() {
        guard let documents = manager.documents(of: addon) else { return }
        try? FileManager.default.removeItem(at: documents.appendingPathComponent("Strata-Certificate.p12"))
        status = "Certificate file deleted."
        scan()
    }

    private func add(_ file: URL) async {
        busy = file
        defer { busy = nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("StrataBuilt-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let name = file.deletingPathExtension().lastPathComponent
            let warning = try await StrataAddonManager.installGuestIPA(file, expectedBundleID: nil, label: name, work: work)
            status = "\(name) was added to your library." + (warning.map { " " + $0 } ?? "") + " You can delete the IPA in the builder to free space."
        } catch { status = error.localizedDescription }
    }
}
