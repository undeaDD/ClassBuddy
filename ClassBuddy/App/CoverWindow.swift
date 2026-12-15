import SwiftUI
import UIKit

/// Was die App gerade verdeckt (höchstens eins).
enum AppCover: Equatable {
    /// Klassenbuch: Sperrbildschirm und Start-Animation.
    case book
    /// Sperrbildschirm ohne Animation.
    case lock
    /// App nicht im Vordergrund (App-Umschalter).
    case privacy
}

/// Inhalt des Fensters über der App.
struct AppCoverView: View {
    let cover: AppCover?
    let isActive: Bool

    var body: some View {
        ZStack {
            switch cover {
            case .book:
                LaunchBookView(isActive: isActive)
                    .transition(.identity)
            case .lock:
                LockScreenView()
                    .transition(.opacity)
            case .privacy:
                PrivacyCoverView()
                    .transition(.identity)
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.smooth(duration: CoverWindow.fadeDuration), value: cover == .lock)
        // Toasts auch über der Sperre (z. B. Fehlermeldungen beim Entsperren).
        .overlay(alignment: .top) {
            if cover != nil { ToastOverlay() }
        }
    }
}

/// Zeigt `AppCoverView` in einem eigenen Fenster über allem: Ein Overlay in `RootView` läge unter offenen Sheets,
/// Popovern und Vollbild-Covern, deren Inhalt (Schülerdaten) bliebe dann trotz Sperre sichtbar und bedienbar.
struct CoverWindow: UIViewRepresentable {
    static let fadeDuration = 0.25

    let cover: AppCover?
    let isActive: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let anchor = AnchorView()
        anchor.isUserInteractionEnabled = false
        anchor.onWindowChange = { [coordinator = context.coordinator] in coordinator.attach(to: $0) }
        return anchor
    }

    func updateUIView(_ view: UIView, context: Context) {
        // Das Fenster hat eine eigene Hierarchie: Umgebung (Modelle, Sprache, Akzentfarbe) komplett durchreichen.
        let content = AppCoverView(cover: cover, isActive: isActive).environment(\.self, context.environment)
        context.coordinator.update(AnyView(content), isCovering: cover != nil)
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.attach(to: nil)
    }

    final class Coordinator {
        private let host = UIHostingController(rootView: AnyView(EmptyView()))
        private weak var appWindow: UIWindow?
        private var window: UIWindow?
        private var isCovering = false
        private var hideTask: Task<Void, Never>?

        func update(_ content: AnyView, isCovering: Bool) {
            host.rootView = content
            self.isCovering = isCovering
            apply()
        }

        func attach(to appWindow: UIWindow?) {
            self.appWindow = appWindow
            guard window?.windowScene !== appWindow?.windowScene else { return }
            hideTask?.cancel()
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
            guard let scene = appWindow?.windowScene else { return }
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = .clear
            window.accessibilityViewIsModal = true
            host.view.backgroundColor = .clear
            window.rootViewController = host
            self.window = window
            apply()
        }

        private func apply() {
            guard let window else { return }
            hideTask?.cancel()
            window.isUserInteractionEnabled = isCovering
            if isCovering {
                guard window.isHidden else { return }
                window.overrideUserInterfaceStyle = appWindow?.overrideUserInterfaceStyle ?? .unspecified
                window.tintColor = appWindow?.tintColor
                window.isHidden = false
            } else if !window.isHidden {
                // Ausblenden des Sperrbildschirms noch zu Ende zeigen.
                hideTask = Task { [weak window] in
                    try? await Task.sleep(for: .seconds(CoverWindow.fadeDuration + 0.05))
                    guard !Task.isCancelled else { return }
                    window?.isHidden = true
                }
            }
        }
    }

    private final class AnchorView: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }
}
