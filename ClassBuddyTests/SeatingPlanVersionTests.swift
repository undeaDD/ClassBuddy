import Foundation
import SwiftData
import Testing
@testable import ClassBuddy

@Suite("Sitzplan-Versionen und Grundrisse")
struct SeatingPlanVersionTests {
    init() {
        AppLanguage.current = .german
    }

    private static func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> [GridPoint] {
        [GridPoint(x, y), GridPoint(x + width, y), GridPoint(x + width, y + height), GridPoint(x, y + height), GridPoint(x, y)]
    }

    /// Raum mit drei Tischen, Klasse 7b mit drei Schülern.
    private struct Fixture {
        let context: ModelContext
        let room: Room
        let schoolClass: SchoolClass
        let students: [Student]
    }

    private static func fixture() throws -> Fixture {
        let context = try SeatingPlanTests.makeContext()
        let room = Room(name: "R 1")
        context.insert(room)
        room.replaceElements(with: shapes, in: context)
        let schoolClass = SchoolClass(shortName: "7b")
        context.insert(schoolClass)
        let students = ["Emma", "Ben", "Lea"].map { name in
            let student = Student(firstName: name, lastName: "S")
            context.insert(student)
            student.schoolClass = schoolClass
            return student
        }
        try context.save()
        return Fixture(context: context, room: room, schoolClass: schoolClass, students: students)
    }

    private static var shapes: [RoomShape] {
        [RoomShape(kind: .outline, points: rect(0, 0, 10, 6))] + (0..<3).map { RoomShape(kind: .table, points: rect(1 + 3 * $0, 1, 2, 1)) }
    }

    /// Setzt die Schüler der Reihe nach auf die Tische der Version.
    private static func seat(_ students: [Student], in version: SeatingPlanVersion, context: ModelContext) {
        for (student, table) in zip(students, SeatingPlan.tables(in: version.effectiveLayout)) {
            SeatingPlan.assign(student, to: table, in: version, context: context)
        }
    }

    @Test("Erste Version: feste ID, aktiv, Standard-Grundriss; zweiter Aufruf legt keine weitere an")
    func ensureActive() throws {
        let fixture = try Self.fixture()
        let version = SeatingPlanVersions.ensureActive(in: fixture.room, schoolClass: fixture.schoolClass, context: fixture.context)
        #expect(version.id == SeatingPlanVersions.firstVersionID(room: fixture.room.id, schoolClass: fixture.schoolClass.id))
        #expect(version.name == "Version 1" && version.isActive)
        #expect(version.effectiveLayout?.id == fixture.room.standardLayout?.id)
        let again = SeatingPlanVersions.ensureActive(in: fixture.room, schoolClass: fixture.schoolClass, context: fixture.context)
        #expect(again.id == version.id)
        #expect(SeatingPlanVersions.versions(in: fixture.room, schoolClass: fixture.schoolClass).count == 1)
    }

    @Test("Kopie übernimmt Plätze und Notiz und wird aktiv; die alte bleibt unverändert")
    func duplicate() throws {
        let fixture = try Self.fixture()
        let (context, room, schoolClass) = (fixture.context, fixture.room, fixture.schoolClass)
        let original = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        original.note = "Reihen"
        Self.seat(fixture.students, in: original, context: context)
        let copy = try #require(SeatingPlanVersions.duplicate(original, context: context))
        try context.save()

        #expect(copy.name == "Version 2" && copy.note == "Reihen")
        #expect(SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.id == copy.id)
        #expect(!original.isActive)
        #expect(SeatingPlan.occupants(in: copy).mapValues(\.id) == SeatingPlan.occupants(in: original).mapValues(\.id))

        // Umsetzen in der Kopie ändert das Original nicht.
        let tables = SeatingPlan.tables(in: copy.effectiveLayout)
        SeatingPlan.move(fixture.students[0], to: tables[1], in: copy, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: original)[tables[0].id]?.id == fixture.students[0].id)
        #expect(SeatingPlan.occupants(in: copy)[tables[1].id]?.id == fixture.students[0].id)
    }

    @Test("Leere Version, Aktivieren, Löschen: die letzte bleibt, gelöschte aktive übergibt an die jüngste")
    func emptyActivateDelete() throws {
        let fixture = try Self.fixture()
        let (context, room, schoolClass) = (fixture.context, fixture.room, fixture.schoolClass)
        let first = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        Self.seat(fixture.students, in: first, context: context)
        let empty = SeatingPlanVersions.createEmpty(in: room, schoolClass: schoolClass, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: empty).isEmpty)
        #expect(SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.id == empty.id)

        SeatingPlanVersions.activate(first)
        try context.save()
        #expect(SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.id == first.id)
        #expect(!empty.isActive)

        SeatingPlanVersions.delete(first, context: context)
        try context.save()
        #expect(SeatingPlanVersions.versions(in: room, schoolClass: schoolClass).map(\.id) == [empty.id])
        #expect(SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.id == empty.id)
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 0)

        SeatingPlanVersions.delete(empty, context: context)
        try context.save()
        #expect(SeatingPlanVersions.versions(in: room, schoolClass: schoolClass).count == 1)
    }

    @Test("Namen: nächste freie Nummer")
    func names() {
        #expect(SeatingPlanVersions.nextName(existing: ["Version 1"]) == "Version 2")
        #expect(SeatingPlanVersions.nextName(existing: ["Version 1", "Version 3"]) == "Version 4")
        #expect(SeatingPlanVersions.nextName(existing: ["Gruppen", "Version 3"]) == "Version 4")
        #expect(RoomLayouts.nextName(existing: ["Standard"]) == "Grundriss 2")
    }

    @Test("Grundriss nur für eine Version: neue Tische, Plätze ziehen mit, andere Versionen behalten den alten")
    func detach() throws {
        let fixture = try Self.fixture()
        let (context, room, schoolClass) = (fixture.context, fixture.room, fixture.schoolClass)
        let first = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        Self.seat(fixture.students, in: first, context: context)
        let second = try #require(SeatingPlanVersions.duplicate(first, context: context))
        try context.save()
        let standard = try #require(room.standardLayout)
        let standardShapes = standard.shapes

        // Letzten Tisch entfernen, nur für die zweite Version.
        let layout = try #require(RoomLayouts.detach(second, applying: Array(standardShapes.dropLast()), context: context))
        try context.save()

        #expect(room.layouts.count == 2 && layout.name == "Grundriss 2")
        #expect(room.standardLayout?.id == standard.id && standard.shapes == standardShapes)
        #expect(second.effectiveLayout?.id == layout.id && first.effectiveLayout?.id == standard.id)
        #expect(Set(layout.elements.map(\.id)).isDisjoint(with: standard.elements.map(\.id)))
        #expect(layout.seatCount == 2)
        #expect(SeatingPlan.occupants(in: first).count == 3)
        #expect(Set(SeatingPlan.occupants(in: second).values.map(\.id)) == Set(fixture.students.prefix(2).map(\.id)))
        #expect(RoomLayouts.versions(using: layout).map(\.id) == [second.id])
        #expect(RoomLayouts.versions(using: standard).map(\.id) == [first.id])
    }

    @Test("Grundriss wechseln gibt die Plätze frei; gelöschter Grundriss führt zurück zum Standard")
    func setAndDeleteLayout() throws {
        let fixture = try Self.fixture()
        let (context, room, schoolClass) = (fixture.context, fixture.room, fixture.schoolClass)
        let version = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        let standard = try #require(room.standardLayout)
        let other = try #require(RoomLayouts.detach(version, applying: standard.shapes, context: context))
        Self.seat(fixture.students, in: version, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: version).count == 3)

        SeatingPlanVersions.setLayout(standard, of: version, context: context)
        try context.save()
        #expect(version.effectiveLayout?.id == standard.id)
        #expect(SeatingPlan.occupants(in: version).isEmpty)

        SeatingPlanVersions.setLayout(other, of: version, context: context)
        Self.seat(fixture.students, in: version, context: context)
        RoomLayouts.delete(other, context: context)
        try context.save()
        #expect(room.layouts.map(\.id) == [standard.id])
        #expect(version.effectiveLayout?.id == standard.id)
        #expect(SeatingPlan.occupants(in: version).isEmpty)

        // Den Standard löscht `delete` nicht.
        RoomLayouts.delete(standard, context: context)
        #expect(room.layouts.count == 1)
    }

    @Test("Standard festlegen und Raum duplizieren kopiert alle Grundrisse ohne Sitzpläne")
    func standardAndCopy() throws {
        let fixture = try Self.fixture()
        let (context, room, schoolClass) = (fixture.context, fixture.room, fixture.schoolClass)
        let version = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        let other = try #require(RoomLayouts.detach(version, applying: Array(Self.shapes.dropLast()), context: context))
        RoomLayouts.setStandard(other)
        try context.save()
        #expect(room.standardLayout?.id == other.id)
        #expect(room.seatCount == 2)
        #expect(room.sortedLayouts.first?.id == other.id)

        let copy = Room(name: "R 2")
        context.insert(copy)
        RoomLayouts.copyLayouts(from: room, to: copy, context: context)
        try context.save()
        #expect(copy.layouts.count == 2)
        #expect(copy.shapes.map(\.kind) == room.shapes.map(\.kind))
        #expect(copy.seatCount == 2)
        #expect(copy.seatingPlans.isEmpty)
        #expect(Set(copy.elements.map(\.id)).isDisjoint(with: room.elements.map(\.id)))
    }

    @Test("Umstellung älterer Daten: Standard-Grundriss und „Version 1“ mit festen IDs, danach nichts mehr zu tun")
    func migration() throws {
        let context = try SeatingPlanTests.makeContext()
        let room = Room(name: "Alt")
        context.insert(room)
        let schoolClass = SchoolClass(shortName: "7b")
        context.insert(schoolClass)
        let student = Student(firstName: "Emma", lastName: "S")
        context.insert(student)
        student.schoolClass = schoolClass
        // Wie vor den Versionen: Elemente nur am Raum, Platz ohne Version, verwaiste Zuordnung ohne Schüler.
        let table = RoomElement(kind: .table, points: Self.rect(1, 1, 2, 1), order: 1, room: room)
        context.insert(table)
        context.insert(RoomElement(kind: .outline, points: Self.rect(0, 0, 10, 6), order: 0, room: room))
        context.insert(SeatAssignment(element: table, student: student))
        context.insert(SeatAssignment(element: table, student: nil))
        try context.save()

        #expect(SeatingPlanMigration.run(in: context))
        let standard = try #require(room.standardLayout)
        #expect(standard.id == Room.standardLayoutID(for: room.id))
        #expect(standard.elements.count == 2 && room.seatCount == 1)
        let version = try #require(SeatingPlanVersions.active(in: room, schoolClass: schoolClass))
        #expect(version.id == SeatingPlanVersions.firstVersionID(room: room.id, schoolClass: schoolClass.id))
        #expect(SeatingPlan.occupants(in: version) == [table.id: student])
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 1)
        #expect(!SeatingPlanMigration.run(in: context))
    }

    @Test("Abgeleitete IDs: gleich bei gleichen Teilen, verschieden sonst, gültige UUID Version 5")
    func derivedIDs() {
        let id = UUID.derived(from: ["layout", "A"])
        #expect(id == UUID.derived(from: ["layout", "A"]))
        #expect(id != UUID.derived(from: ["layout", "B"]))
        let text = id.uuidString
        #expect(Array(text)[14] == "5")
        #expect("89AB".contains(Array(text)[19]))
    }

    @Test("Mehrere aktive nach einem Sync: die zuletzt geänderte gilt")
    func conflictingActive() throws {
        let fixture = try Self.fixture()
        let (context, room, schoolClass) = (fixture.context, fixture.room, fixture.schoolClass)
        let first = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        let second = SeatingPlanVersions.createEmpty(in: room, schoolClass: schoolClass, context: context)
        first.isActive = true
        second.isActive = true
        first.lastModified = .now
        second.lastModified = .now.addingTimeInterval(-60)
        #expect(SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.id == first.id)
        #expect(SeatingPlanVersions.activeVersions(in: room).map(\.id) == [first.id])
    }
}
