import SwiftData
import SwiftUI

/// Stammdaten eines Raums im Editor; übernommen erst beim Speichern des Raums.
struct RoomDetails: Equatable {
    var name = ""
    var subtitle = ""
    var category: RoomCategory = .classroom
    var assignments: [String] = []
    var equipment: [String] = []
    /// Grundrisse des Raums (umbenennen, Standard festlegen, löschen).
    var layouts: [LayoutDetails] = []
    var standardLayoutID: UUID?
    /// Im Editor geöffneter Grundriss: lässt sich hier nicht löschen.
    var editedLayoutID: UUID?

    struct LayoutDetails: Equatable, Identifiable {
        let id: UUID
        var name: String
        /// Sitzplan-Versionen (aller Klassen) mit diesem Grundriss.
        let usage: Int
    }

    init(room: Room?, editedLayout: RoomLayout? = nil) {
        guard let room else { return }
        name = room.name
        subtitle = room.subtitle
        category = room.category
        assignments = room.assignments
        equipment = room.equipment
        layouts = room.sortedLayouts.map { LayoutDetails(id: $0.id, name: $0.name, usage: RoomLayouts.versions(using: $0).count) }
        standardLayoutID = room.standardLayout?.id
        editedLayoutID = editedLayout?.id
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    func apply(to room: Room, context: ModelContext) {
        room.name = trimmedName
        room.subtitle = subtitle.trimmingCharacters(in: .whitespaces)
        room.category = category
        room.assignments = assignments
        room.equipment = equipment
        guard !layouts.isEmpty else { return }
        if let standardLayoutID, let standard = room.layouts.first(where: { $0.id == standardLayoutID }) {
            RoomLayouts.setStandard(standard)
        }
        let byID = Dictionary(layouts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for layout in room.layouts {
            if let details = byID[layout.id] {
                let name = details.name.trimmingCharacters(in: .whitespaces)
                if layout.name != name { layout.name = name }
            } else {
                RoomLayouts.delete(layout, context: context)
            }
        }
    }
}

/// Formular „Details“: Name, Untertitel, Kategorie, Fächer und Ausstattung.
struct RoomDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SchoolSettings.self) private var settings
    @Binding var details: RoomDetails
    /// Neuer Raum: Namensfeld beim Öffnen fokussieren.
    var focusesName = false

    @FocusState private var focus: Field?

    /// Tab-Reihenfolge mit externer Tastatur (`tabOrder`).
    private enum Field: Hashable {
        case name, subtitle
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Raum") {
                    Label {
                        TextField("Name (z. B. R 204)", text: $details.name)
                            .tabOrder(.name, in: [.name, .subtitle], focus: $focus)
                            .sensitive()
                    } icon: {
                        Image(icon: .label)
                    }
                    Label {
                        TextField("Untertitel (z. B. Physikraum, 2. OG)", text: $details.subtitle)
                            .tabOrder(.subtitle, in: [.name, .subtitle], focus: $focus)
                            .sensitive()
                    } icon: {
                        Image(icon: .label)
                    }
                    Picker(selection: $details.category) {
                        ForEach(RoomCategory.allCases) { category in
                            Text(category.displayTitle).tag(category)
                        }
                    } label: {
                        Label("Kategorie", symbol: AppTab.rooms.symbol)
                    }
                }

                Section {
                    ForEach(details.assignments, id: \.self) { subject in
                        Text(SchoolClass.displayName(ofSubject: subject))
                            .sensitive()
                    }
                    .onDelete { details.assignments.remove(atOffsets: $0) }
                    NavigationLink {
                        SubjectPickerView(subjects: $details.assignments, preferred: settings.values.teacher.subjects)
                    } label: {
                        Label("Fach hinzufügen", icon: .graduationCap)
                    }
                } header: {
                    Text("Fächer")
                } footer: {
                    Text(details.assignments.isEmpty
                        ? loc("Ohne Auswahl können hier alle Fächer unterrichtet werden.")
                        : loc("Zum Entfernen nach links wischen."))
                }

                if details.layouts.count > 1 {
                    layoutsSection
                }

                Section("Ausstattung") {
                    ForEach(details.equipment, id: \.self) { item in
                        Text(Room.displayName(ofEquipment: item))
                    }
                    .onDelete { details.equipment.remove(atOffsets: $0) }
                    NavigationLink {
                        MultiSelectPickerView(
                            title: loc("Ausstattung"),
                            selection: $details.equipment,
                            suggestions: Room.suggestedEquipment,
                            displayName: Room.displayName(ofEquipment:),
                            customPlaceholder: loc("Eigene Ausstattung")
                        )
                    } label: {
                        Label("Ausstattung hinzufügen", icon: .box)
                    }
                }
            }
            .readableFormWidth()
            .onAppear {
                if focusesName { focus = .name }
            }
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmButton(title: loc("Fertig")) { dismiss() }
                        .toolbarGroupBackground(prominent: true)
                }
            }
        }
    }
}

extension RoomDetailsView {
    /// Grundrisse: umbenennen, Standard wählen, löschen (nicht den Standard und nicht den geöffneten).
    var layoutsSection: some View {
        Section {
            ForEach($details.layouts) { $layout in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        TextField("Name des Grundrisses", text: $layout.name)
                            .sensitive()
                        Text(layoutCaption(layout))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(icon: .floorLayout)
                }
                .deleteDisabled(layout.id == details.standardLayoutID || layout.id == details.editedLayoutID)
            }
            .onDelete { details.layouts.remove(atOffsets: $0) }
            Picker(selection: $details.standardLayoutID) {
                ForEach(details.layouts) { layout in
                    Text(layout.name.trimmingCharacters(in: .whitespaces).isEmpty ? loc("Grundriss") : layout.name)
                        .tag(Optional(layout.id))
                }
            } label: {
                Label("Standard", icon: .check)
            }
        } header: {
            Text("Grundrisse")
        } footer: {
            Text("""
                Der Standard erscheint in der Raumübersicht. Zum Löschen nach links wischen: \
                Sitzpläne mit diesem Grundriss wechseln auf den Standard und verlieren ihre Plätze.
                """)
        }
    }

    private func layoutCaption(_ layout: RoomDetails.LayoutDetails) -> String {
        var parts = [layout.usage == 1 ? loc("1 Sitzplan") : loc("\(layout.usage) Sitzpläne")]
        if layout.id == details.editedLayoutID { parts.append(loc("Geöffnet")) }
        return parts.joined(separator: " · ")
    }
}

/// Mehrfachauswahl aus Vorschlägen plus eigene Einträge (Reihenfolge = Reihenfolge des Antippens).
struct MultiSelectPickerView: View {
    let title: String
    @Binding var selection: [String]
    let suggestions: [String]
    let displayName: (String) -> String
    let customPlaceholder: String

    @State private var customItem = ""

    var body: some View {
        List {
            Section {
                ForEach(suggestions, id: \.self, content: row)
            }
            Section("Eigene Einträge") {
                ForEach(selection.filter { !suggestions.contains($0) }, id: \.self, content: row)
                HStack {
                    TextField(customPlaceholder, text: $customItem)
                        .onSubmit(addCustomItem)
                    Button("Hinzufügen", icon: .check, action: addCustomItem)
                        .labelStyle(.iconOnly)
                        .disabled(customItem.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addCustomItem() {
        let item = customItem.trimmingCharacters(in: .whitespaces)
        guard !item.isEmpty else { return }
        if !selection.contains(item) { selection.append(item) }
        customItem = ""
    }

    private func row(_ item: String) -> some View {
        let isSelected = selection.contains(item)
        return Button {
            if isSelected {
                selection.removeAll { $0 == item }
            } else {
                selection.append(item)
            }
        } label: {
            HStack {
                Text(displayName(item))
                    .foregroundStyle(Color.primary)
                Spacer()
                if isSelected {
                    Image(icon: .check)
                        .iconSize(20)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
