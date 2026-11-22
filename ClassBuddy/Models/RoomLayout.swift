import CryptoKit
import Foundation
import SwiftData

/// Grundriss eines Raums (Raumvariante, z. B. „Reihen“ oder „Gruppentische“). Ein Raum hat mindestens einen; einer
/// ist der Standard (Raumübersicht, Raumkarte, Statistik). Sitzplan-Versionen wählen je einen Grundriss, mehrere
/// Klassen können denselben nutzen.
@Model
final class RoomLayout {
    @Attribute(.unique) var id: UUID
    var lastModified: Date = Date.distantPast
    var name: String = ""
    /// Standard des Raums; gibt es (nach einem Sync) mehrere, gilt der zuletzt geänderte.
    var isStandard: Bool = false
    var createdAt: Date = Date.now
    var room: Room?

    @Relationship(deleteRule: .cascade, inverse: \RoomElement.layout)
    var elements: [RoomElement] = []

    /// Sitzplan-Versionen mit diesem Grundriss; wird er gelöscht, wechseln sie auf den Standard.
    @Relationship(deleteRule: .nullify, inverse: \SeatingPlanVersion.layout)
    var seatingPlans: [SeatingPlanVersion] = []

    init(id: UUID = UUID(), name: String, isStandard: Bool = false, room: Room? = nil, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.isStandard = isStandard
        self.room = room
        self.createdAt = createdAt
    }

    /// Elemente in Zeichenreihenfolge als reine Werte (für Geometrie, Vorschau und Editor).
    var shapes: [RoomShape] {
        elements.sorted { $0.order < $1.order }.map(\.shape)
    }

    /// Sitzplätze = Tische.
    var seatCount: Int {
        elements.count { $0.kind == .table }
    }

    /// Name zum Anzeigen; ohne Namen „Grundriss“.
    var displayName: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? loc("Grundriss") : name
    }

    /// Ersetzt die Elemente durch `shapes` (normalisiert). Elemente mit gleicher ID, Art und gleichen Punkten
    /// behalten ihre Sitzplatz-Zuordnungen; geänderte verlieren sie, entfernte werden gelöscht.
    func replaceElements(with shapes: [RoomShape], in context: ModelContext) {
        // Auf einen Rasterpunkt verschieben, damit das Raster unter dem Raum gleich bleibt.
        let offset = RoomGeometry.roomBounds(shapes)?.min.gridFloor ?? .zero
        let existing = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = RoomElementSync.unchangedIDs(old: self.shapes, new: shapes)
        var result: [RoomElement] = []
        for (order, shape) in shapes.enumerated() {
            let points = shape.points.map { $0 - offset }
            if let element = existing[shape.id] {
                if !kept.contains(shape.id) {
                    element.seatAssignments.forEach(context.delete)
                    element.kindRaw = shape.kind.rawValue
                }
                element.points = points
                element.order = order
                result.append(element)
            } else {
                let element = RoomElement(id: shape.id, kind: shape.kind, points: points, order: order)
                context.insert(element)
                element.room = room
                result.append(element)
            }
        }
        let resultIDs = Set(result.map(\.id))
        for element in elements where !resultIDs.contains(element.id) {
            context.delete(element)
        }
        elements = result
        room?.updatedAt = .now
    }
}

/// Sitzplan-Version einer Klasse in einem Raum: Name, Notiz, Grundriss und die Plätze. Je Klasse und Raum ist genau
/// eine aktiv (Kalender, Übersicht, PDF); die anderen liegen bereit, bis man sie auswählt.
@Model
final class SeatingPlanVersion {
    @Attribute(.unique) var id: UUID
    var lastModified: Date = Date.distantPast
    var name: String = ""
    var note: String = ""
    /// Aktiv für Klasse und Raum; gibt es (nach einem Sync) mehrere, gilt die zuletzt geänderte.
    var isActive: Bool = false
    var createdAt: Date = Date.now
    var room: Room?
    var schoolClass: SchoolClass?
    /// `nil` (Grundriss gelöscht): der Standard-Grundriss des Raums.
    var layout: RoomLayout?

    @Relationship(deleteRule: .cascade, inverse: \SeatAssignment.version)
    var assignments: [SeatAssignment] = []

    init(
        id: UUID = UUID(), name: String, note: String = "", isActive: Bool = false,
        room: Room? = nil, schoolClass: SchoolClass? = nil, layout: RoomLayout? = nil, createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.note = note
        self.isActive = isActive
        self.room = room
        self.schoolClass = schoolClass
        self.layout = layout
        self.createdAt = createdAt
    }

    /// Grundriss dieser Version (gelöscht → Standard des Raums).
    var effectiveLayout: RoomLayout? { layout ?? room?.standardLayout }

    /// Name zum Anzeigen; ohne Namen „Sitzplan“.
    var displayName: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? loc("Sitzplan") : name
    }
}

nonisolated extension UUID {
    /// Aus festen Teilen abgeleitete ID (SHA-256, Version 5): Jedes Gerät erzeugt beim Umstellen älterer Daten dieselbe
    /// ID, damit der Sync die Einträge zusammenführt statt zu verdoppeln.
    static func derived(from parts: [String]) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(parts.joined(separator: "/").utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
