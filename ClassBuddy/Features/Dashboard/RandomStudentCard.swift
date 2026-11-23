import SwiftUI

/// Zufallsauswahl: antippen wählt eine Schülerin / einen Schüler der Klasse. Unten rechts schaltet
/// das Gehirn zwischen „jede Person einmal“ (bis alle dran waren) und „immer aus allen“ um.
struct RandomStudentCard: View {
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(ToastCenter.self) private var toasts
    let students: [Student]

    @AppStorage(RandomPool.modeKey) private var usesPool = true
    /// Bereits gezogene Personen dieser Klasse (bleibt über Neustarts erhalten).
    @AppStorage private var drawnStorage: String
    @State private var picked: Student?
    @State private var showsPoolEmpty = false

    init(schoolClass: SchoolClass) {
        students = schoolClass.students
        _drawnStorage = AppStorage(wrappedValue: "", RandomPool.drawnKey(classID: schoolClass.id))
    }

    private var drawn: Set<UUID> { RandomPool.decode(drawnStorage) }

    var body: some View {
        StatCard(
            title: DashboardBuiltInCard.randomStudent.title,
            value: picked.map(Self.shortName) ?? "?",
            detail: detail,
            symbol: DashboardBuiltInCard.randomStudent.symbol,
            trailingInset: Self.toggleSize
        ) {
            pick()
        }
        .id(picked?.id)
        .transition(.scale(scale: 0.96).combined(with: .opacity))
        .overlay(alignment: .bottomTrailing) { modeToggle }
        .alert(loc("Alle wurden ausgewählt"), isPresented: $showsPoolEmpty) {
            Button("Neu starten") {
                drawnStorage = ""
                pick()
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Jede Person war einmal dran. Von vorn beginnen?")
        }
    }

    private static let toggleSize: CGFloat = 36

    private var detail: String {
        if students.isEmpty { return loc("Noch keine Schüler") }
        if usesPool {
            let remaining = RandomPool.remaining(of: students.map(\.id), drawn: drawn).count
            return loc("Noch \(remaining) / \(students.count) übrig")
        }
        return picked == nil ? loc("Antippen zum Auswählen") : loc("Antippen für neue Auswahl")
    }

    private var modeToggle: some View {
        Button(action: Haptics.tapping {
            usesPool.toggle()
            // Eingeschaltet sind immer alle wieder dabei.
            if usesPool { drawnStorage = "" }
        }) {
            Image(icon: usesPool ? .brain : .brainSlash)
                .iconSize(22)
                .foregroundStyle(usesPool ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: Self.toggleSize, height: Self.toggleSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.trailing, 10)
        .padding(.bottom, 8)
        .help(usesPool ? loc("Jede Person nur einmal") : loc("Immer aus allen auswählen"))
        .accessibilityLabel(loc("Jede Person nur einmal"))
        .accessibilityValue(usesPool ? loc("Ein") : loc("Aus"))
    }

    private func pick() {
        // Im Privatsphäre-Modus nicht neu auslosen (Name bleibt ohnehin verborgen).
        guard !redactionReasons.contains(.privacy), !students.isEmpty else { return }
        let ids = students.map(\.id)
        let candidateIDs: [UUID]
        if usesPool {
            candidateIDs = RandomPool.remaining(of: ids, drawn: drawn)
            guard !candidateIDs.isEmpty else {
                showsPoolEmpty = true
                return
            }
        } else {
            // Ganz zufällig: auch zweimal hintereinander dieselbe Person.
            candidateIDs = ids
        }
        guard let id = candidateIDs.randomElement(), let student = students.first(where: { $0.id == id }) else { return }
        if usesPool {
            drawnStorage = RandomPool.encode(drawn.union([id]))
        } else if id == picked?.id, ids.count > 1 {
            toasts.info(loc("Pech gehabt, gleich nochmal dran!"))
        }
        withAnimation(.bouncy) { picked = student }
        FunStat.randomPicks.increment()
    }

    static func shortName(_ student: Student) -> String {
        [student.firstName, student.lastName.first.map { "\($0)." }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Zufallsauswahl ohne Wiederholung: wer schon dran war, wird bis zum Zurücksetzen nicht erneut gezogen.
nonisolated enum RandomPool {
    static let modeKey = "randomStudent.usesPool"

    static func drawnKey(classID: UUID) -> String { "randomStudent.drawn.\(classID.uuidString)" }

    /// Noch nicht gezogene Personen (neu hinzugekommene sind automatisch dabei).
    static func remaining(of students: [UUID], drawn: Set<UUID>) -> [UUID] {
        students.filter { !drawn.contains($0) }
    }

    static func encode(_ ids: Set<UUID>) -> String {
        ids.map(\.uuidString).sorted().joined(separator: ",")
    }

    static func decode(_ string: String) -> Set<UUID> {
        Set(string.split(separator: ",").compactMap { UUID(uuidString: String($0)) })
    }
}
