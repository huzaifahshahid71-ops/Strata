import SwiftUI
import UniformTypeIdentifiers

/// The picture at the top of Settings. Kept only on this iPhone, in Strata's folder: Artwork/Account.jpg.
@MainActor final class StrataAccountPicture: ObservableObject {
    static let shared = StrataAccountPicture()
    @Published private(set) var image: UIImage?
    private let file = LCPath.docPath.appendingPathComponent("Artwork/Account.jpg")
    private init() { image = UIImage(contentsOfFile: file.path) }

    /// Keeps the middle square, small enough to load at once.
    func set(_ picture: UIImage) throws {
        let side = min(picture.size.width, picture.size.height)
        guard side > 0 else { throw StrataAddonError("This picture can't be read.") }
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let scale = 512 / side, size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
        let square = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).image { context in
            UIColor.systemGray5.setFill(); context.fill(CGRect(x: 0, y: 0, width: 512, height: 512))
            picture.draw(in: CGRect(x: (512 - size.width) / 2, y: (512 - size.height) / 2, width: size.width, height: size.height))
        }
        guard let data = square.jpegData(compressionQuality: 0.9) else { throw StrataAddonError("This picture can't be saved.") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        image = square
    }
    func remove() { try? FileManager.default.removeItem(at: file); image = nil }
}

/// Shows the picture, or a symbol while there is none. Tapping it offers to change it.
struct StrataAccountPictureButton: View {
    let size: CGFloat
    var symbol = "person.crop.circle.fill"
    @ObservedObject private var picture = StrataAccountPicture.shared
    @State private var photos = false
    @State private var files = false
    @State private var problem: String?
    var body: some View {
        Menu {
            Button { photos = true } label: { Label("Choose from Photos", systemImage: "photo.on.rectangle") }
            Button { files = true } label: { Label("Choose from Files", systemImage: "folder") }
            if picture.image != nil { Button(role: .destructive) { picture.remove() } label: { Label("Remove Picture", systemImage: "trash") } }
        } label: {
            Group {
                if let image = picture.image { Image(uiImage: image).resizable().scaledToFill().clipShape(Circle()) }
                else { Image(systemName: symbol).resizable().scaledToFit().symbolRenderingMode(.hierarchical).foregroundStyle(.tint) }
            }
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "camera.fill").font(.system(size: size * 0.16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: size * 0.36, height: size * 0.36).background(Color.accentColor, in: Circle())
                    .overlay(Circle().strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2)).offset(x: size * 0.05, y: size * 0.05)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(picture.image == nil ? "Add a picture" : "Change your picture").accessibilityIdentifier("account.picture")
        .sheet(isPresented: $photos) { LiveBoardWallpaperPicker { image in photos = false; if let image { use(image) } }.ignoresSafeArea() }
        .fileImporter(isPresented: $files, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            let opened = url.startAccessingSecurityScopedResource(); defer { if opened { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) { use(image) } else { problem = "This picture can't be read." }
        }
        .alert("Picture", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
    }
    private func use(_ image: UIImage) { do { try picture.set(image) } catch { problem = error.localizedDescription } }
}
