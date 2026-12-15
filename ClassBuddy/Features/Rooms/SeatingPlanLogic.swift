import Foundation
import SwiftData

/// Regeln des Sitzplans innerhalb einer Version: höchstens ein Schüler pro Tisch, je Schüler höchstens ein Tisch.
/// Jede Klasse hat in jedem Raum eigene Versionen, Klassen teilen sich darum keine Plätze.
enum SeatingPlan {
    /// Tische des Grundrisses in Zeichenreihenfolge.
    static func tables(in layout: RoomLayout?) -> [RoomElement] {
        (layout?.elements ?? []).filter { $0.kind == .table }.sorted { $0.order < $1.order }
    }

    /// Tisch-ID → Schüler auf diesem Tisch (nur Tische des Grundrisses der Version, nur Schüler ihrer Klasse).
    /// Nach einem Sync kann ein Schüler auf zwei Tischen oder ein Tisch doppelt besetzt sein (beide Geräte haben ohne
    /// Verbindung umgesetzt): Wie überall gilt der neuere Stand, jeder Schüler und jeder Tisch kommt höchstens einmal vor.
    static func occupants(in version: SeatingPlanVersion?) -> [UUID: Student] {
        guard let version else { return [:] }
        let tableIDs = Set(tables(in: version.effectiveLayout).map(\.id))
        var result: [UUID: Student] = [:]
        var seated: Set<UUID> = []
        let newestFirst = version.assignments.sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
        for assignment in newestFirst {
            guard let table = assignment.element, tableIDs.contains(table.id), result[table.id] == nil,
                  let student = assignment.student, student.schoolClass?.id == version.schoolClass?.id,
                  seated.insert(student.id).inserted
            else { continue }
            result[table.id] = student
        }
        return result
    }

    /// Setzt den Schüler auf den Tisch. Sein bisheriger Platz und ein bisheriger Schüler auf dem Tisch werden
    /// (in dieser Version) freigegeben.
    static func assign(_ student: Student, to table: RoomElement, in version: SeatingPlanVersion, context: ModelContext) {
        guard table.layout?.id == version.effectiveLayout?.id else { return }
        let replaced = version.assignments.filter { $0.student?.id == student.id || $0.element?.id == table.id }
        delete(replaced, in: context)
        let assignment = SeatAssignment(element: nil, student: nil)
        context.insert(assignment)
        assignment.element = table
        assignment.student = student
        assignment.version = version
    }

    /// Zieht einen Schüler auf einen Tisch (aus der Liste oder von einem anderen Tisch).
    /// Kommt er von einem anderen Tisch und sitzt auf dem Ziel schon jemand, tauschen beide die Plätze.
    static func move(_ student: Student, to table: RoomElement, in version: SeatingPlanVersion, context: ModelContext) {
        // Nur sichtbare Plätze zählen, nicht Reste nach einem Sync oder von Schülern, die die Klasse gewechselt haben.
        let seats = occupants(in: version)
        let previousID = seats.first { $0.value.id == student.id }?.key
        guard previousID != table.id else { return }
        let previous = tables(in: version.effectiveLayout).first { $0.id == previousID }
        let other = seats[table.id]
        assign(student, to: table, in: version, context: context)
        if let other, let previous {
            assign(other, to: previous, in: version, context: context)
        }
    }

    /// Gibt den Tisch in dieser Version frei.
    static func clear(_ table: RoomElement, in version: SeatingPlanVersion, context: ModelContext) {
        delete(version.assignments.filter { $0.element?.id == table.id }, in: context)
    }

    /// Gibt alle Plätze der Version frei.
    static func clearAll(in version: SeatingPlanVersion, context: ModelContext) {
        delete(version.assignments, in: context)
    }

    /// Verteilt alle Schüler der Klasse zufällig neu. Liefert die Zahl der Schüler ohne Platz.
    @discardableResult
    static func shuffle(in version: SeatingPlanVersion, context: ModelContext) -> Int {
        guard let schoolClass = version.schoolClass else { return 0 }
        clearAll(in: version, context: context)
        let tables = Dictionary(tables(in: version.effectiveLayout).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let students = Dictionary(schoolClass.students.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var generator = SystemRandomNumberGenerator()
        let plan = randomPlan(students: Array(students.keys), tables: Array(tables.keys), using: &generator)
        for (studentID, tableID) in plan {
            guard let student = students[studentID], let table = tables[tableID] else { continue }
            assign(student, to: table, in: version, context: context)
        }
        return students.count - plan.count
    }

    /// Zufällige Zuordnung Schüler → Tisch (rein, testbar). Gibt es mehr Schüler als Tische,
    /// bleiben die übrigen ohne Platz; gibt es mehr Tische, bleiben zufällige Tische frei.
    static func randomPlan<G: RandomNumberGenerator>(students: [UUID], tables: [UUID], using generator: inout G) -> [UUID: UUID] {
        let students = students.shuffled(using: &generator)
        let tables = tables.shuffled(using: &generator)
        return Dictionary(zip(students, tables).map { ($0, $1) }, uniquingKeysWith: { first, _ in first })
    }

    /// Löscht Zuordnungen und nimmt sie sofort aus den Beziehungen (sonst bis zum Speichern noch sichtbar).
    static func delete(_ assignments: [SeatAssignment], in context: ModelContext) {
        let ids = Set(assignments.map(\.id))
        guard !ids.isEmpty else { return }
        for assignment in assignments {
            assignment.element?.seatAssignments.removeAll { ids.contains($0.id) }
            assignment.student?.seatAssignments.removeAll { ids.contains($0.id) }
            assignment.version?.assignments.removeAll { ids.contains($0.id) }
            context.delete(assignment)
        }
    }
}
