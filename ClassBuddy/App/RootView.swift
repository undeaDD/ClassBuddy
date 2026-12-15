import SwiftData
import SwiftUI
import TipKit

/// Oberste View: Navigation + Privatsphäre-Modus + App-Sperre.
struct RootView: View {
    @Environment(AppSecurity.self) private var security
    @Environment(PurchaseStore.self) private var purchases
    @Environment(LaunchBook.self) private var book
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage(OnboardingView.storageKey) private var hasCompletedOnboarding = false
    @AppStorage(WhatsNew.storageKey) private var lastSeenWhatsNew = ""
    @AppStorage(AppPreference.keepsScreenAwake) private var keepsScreenAwake = false
    @AppStorage(AppPreference.showsTips) private var showsTips = true
    @Environment(\.openURL) private var openURL
    private let homeScreenActions = HomeScreenActionCenter.shared
    @Environment(AppModel.self) private var app
    @Environment(\.modelContext) private var modelContext
    @Environment(LocalSyncService.self) private var localSync
    @Environment(ICloudSync.self) private var iCloud
    @Environment(SchoolSettings.self) private var settings

    var body: some View {
        AppTabView()
            // Weiche Kanten für alle Scroll-Container (ScrollView, List, Form …).
            // Sheets, Popover und Vollbild-Cover erben das nicht → dort jeweils `.softScrollEdges()`.
            .softScrollEdges()
            .modifier(SharedPackageImport())
            .redacted(reason: security.isPrivacyModeOn ? .privacy : [])
            // Gesperrt / im Hintergrund: Inhalt stark unscharf, darüber Milchglas.
            // Ohne Kaufentscheidung ebenso (auf dem iPad liegt die Kaufseite als Sheet über der App).
            .blur(radius: security.isLocked || scenePhase != .active || purchases.status.requiresChoice ? 12 : 0)
            // Gilt nur im Vordergrund – iOS setzt es im Hintergrund ohnehin außer Kraft.
            .onChange(of: keepsScreenAwake, initial: true) { _, isOn in
                UIApplication.shared.isIdleTimerDisabled = isOn
            }
            .environment(\.device, Device(horizontalSizeClass: horizontalSizeClass))
            // Einführung einmalig nach dem Entsperren (iPhone: Vollbild, iPad: Form-Sheet). Wird die App
            // dabei gesperrt, verschwindet sie und erscheint danach wieder – erledigt über „Los geht’s“ oder xmark.
            // Zwei getrennte Präsentationen statt if/else, damit die App beim Größenwechsel nicht neu aufgebaut wird.
            .fullScreenCover(isPresented: onboardingBinding(isPhone: true)) {
                OnboardingView(mode: onboardingMode ?? .intro, onFinish: finishOnboarding)
            }
            .sheet(isPresented: onboardingBinding(isPhone: false)) {
                OnboardingView(mode: onboardingMode ?? .intro, onFinish: finishOnboarding)
                    .appPresentationSizing(.form)
            }
            // Vollbild-Cover und Sheets liegen außerhalb der Modifier oben → Geräteweiche und
            // Privatsphäre-Modus dort erneut setzen.
            .fullScreenCover(item: Bindable(app).seatingPlan) { route in
                SeatingPlanView(route: route)
                    .softScrollEdges()
                    .environment(\.device, Device(horizontalSizeClass: horizontalSizeClass))
                    .redacted(reason: security.isPrivacyModeOn ? .privacy : [])
            }
            .sheet(isPresented: Bindable(app).isRoomsSheetPresented) {
                NavigationStack { RoomsView(isModal: true) }
                    .softScrollEdges()
                    .environment(\.device, Device(horizontalSizeClass: horizontalSizeClass))
                    .redacted(reason: security.isPrivacyModeOn ? .privacy : [])
            }
            // Neuigkeiten einmal nach jedem Update (nicht nach der Einführung einer Neuinstallation).
            .sheet(isPresented: whatsNewBinding) {
                if let release = WhatsNew.current {
                    WhatsNewView(release: release) { lastSeenWhatsNew = release.version }
                        .appPresentationSizing(.form)
                }
            }
            // Sperre, Klassenbuch und Abdeckung im App-Umschalter: eigenes Fenster, damit auch Sheets verdeckt sind.
            .background { CoverWindow(cover: cover, isActive: scenePhase == .active) }
            // Darunter nur der Hintergrund, falls das Fenster im allerersten Moment noch fehlt.
            .overlay { coverPlaceholder }
            .onChange(of: security.isLocked) { _, isLocked in
                guard isLocked else { return }
                // Offene Tastatur liegt in einem eigenen Fenster über der Sperre.
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                book.close()
            }
            // Erst aufklappen, wenn die Face-ID-Abfrage weg und die App wieder im Vordergrund ist.
            .onChange(of: !security.isLocked && scenePhase == .active, initial: true) { _, isReady in
                if isReady { book.open() }
            }
            #if DEBUG
            // Nur Debug: schwebender Maskottchen-Button unten rechts (Ausprobieren, öffnet das Debug-Menü).
            .overlay(alignment: .bottomTrailing) {
                if isRevealed, scenePhase == .active {
                    DebugMascotButton(isPhone: Device(horizontalSizeClass: horizontalSizeClass).isPhone)
                }
            }
            #endif
            // Toasts über allem (über der Sperre zeigt sie `AppCoverView`).
            .overlay(alignment: .top) { ToastOverlay() }
            .task {
                // Ältere Daten zuerst umstellen (Grundrisse, Sitzplan-Versionen), dann das Demo-Klassenzimmer.
                SeatingPlanMigration.run(in: modelContext)
                RoomDemo.createIfNeeded(in: modelContext)
            }
            .background { WidgetScheduleSync() }
            #if DEBUG
            .task { ScreenshotMode.prepare(app: app, context: modelContext, settings: settings, purchases: purchases) }
            #endif
            // Schnellaktion vom App-Icon: erst nach dem Entsperren ausführen.
            .onChange(of: homeScreenActions.pending == nil || security.isLocked, initial: true) { _, isWaiting in
                guard !isWaiting, let action = homeScreenActions.pending else { return }
                homeScreenActions.pending = nil
                perform(action)
            }
            .onChange(of: appearance, initial: true) { _, appearance in
                appearance.apply()
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .background:
                    security.lock()
                    localSync.stop()
                case .active:
                    // Frühere Bewertungs-Einstellungen je Fach übernehmen (jetzt je Stufe bzw. Klasse), einmalig.
                    SubjectSettings.migrateOnce(school: settings.values, in: modelContext)
                    // Auf gekoppelte Geräte warten, solange die App offen ist (lokaler Sync).
                    localSync.start(
                        context: modelContext, settings: settings,
                        deviceName: LocalSyncService.deviceName(teacher: settings.values.teacher)
                    )
                    Task { await security.sceneDidBecomeActive() }
                    syncICloudOnOpen()
                    // Tageszähler der Testphase und Ablauf aktuell halten.
                    Task { await purchases.load() }
                    Task { await PrivacyModeTip.appOpened.donate() }
                default: break
                }
            }
            // Kaufstatus wird erst nach dem Start geladen: dann ebenfalls abgleichen.
            .onChange(of: purchases.status.requiresChoice) { _, _ in syncICloudOnOpen() }
            .onChange(of: tipsAllowed, initial: true) { _, isAllowed in
                SetupTip.isAllowed = isAllowed
            }
            .task { await TipVisibility.shared.observe() }
            .onChange(of: app.selectedTab, initial: true) { _, tab in
                if tab == .dashboard { Task { await ArrangeCardsTip.dashboardOpened.donate() } }
            }
            // „Kacheln anordnen“ erst nach dem Tipp zum Privatsphäre-Modus (nie zwei Popover gleichzeitig).
            .task {
                for await status in PrivacyModeTip().statusUpdates {
                    if case .invalidated = status { ArrangeCardsTip.isPrivacyTipDone = true }
                }
            }
    }
}

extension RootView {
    /// Entsperrt und das Klassenbuch ganz aufgeklappt: erst jetzt Einführung, Neuigkeiten und Tipps zeigen.
    private var isRevealed: Bool { !security.isLocked && book.phase == .open }

    private var cover: AppCover? {
        if book.phase != .open { return .book }
        if security.isLocked { return .lock }
        return scenePhase == .active ? nil : .privacy
    }

    @ViewBuilder
    private var coverPlaceholder: some View {
        if book.phase == .closed {
            Color(.classbookGreen)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        } else if security.isLocked {
            Rectangle()
                .fill(.thinMaterial)
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }

    /// iCloud gleicht als einziger Weg automatisch ab, beim Öffnen der App (nur Vollversion bzw. Testphase).
    private func syncICloudOnOpen() {
        guard scenePhase == .active, !purchases.status.requiresChoice else { return }
        Task {
            await iCloud.syncOnOpen(
                context: modelContext, settings: settings,
                deviceName: LocalSyncService.deviceName(teacher: settings.values.teacher)
            )
        }
    }

    private func perform(_ action: HomeScreenAction) {
        switch action {
        case .calendar: app.open(.calendar)
        case .feedback: openURL(AppInfo.feedbackMailURL)
        }
    }

    /// Tipps nur bei eingeschalteter Einstellung, nach der Einführung, entsperrt, im Vordergrund
    /// und ohne Neuigkeiten-Sheet (darüber kann kein Popover erscheinen).
    private var tipsAllowed: Bool {
        #if DEBUG
        if ScreenshotMode.isActive { return false }
        #endif
        return showsTips && hasCompletedOnboarding && isRevealed && scenePhase == .active
            && !whatsNewBinding.wrappedValue && onboardingMode == nil
    }

    /// Einführung bzw. Kaufseite, falls nötig: vor der Entscheidung und nach Ablauf nicht schließbar
    /// (wer die Einführung schon kennt, bekommt nur die Kaufseite), von der Testphasen-Kachel mit xmark.
    private var onboardingMode: OnboardingView.Mode? {
        switch purchases.status {
        case .expired: return .purchase(isClosable: false)
        case .notStarted: return hasCompletedOnboarding ? .purchase(isClosable: false) : .intro
        default:
            if !hasCompletedOnboarding { return .intro }
            if app.isPurchasePagePresented, purchases.status.trialDaysLeft != nil { return .purchase(isClosable: true) }
            return nil
        }
    }

    /// Wer die Einführung gerade gesehen hat, braucht die Neuigkeiten dieser Version nicht mehr.
    private func finishOnboarding() {
        hasCompletedOnboarding = true
        lastSeenWhatsNew = AppInfo.shortVersion
        app.isPurchasePagePresented = false
    }

    private var whatsNewBinding: Binding<Bool> {
        Binding(
            get: {
                guard let release = WhatsNew.current else { return false }
                return hasCompletedOnboarding && isRevealed && lastSeenWhatsNew != release.version
                    && !purchases.status.requiresChoice
            },
            set: { isPresented in
                if !isPresented, let release = WhatsNew.current { lastSeenWhatsNew = release.version }
            }
        )
    }

    private func onboardingBinding(isPhone: Bool) -> Binding<Bool> {
        Binding(
            get: {
                onboardingMode != nil && isRevealed
                    && Device(horizontalSizeClass: horizontalSizeClass).isPhone == isPhone
            },
            // Nur die Kaufseite von der Kachel lässt sich wegwischen (iPad-Sheet).
            set: { isPresented in
                if !isPresented { app.isPurchasePagePresented = false }
            }
        )
    }
}

extension View {
    /// Weiche Scroll-Kanten für alle Scroll-Container darunter. Einmal in `RootView` und
    /// zusätzlich in jedem Sheet/Popover/Vollbild-Cover (die erben es nicht). Erst ab iOS 26.
    @ViewBuilder
    func softScrollEdges() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }
}
