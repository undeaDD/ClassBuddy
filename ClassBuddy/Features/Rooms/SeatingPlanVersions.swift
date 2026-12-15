import Foundation
import SwiftData

/// Sitzplan-Versionen einer Klasse in einem Raum: anlegen (Kopie oder leer), aktivieren, Grundriss wechseln, löschen.
/// Je Klasse und Raum ist genau eine aktiv; ohne Version legt `ensureActive` „Version 1“ an.
enum SeatingPlanVersions {
    /// Versionen der Klasse im Raum, älteste zuerst.
    static func versions(in room: Room, schoolClass: SchoolClass) -> [SeatingPlanVersion] {
        room.seatingPlans
            .filter { $0.schoolClass?.id == schoolClass.id }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    /// Aktive Version (bei mehreren nach einem Sync die zuletzt geänderte, ohne Markierung die älteste).
    static func active(in room: Room, schoolClass: SchoolClass) -> SeatingPlanVersion? {
        let versions = versions(in: room, schoolClass: schoolClass)
        return versions.filter(\.isActive).max { $0.lastModified < $1.lastModified } ?? versions.first
    }

    /// Aktive Version jeder Klasse mit Sitzplan in diesem Raum.
    static func activeVersions(in room: Room) -> [SeatingPlanVersion] {
        let classes = Dictionary(
            room.seatingPlans.compactMap { $0.schoolClass.map { ($0.id, $0) } }, uniquingKeysWith: { first, _ in first }
        )
        return classes.values.compactMap { active(in: room, schoolClass: $0) }
    }

    /// Aktive Version; gibt es noch keine, wird „Version 1“ mit dem Standard-Grundriss angelegt. Feste ID aus Raum
    /// und Klasse, damit zwei Geräte, die gleichzeitig die erste Version anlegen, dieselbe erzeugen.
    @discardableResult
    static func ensureActive(in room: Room, schoolClass: SchoolClass, context: ModelContext) -> SeatingPlanVersion {
        if let active = active(in: room, schoolClass: schoolClass) { return active }
        let version = SeatingPlanVersion(
            id: firstVersionID(room: room.id, schoolClass: schoolClass.id), name: loc("Version 1"), isActive: true
        )
        context.insert(version)
        version.room = room
        version.schoolClass = schoolClass
        version.layout = room.ensureStandardLayout(in: context)
        return version
    }

    static func firstVersionID(room: UUID, schoolClass: UUID) -> UUID {
        .derived(from: ["seating", room.uuidString, schoolClass.uuidString])
    }

    /// Macht die Version aktiv, alle anderen der Klasse im Raum inaktiv.
    static func activate(_ version: SeatingPlanVersion) {
        guard let room = version.room, let schoolClass = version.schoolClass else { return }
        for other in versions(in: room, schoolClass: schoolClass) where other.isActive != (other.id == version.id) {
            other.isActive = other.id == version.id
        }
    }

    /// Neue, aktive Version als Kopie (gleicher Grundriss, gleiche Plätze, Notiz übernommen).
    @discardableResult
    static func duplicate(_ version: SeatingPlanVersion, context: ModelContext) -> SeatingPlanVersion? {
        guard let room = version.room, let schoolClass = version.schoolClass else { return nil }
        let copy = makeVersion(in: room, schoolClass: schoolClass, layout: version.effectiveLayout, context: context)
        copy.note = version.note
        let tables = Dictionary(SeatingPlan.tables(in: copy.effectiveLayout).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (tableID, student) in SeatingPlan.occupants(in: version) {
            guard let table = tables[tableID] else { continue }
            SeatingPlan.assign(student, to: table, in: copy, context: context)
        }
        return copy
    }

    /// Neue, aktive Version ohne Plätze mit dem Grundriss der bisher aktiven (sonst dem Standard).
    @discardableResult
    static func createEmpty(in room: Room, schoolClass: SchoolClass, context: ModelContext) -> SeatingPlanVersion {
        let layout = active(in: room, schoolClass: schoolClass)?.effectiveLayout ?? room.ensureStandardLayout(in: context)
        return makeVersion(in: room, schoolClass: schoolClass, layout: layout, context: context)
    }

    /// Löscht die Version samt Plätzen; war sie aktiv, wird die jüngste übrige aktiv. Die letzte bleibt.
    static func delete(_ version: SeatingPlanVersion, context: ModelContext) {
        guard let room = version.room, let schoolClass = version.schoolClass else { return }
        let others = versions(in: room, schoolClass: schoolClass).filter { $0.id != version.id }
        guard let replacement = others.last else { return }
        if active(in: room, schoolClass: schoolClass)?.id == version.id {
            activate(replacement)
        }
        SeatingPlan.delete(version.assignments, in: context)
        room.seatingPlans.removeAll { $0.id == version.id }
        schoolClass.seatingPlans.removeAll { $0.id == version.id }
        context.delete(version)
    }

    /// Wechselt den Grundriss; die Plätze der Version gehen dabei verloren (andere Tische).
    static func setLayout(_ layout: RoomLayout, of version: SeatingPlanVersion, context: ModelContext) {
        guard version.effectiveLayout?.id != layout.id else { return }
        SeatingPlan.delete(version.assignments, in: context)
        version.layout = layout
    }

    /// „Version 2“, „Version 3“ …: die kleinste noch freie Nummer ab der Anzahl der Versionen.
    static func nextName(existing: [String]) -> String {
        var number = existing.count + 1
        while existing.contains(loc("Version \(number)")) { number += 1 }
        return loc("Version \(number)")
    }

    private static func makeVersion(
        in room: Room, schoolClass: SchoolClass, layout: RoomLayout?, context: ModelContext
    ) -> SeatingPlanVersion {
        let name = nextName(existing: versions(in: room, schoolClass: schoolClass).map(\.name))
        let version = SeatingPlanVersion(name: name)
        context.insert(version)
        version.room = room
        version.schoolClass = schoolClass
        version.layout = layout
        activate(version)
        return version
    }
}

/// Grundrisse eines Raums: Standard festlegen, für eine Version abzweigen, löschen.
enum RoomLayouts {
    /// Sitzplan-Versionen (aller Klassen), die diesen Grundriss nutzen.
    static func versions(using layout: RoomLayout) -> [SeatingPlanVersion] {
        guard let room = layout.room else { return layout.seatingPlans }
        return room.seatingPlans.filter { $0.effectiveLayout?.id == layout.id }
    }

    /// Neuer Standard des Raums. Versionen ohne eigenen Grundriss (nutzen den Standard) behalten den bisherigen,
    /// sonst verlören sie ihre Plätze.
    static func setStandard(_ layout: RoomLayout) {
        if let room = layout.room, let previous = room.standardLayout, previous.id != layout.id {
            for version in room.seatingPlans where version.layout == nil { version.layout = previous }
        }
        for other in layout.room?.layouts ?? [] where other.isStandard != (other.id == layout.id) {
            other.isStandard = other.id == layout.id
        }
    }

    /// „Grundriss 2“, „Grundriss 3“ …
    static func nextName(existing: [String]) -> String {
        var number = existing.count + 1
        while existing.contains(loc("Grundriss \(number)")) { number += 1 }
        return loc("Grundriss \(number)")
    }

    /// Löscht einen Grundriss (nicht den Standard). Versionen damit wechseln auf den Standard und verlieren ihre Plätze.
    static func delete(_ layout: RoomLayout, context: ModelContext) {
        guard let room = layout.room, let standard = room.standardLayout, standard.id != layout.id else { return }
        for version in versions(using: layout) {
            SeatingPlanVersions.setLayout(standard, of: version, context: context)
        }
        room.layouts.removeAll { $0.id == layout.id }
        context.delete(layout)
    }

    /// Bearbeiteter Grundriss nur für diese Version: Kopie des bisherigen Grundrisses (neue IDs, Plätze der Version
    /// ziehen mit um), danach `shapes` darauf anwenden. Andere Versionen behalten den bisherigen Grundriss.
    @discardableResult
    static func detach(_ version: SeatingPlanVersion, applying shapes: [RoomShape], context: ModelContext) -> RoomLayout? {
        guard let room = version.room, let source = version.effectiveLayout else { return nil }
        let layout = RoomLayout(name: nextName(existing: room.layouts.map(\.name)))
        context.insert(layout)
        layout.room = room
        var copies: [UUID: RoomElement] = [:]
        for element in source.elements {
            let copy = RoomElement(kind: element.kind, points: element.points, order: element.order)
            context.insert(copy)
            copy.room = room
            copy.layout = layout
            copies[element.id] = copy
        }
        for assignment in version.assignments {
            if let element = assignment.element, let copy = copies[element.id] { assignment.element = copy }
        }
        version.layout = layout
        let remapped = shapes.map { RoomShape(id: copies[$0.id]?.id ?? $0.id, kind: $0.kind, points: $0.points) }
        layout.replaceElements(with: remapped, in: context)
        return layout
    }

    /// Kopiert alle Grundrisse von `source` nach `target` (neue IDs, ohne Sitzpläne), z. B. beim Duplizieren eines Raums.
    static func copyLayouts(from source: Room, to target: Room, context: ModelContext) {
        let standardID = source.standardLayout?.id
        for original in source.sortedLayouts {
            let isStandard = original.id == standardID
            let layout = isStandard
                ? target.ensureStandardLayout(in: context)
                : RoomLayout(name: original.name, createdAt: original.createdAt)
            if !isStandard {
                context.insert(layout)
                layout.room = target
            }
            layout.name = original.name
            layout.replaceElements(with: original.shapes.map { RoomShape(kind: $0.kind, points: $0.points) }, in: context)
        }
    }
}

/// Umstellung älterer Daten (ein Grundriss je Raum, Plätze direkt am Tisch): jeder Raum bekommt den Standard-Grundriss,
/// jede Klasse mit Plätzen „Version 1“. Feste IDs (`UUID.derived`), damit gekoppelte Geräte dasselbe erzeugen.
/// Läuft bei jedem Start und nach einem Excel-Import; ohne alte Daten ändert sie nichts.
enum SeatingPlanMigration {
    @discardableResult
    static func run(in context: ModelContext) -> Bool {
        var changed = false
        for room in (try? context.fetch(FetchDescriptor<Room>())) ?? [] {
            let orphans = room.elements.filter { $0.layout == nil }
            guard room.layouts.isEmpty || !orphans.isEmpty else { continue }
            let standard = room.ensureStandardLayout(in: context)
            orphans.forEach { $0.layout = standard }
            changed = true
        }
        let assignments = (try? context.fetch(FetchDescriptor<SeatAssignment>())) ?? []
        for assignment in assignments where assignment.version == nil {
            if let room = assignment.element?.room, let schoolClass = assignment.student?.schoolClass {
                assignment.version = SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
            } else {
                context.delete(assignment)
            }
            changed = true
        }
        if changed { try? context.save() }
        return changed
    }
}
