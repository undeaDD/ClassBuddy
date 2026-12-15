import Foundation
import SwiftData

// Räume, Grundrisse, Raumelemente, Sitzplan-Versionen und Sitzplätze im Excel-Export (Teil von `Backup`).
// Ältere Exporte ohne „Grundrisse“ und „Sitzplan-Versionen“: alle Elemente bilden den Standard-Grundriss, die Plätze
// jeder Klasse landen in „Version 1“.
extension Backup {
    static func roomsSheet(_ rooms: [Room]) -> XLSXSheet {
        XLSXSheet(name: Sheet.rooms, rows: [
            ["ID", "Name", "Untertitel", "Kategorie", "Fächer", "Ausstattung", "Reihenfolge", "Erstellt"],
        ] + rooms.map {
            [$0.id.uuidString, $0.name, $0.subtitle, $0.category.title, Cell.list($0.assignments), Cell.list($0.equipment),
             "\($0.sortIndex)", Cell.dateTime($0.createdAt)]
        })
    }

    static func roomLayoutsSheet(_ rooms: [Room]) -> XLSXSheet {
        XLSXSheet(name: Sheet.roomLayouts, rows: [
            ["ID", "Raum-ID", "Raum", "Name", "Standard", "Erstellt"],
        ] + rooms.flatMap { room in
            let standardID = room.standardLayout?.id
            return room.sortedLayouts.map {
                [$0.id.uuidString, room.id.uuidString, room.name, $0.name, Cell.bool($0.id == standardID), Cell.dateTime($0.createdAt)]
            }
        })
    }

    /// Grundriss-ID als letzte Spalte, damit ältere Versionen der App die Datei weiter lesen.
    static func roomElementsSheet(_ rooms: [Room]) -> XLSXSheet {
        XLSXSheet(name: Sheet.roomElements, rows: [
            ["ID", "Raum-ID", "Raum", "Art", "Punkte", "Grundriss-ID"],
        ] + rooms.flatMap { room in
            room.sortedLayouts.flatMap { layout in
                layout.shapes.map {
                    [$0.id.uuidString, room.id.uuidString, room.name, $0.kind.title, Cell.points($0.points), layout.id.uuidString]
                }
            }
        })
    }

    static func seatingVersionsSheet(_ rooms: [Room]) -> XLSXSheet {
        XLSXSheet(name: Sheet.seatingVersions, rows: [
            ["ID", "Raum-ID", "Raum", "Klassen-ID", "Klasse", "Grundriss-ID", "Name", "Notiz", "Aktiv", "Erstellt"],
        ] + rooms.flatMap { room in
            room.seatingPlans.sorted { $0.createdAt < $1.createdAt }.compactMap { version in
                version.schoolClass.map { schoolClass in
                    let isActive = SeatingPlanVersions.active(in: room, schoolClass: schoolClass)?.id == version.id
                    return [version.id.uuidString, room.id.uuidString, room.name, schoolClass.id.uuidString, schoolClass.shortName,
                            version.effectiveLayout?.id.uuidString ?? "", version.name, version.note, Cell.bool(isActive),
                            Cell.dateTime(version.createdAt)]
                }
            }
        })
    }

    /// Sitzplan: Schüler je Tisch und Version (eine Zeile je Zuordnung).
    static func seatsSheet(_ rooms: [Room]) -> XLSXSheet {
        XLSXSheet(name: Sheet.seats, rows: [
            ["ID", "Tisch-ID", "Raum", "Schüler-ID", "Schüler", "Klasse", "Version-ID"],
        ] + rooms.flatMap { room in
            room.seatingPlans.sorted { $0.createdAt < $1.createdAt }.flatMap { version in
                version.assignments.sorted { $0.createdAt < $1.createdAt }.compactMap { assignment in
                    guard let table = assignment.element, let student = assignment.student else { return nil }
                    return [assignment.id.uuidString, table.id.uuidString, room.name, student.id.uuidString, student.fullName,
                            student.schoolClass?.shortName ?? "", version.id.uuidString]
                }
            }
        })
    }
}

extension Backup.Importer {
    /// Räume mit ihren Grundrissen; dieselbe Gültigkeitsprüfung wie im Editor. Ist der Standard-Grundriss ungültig,
    /// wird der Raum übersprungen, andere ungültige Grundrisse fallen allein weg.
    mutating func importRooms(
        _ rows: [Backup.Table.Row], layouts layoutRows: [Backup.Table.Row], elements elementRows: [Backup.Table.Row]
    ) {
        let elementsByRoom = Dictionary(grouping: elementRows) { $0["Raum-ID"] }
        let layoutsByRoom = Dictionary(grouping: layoutRows) { $0["Raum-ID"] }
        for row in rows {
            guard let name = row["Name"].nonEmpty else { continue }
            let id = UUID(uuidString: row["ID"]).flatMap { roomsByID[$0] == nil ? $0 : nil } ?? UUID()
            let roomLayouts = layoutsByRoom[row["ID"]] ?? []
            // Standard: markierte Zeile, sonst die erste; Elemente ohne bekannten Grundriss gehören zum Standard.
            let standardRow = roomLayouts.first { Backup.Cell.parseBool($0["Standard"]) == true } ?? roomLayouts.first
            let knownIDs = Set(roomLayouts.map { $0["ID"] })
            let elementsByLayout = Dictionary(grouping: elementsByRoom[row["ID"]] ?? []) { element in
                knownIDs.contains(element["Grundriss-ID"]) ? element["Grundriss-ID"] : standardRow?["ID"] ?? ""
            }
            guard let standardShapes = Self.shapes(from: elementsByLayout[standardRow?["ID"] ?? ""] ?? []),
                  RoomValidation.isValid(standardShapes) else {
                summary.invalidRooms.append(name)
                continue
            }
            let room = Room(
                id: id,
                name: name,
                subtitle: row["Untertitel"],
                category: Backup.Cell.parseRoomCategory(row["Kategorie"]),
                assignments: Backup.Cell.parseList(row["Fächer"]),
                sortIndex: Int(row["Reihenfolge"]) ?? roomsByID.count,
                createdAt: Backup.Cell.parseDateTime(row["Erstellt"]) ?? .now
            )
            room.equipment = Backup.Cell.parseList(row["Ausstattung"])
            context.insert(room)
            if let standardRow {
                insertLayout(standardRow, isStandard: true, shapes: standardShapes, in: room)
            } else {
                room.replaceElements(with: standardShapes, in: context)
            }
            for (index, layoutRow) in roomLayouts.enumerated() where layoutRow["ID"] != standardRow?["ID"] {
                guard let shapes = Self.shapes(from: elementsByLayout[layoutRow["ID"]] ?? []), RoomValidation.isValid(shapes) else {
                    summary.invalidRooms.append("\(name) (\(layoutRow["Name"]))")
                    continue
                }
                insertLayout(layoutRow, isStandard: false, shapes: shapes, in: room, index: index)
            }
            roomsByID[id] = room
            summary.rooms += 1
        }
    }

    /// Erstellt-Datum einer Zeile. Die Datei kennt nur Minuten: Millisekunden aus der Zeilennummer erhalten die
    /// Reihenfolge von Einträgen derselben Minute.
    private static func createdAt(_ row: Backup.Table.Row, index: Int, fallback: Date) -> Date {
        (Backup.Cell.parseDateTime(row["Erstellt"]) ?? fallback).addingTimeInterval(Double(index) / 1000)
    }

    private mutating func insertLayout(
        _ row: Backup.Table.Row, isStandard: Bool, shapes: [RoomShape], in room: Room, index: Int = 0
    ) {
        let id = UUID(uuidString: row["ID"]).flatMap { layoutsByID[$0] == nil ? $0 : nil } ?? UUID()
        let layout = RoomLayout(
            id: id, name: row["Name"], isStandard: isStandard,
            createdAt: Self.createdAt(row, index: index, fallback: room.createdAt)
        )
        context.insert(layout)
        layout.room = room
        layout.replaceElements(with: shapes, in: context)
        layoutsByID[id] = layout
    }

    /// Versionen und Plätze nach denselben Regeln wie im Sitzplan; Zeilen ohne passenden Raum, Tisch oder Schüler
    /// entfallen. Plätze ohne bekannte Version kommen in die aktive Version (ältere Exporte: „Version 1“).
    mutating func importSeats(_ rows: [Backup.Table.Row], versions versionRows: [Backup.Table.Row]) {
        var versionsByID: [UUID: SeatingPlanVersion] = [:]
        for (index, row) in versionRows.enumerated() {
            guard let room = UUID(uuidString: row["Raum-ID"]).flatMap({ roomsByID[$0] }),
                  let schoolClass = UUID(uuidString: row["Klassen-ID"]).flatMap({ classesByID[$0] })
            else { continue }
            let id = UUID(uuidString: row["ID"]).flatMap { versionsByID[$0] == nil ? $0 : nil } ?? UUID()
            let layout = UUID(uuidString: row["Grundriss-ID"]).flatMap { layoutsByID[$0] }.flatMap { $0.room?.id == room.id ? $0 : nil }
            let version = SeatingPlanVersion(
                id: id, name: row["Name"], note: row["Notiz"], isActive: Backup.Cell.parseBool(row["Aktiv"]) ?? false,
                createdAt: Self.createdAt(row, index: index, fallback: .now)
            )
            context.insert(version)
            version.room = room
            version.schoolClass = schoolClass
            version.layout = layout ?? room.ensureStandardLayout(in: context)
            versionsByID[id] = version
        }
        let tables = roomsByID.values.flatMap(\.elements).filter { $0.kind == .table }
            .reduce(into: [UUID: RoomElement]()) { $0[$1.id] = $1 }
        for row in rows {
            guard let table = UUID(uuidString: row["Tisch-ID"]).flatMap({ tables[$0] }),
                  let student = UUID(uuidString: row["Schüler-ID"]).flatMap({ studentsByID[$0] }),
                  let room = table.room, let schoolClass = student.schoolClass
            else { continue }
            let version = UUID(uuidString: row["Version-ID"]).flatMap { versionsByID[$0] }
                ?? SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
            guard version.schoolClass?.id == schoolClass.id, table.layout?.id == version.effectiveLayout?.id else { continue }
            SeatingPlan.assign(student, to: table, in: version, context: context)
            summary.seats += 1
        }
    }

    /// Raumelemente aus den Zeilen; `nil`, wenn eine Art oder ein Punkt nicht lesbar ist.
    private static func shapes(from rows: [Backup.Table.Row]) -> [RoomShape]? {
        var usedIDs: Set<UUID> = []
        var shapes: [RoomShape] = []
        for row in rows {
            guard let kind = Backup.Cell.parseRoomElementKind(row["Art"]),
                  let points = Backup.Cell.parsePoints(row["Punkte"])
            else { return nil }
            let id = UUID(uuidString: row["ID"]).flatMap { usedIDs.contains($0) ? nil : $0 } ?? UUID()
            usedIDs.insert(id)
            shapes.append(RoomShape(id: id, kind: kind, points: points))
        }
        return shapes
    }
}
