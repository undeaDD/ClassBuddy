import SwiftData
import SwiftUI

/// Toolbar-Menü der Sitzplan-Versionen: Version auswählen (= aktiv), neue Version als Kopie oder leer anlegen,
/// bearbeiten (Name, Notiz, Grundriss) und löschen. Die letzte Version lässt sich nicht löschen.
struct SeatingPlanVersionMenu: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ToastCenter.self) private var toasts
    let room: Room
    let schoolClass: SchoolClass
    let active: SeatingPlanVersion

    @State private var editing: SeatingPlanVersion?
    @State private var pendingDeletion: SeatingPlanVersion?

    private var versions: [SeatingPlanVersion] {
        SeatingPlanVersions.versions(in: room, schoolClass: schoolClass)
    }

    private var selection: Binding<UUID> {
        Binding(get: { active.id }, set: { id in
            guard let version = versions.first(where: { $0.id == id }), id != active.id else { return }
            SeatingPlanVersions.activate(version)
            save()
            Haptics.selection()
        })
    }

    var body: some View {
        Menu {
            Section("Versionen") {
                Picker("Version", selection: selection) {
                    // Zweiter Text = Untertitel im Menü.
                    ForEach(versions) { version in
                        VStack {
                            Text(version.displayName)
                            Text(subtitle(of: version))
                        }
                        .tag(version.id)
                    }
                }
                .pickerStyle(.inline)
            }
            Section {
                Button("Neue Version", icon: .duplicate) {
                    if let copy = SeatingPlanVersions.duplicate(active, context: modelContext), save() {
                        toasts.success(loc("\(copy.displayName) angelegt"))
                    }
                }
                Button("Neue leere Version", icon: .plus) {
                    let version = SeatingPlanVersions.createEmpty(in: room, schoolClass: schoolClass, context: modelContext)
                    if save() { toasts.success(loc("\(version.displayName) angelegt")) }
                }
            }
            Section {
                Button("Version bearbeiten", icon: .editPencil) { editing = active }
                Button("Version löschen", destructiveIcon: .trash) { pendingDeletion = active }
                    .disabled(versions.count < 2)
            }
        } label: {
            Label(active.displayName, icon: .version)
                .labelStyle(.titleAndIcon)
        }
        .confirmationDialog(
            "Version löschen?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { version in
            Button("Version löschen", role: .destructive) { delete(version) }
        } message: { version in
            Text("„\(version.displayName)“ und alle Plätze darin werden gelöscht.")
        }
        .sheet(item: $editing) { version in
            SeatingPlanVersionEditor(version: version)
                .softScrollEdges()
        }
    }

    /// „Erstellt am 22.11.2026 · Gruppentische“ (Grundriss nur, wenn der Raum mehrere hat).
    private func subtitle(of version: SeatingPlanVersion) -> String {
        var parts = [loc("Erstellt am \(version.createdAt.formatted(date: .numeric, time: .omitted))")]
        if room.layouts.count > 1, let layout = version.effectiveLayout {
            parts.append(layout.displayName)
        }
        return parts.joined(separator: " · ")
    }

    private func delete(_ version: SeatingPlanVersion) {
        let name = version.displayName
        SeatingPlanVersions.delete(version, context: modelContext)
        if save() { toasts.success(loc("\(name) gelöscht")) }
    }

    @discardableResult
    private func save() -> Bool {
        do {
            try modelContext.save()
            return true
        } catch {
            toasts.error(loc("Speichern fehlgeschlagen: \(error.localizedDescription)"))
            return false
        }
    }
}

/// Sheet „Version bearbeiten“: Name, Notiz, Grundriss und Erstelldatum. Ein anderer Grundriss gibt alle Plätze frei.
struct SeatingPlanVersionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AppSecurity.self) private var security
    @Environment(ToastCenter.self) private var toasts
    let version: SeatingPlanVersion

    @State private var name = ""
    @State private var note = ""
    @State private var layoutID: UUID?
    @State private var isLayoutChangeConfirmationPresented = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name, note
    }

    private var layouts: [RoomLayout] { version.room?.sortedLayouts ?? [] }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    private var changesLayout: Bool { layoutID != nil && layoutID != version.effectiveLayout?.id }

    var body: some View {
        NavigationStack {
            Form {
                Section("Version") {
                    Label {
                        TextField("Name (z. B. Gruppenarbeit)", text: $name)
                            .tabOrder(.name, in: [.name, .note], focus: $focus)
                            .sensitive()
                    } icon: {
                        Image(icon: .label)
                    }
                    Label {
                        TextField("Notiz (optional)", text: $note, axis: .vertical)
                            .lineLimit(3...8)
                            .tabOrder(.note, in: [.name, .note], focus: $focus)
                            .sensitive()
                    } icon: {
                        Image(icon: .notes)
                    }
                }

                Section {
                    Picker(selection: $layoutID) {
                        ForEach(layouts) { layout in
                            Text(layout.displayName).tag(Optional(layout.id))
                        }
                    } label: {
                        Label("Grundriss", icon: .floorLayout)
                    }
                    .disabled(layouts.count < 2)
                } footer: {
                    Text(layouts.count < 2
                        ? loc("Weitere Grundrisse entstehen, wenn Sie den Raum aus dem Sitzplan heraus nur für diese Version ändern.")
                        : loc("Mit einem anderen Grundriss werden alle Plätze dieser Version freigegeben."))
                }

                Section {
                    LabeledContent {
                        Text(version.createdAt.formatted(date: .long, time: .shortened))
                    } label: {
                        Label("Erstellt", icon: .calendar)
                    }
                }
            }
            .readableFormWidth()
            .navigationTitle("Version bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CancelButton()
                        .toolbarGroupBackground()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PrivacyModeButton()
                        .toolbarGroupBackground()
                }
                AppToolbarSpacer(placement: .topBarTrailing)
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmButton(title: loc("Sichern"), action: attemptSave)
                        .disabled(security.isPrivacyModeOn)
                        .toolbarGroupBackground(prominent: true)
                }
            }
            .confirmationDialog("Grundriss wechseln?", isPresented: $isLayoutChangeConfirmationPresented, titleVisibility: .visible) {
                Button("Wechseln und Plätze freigeben", role: .destructive, action: save)
            } message: {
                Text("Alle Plätze dieser Version werden freigegeben.")
            }
        }
        .onAppear {
            name = version.name
            note = version.note
            layoutID = version.effectiveLayout?.id
        }
    }

    private func attemptSave() {
        if changesLayout, !version.assignments.isEmpty {
            isLayoutChangeConfirmationPresented = true
        } else {
            save()
        }
    }

    private func save() {
        version.name = trimmedName
        version.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if changesLayout, let layout = layouts.first(where: { $0.id == layoutID }) {
            SeatingPlanVersions.setLayout(layout, of: version, context: modelContext)
        }
        do {
            try modelContext.save()
            dismiss()
        } catch {
            toasts.error(loc("Speichern fehlgeschlagen: \(error.localizedDescription)"))
        }
    }
}
