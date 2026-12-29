import SwiftUI

extension Notification.Name { static let strataArtworkChanged = Notification.Name("StrataArtworkChanged") }

/// Game artwork from steamgriddb.com. Every user needs their own free API key; it is kept in this iPhone's Keychain.
struct StrataSteamGridDB {
    struct Game: Decodable, Identifiable, Hashable { let id: Int; let name: String; let release_date: Double? }
    struct Art: Decodable, Identifiable {
        struct Author: Decodable { let name: String? }
        let id: Int; let url: URL; let thumb: URL; let width: Double?; let height: Double?; let author: Author?
    }
    enum Shape: String {
        case square, wide, portrait, background, icon
        var title: String { switch self { case .square: return "Square covers"; case .wide: return "Wide covers"; case .portrait: return "Posters"; case .background: return "Backgrounds"; case .icon: return "Icons" } }
        var endpoint: String { switch self { case .background: return "heroes"; case .icon: return "icons"; default: return "grids" } }
        /// Sizes SteamGridDB offers for this shape.
        var dimensions: String? { switch self { case .square: return "1024x1024,512x512"; case .wide: return "920x430,460x215"; case .portrait: return "600x900,660x930,342x482"; case .background, .icon: return nil } }
        var ratio: CGFloat { switch self { case .square, .icon: return 1; case .wide: return 920.0 / 430; case .portrait: return 2.0 / 3; case .background: return 1920.0 / 620 } }
        func fits(_ art: Art) -> Bool {
            guard let w = art.width, let h = art.height, w > 0, h > 0 else { return true }
            let value = w / h
            switch self { case .square, .icon: return abs(value - 1) < 0.08; case .wide: return value > 1.3; case .portrait: return value < 0.85; case .background: return value > 1.3 }
        }
        /// The shape an interface shows for one of its artwork slots.
        static func of(_ kind: LiveBoardArtworkStore.Kind, mode: String) -> Shape {
            switch kind { case .background: return .background; case .portrait: return .portrait; case .cover: return mode == "bigPicture" ? .wide : .square }
        }
    }
    private struct Reply<T: Decodable>: Decodable { let success: Bool?; let data: T?; let errors: [String]? }
    private static let account = "steamgriddb"
    static var key: String? {
        get { StrataRefreshKeychain.read(account)?["key"].flatMap { String(data: $0, encoding: .utf8) } }
        set {
            let value = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if value.isEmpty { StrataRefreshKeychain.remove(account) } else { StrataRefreshKeychain.write(account, ["key": Data(value.utf8)]) }
        }
    }
    private static func request<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> (T?, Int) {
        guard let key else { throw "Add your SteamGridDB key first." }
        var parts = URLComponents(string: "https://www.steamgriddb.com/api/v2/" + path)!
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!, timeoutInterval: 20)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = try? JSONDecoder().decode(Reply<T>.self, from: data)
        switch status {
        case 200..<300:
            guard let reply else { throw "SteamGridDB sent an answer Strata can’t read. Try again later." }
            return (reply.data, status)
        case 400, 404: return (nil, status)
        case 401, 403: throw "SteamGridDB didn’t accept the key. Make a new one and enter it again."
        case 429: throw "SteamGridDB is limiting requests. Wait a few minutes, then try again."
        default: throw reply?.errors?.first ?? "SteamGridDB isn’t answering (error \(status)). Try again later."
        }
    }
    static func games(_ name: String) async throws -> [Game] {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var allowed = CharacterSet.urlPathAllowed; allowed.remove(charactersIn: "/?#;")
        guard !text.isEmpty, let path = text.addingPercentEncoding(withAllowedCharacters: allowed) else { return [] }
        let (list, _): ([Game]?, Int) = try await request("search/autocomplete/" + path)
        return list ?? []
    }
    static func art(_ game: Int, shape: Shape, page: Int = 0) async throws -> [Art] {
        var query = [URLQueryItem(name: "types", value: "static"), URLQueryItem(name: "nsfw", value: "false"), URLQueryItem(name: "humor", value: "false")]
        if page > 0 { query.append(URLQueryItem(name: "page", value: String(page))) }
        let path = "\(shape.endpoint)/game/\(game)"
        if let dimensions = shape.dimensions {
            let (list, status): ([Art]?, Int) = try await request(path, query: query + [URLQueryItem(name: "dimensions", value: dimensions)])
            if status != 400 { return (list ?? []).filter(shape.fits) }
        }
        let (list, _): ([Art]?, Int) = try await request(path, query: query)
        return (list ?? []).filter(shape.fits)
    }
    /// Downloads one image. Addresses outside SteamGridDB are refused, and the key is never sent along.
    static func image(_ url: URL) async throws -> UIImage {
        guard url.scheme == "https", let host = url.host?.lowercased(), host == "steamgriddb.com" || host.hasSuffix(".steamgriddb.com") else { throw "SteamGridDB sent an unexpected image address." }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 40))
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 40_000_000, let image = UIImage(data: data) else { throw "The image couldn’t be downloaded." }
        return image
    }

    // MARK: Matching names
    static func plain(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
        return String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }).split(separator: " ").joined(separator: " ")
    }
    /// The game to use without asking, only when the names agree.
    static func sureMatch(_ name: String, in games: [Game]) -> Game? {
        let wanted = plain(name); guard wanted.count > 1 else { return nil }
        if let same = games.first(where: { plain($0.name) == wanted }) { return same }
        return games.first { game in
            let other = plain(game.name), short = wanted.count < other.count ? wanted : other, long = wanted.count < other.count ? other : wanted
            return short.count >= 5 && (long + " ").hasPrefix(short + " ")
        }
    }
}

/// Where to get the key, and a field for it.
struct StrataSteamGridDBKeyForm: View {
    let saved: () -> Void
    @State private var text = ""
    private func save() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        StrataSteamGridDB.key = text; text = ""; saved()
    }
    var body: some View {
        Section {
            Link(destination: URL(string: "https://www.steamgriddb.com/profile/preferences/api")!) { Label("Get a free key", systemImage: "safari") }
            SecureField("Paste the key", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(save).accessibilityIdentifier("sgdb.key")
            Button("Save Key", action: save).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("sgdb.save")
        } header: { Text("Connect SteamGridDB") } footer: {
            Text("Sign in on steamgriddb.com, open Preferences › API and generate a key. It stays in this device’s Keychain. Strata sends the names you search for to SteamGridDB.")
        }
    }
}

/// Picks one image: from SteamGridDB, or from Photos as before.
struct StrataArtworkPicker: View {
    let name: String
    let shape: StrataSteamGridDB.Shape
    let completion: (UIImage?) -> Void
    @State private var hasKey = StrataSteamGridDB.key != nil
    @State private var query = ""
    @State private var games: [StrataSteamGridDB.Game] = []
    @State private var game: StrataSteamGridDB.Game?
    @State private var art: [StrataSteamGridDB.Art] = []
    @State private var page = 0
    @State private var more = false
    @State private var loading = false
    @State private var saving: Int?
    @State private var message: String?
    @State private var photos = false
    @State private var token = UUID()
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: shape == .background ? 260 : shape == .wide ? 170 : 105), spacing: 12)] }
    var body: some View {
        NavigationView {
            Form {
                if hasKey {
                    Section {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField("Game name", text: $query).submitLabel(.search).autocorrectionDisabled().onSubmit { search() }.accessibilityIdentifier("artwork.search")
                            if loading { ProgressView() }
                        }
                        if games.count > 1 {
                            Picker("Game", selection: Binding(get: { game }, set: { game = $0; load() })) {
                                ForEach(games) { item in Text(label(item)).tag(Optional(item)) }
                            }
                        }
                    } header: { Text("SteamGridDB") }
                    Section {
                        if let message { Text(message).font(.subheadline).foregroundStyle(.secondary) }
                        if !art.isEmpty {
                            LazyVGrid(columns: columns, spacing: 12) { ForEach(art) { item in tile(item) } }.padding(.vertical, 6)
                            if more { Button("Show More") { page += 1; load(append: true) }.disabled(loading) }
                        }
                    } header: { Text(shape.title) } footer: { if !art.isEmpty { Text("Made and shared by the people named under each image.") } }
                } else {
                    StrataSteamGridDBKeyForm { hasKey = StrataSteamGridDB.key != nil; search() }
                }
            }
            .navigationTitle("Artwork").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { completion(nil) } }
                ToolbarItem(placement: .primaryAction) { Button("Photos") { photos = true }.accessibilityLabel("Choose from Photos").accessibilityIdentifier("artwork.photos") }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { if query.isEmpty { query = name; if hasKey { search() } } }
        .sheet(isPresented: $photos) { LiveBoardWallpaperPicker { image in photos = false; if let image { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { completion(image) } } } }
    }
    private func label(_ game: StrataSteamGridDB.Game) -> String {
        guard let date = game.release_date, date > 0 else { return game.name }
        return game.name + " (" + String(Calendar.current.component(.year, from: Date(timeIntervalSince1970: date))) + ")"
    }
    private func tile(_ item: StrataSteamGridDB.Art) -> some View {
        Button { choose(item) } label: {
            VStack(spacing: 4) {
                Color(.secondarySystemFill).aspectRatio(shape.ratio, contentMode: .fit)
                    .overlay { AsyncImage(url: item.thumb) { $0.resizable().scaledToFill() } placeholder: { ProgressView() } }
                    .overlay { if saving == item.id { ZStack { Color.black.opacity(0.5); ProgressView().tint(.white) } } }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(item.author?.name ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }.buttonStyle(.plain).disabled(saving != nil).accessibilityLabel("Use artwork by " + (item.author?.name ?? "unknown"))
    }
    private func search() {
        let current = UUID(); token = current; loading = true; message = nil; art = []
        Task {
            do {
                let found = try await StrataSteamGridDB.games(query)
                guard token == current else { return }
                games = found; game = StrataSteamGridDB.sureMatch(query, in: found) ?? found.first
                if game == nil { loading = false; message = "No game found. Try a shorter or the full official name." } else { load() }
            } catch { guard token == current else { return }; fail(error) }
        }
    }
    private func load(append: Bool = false) {
        guard let game else { return }
        let current = UUID(); token = current; loading = true; message = nil
        if !append { page = 0; art = [] }
        Task {
            do {
                let found = try await StrataSteamGridDB.art(game.id, shape: shape, page: page)
                guard token == current else { return }
                let known = Set(art.map(\.id)); let fresh = found.filter { !known.contains($0.id) }
                art += fresh; more = fresh.count >= 20; loading = false
                if art.isEmpty { message = "SteamGridDB has no \(shape.title.lowercased()) for this game." }
            } catch { guard token == current else { return }; fail(error) }
        }
    }
    private func fail(_ error: Error) { loading = false; message = error.localizedDescription; if message?.contains("didn’t accept the key") == true { hasKey = false } }
    private func choose(_ item: StrataSteamGridDB.Art) {
        saving = item.id
        Task { do { completion(try await StrataSteamGridDB.image(item.url)) } catch { saving = nil; message = error.localizedDescription } }
    }
}

/// Fills every empty artwork slot of the chosen apps, in all interfaces.
@MainActor final class StrataArtworkFiller: ObservableObject {
    static let shared = StrataArtworkFiller()
    struct Row: Identifiable { let id: String; let name: String; var status: String; var ok: Bool? }
    @Published private(set) var rows: [Row] = []
    @Published private(set) var running = false
    @Published private(set) var done = 0
    @Published var error: String?
    private var task: Task<Void, Never>?
    static let slots: [(mode: String, kind: LiveBoardArtworkStore.Kind)] = [("switchboard", .cover), ("cinematic", .cover), ("cinematic", .background), ("bigPicture", .cover), ("bigPicture", .portrait), ("bigPicture", .background)]
    func cancel() { task?.cancel() }
    func start(_ apps: [LCAppModel]) {
        guard !running, !apps.isEmpty else { return }
        running = true; done = 0; error = nil
        rows = apps.map { Row(id: liveBoardAppKey($0), name: LiveBoardAppCustomization.shared.name($0), status: "Waiting", ok: nil) }
        let store = LiveBoardArtworkStore()
        task = Task {
            for index in rows.indices {
                if Task.isCancelled { break }
                do {
                    let result = try await fill(rows[index], store: store)
                    rows[index].status = result.0; rows[index].ok = result.1
                } catch is CancellationError { break }
                catch let failure as URLError where failure.code == .cancelled { break }
                catch { self.error = error.localizedDescription; break }
                done += 1
            }
            for index in rows.indices where rows[index].ok == nil { rows[index].status = "Not done" }
            running = false
            NotificationCenter.default.post(name: .strataArtworkChanged, object: nil)
        }
    }
    private func fill(_ row: Row, store: LiveBoardArtworkStore) async throws -> (String, Bool) {
        let empty = Self.slots.filter { !store.hasArtwork(for: row.id, kind: $0.kind, mode: $0.mode) }
        guard !empty.isEmpty else { return ("Already complete", true) }
        guard let game = StrataSteamGridDB.sureMatch(row.name, in: try await StrataSteamGridDB.games(row.name)) else { return ("No sure match. Choose its artwork yourself.", false) }
        var images: [StrataSteamGridDB.Shape: UIImage] = [:], added = 0
        for slot in empty {
            try Task.checkCancellation()
            let shape = StrataSteamGridDB.Shape.of(slot.kind, mode: slot.mode)
            if images[shape] == nil, let first = try await StrataSteamGridDB.art(game.id, shape: shape).first { images[shape] = try? await StrataSteamGridDB.image(first.url) }
            if let image = images[shape] { try store.save(image, for: row.id, kind: slot.kind, mode: slot.mode); added += 1 }
        }
        return added == 0 ? ("“\(game.name)” has no artwork", false) : (added == empty.count ? game.name : "\(game.name): \(added) of \(empty.count)", true)
    }
}

struct StrataArtworkSettings: View {
    let apps: [LCAppModel]
    @ObservedObject private var filler = StrataArtworkFiller.shared
    @State private var hasKey = StrataSteamGridDB.key != nil
    @State private var chosen: Set<String> = []
    @State private var prepared = false
    private var list: [LCAppModel] { apps.filter { !($0.appInfo is StrataPhoneAppInfo) && !($0.appInfo is BuiltInSideStoreAppInfo) && !$0.appInfo.is32bitEmulator } }
    var body: some View {
        Form {
            if !hasKey { StrataSteamGridDBKeyForm { hasKey = StrataSteamGridDB.key != nil } }
            else {
                Section {
                    if filler.running {
                        ProgressView(value: Double(filler.done), total: Double(max(1, filler.rows.count))) { Text("\(filler.done) of \(filler.rows.count)") }
                        Button("Stop", role: .cancel) { filler.cancel() }
                    } else {
                        Button { filler.start(list.filter { chosen.contains(liveBoardAppKey($0)) }) } label: { Label("Get Missing Artwork", systemImage: "wand.and.stars") }
                            .disabled(chosen.isEmpty).accessibilityIdentifier("artwork.fill")
                    }
                    if let error = filler.error { Text(error).font(.subheadline).foregroundStyle(.red) }
                } footer: { Text("Finds covers, posters and backgrounds on SteamGridDB for the apps ticked below, for every interface. Artwork you already chose isn’t replaced. To pick another image, touch and hold the game in an interface.") }
                if !filler.rows.isEmpty {
                    Section("Results") {
                        ForEach(filler.rows) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) { Text(row.name).lineLimit(1); Text(row.status).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if let ok = row.ok { Image(systemName: ok ? "checkmark.circle.fill" : "questionmark.circle").foregroundStyle(ok ? .green : .orange) }
                            }
                        }
                    }
                }
                Section {
                    ForEach(list, id: \.self) { app in
                        let key = liveBoardAppKey(app)
                        Button { if chosen.contains(key) { chosen.remove(key) } else { chosen.insert(key) } } label: {
                            HStack(spacing: 12) {
                                LiveBoardIconImage(app: app, dark: false).frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                Text(LiveBoardAppCustomization.shared.name(app)).foregroundStyle(.primary); Spacer()
                                Image(systemName: chosen.contains(key) ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen.contains(key) ? Color.accentColor : .secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(filler.running)
                    }
                } header: { Text("Apps") }
                Section {
                    Button("Remove Key", role: .destructive) { StrataSteamGridDB.key = nil; hasKey = false }.disabled(filler.running)
                    Link("steamgriddb.com", destination: URL(string: "https://www.steamgriddb.com")!)
                } footer: { Text("Artwork is made by SteamGridDB’s community and is meant for your own library.") }
            }
        }
        .onAppear {
            guard !prepared else { return }; prepared = true
            // Games and Ports are ticked; without categories, everything is.
            let games = list.map(liveBoardAppKey).filter { ["Games", "Ports"].contains(LiveBoardSharedCategories.category(forKey: $0) ?? "") }
            chosen = Set(games.isEmpty ? list.map(liveBoardAppKey) : games)
        }
    }
}
