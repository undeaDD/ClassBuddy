import Foundation
import SwiftData
import Testing
@testable import ClassBuddy

/// Sitzplan-Versionen in Randfällen: widersprüchliche Plätze nach einem Sync, Klassenwechsel, gemeinsam genutzte und
/// gelöschte Grundrisse.
@Suite("Sitzplan-Versionen: Randfälle")
struct SeatingPlanConsistencyTests {
    init() {
        AppLanguage.current = .german
    }

    private struct Fixture {
        let context: ModelContext
        let room: Room
        let schoolClass: SchoolClass
        let emma: Student
        let ben: Student
        let lea: Student
        let version: SeatingPlanVersion

        var tables: [RoomElement] { SeatingPlan.tables(in: version.effectiveLayout) }

        /// Platz ohne die Regeln von `SeatingPlan.assign`, wie er nach einem Sync entstehen kann.
        func insertSeat(_ student: Student, at table: RoomElement, secondsAgo: Double) {
            let seat = SeatAssignment(element: nil, student: nil)
            context.insert(seat)
            seat.element = table
            seat.student = student
            seat.version = version
            seat.createdAt = .now.addingTimeInterval(-secondsAgo)
        }
    }

    private static func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> [GridPoint] {
        [GridPoint(x, y), GridPoint(x + width, y), GridPoint(x + width, y + height), GridPoint(x, y + height), GridPoint(x, y)]
    }

    private static func fixture() throws -> Fixture {
        let context = try SeatingPlanTests.makeContext()
        let room = Room(name: "R 1")
        context.insert(room)
        room.replaceElements(with: [RoomShape(kind: .outline, points: rect(0, 0, 10, 6))] + (0..<3).map {
            RoomShape(kind: .table, points: rect(1 + 3 * $0, 1, 2, 1))
        }, in: context)
        let schoolClass = SchoolClass(shortName: "7b")
        context.insert(schoolClass)
        let students = ["Emma", "Ben", "Lea"].map { name in
            let student = Student(firstName: name, lastName: "S")
            context.insert(student)
            student.schoolClass = schoolClass
            return student
        }
        let version = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        try context.save()
        return Fixture(
            context: context, room: room, schoolClass: schoolClass, emma: students[0], ben: students[1], lea: students[2], version: version
        )
    }

    private static func seats(_ version: SeatingPlanVersion) -> [UUID: UUID] {
        SeatingPlan.occupants(in: version).mapValues(\.id)
    }

    // MARK: Widersprüchliche Plätze

    @Test("Schüler nach einem Sync auf zwei Tischen: nur der neuere Platz zählt")
    func studentSeatedTwice() throws {
        let fixture = try Self.fixture()
        fixture.insertSeat(fixture.emma, at: fixture.tables[0], secondsAgo: 60)
        fixture.insertSeat(fixture.emma, at: fixture.tables[1], secondsAgo: 10)
        try fixture.context.save()
        #expect(Self.seats(fixture.version) == [fixture.tables[1].id: fixture.emma.id])

        // Der alte Platz sieht frei aus: Ziehen dorthin muss gehen und danach gibt es nur noch einen.
        SeatingPlan.move(fixture.emma, to: fixture.tables[0], in: fixture.version, context: fixture.context)
        try fixture.context.save()
        #expect(Self.seats(fixture.version) == [fixture.tables[0].id: fixture.emma.id])
        #expect(fixture.version.assignments.count == 1)
    }

    @Test("Zwei Schüler nach einem Sync auf einem Tisch: der neuere sitzt, tauschen geht mit ihm")
    func tableTakenTwice() throws {
        let fixture = try Self.fixture()
        fixture.insertSeat(fixture.emma, at: fixture.tables[0], secondsAgo: 60)
        fixture.insertSeat(fixture.ben, at: fixture.tables[0], secondsAgo: 10)
        SeatingPlan.assign(fixture.lea, to: fixture.tables[1], in: fixture.version, context: fixture.context)
        try fixture.context.save()
        #expect(Self.seats(fixture.version) == [fixture.tables[0].id: fixture.ben.id, fixture.tables[1].id: fixture.lea.id])

        SeatingPlan.move(fixture.lea, to: fixture.tables[0], in: fixture.version, context: fixture.context)
        try fixture.context.save()
        #expect(Self.seats(fixture.version) == [fixture.tables[0].id: fixture.lea.id, fixture.tables[1].id: fixture.ben.id])
    }

    @Test("Klassenwechsel: der Platz wird frei, ein anderer Schüler nimmt ihn ohne Tausch")
    func studentChangesClass() throws {
        let fixture = try Self.fixture()
        let (context, version, tables) = (fixture.context, fixture.version, fixture.tables)
        SeatingPlan.assign(fixture.emma, to: tables[0], in: version, context: context)
        SeatingPlan.assign(fixture.ben, to: tables[1], in: version, context: context)
        let other = SchoolClass(shortName: "8a")
        context.insert(other)
        fixture.ben.schoolClass = other
        try context.save()
        #expect(Self.seats(version) == [tables[0].id: fixture.emma.id])

        SeatingPlan.move(fixture.emma, to: tables[1], in: version, context: context)
        try context.save()
        #expect(Self.seats(version) == [tables[1].id: fixture.emma.id])
        // Ben hat keinen unsichtbaren Platz behalten, der bei einer Rückkehr wieder auftaucht.
        #expect(version.assignments.compactMap(\.student?.id) == [fixture.emma.id])
    }

    // MARK: Versionen

    @Test("Verteilen und Freigeben in einer Version lassen die anderen unberührt")
    func bulkActionsStayInVersion() throws {
        let fixture = try Self.fixture()
        SeatingPlan.assign(fixture.emma, to: fixture.tables[2], in: fixture.version, context: fixture.context)
        let copy = try #require(SeatingPlanVersions.duplicate(fixture.version, context: fixture.context))
        try fixture.context.save()
        let before = Self.seats(fixture.version)

        #expect(SeatingPlan.shuffle(in: copy, context: fixture.context) == 0)
        try fixture.context.save()
        #expect(Self.seats(copy).count == 3 && Self.seats(fixture.version) == before)
        SeatingPlan.clearAll(in: copy, context: fixture.context)
        try fixture.context.save()
        #expect(Self.seats(copy).isEmpty && Self.seats(fixture.version) == before)
    }

    @Test("Inaktive Version löschen: aktive bleibt; zweite Klasse im selben Raum behält ihre Versionen")
    func deleteInactive() throws {
        let fixture = try Self.fixture()
        let (context, room) = (fixture.context, fixture.room)
        let other = SchoolClass(shortName: "8a")
        context.insert(other)
        let otherVersion = SeatingPlanVersions.ensureActive(in: room, schoolClass: other, context: context)
        SeatingPlan.assign(fixture.emma, to: fixture.tables[0], in: fixture.version, context: context)
        let second = SeatingPlanVersions.createEmpty(in: room, schoolClass: fixture.schoolClass, context: context)
        let third = try #require(SeatingPlanVersions.duplicate(fixture.version, context: context))
        try context.save()

        SeatingPlanVersions.delete(second, context: context)
        try context.save()
        #expect(SeatingPlanVersions.active(in: room, schoolClass: fixture.schoolClass)?.id == third.id)
        #expect(Self.seats(third) == [fixture.tables[0].id: fixture.emma.id])
        #expect(SeatingPlanVersions.active(in: room, schoolClass: other)?.id == otherVersion.id && otherVersion.isActive)
        #expect(SeatingPlanVersions.nextName(existing: [fixture.version.name, third.name]) == "Version 4")

        // Klasse löschen nimmt ihre Versionen und Plätze mit, die der anderen bleiben.
        context.delete(fixture.schoolClass)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<SeatingPlanVersion>()).map(\.id) == [otherVersion.id])
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 0)
    }

    @Test("Raum löschen nimmt Versionen, Grundrisse und Plätze mit, Klasse und Schüler bleiben")
    func deleteRoom() throws {
        let fixture = try Self.fixture()
        let context = fixture.context
        SeatingPlan.assign(fixture.emma, to: fixture.tables[0], in: fixture.version, context: context)
        let shapes = try #require(fixture.room.standardLayout).shapes
        RoomLayouts.detach(fixture.version, applying: shapes, context: context)
        try context.save()

        context.delete(fixture.room)
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<SeatingPlanVersion>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<RoomLayout>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<RoomElement>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 0)
        #expect(fixture.schoolClass.seatingPlans.isEmpty && fixture.schoolClass.students.count == 3)
    }

    // MARK: Grundrisse

    @Test("Gemeinsamer Grundriss für alle geändert: nur der geänderte Tisch wird frei, in jeder Version")
    func editSharedLayout() throws {
        let fixture = try Self.fixture()
        let (context, version, tables) = (fixture.context, fixture.version, fixture.tables)
        for (student, table) in zip([fixture.emma, fixture.ben, fixture.lea], tables) {
            SeatingPlan.assign(student, to: table, in: version, context: context)
        }
        let copy = try #require(SeatingPlanVersions.duplicate(version, context: context))
        try context.save()

        let layout = try #require(version.effectiveLayout)
        let moved = tables[2].id
        layout.replaceElements(with: layout.shapes.map { shape in
            shape.id == moved ? RoomShape(id: shape.id, kind: .table, points: Self.rect(4, 4, 2, 1)) : shape
        }, in: context)
        try context.save()

        let expected = [tables[0].id: fixture.emma.id, tables[1].id: fixture.ben.id]
        #expect(Self.seats(version) == expected && Self.seats(copy) == expected)
        #expect(version.assignments.count == 2 && copy.assignments.count == 2)
        // Der geänderte Tisch lässt sich wieder besetzen.
        let table = try #require(fixture.tables.first { $0.id == moved })
        SeatingPlan.assign(fixture.lea, to: table, in: copy, context: context)
        try context.save()
        #expect(Self.seats(copy).count == 3 && Self.seats(version).count == 2)
    }

    @Test("Eigener Grundriss mit nach links oben erweitertem Raum: alle Plätze bleiben")
    func detachWithShiftedOrigin() throws {
        let fixture = try Self.fixture()
        let (context, version) = (fixture.context, fixture.version)
        for (student, table) in zip([fixture.emma, fixture.ben, fixture.lea], fixture.tables) {
            SeatingPlan.assign(student, to: table, in: version, context: context)
        }
        try context.save()
        let standard = try #require(version.effectiveLayout)
        let shapes = standard.shapes.map { shape in
            shape.kind == .outline ? RoomShape(id: shape.id, kind: .outline, points: Self.rect(-2, -2, 12, 8)) : shape
        }
        let layout = try #require(RoomLayouts.detach(version, applying: shapes, context: context))
        try context.save()

        #expect(SeatingPlan.occupants(in: version).values.map(\.firstName).sorted() == ["Ben", "Emma", "Lea"])
        #expect(layout.shapes.first?.points.first == GridPoint(0, 0))
        // Neue Tische verschieben sich mit dem Ursprung, der bisherige Grundriss bleibt, wie er ist.
        #expect(SeatingPlan.tables(in: layout).first?.points.first == GridPoint(3, 3))
        #expect(SeatingPlan.tables(in: standard).first?.points.first == GridPoint(1, 1))
    }

    @Test("Neuer Standard: Versionen ohne eigenen Grundriss behalten den bisherigen und ihre Plätze")
    func changeStandardKeepsSeats() throws {
        let fixture = try Self.fixture()
        let (context, room, version) = (fixture.context, fixture.room, fixture.version)
        let standard = try #require(room.standardLayout)
        let other = SeatingPlanVersions.createEmpty(in: room, schoolClass: fixture.schoolClass, context: context)
        let layout = try #require(RoomLayouts.detach(other, applying: standard.shapes, context: context))
        // Wie nach dem Löschen eines Grundrisses auf einem anderen Gerät: gilt der Standard, ohne Verweis.
        version.layout = nil
        SeatingPlan.assign(fixture.emma, to: fixture.tables[0], in: version, context: context)
        try context.save()

        RoomLayouts.setStandard(layout)
        try context.save()
        #expect(room.standardLayout?.id == layout.id)
        #expect(version.effectiveLayout?.id == standard.id)
        #expect(SeatingPlan.occupants(in: version).values.map(\.id) == [fixture.emma.id])
    }

    @Test("Details des Raums: Standard wechseln und den alten Grundriss löschen")
    func roomDetails() throws {
        let fixture = try Self.fixture()
        let (context, room, version) = (fixture.context, fixture.room, fixture.version)
        SeatingPlan.assign(fixture.emma, to: fixture.tables[0], in: version, context: context)
        let standard = try #require(room.standardLayout)
        let second = SeatingPlanVersions.createEmpty(in: room, schoolClass: fixture.schoolClass, context: context)
        let layout = try #require(RoomLayouts.detach(second, applying: standard.shapes, context: context))
        SeatingPlan.assign(fixture.ben, to: SeatingPlan.tables(in: layout)[1], in: second, context: context)
        try context.save()

        var details = RoomDetails(room: room, editedLayout: layout)
        details.standardLayoutID = layout.id
        details.layouts.removeAll { $0.id == standard.id }
        details.apply(to: room, context: context)
        try context.save()

        #expect(room.layouts.map(\.id) == [layout.id] && room.standardLayout?.id == layout.id)
        #expect(version.effectiveLayout?.id == layout.id && SeatingPlan.occupants(in: version).isEmpty)
        #expect(SeatingPlan.occupants(in: second).values.map(\.id) == [fixture.ben.id])
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 1)
    }

    // MARK: Excel

    @Test("Excel: Reihenfolge der Versionen bleibt, auch wenn sie in derselben Minute entstanden sind")
    func backupKeepsOrder() throws {
        let fixture = try Self.fixture()
        let start = Date(timeIntervalSince1970: 1_790_000_040)
        fixture.version.createdAt = start
        for number in 1...8 {
            let version = SeatingPlanVersions.createEmpty(in: fixture.room, schoolClass: fixture.schoolClass, context: fixture.context)
            version.createdAt = start.addingTimeInterval(Double(number))
        }
        try fixture.context.save()

        let data = try Backup.export(context: fixture.context, settings: SchoolSettings.Values(), appearance: .system)
        let target = try SeatingPlanTests.makeContext()
        _ = try Backup.import(data, context: target, currentSettings: SchoolSettings.Values())
        let room = try #require(try target.fetch(FetchDescriptor<Room>()).first)
        let schoolClass = try #require(try target.fetch(FetchDescriptor<SchoolClass>()).first)
        #expect(SeatingPlanVersions.versions(in: room, schoolClass: schoolClass).map(\.name) == (1...9).map { "Version \($0)" })
        #expect(SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.name == "Version 9")
    }
}
