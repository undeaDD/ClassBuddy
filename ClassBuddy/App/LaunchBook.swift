import SwiftUI
import UIKit

/// Zustand des Klassenbuchs über der App (`LaunchBookView`): zugeklappt beim Start und solange die App gesperrt ist,
/// nach dem Entsperren klappt es auf. Ohne App-Sperre nur einmal beim Start.
/// Ausgeschaltet (Einstellung oder „Bewegung reduzieren“) bleibt es immer offen, dann erscheint der normale Sperrbildschirm.
@Observable
final class LaunchBook {
    enum Phase {
        case closed, opening, open
    }

    private(set) var phase: Phase
    /// Erstes Aufklappen nach dem Start: etwas langsamer als beim späteren Entsperren.
    private(set) var isFirstOpening = true

    private let isEnabled: () -> Bool
    private var finishTask: Task<Void, Never>?

    init(isEnabled: @escaping () -> Bool = { LaunchBook.isAnimationEnabled }) {
        self.isEnabled = isEnabled
        phase = isEnabled() ? .closed : .open
    }

    static var isAnimationEnabled: Bool {
        #if DEBUG
        if ScreenshotMode.isActive { return false }
        #endif
        let isOn = UserDefaults.standard.object(forKey: AppPreference.showsBookAnimation) as? Bool ?? true
        return isOn && !UIAccessibility.isReduceMotionEnabled
    }

    /// Feder: zieht sanft an, schwingt zügig auf und läuft weich aus.
    var spring: Spring { Spring(duration: isFirstOpening ? 1.8 : 1.1, bounce: 0.15) }
    /// Nach gut der halben Federdauer ist der Deckel aus dem Bild; das unsichtbare Ausschwingen nicht abwarten,
    /// damit die App sofort bedienbar ist.
    private var duration: Double { spring.duration * 0.65 }
    /// Beim Start kurz warten, damit man das Etikett sieht und die App darunter fertig aufgebaut ist.
    var delay: Double { isFirstOpening ? 0.35 : 0.05 }

    /// Zuklappen, sobald die App gesperrt wird (ohne Animation, die App ist dabei schon im Hintergrund).
    func close() {
        finishTask?.cancel()
        phase = isEnabled() ? .closed : .open
    }

    func open() {
        guard phase == .closed else { return }
        guard isEnabled() else {
            finish()
            return
        }
        Haptics.tap()
        phase = .opening
        let seconds = delay + duration
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    /// Ende der Animation, auch vorzeitig per Tipp.
    func finish() {
        finishTask?.cancel()
        phase = .open
        isFirstOpening = false
    }

    #if DEBUG
    /// Debug-Menü: noch einmal wie beim Start abspielen.
    func replay() {
        finishTask?.cancel()
        isFirstOpening = true
        phase = .closed
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            open()
        }
    }
    #endif
}
