import SwiftUI

/// Switchboard's colours: from the selected game, a plain console theme, or the user's own.
struct StrataSwitchboardStyle: Codable, Equatable {
    enum Background: String, Codable, CaseIterable, Identifiable { case game, plain, custom; var id: String { rawValue }
        var title: String { switch self { case .game: return "Selected game"; case .plain: return "Plain"; case .custom: return "My colors" } } }
    enum Appearance: String, Codable, CaseIterable, Identifiable { case dark, light, system; var id: String { rawValue }
        var title: String { switch self { case .dark: return "Dark"; case .light: return "Light"; case .system: return "Automatic" } } }
    var background: Background = .game
    var appearance: Appearance = .dark
    var top = "#1F3A93"
    var bottom = "#0B1026"
    var gradient = true

    static let key = "StrataSwitchboardStyle"
    static func decode(_ text: String) -> Self { (try? JSONDecoder().decode(Self.self, from: Data(text.utf8))) ?? Self() }
    var encoded: String { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "" }

    /// The user's own colours decide by themselves whether text has to be dark.
    func isLight(systemLight: Bool) -> Bool {
        if background == .custom {
            let first = UIColor(strataHex: top), second = gradient ? UIColor(strataHex: bottom) : first
            return (first.strataLuminance + second.strataLuminance) / 2 > 0.55
        }
        switch appearance { case .dark: return false; case .light: return true; case .system: return systemLight }
    }
    /// `game`: the two colours taken from the selected game, made for a dark background.
    func colors(game: [Color], light: Bool) -> [Color] {
        switch background {
        case .custom: return [Color(UIColor(strataHex: top)), Color(UIColor(strataHex: gradient ? bottom : top))]
        case .plain: return light ? [Color(white: 0.925), Color(white: 0.925)] : [Color(white: 0.176), Color(white: 0.176)]
        case .game: return light ? Self.pastel(game) : game
        }
    }
    private static func pastel(_ colors: [Color]) -> [Color] {
        guard let first = colors.first else { return [Color(white: 0.95), Color(white: 0.88)] }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(first).getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return [Color(white: 0.95), Color(white: 0.88)] }
        return [Color(hue: h, saturation: min(0.38, s * 0.5), brightness: 0.95), Color(hue: h, saturation: min(0.14, s * 0.18), brightness: 0.98)]
    }
}

/// What Switchboard draws with, for a dark or a light background.
struct StrataSwitchboardInk {
    let light: Bool
    var text: Color { light ? Color(white: 0.16) : .white }
    var accent: Color { light ? Color(red: 0.02, green: 0.42, blue: 0.86) : Color(red: 0.25, green: 0.85, blue: 1) }
    var tile: Color { light ? Color(white: 0.86) : Color(white: 0.2) }
    var button: Color { light ? .white : Color(white: 0.27) }
    var line: Color { light ? Color.black.opacity(0.18) : Color.white.opacity(0.12) }
    var shadow: Color { .black.opacity(light ? 0.18 : 0.35) }
}

extension UIColor {
    convenience init(strataHex text: String) {
        let value = UInt32(text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    var strataHex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func part(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", part(r), part(g), part(b))
    }
    var strataLuminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b
    }
}

struct StrataSwitchboardStyleSheet: View {
    @AppStorage(StrataSwitchboardStyle.key, store: LCUtils.appGroupUserDefault) private var saved = ""
    @Environment(\.dismiss) private var dismiss
    private var style: Binding<StrataSwitchboardStyle> { Binding(get: { .decode(saved) }, set: { saved = $0.encoded }) }
    private func color(_ path: WritableKeyPath<StrataSwitchboardStyle, String>) -> Binding<Color> {
        Binding(get: { Color(UIColor(strataHex: style.wrappedValue[keyPath: path])) }, set: { style.wrappedValue[keyPath: path] = UIColor($0).strataHex })
    }
    private let presets: [(name: String, top: String, bottom: String)] = [
        ("Midnight", "#1F3A93", "#0B1026"), ("Crimson", "#B3122B", "#2A0509"), ("Forest", "#1E7A4C", "#071D13"), ("Violet", "#6A35C9", "#160A33"), ("Sunset", "#F2994A", "#B2336B"),
        ("Sky", "#CDE9FF", "#F4FAFF"), ("Peach", "#FFDCC8", "#FFF6EE"), ("Mint", "#CFF3E1", "#F3FCF7"), ("Graphite", "#4A4D55", "#17181B"), ("Paper", "#F3F1EA", "#E3DFD3")]
    var body: some View {
        NavigationView {
            Form {
                Section("Background") {
                    Picker("Background", selection: style.background) { ForEach(StrataSwitchboardStyle.Background.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).accessibilityIdentifier("switchboard.background")
                }
                if style.wrappedValue.background == .custom {
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 12) {
                            ForEach(presets, id: \.name) { preset in
                                let active = style.wrappedValue.top == preset.top && style.wrappedValue.bottom == preset.bottom
                                Button { var next = style.wrappedValue; next.top = preset.top; next.bottom = preset.bottom; next.gradient = true; style.wrappedValue = next } label: {
                                    VStack(spacing: 4) {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LinearGradient(colors: [Color(UIColor(strataHex: preset.top)), Color(UIColor(strataHex: preset.bottom))], startPoint: .topLeading, endPoint: .bottomTrailing))
                                            .frame(height: 44).overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(active ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: active ? 3 : 1))
                                        Text(preset.name).font(.caption2).lineLimit(1)
                                    }
                                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }.padding(.vertical, 6)
                        ColorPicker(style.wrappedValue.gradient ? "First color" : "Color", selection: color(\.top), supportsOpacity: false)
                        Toggle("Blend into a second color", isOn: style.gradient)
                        if style.wrappedValue.gradient { ColorPicker("Second color", selection: color(\.bottom), supportsOpacity: false) }
                    } footer: { Text("On light colors, text and buttons turn dark by themselves.") }
                } else {
                    Section {
                        Picker("Appearance", selection: style.appearance) { ForEach(StrataSwitchboardStyle.Appearance.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).accessibilityIdentifier("switchboard.appearance")
                    } header: { Text("Appearance") } footer: { Text("Automatic follows Light and Dark Mode of this device.") }
                }
            }
            .navigationTitle("Switchboard Colors").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.navigationViewStyle(.stack)
    }
}
