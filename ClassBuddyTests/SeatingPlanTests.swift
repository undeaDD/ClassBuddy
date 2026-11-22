import Foundation
import SwiftData
import Testing
@testable import ClassBuddy

@Suite("Sitzplan: Zuordnen, Freigeben, Zufällig verteilen")
struct SeatingPlanTests {
    init() {
        AppLanguage.current = .german
    }

    private static func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> [GridPoint] {
        [GridPoint(x, y), GridPoint(x + width, y), GridPoint(x + width, y + height), GridPoint(x, y + height), GridPoint(x, y)]
    }

    /// Raum mit drei Tischen und zwei Klassen (je zwei Schüler), je Klasse die aktive „Version 1“.
    private struct Fixture {
        let context: ModelContext
        let room: Room
        let tables: [RoomElement]
        let first: SchoolClass
        let second: SchoolClass
        let firstVersion: SeatingPlanVersion
        let secondVersion: SeatingPlanVersion
    }

    static func makeContext() throws -> ModelContext {
        let container = try ModelContainer(
            for: SchoolClass.self, Student.self, Lesson.self, CalendarEntry.self, Room.self, RoomLayout.self, RoomElement.self,
            SeatingPlanVersion.self, SeatAssignment.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        return ModelContext(container)
    }

    private static func fixture() throws -> Fixture {
        let context = try makeContext()
        let room = Room(name: "R 1")
        context.insert(room)
        let shapes = [RoomShape(kind: .outline, points: rect(0, 0, 10, 6))]
            + (0..<3).map { RoomShape(kind: .table, points: rect(1 + 3 * $0, 1, 2, 1)) }
        room.replaceElements(with: shapes, in: context)
        let first = SchoolClass(shortName: "7b"), second = SchoolClass(shortName: "8a")
        context.insert(first)
        context.insert(second)
        for (schoolClass, names) in [(first, ["Emma", "Ben"]), (second, ["Lea", "Tom"])] {
            for name in names {
                let student = Student(firstName: name, lastName: "S")
                context.insert(student)
                student.schoolClass = schoolClass
            }
        }
        let firstVersion = SeatingPlanVersions.ensureActive(in: room, schoolClass: first, context: context)
        let secondVersion = SeatingPlanVersions.ensureActive(in: room, schoolClass: second, context: context)
        try context.save()
        return Fixture(
            context: context, room: room, tables: SeatingPlan.tables(in: room.standardLayout), first: first, second: second,
            firstVersion: firstVersion, secondVersion: secondVersion
        )
    }

    @Test("Umsetzen gibt den alten Platz frei, besetzter Tisch wird ersetzt, andere Klassen bleiben")
    func seatingAssign() throws {
        let fixture = try Self.fixture()
        let (context, tables, first, second) = (fixture.context, fixture.tables, fixture.first, fixture.second)
        let (firstVersion, secondVersion) = (fixture.firstVersion, fixture.secondVersion)
        let emma = try #require(first.students.first { $0.firstName == "Emma" })
        let ben = try #require(first.students.first { $0.firstName == "Ben" })
        let lea = try #require(second.students.first)

        SeatingPlan.assign(emma, to: tables[0], in: firstVersion, context: context)
        SeatingPlan.assign(lea, to: tables[0], in: secondVersion, context: context)
        SeatingPlan.assign(emma, to: tables[1], in: firstVersion, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: firstVersion).mapValues(\.id) == [tables[1].id: emma.id])
        #expect(SeatingPlan.occupants(in: secondVersion).mapValues(\.id) == [tables[0].id: lea.id])

        SeatingPlan.assign(ben, to: tables[1], in: firstVersion, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: firstVersion).mapValues(\.id) == [tables[1].id: ben.id])
        #expect(emma.seatAssignments.isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 2)
    }

    @Test("Freigeben und alle freigeben betreffen nur die eigene Version")
    func seatingClear() throws {
        let fixture = try Self.fixture()
        let (context, tables, first, second) = (fixture.context, fixture.tables, fixture.first, fixture.second)
        for (index, student) in first.students.enumerated() {
            SeatingPlan.assign(student, to: tables[index], in: fixture.firstVersion, context: context)
        }
        SeatingPlan.assign(try #require(second.students.first), to: tables[0], in: fixture.secondVersion, context: context)
        SeatingPlan.clear(tables[0], in: fixture.firstVersion, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: fixture.firstVersion).count == 1)

        SeatingPlan.clearAll(in: fixture.firstVersion, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: fixture.firstVersion).isEmpty)
        #expect(SeatingPlan.occupants(in: fixture.secondVersion).count == 1)
    }

    @Test("zufällig verteilen nutzt jeden Tisch höchstens einmal")
    func seatingShuffle() throws {
        let fixture = try Self.fixture()
        let (context, first) = (fixture.context, fixture.first)
        #expect(SeatingPlan.shuffle(in: fixture.firstVersion, context: context) == 0)
        try context.save()
        let occupants = SeatingPlan.occupants(in: fixture.firstVersion)
        #expect(Set(occupants.values.map(\.id)) == Set(first.students.map(\.id)))

        let students = (0..<5).map { _ in UUID() }, tables = (0..<3).map { _ in UUID() }
        var generator = SystemRandomNumberGenerator()
        let plan = SeatingPlan.randomPlan(students: students, tables: tables, using: &generator)
        #expect(plan.count == 3)
        #expect(Set(plan.values) == Set(tables))
        #expect(SeatingPlan.randomPlan(students: Array(students.prefix(2)), tables: tables, using: &generator).count == 2)
    }

    @Test("Ziehen auf einen besetzten Tisch tauscht die Plätze; aus der Liste ersetzt es den Schüler")
    func seatingMove() throws {
        let fixture = try Self.fixture()
        let (context, tables, first, version) = (fixture.context, fixture.tables, fixture.first, fixture.firstVersion)
        let emma = try #require(first.students.first { $0.firstName == "Emma" })
        let ben = try #require(first.students.first { $0.firstName == "Ben" })
        SeatingPlan.assign(emma, to: tables[0], in: version, context: context)
        SeatingPlan.assign(ben, to: tables[1], in: version, context: context)

        SeatingPlan.move(emma, to: tables[1], in: version, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: version).mapValues(\.id) == [tables[1].id: emma.id, tables[0].id: ben.id])

        SeatingPlan.move(emma, to: tables[2], in: version, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: version).mapValues(\.id) == [tables[2].id: emma.id, tables[0].id: ben.id])

        SeatingPlan.clear(tables[2], in: version, context: context)
        SeatingPlan.move(emma, to: tables[0], in: version, context: context)
        try context.save()
        #expect(SeatingPlan.occupants(in: version).mapValues(\.id) == [tables[0].id: emma.id])
        #expect(try context.fetchCount(FetchDescriptor<SeatAssignment>()) == 1)
    }

    @Test("Excel: Sitzplätze, Versionen und Grundrisse überstehen Export und Import")
    func seatingBackupRoundTrip() throws {
        let fixture = try Self.fixture()
        let (context, room, tables, first, second) = (fixture.context, fixture.room, fixture.tables, fixture.first, fixture.second)
        for (index, student) in first.students.enumerated() {
            SeatingPlan.assign(student, to: tables[index], in: fixture.firstVersion, context: context)
        }
        SeatingPlan.assign(try #require(second.students.first), to: tables[0], in: fixture.secondVersion, context: context)
        // Zweite Version der 7b mit eigenem Grundriss (ein Tisch weniger), aktiv, mit Notiz.
        let group = try #require(SeatingPlanVersions.duplicate(fixture.firstVersion, context: context))
        group.name = "Gruppenarbeit"
        group.note = "Fenster offen"
        let groupLayout = try #require(RoomLayouts.detach(group, applying: Array(room.shapes.dropLast()), context: context))
        groupLayout.name = "Gruppentische"
        try context.save()
        let expected = [fixture.firstVersion, group, fixture.secondVersion].map { SeatingPlan.occupants(in: $0).mapValues(\.id) }

        let data = try Backup.export(context: context, settings: SchoolSettings.Values(), appearance: .system)
        let target = try Self.makeContext()
        let result = try Backup.import(data, context: target, currentSettings: SchoolSettings.Values())

        #expect(result.summary.seats == 5)
        let importedRoom = try #require(try target.fetch(FetchDescriptor<Room>()).first)
        #expect(importedRoom.layouts.count == 2)
        #expect(importedRoom.standardLayout?.id == room.standardLayout?.id)
        #expect(importedRoom.shapes == room.shapes)
        let versions = try target.fetch(FetchDescriptor<SeatingPlanVersion>())
        let imported = try [fixture.firstVersion, group, fixture.secondVersion].map { version in
            try #require(versions.first { $0.id == version.id })
        }
        #expect(imported.map { SeatingPlan.occupants(in: $0).mapValues(\.id) } == expected)
        #expect(imported[1].name == "Gruppenarbeit" && imported[1].note == "Fenster offen")
        #expect(imported[1].effectiveLayout?.name == "Gruppentische")
        #expect(imported[1].effectiveLayout?.shapes == groupLayout.shapes)
        let importedFirst = try #require(try target.fetch(FetchDescriptor<SchoolClass>()).first { $0.id == first.id })
        #expect(SeatingPlanVersions.active(in: importedRoom, schoolClass: importedFirst)?.id == group.id)
    }

    @Test("Excel: ältere Datei ohne Versionen legt „Version 1“ je Klasse an")
    func seatingImportOlderFile() throws {
        let fixture = try Self.fixture()
        let (context, tables, first, second) = (fixture.context, fixture.tables, fixture.first, fixture.second)
        let emma = try #require(first.students.first)
        let lea = try #require(second.students.first)
        SeatingPlan.assign(emma, to: tables[0], in: fixture.firstVersion, context: context)
        SeatingPlan.assign(lea, to: tables[0], in: fixture.secondVersion, context: context)
        try context.save()
        // Wie eine Datei älterer Versionen: ohne Grundrisse und Versionen, ohne Spalten Grundriss-ID und Version-ID.
        let sheets = try XLSX.read(Backup.export(context: context, settings: SchoolSettings.Values(), appearance: .system))
        let older = sheets
            .filter { $0.key != Backup.Sheet.roomLayouts && $0.key != Backup.Sheet.seatingVersions }
            .map { name, rows in
                let trimsLastColumn = [Backup.Sheet.roomElements, Backup.Sheet.seats].contains(name)
                return XLSXSheet(name: name, rows: trimsLastColumn ? rows.map { Array($0.dropLast()) } : rows)
            }

        let target = try Self.makeContext()
        let result = try Backup.import(XLSX.write(older), context: target, currentSettings: SchoolSettings.Values())
        #expect(result.summary.seats == 2)
        let room = try #require(try target.fetch(FetchDescriptor<Room>()).first)
        #expect(room.layouts.count == 1 && room.standardLayout?.id == Room.standardLayoutID(for: room.id))
        let classes = try target.fetch(FetchDescriptor<SchoolClass>())
        for (schoolClass, student) in [(first, emma), (second, lea)] {
            let imported = try #require(classes.first { $0.id == schoolClass.id })
            let version = try #require(SeatingPlanVersions.active(in: room, schoolClass: imported))
            #expect(version.name == "Version 1")
            #expect(SeatingPlan.occupants(in: version).mapValues(\.id) == [tables[0].id: student.id])
        }
    }

    @Test("Notizen-Tab steht nach den Räumen und nutzt die Klassenauswahl")
    func notesTab() {
        #expect(AppTabSection.schoolClass.tabs == [.rooms, .board, .checklists, .notes])
        #expect(AppTab.notes.usesClassSelection)
        #expect(AppTab.notes.symbol == .custom(.notes))
    }

    @Test("PDF des Sitzplans wird erzeugt")
    @MainActor
    func seatingPDF() throws {
        let fixture = try Self.fixture()
        let student = try #require(fixture.first.students.first)
        SeatingPlan.assign(student, to: fixture.tables[0], in: fixture.firstVersion, context: fixture.context)
        let occupants = SeatingPlan.occupants(in: fixture.firstVersion)
        let url = try #require(SeatingPlanPDF.make(shapes: fixture.room.shapes, subtitle: "R 1 · Klasse 7b", occupants: occupants))
        #expect(try Data(contentsOf: url).count > 1000)
    }

    @Test("Termin mit Raum: übersteht Excel, Raum löschen lässt den Termin ohne Raum")
    func entryRoom() throws {
        let fixture = try Self.fixture()
        let (context, room) = (fixture.context, fixture.room)
        let entry = CalendarEntry(title: "Vertretung", start: .now, end: .now.addingTimeInterval(2700))
        context.insert(entry)
        entry.room = room
        try context.save()

        let data = try Backup.export(context: context, settings: SchoolSettings.Values(), appearance: .system)
        let target = try Self.makeContext()
        _ = try Backup.import(data, context: target, currentSettings: SchoolSettings.Values())
        let imported = try #require(try target.fetch(FetchDescriptor<CalendarEntry>()).first)
        #expect(imported.room?.id == room.id)

        context.delete(room)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<CalendarEntry>()).first?.room == nil)
    }

    @Test("Geschlechts-Symbole werden auf ihre sichtbare Mitte verschoben", arguments: [Gender.female, .male, .diverse])
    @MainActor
    func glyphCentering(gender: Gender) {
        let offset = GlyphCentering.offset(of: gender.symbol, size: 20, weight: .bold)
        #expect(abs(offset.width) < 10 && abs(offset.height) < 10)
        #expect(GlyphCentering.offset(of: "", size: 20, weight: .bold) == .zero)
    }
}
