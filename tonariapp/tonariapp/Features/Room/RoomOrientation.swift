import Combine
import Foundation
import UIKit

@MainActor
final class RoomSceneConfiguration: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = RoomOrientation.self }
        return configuration
    }
}

@MainActor
final class RoomOrientation: NSObject, UIWindowSceneDelegate, ObservableObject {
    private enum Layout: String {
        case portrait, landscape

        var mask: UIInterfaceOrientationMask {
            self == .landscape ? .landscape : .portrait
        }

        init?(isLandscape: Bool, isPortrait: Bool) {
            if isLandscape { self = .landscape }
            else if isPortrait { self = .portrait }
            else { return nil }
        }
    }

    private static let preferenceKey = "tonari.roomOrientation"
    private static var savedLayout: Layout? {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Layout.init(rawValue:))
    }

    private weak var windowScene: UIWindowScene?
    private var heldLayout = RoomOrientation.savedLayout
    private var lastLayout: Layout?
    private var geometryRequest: UUID?
    private var deviceObservation: AnyCancellable?
    private var lastDeviceLayout: Layout?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        windowScene = scene as? UIWindowScene
    }

    func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
        // UIKit can query this mask before SwiftUI lays out the first foreground frame.
        heldLayout?.mask ?? (windowScene.traitCollection.userInterfaceIdiom == .pad ? .all : .allButUpsideDown)
    }

    func sceneWillResignActive(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        stopWatchingDeviceOrientation()
        geometryRequest = nil
        heldLayout = lastLayout ?? Self.savedLayout
        updateSupportedOrientations(in: windowScene)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene, let heldLayout else { return }
        updateSupportedOrientations(in: windowScene)
        if currentLayout(in: windowScene) != heldLayout {
            request(heldLayout, in: windowScene) {}
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        if let heldLayout, currentLayout(in: windowScene) != heldLayout {
            request(heldLayout, in: windowScene) { [weak self, weak windowScene] in
                guard let self, let windowScene else { return }
                // Keep the stored choice if this window cannot honor the request.
                self.lastLayout = self.currentLayout(in: windowScene)
                self.heldLayout = nil
                self.updateSupportedOrientations(in: windowScene)
            }
        } else {
            recordGeometry(in: windowScene)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        stopWatchingDeviceOrientation()
        geometryRequest = nil
        windowScene = nil
    }

    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previous: UIWindowScene.Geometry) {
        recordGeometry(in: windowScene)
    }

    func switchLayout(fromLandscape: Bool, onFailure: @escaping @MainActor () -> Void) {
        guard let windowScene else {
            onFailure()
            return
        }

        let target: Layout = fromLandscape ? .portrait : .landscape
        let previousHold = heldLayout
        stopWatchingDeviceOrientation()
        heldLayout = target
        updateSupportedOrientations(in: windowScene)
        request(target, in: windowScene) { [weak self, weak windowScene] in
            if let self, let windowScene {
                self.heldLayout = previousHold
                self.updateSupportedOrientations(in: windowScene)
                self.recordGeometry(in: windowScene)
            }
            onFailure()
        }
        recordGeometry(in: windowScene)
    }

    private func currentLayout(in scene: UIWindowScene) -> Layout? {
        let orientation = scene.effectiveGeometry.interfaceOrientation
        return Layout(isLandscape: orientation.isLandscape, isPortrait: orientation.isPortrait)
    }

    private func recordGeometry(in scene: UIWindowScene) {
        guard scene.activationState == .foregroundActive, let current = currentLayout(in: scene),
              heldLayout == nil || heldLayout == current else { return }
        if current != lastLayout {
            lastLayout = current
            UserDefaults.standard.set(current.rawValue, forKey: Self.preferenceKey)
        }
        if heldLayout != nil {
            geometryRequest = nil
            watchDeviceOrientation()
        }
    }

    private func watchDeviceOrientation() {
        guard deviceObservation == nil else { return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        lastDeviceLayout = deviceLayout()
        deviceObservation = NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.deviceOrientationDidChange() }
    }

    private func stopWatchingDeviceOrientation() {
        guard deviceObservation != nil else { return }
        deviceObservation = nil
        lastDeviceLayout = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    private func deviceOrientationDidChange() {
        guard let windowScene, windowScene.activationState == .foregroundActive,
              let current = deviceLayout() else { return }
        let previous = lastDeviceLayout
        lastDeviceLayout = current
        guard let previous, previous != current else { return }

        // Resume native automatic rotation on the next actual device rotation.
        stopWatchingDeviceOrientation()
        heldLayout = nil
        updateSupportedOrientations(in: windowScene)
    }

    private func deviceLayout() -> Layout? {
        let orientation = UIDevice.current.orientation
        return Layout(isLandscape: orientation.isLandscape, isPortrait: orientation.isPortrait)
    }

    private func updateSupportedOrientations(in scene: UIWindowScene) {
        var controller = scene.keyWindow?.rootViewController
        while let current = controller {
            current.setNeedsUpdateOfSupportedInterfaceOrientations()
            controller = current.presentedViewController
        }
    }

    private func request(_ layout: Layout, in scene: UIWindowScene, onFailure: @escaping @MainActor () -> Void) {
        let request = UUID()
        geometryRequest = request
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: layout.mask)) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.geometryRequest == request else { return }
                self.geometryRequest = nil
                onFailure()
            }
        }
    }
}
