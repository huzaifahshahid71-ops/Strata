import SwiftUI
import UIKit

/// Strata on a connected display (cable or AirPlay): full screen in the display's own shape instead of a mirrored iPhone.
///
/// The iPhone's window is laid out and drawn for the display's own pixels, like on an iPad's screen, and shown twice:
/// small on the iPhone, where touches, the keyboard and sheets keep working, and full screen on the display. Apps opened
/// in Strata live in that window too and are told the same size and scale (TweakLoader).
@MainActor final class StrataExternalDisplay: NSObject, ObservableObject {
    static let shared = StrataExternalDisplay()
    nonisolated static let enabledKey = "StrataExternalDisplay", zoomKey = "StrataExternalZoom", besideKey = "StrataExternalBeside", phoneOffKey = "StrataPhoneScreenOff", resolutionKey = "StrataExternalResolution"
    /// Read by code outside the main actor; written only on the main thread.
    nonisolated(unsafe) private(set) static var active = false

    /// Apps run beside Strata, which shows them on the display. With "Full memory" (iOS 27) they open in Strata's own
    /// process as usual and fill the display themselves (TweakLoader/StrataGuestDisplay.m).
    nonisolated static var needsSeparateProcess: Bool { active && !fullMemory }
    /// Apps open as full apps in Strata's place, also when windows or seamless switching are the usual way.
    nonisolated static var needsFullApp: Bool { active && fullMemory }
    nonisolated static var fullMemorySupported: Bool { if #available(iOS 27.0, *) { return true }; return false }
    nonisolated static var fullMemory: Bool { fullMemorySupported && !LCUtils.appGroupUserDefault.bool(forKey: besideKey) }
    func setFullMemory(_ on: Bool) { objectWillChange.send(); LCUtils.appGroupUserDefault.set(!on, forKey: Self.besideKey) }

    /// The iPhone's own screen goes black while the display shows the picture (also read by TweakLoader).
    var phoneOff: Bool {
        get { LCUtils.appGroupUserDefault.object(forKey: Self.phoneOffKey) as? Bool ?? true }
        set { objectWillChange.send(); LCUtils.appGroupUserDefault.set(newValue, forKey: Self.phoneOffKey); if !newValue { StrataPhoneCover.shared().stop() } }
    }

    enum Zoom: String, CaseIterable, Identifiable {
        case larger, standard, more
        var id: String { rawValue }
        var title: String { switch self { case .larger: return "Larger"; case .standard: return "Standard"; case .more: return "More Space" } }
        var level: Int32 { switch self { case .larger: return 0; case .standard: return 1; case .more: return 2 } }
    }
    /// How much of the display's width and height apps draw, in percent; 0 is automatic (StrataLinesFor).
    var renderScale: Int {
        get { Int((StrataShareFor(LCUtils.appGroupUserDefault.string(forKey: Self.resolutionKey)) * 100).rounded()) }
        set {
            objectWillChange.send()
            if newValue > 0 { LCUtils.appGroupUserDefault.set(String(newValue), forKey: Self.resolutionKey) } else { LCUtils.appGroupUserDefault.removeObject(forKey: Self.resolutionKey) }
            if let screen = scene?.screen { StrataUseBestMode(screen, resolution) }
            update()
        }
    }
    private var resolution: String? { LCUtils.appGroupUserDefault.string(forKey: Self.resolutionKey) }
    func renderScaleTitle(_ percent: Int) -> String {
        guard percent > 0 else { return "Automatic" }
        guard pixels.width > 0 else { return "\(percent)%" }
        return "\(percent)% · \(Int((max(pixels.width, pixels.height) * CGFloat(percent) / 100).rounded())) × \(Int((min(pixels.width, pixels.height) * CGFloat(percent) / 100).rounded()))"
    }
    @Published private(set) var pixels = CGSize.zero
    @Published private(set) var connected = false
    @Published private(set) var screenText = ""
    static var supported: Bool { portalClass != nil }
    var enabled: Bool {
        get { LCUtils.appGroupUserDefault.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { objectWillChange.send(); LCUtils.appGroupUserDefault.set(newValue, forKey: Self.enabledKey); newValue ? start() : stop() }
    }
    var zoom: Zoom {
        get { Zoom(rawValue: LCUtils.appGroupUserDefault.string(forKey: Self.zoomKey) ?? "") ?? .standard }
        set { objectWillChange.send(); LCUtils.appGroupUserDefault.set(newValue.rawValue, forKey: Self.zoomKey); update() }
    }

    private static let portalClass = NSClassFromString("_UIPortalView") as? UIView.Type
    private weak var scene: UIWindowScene?
    private var window: UIWindow?
    private let stage = UIView()
    private var portal: UIView?
    private weak var mirrored: UIWindow?
    private var holder: UIWindow?
    private var registration: AnyObject?
    private var timer: Timer?
    private var idleTimer = false
    /// The size apps opened now are told for their screen (TweakLoader).
    private static let guestKey = "StrataGuestScreen"
    private var told: [Double] = []

    // MARK: Asking iOS for the display

    /// iOS 27 hands out the display only to an app that registered for it. The registration lives in its own tiny
    /// window, because iOS withdraws it when something full screen covers the view controller that made it.
    func start() {
        if !Self.active { LCUtils.appGroupUserDefault.removeObject(forKey: Self.guestKey) }
        guard enabled, Self.supported else { return }
        if #available(iOS 27.0, *) {
            guard registration == nil, let main = Self.mainScene else { return }
            let holder = UIWindow(windowScene: main)
            holder.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            holder.windowLevel = .normal + 1; holder.isUserInteractionEnabled = false; holder.backgroundColor = .clear
            let controller = StrataDisplayHolder(); holder.rootViewController = controller; holder.isHidden = false
            self.holder = holder
            let configuration = UISceneConfiguration()
            configuration.delegateClass = StrataExternalSceneDelegate.self
            registration = controller.registerSceneAccessory(.externalNonInteractive(sceneConfiguration: configuration))
        } else if let scene, window == nil { connect(scene) }
    }
    private func stop() {
        if #available(iOS 27.0, *), let registration = registration as? UISceneAccessoryRegistration { holder?.rootViewController?.unregisterSceneAccessory(registration) }
        registration = nil; holder?.isHidden = true; holder = nil
        let kept = scene; disconnect(); scene = kept
    }

    // MARK: Display

    func connect(_ scene: UIWindowScene) {
        self.scene = scene
        guard enabled, Self.supported, window == nil else { return }
        StrataUseBestMode(scene.screen, resolution)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        controller.view.backgroundColor = .black; window.backgroundColor = .black
        window.rootViewController = controller; window.isHidden = false
        window.addSubview(stage) // not in the root view, which UIKit can turn
        self.window = window
        idleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        Self.active = true; connected = true
        LiveBoardOrientation.refresh(window: Self.mainWindow)
        StrataPhoneCover.shared().pad = { command in MainActor.assumeIsolated { Self.steer(command) } }
        StrataPhoneCover.shared().changed = { [weak self] covering in MainActor.assumeIsolated { self?.hideSource(covering) } }
        update()
        // iOS resets the window's size when the iPhone turns or an app changes the orientation.
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }
    func disconnect() {
        timer?.invalidate(); timer = nil
        StrataPhoneCover.shared().stop()
        portal?.removeFromSuperview(); portal = nil
        window?.isHidden = true; window = nil; scene = nil
        guard Self.active else { return }
        Self.active = false; connected = false
        told = []; LCUtils.appGroupUserDefault.removeObject(forKey: Self.guestKey)
        UIApplication.shared.isIdleTimerDisabled = idleTimer
        if let mirrored { restore(mirrored) }
        mirrored = nil
        LiveBoardOrientation.refresh(window: Self.mainWindow)
    }

    private func update() {
        guard Self.active, let window, let source = Self.mainWindow, let main = source.windowScene, let phone = Optional(main.coordinateSpace.bounds.size), phone.width > 0 else { return }
        if mirrored !== source { if let mirrored { restore(mirrored) }; mirrored = source; portal?.removeFromSuperview(); portal = nil }
        if phoneOff { StrataPhoneCover.shared().follow(main, source: source) }
        let display = window.bounds.size
        guard display.width > 0, display.height > 0 else { return }
        // Apps that only support portrait keep the iPhone's own shape and are centred on the display.
        let landscape = phone.width >= phone.height
        let pixels = StrataPixels(window.screen), full = StrataFullPixels(window.screen)
        if self.pixels != full { self.pixels = full; screenText = "\(Int(max(full.width, full.height))) × \(Int(min(full.width, full.height)))" }
        // Strata itself always stays sharp; the render scale is for the apps.
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let layout = StrataLayoutForDisplay(pixels, tablet, zoom.level, StrataLinesFor(window.screen, nil))
        let apps = StrataLayoutForDisplay(pixels, tablet, zoom.level, StrataLinesFor(window.screen, resolution))
        let size = landscape ? layout.size : phone
        let next = [Double(size.width), Double(size.height), Double(apps.scale)]
        if landscape, told != next {
            told = next; LCUtils.appGroupUserDefault.set(next, forKey: Self.guestKey)
        }
        StrataDrawWindow(source, landscape ? layout.scale : 0)
        let scale = min(phone.width / size.width, phone.height / size.height)
        let middle = CGPoint(x: phone.width / 2, y: phone.height / 2), transform = CGAffineTransform(scaleX: scale, y: scale)
        if source.bounds.size != size || source.transform != transform || source.center != middle {
            source.transform = .identity; source.bounds = CGRect(origin: .zero, size: size)
            source.center = middle; source.transform = transform
            source.setNeedsLayout(); source.layoutIfNeeded()
        }
        if portal == nil, let made = Self.makePortal(source) { stage.addSubview(made); portal = made; hideSource(StrataPhoneCover.shared().covering) }
        let fit = min(display.width / size.width, display.height / size.height)
        if stage.bounds.size != size || abs(stage.transform.a - fit) > 0.0001 {
            stage.transform = .identity; stage.bounds = CGRect(origin: .zero, size: size); portal?.frame = stage.bounds
            stage.transform = CGAffineTransform(scaleX: fit, y: fit)
        }
        portal?.frame = CGRect(origin: .zero, size: size)
        stage.center = CGPoint(x: display.width / 2, y: display.height / 2)
    }
    /// While the iPhone's screen is black, the picture is drawn for the display only.
    private func hideSource(_ hide: Bool) {
        if let portal, portal.responds(to: NSSelectorFromString("setHidesSourceView:")) { portal.setValue(hide, forKey: "hidesSourceView") }
    }
    /// The touchpad: the same commands a controller sends to Strata's interfaces.
    private static func steer(_ command: Int) -> Bool {
        guard let input = LiveBoardControllerInput.current, let run = input.onCommand, let root = mainWindow?.rootViewController, root.presentedViewController == nil else { return false }
        switch StrataPad(rawValue: command) {
        case .left: run(.left)
        case .right: run(.right)
        case .up: run(.up)
        case .down: run(.down)
        case .confirm: run(.confirm)
        case .back: run(.back)
        case .options: run(.details)
        default: break
        }
        return true
    }
    private func restore(_ window: UIWindow) {
        StrataDrawWindow(window, 0)
        window.transform = .identity
        if let scene = window.windowScene { window.frame = scene.coordinateSpace.bounds }
        window.setNeedsLayout()
    }
    private static func makePortal(_ source: UIView) -> UIView? {
        guard let portalClass else { return nil }
        let view = portalClass.init(frame: source.bounds)
        func set(_ value: Any, _ key: String) { if view.responds(to: NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")) { view.setValue(value, forKey: key) } }
        set(source, "sourceView"); set(false, "matchesPosition"); set(false, "matchesTransform"); set(false, "matchesAlpha"); set(false, "hidesSourceView"); set(true, "allowsBackdropGroups")
        if view.layer.responds(to: NSSelectorFromString("setCrossDisplay:")) { view.layer.setValue(true, forKey: "crossDisplay") }
        view.isUserInteractionEnabled = false
        return view
    }

    // MARK: The iPhone's own window

    nonisolated static var mainScene: UIWindowScene? { LCUtils.strataMainScene() }
    /// UIKit only: every caller is on the main thread.
    nonisolated static var mainWindow: UIWindow? { MainActor.assumeIsolated { findMainWindow() } }
    private static func findMainWindow() -> UIWindow? {
        guard let scene = mainScene else { return nil }
        let windows = scene.windows.filter { $0.windowLevel == .normal && !($0.rootViewController is StrataDisplayHolder) }
        return windows.first { $0.isKeyWindow } ?? windows.first
    }
}

private final class StrataDisplayHolder: UIViewController {
    override func loadView() { view = UIView(); view.backgroundColor = .clear }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
}

@objc(StrataExternalSceneDelegate) final class StrataExternalSceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        StrataExternalDisplay.shared.connect(scene)
    }
    func sceneDidDisconnect(_ scene: UIScene) { StrataExternalDisplay.shared.disconnect() }
}

struct StrataExternalDisplaySettings: View {
    @ObservedObject private var display = StrataExternalDisplay.shared
    var body: some View {
        Form {
            Section {
                Toggle("Use the whole display", isOn: Binding(get: { display.enabled }, set: { display.enabled = $0 })).disabled(!StrataExternalDisplay.supported).accessibilityIdentifier("display.enabled")
                HStack { Text("Status"); Spacer(); Text(display.connected ? "Connected · \(display.screenText)" : "No display connected").foregroundStyle(.secondary) }
                Toggle("Turn this screen off meanwhile", isOn: Binding(get: { display.phoneOff }, set: { display.phoneOff = $0 })).disabled(!display.enabled).accessibilityIdentifier("display.phoneOff")
            } footer: { Text("Connect a display with a cable or AirPlay. Strata fills it at its own resolution instead of mirroring, and so do the apps you open. While this screen is black it is a touchpad for the landscape interfaces: swipe to move, tap to open, hold for options, tap with two fingers to go back. In a game, use a controller, or tap the black screen to see the picture there and touch it. It goes black again 10 seconds after your last touch.") }
            Section {
                Picker("Size", selection: Binding(get: { display.zoom }, set: { display.zoom = $0 })) { ForEach(StrataExternalDisplay.Zoom.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            } header: { Text("Size of text and icons") } footer: { Text("More Space shows more at once. The resolution stays the same.") }
            Section {
                Picker("Render scale", selection: Binding(get: { display.renderScale }, set: { display.renderScale = $0 })) {
                    ForEach([0] + Array(stride(from: 100, through: 20, by: -10)), id: \.self) { Text(display.renderScaleTitle($0)).tag($0) }
                }.pickerStyle(.menu).accessibilityIdentifier("display.renderScale")
            } header: { Text("Render scale of apps") } footer: { Text("How much of the display's resolution apps and games draw. 100% is exactly the display's own pixels. Lower is faster and less sharp; the picture always fills the display. Automatic draws everything on a cable, and over AirPlay about as many pixels as this device's own screen. It counts for apps you open afterwards.") }
            if StrataExternalDisplay.fullMemorySupported {
                Section {
                    Picker("Open apps", selection: Binding(get: { StrataExternalDisplay.fullMemory }, set: { display.setFullMemory($0) })) {
                        Text("As Full Apps").tag(true); Text("Beside Strata").tag(false)
                    }.pickerStyle(.inline).labelsHidden().accessibilityIdentifier("display.memory")
                } header: { Text("Open apps") } footer: { Text("As Full Apps gives an app all the memory iOS allows: it takes Strata's place while it runs. Beside Strata switches faster between apps, but they get less memory. Apps that use Built-in JIT always open beside Strata.") }
            }
        }
    }
}

/// For the Objective-C window code.
@objc public final class StrataDisplayState: NSObject { @objc public static func active() -> Bool { StrataExternalDisplay.active } }
