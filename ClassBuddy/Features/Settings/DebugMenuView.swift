#if DEBUG
import SwiftData
import SwiftUI

/// Nur in Debug-Builds: schneller Zugriff auf schwer erreichbare Screens und Zustände
/// sowie Testdaten zum Ausprobieren.
struct DebugMenuView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AppModel.self) private var app
    @Environment(AppSecurity.self) private var security
    @Environment(SchoolSettings.self) private var settings
    @Environment(ToastCenter.self) private var toasts
    @Environment(PurchaseStore.self) private var purchases
    @Environment(LaunchBook.self) private var book
    @Query private var classes: [SchoolClass]

    @AppStorage(DebugMascotButton.storageKey) private var showsMascotButton = false
    @AppStorage(BuddyDebugState.storageKey) private var buddyState: BuddyDebugState = .real
    @State private var isLockPreviewPresented = false
    @State private var isPrivacyCoverPresented = false

    private var hasDummyData: Bool {
        classes.contains { DummyData.classIDs.contains($0.id) }
    }

    var body: some View {
        Form {
            Section {
                DebugActionRow(title: loc("Testdaten einfügen"), icon: .plus) {
                    insertDummyData()
                }
                .disabled(hasDummyData)
                DebugActionRow(title: loc("Testdaten entfernen"), icon: .trash) {
                    removeDummyData()
                }
                .disabled(!hasDummyData)
                DebugActionRow(title: loc("Demo-Klassenzimmer zurücksetzen"), icon: .floorLayout) {
                    RoomDemo.reset(in: modelContext)
                    toasts.success(loc("Demo-Klassenzimmer zurückgesetzt"))
                }
            } header: {
                Text("Testdaten")
            } footer: {
                Text("""
                    4 Klassen mit Schülern, ein Stundenplan (wöchentlich und einmalig) und Termine in der aktuellen Woche. \
                    Nur einmal einfügbar – erst nach dem Entfernen (oder „Alle lokalen Daten löschen“) wieder.
                    """)
            }

            Section {
                Toggle(isOn: $showsMascotButton) {
                    Label {
                        Text("Maskottchen-Button")
                    } icon: {
                        Image(.mascotButton)
                            .resizable()
                            .scaledToFit()
                    }
                }
            } header: {
                Text("Oberfläche")
            } footer: {
                Text("Unten rechts über der Tab-Leiste, öffnet dieses Menü.")
            }

            Section {
                Picker("Buddy-Zustand", selection: $buddyState) {
                    ForEach(BuddyDebugState.allCases) { state in
                        Text(verbatim: state.title).tag(state)
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("Buddy-Kachel")
            } footer: {
                Text("Gilt sofort auf der Übersicht und bleibt bis zum Zurückstellen auf „Echt“.")
            }

            Section {
                Picker("Kauf-Status", selection: Bindable(purchases).simulatedStatus) {
                    Text("Echt").tag(PurchaseStatus?.none)
                    ForEach(PurchaseStatus.debugCases, id: \.debugKey) { status in
                        Text(status.debugTitle).tag(Optional(status))
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("Kauf-Status simulieren")
            } footer: {
                Text("Bleibt bis zum Zurückstellen auf „Echt“. Testen und Kaufen schalten dann nur die Simulation weiter.")
            }

            Section("Sperre & Privatsphäre") {
                DebugActionRow(title: loc("App jetzt sperren"), icon: .lock) {
                    guard security.isAppLockEnabled else {
                        toasts.error(loc("App-Sperre ist in den App-Einstellungen ausgeschaltet."))
                        return
                    }
                    security.lock()
                }
                DebugActionRow(title: loc("Sperrbildschirm mit Fehlermeldung"), icon: .fingerprintLockCircle) {
                    isLockPreviewPresented = true
                }
                DebugActionRow(title: loc("Klassenbuch aufklappen"), icon: .bookOpen) {
                    book.replay()
                }
                DebugActionRow(title: loc("Privatsphäre-Abdeckung"), icon: .eyeClosed) {
                    isPrivacyCoverPresented = true
                }
            }

            WeatherDiagnosticsSection()

            Section("Leerzustände") {
                NavigationLink {
                    EmptyStateView(
                        title: loc("Keine Klasse ausgewählt"),
                        message: loc("Legen Sie oben links Ihre erste Klasse an.")
                    )
                    .hidesTabBar()
                } label: {
                    Label("Keine Klasse ausgewählt", icon: .userXmark)
                }
                NavigationLink {
                    EmptyStateView(
                        title: loc("Noch keine Schüler"),
                        message: loc("Fügen Sie über + oben rechts die Schülerinnen und Schüler der Klasse 7b hinzu.")
                    )
                    .hidesTabBar()
                } label: {
                    Label("Noch keine Schüler", symbol: AppTab.students.symbol)
                }
                NavigationLink {
                    EmptyStateView(
                        title: AppTab.rooms.title,
                        message: loc("Hier verwalten Sie bald Ihre Räume und deren Sitzordnungen.")
                    )
                    .hidesTabBar()
                } label: {
                    Label("Räume (Platzhalter)", symbol: AppTab.rooms.symbol)
                }
                NavigationLink {
                    SearchEmptyStateView(text: "Xylophon")
                        .hidesTabBar()
                } label: {
                    Label("Suche ohne Treffer", icon: .search)
                }
            }

            Section("Toasts") {
                DebugActionRow(title: loc("Erfolg"), icon: .toastSuccess) { toasts.success(loc("Export gespeichert")) }
                DebugActionRow(title: loc("Hinweis"), icon: .toastWarning) { toasts.info(loc("Keine Änderungen gefunden")) }
                DebugActionRow(title: loc("Fehler"), icon: .toastError) { toasts.error(loc("Import fehlgeschlagen: Datei beschädigt")) }
            }
        }
        .navigationTitle("Debug-Menü")
        .fullScreenCover(isPresented: $isLockPreviewPresented) {
            LockScreenView(previewError: loc("Authentifizierung fehlgeschlagen."))
                .overlay(alignment: .topTrailing) {
                    closeButton { isLockPreviewPresented = false }
                }
        }
        .fullScreenCover(isPresented: $isPrivacyCoverPresented) {
            PrivacyCoverView()
                .overlay(alignment: .topTrailing) {
                    closeButton { isPrivacyCoverPresented = false }
                }
        }
    }

    private func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Schließen", icon: .xmark)
                .labelStyle(.iconOnly)
                .padding(6)
        }
        .appGlassButtonStyle()
        .padding()
    }

    private func insertDummyData() {
        guard !hasDummyData else { return }
        let firstClass = DummyData.insert(into: modelContext, slotCount: settings.slots.count)
        do {
            try modelContext.save()
            app.selectedClassID = firstClass.id
            toasts.success(loc("Testdaten eingefügt"))
        } catch {
            toasts.error(loc("Testdaten fehlgeschlagen: \(error.localizedDescription)"))
        }
    }

    private func removeDummyData() {
        // Erst abwählen, dann löschen: sonst liest die Übersicht noch Werte der gelöschten Klasse (Absturz).
        if let selected = app.selectedClassID, DummyData.classIDs.contains(selected) {
            app.selectedClassID = classes.first { !DummyData.classIDs.contains($0.id) }?.id
        }
        DummyData.remove(from: modelContext, classes: classes)
        do {
            try modelContext.save()
            toasts.success(loc("Testdaten entfernt"))
        } catch {
            toasts.error(loc("Entfernen fehlgeschlagen: \(error.localizedDescription)"))
        }
    }
}

/// Aktionszeile: Text in Textfarbe (auch bei Löschen), nur das Icon in der Akzentfarbe.
private struct DebugActionRow: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let icon: AppIcon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(title).foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            } icon: {
                Image(icon: icon)
            }
        }
    }
}

/// Woher das Wetter auf der Übersicht zuletzt kam – und warum nicht von Apple (WeatherKit-Fehler).
private struct WeatherDiagnosticsSection: View {
    @State private var source: WeatherService.Source?
    @State private var appleError: String?

    var body: some View {
        Section {
            LabeledContent("Letzte Quelle", value: source.map { $0 == .apple ? "Apple (WeatherKit)" : "Open-Meteo" } ?? "–")
            if let appleError {
                Text(verbatim: appleError)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Wetter")
        } footer: {
            Text("Wird beim nächsten Laden der Wetter-Kachel aktualisiert (höchstens alle 30 Minuten).")
        }
        .task {
            source = await WeatherService.diagnostics.lastSource
            appleError = await WeatherService.diagnostics.lastAppleError
        }
    }
}

extension PurchaseStatus {
    fileprivate var debugTitle: String {
        switch self {
        case .loading: "Lädt"
        case .notStarted: "Nicht gestartet"
        case .trial(let days): "Testphase, \(trialDaysText(days).lowercased())"
        case .expired: "Abgelaufen"
        case .purchased: "Gekauft"
        }
    }
}

/// Schwebender Button unten rechts, nur das Maskottchen (ohne Glas, ohne Hintergrund). Öffnet das Debug-Menü.
struct DebugMascotButton: View {
    /// Schalter im Debug-Menü (Standard: aus).
    static let storageKey = "debug.showsMascotButton"

    let isPhone: Bool
    @AppStorage(storageKey) private var isEnabled = false
    @State private var isMenuPresented = false

    var body: some View {
        if isEnabled { button }
    }

    private var button: some View {
        Button {
            Haptics.tap()
            isMenuPresented = true
        } label: {
            Image(.mascotButton)
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Debug-Menü")
        // Über der Tab-Leiste (iPhone unten), auf dem iPad mit etwas Abstand zum Rand.
        .padding(.trailing, 16)
        .padding(.bottom, isPhone ? 90 : 24)
        .sheet(isPresented: $isMenuPresented) {
            NavigationStack {
                DebugMenuView()
                    .navigationTitle("Debug")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Schließen", icon: .xmark) { isMenuPresented = false }
                        }
                    }
            }
            .softScrollEdges()
        }
    }
}

#endif
