import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import ClassBuddy

/// Schüler per Ziehen umsetzen: im normalen Sitzplan (eine Version) und mit mehreren Versionen, auch nach dem Wechsel
/// auf eine ältere oder neuere und nach einem Neustart der App.
@Suite("Sitzplan: Ziehen und Ablegen", .serialized)
@MainActor
struct SeatingPlanDragTests {
    init() {
        AppLanguage.current = .german
    }

    private static func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> [GridPoint] {
        [GridPoint(x, y), GridPoint(x + width, y), GridPoint(x + width, y + height), GridPoint(x, y + height), GridPoint(x, y)]
    }

    private static let shapes = [RoomShape(kind: .outline, points: rect(0, 0, 13, 6))]
        + (0..<8).map { RoomShape(kind: .table, points: rect(1 + 3 * ($0 % 4), 3 * ($0 / 4), 2, 1)) }

    // MARK: Speicher auf der Festplatte wie in der App

    private static func openStore(at url: URL) throws -> ModelContext {
        let container = try ModelContainer(
            for: SchoolClass.self, Student.self, Lesson.self, CalendarEntry.self, Holiday.self, Room.self, RoomLayout.self,
            RoomElement.self, SeatingPlanVersion.self, SeatAssignment.self,
            configurations: ModelConfiguration(url: url, cloudKitDatabase: .none)
        )
        return ModelContext(container)
    }

    private struct Plan {
        let context: ModelContext
        let room: Room
        let schoolClass: SchoolClass

        init(_ context: ModelContext) throws {
            self.context = context
            room = try #require(try context.fetch(FetchDescriptor<Room>()).first)
            schoolClass = try #require(try context.fetch(FetchDescriptor<SchoolClass>()).first)
        }

        var versions: [SeatingPlanVersion] { SeatingPlanVersions.versions(in: room, schoolClass: schoolClass) }
        var active: SeatingPlanVersion? { SeatingPlanVersions.active(in: room, schoolClass: schoolClass) }

        /// Wie `SeatingPlanView.drop`: immer in der aktiven Version, danach sichern.
        func drop(_ studentID: UUID, on tableID: UUID) throws {
            let version = try #require(active)
            let student = try #require(schoolClass.students.first { $0.id == studentID })
            let table = try #require(version.effectiveLayout?.elements.first { $0.id == tableID })
            SeatingPlan.move(student, to: table, in: version, context: context)
            try context.save()
        }

        var seats: [UUID: [UUID: UUID]] {
            Dictionary(uniqueKeysWithValues: versions.map { ($0.id, SeatingPlan.occupants(in: $0).mapValues(\.id)) })
        }
    }

    private static func makePlan(at url: URL, students: Int = 6) throws -> Plan {
        let context = try openStore(at: url)
        let room = Room(name: "R 1")
        context.insert(room)
        room.replaceElements(with: shapes, in: context)
        let schoolClass = SchoolClass(shortName: "7b")
        context.insert(schoolClass)
        for number in 0..<students {
            let student = Student(firstName: "S\(number)", lastName: "X")
            context.insert(student)
            student.schoolClass = schoolClass
        }
        SeatingPlanVersions.ensureActive(in: room, schoolClass: schoolClass, context: context)
        try context.save()
        return try Plan(context)
    }

    /// Erwartete Plätze nach dem Ablegen: freier Tisch → umsetzen, besetzter → tauschen (aus der Liste: ersetzen).
    private static func dropping(_ student: UUID, on table: UUID, in seats: [UUID: UUID]) -> [UUID: UUID] {
        var result = seats
        let previous = seats.first { $0.value == student }?.key
        if let previous { result[previous] = seats[table] }
        result[table] = student
        return result
    }

    @Test("Viele Züge in wechselnden Versionen, mit Neustart: jede Version hat genau die erwarteten Plätze", arguments: [1, 2, 4])
    func randomDrops(versionCount: Int) throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "test.store")
        var plan = try Self.makePlan(at: url)
        SeatingPlan.shuffle(in: try #require(plan.active), context: plan.context)
        for number in 1..<versionCount {
            if number.isMultiple(of: 2) {
                let current = try #require(plan.active)
                let copy = try #require(SeatingPlanVersions.duplicate(current, context: plan.context))
                RoomLayouts.detach(copy, applying: try #require(copy.effectiveLayout).shapes, context: plan.context)
            } else {
                _ = SeatingPlanVersions.duplicate(try #require(plan.active), context: plan.context)
            }
        }
        try plan.context.save()
        #expect(plan.versions.count == versionCount)

        var expected = plan.seats
        for step in 0..<120 {
            if step.isMultiple(of: 5), let version = plan.versions.randomElement() {
                SeatingPlanVersions.activate(version)
                try plan.context.save()
            }
            if step % 30 == 29 { plan = try Plan(Self.openStore(at: url)) }
            let version = try #require(plan.active)
            let student = try #require(plan.schoolClass.students.randomElement()).id
            let table = try #require(SeatingPlan.tables(in: version.effectiveLayout).randomElement()).id
            expected[version.id] = Self.dropping(student, on: table, in: expected[version.id] ?? [:])
            try plan.drop(student, on: table)
            try #require(plan.seats == expected, "Zug \(step)")
        }
        // Keine unsichtbaren Reste: je Platz genau ein Eintrag.
        #expect(try plan.context.fetchCount(FetchDescriptor<SeatAssignment>()) == expected.values.reduce(0) { $0 + $1.count })
    }

    // MARK: Oberfläche

    /// Der echte Sitzplan in einem Fenster; Ziehen und Ablegen laufen über die Interaktionen, die auch iOS anspricht.
    private struct Screen {
        let plan: Plan
        let window: UIWindow

        init(plan: Plan, device: Device) throws {
            self.plan = plan
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            // iPhone quer: Die Notiz der Version liegt dann über einem Tisch.
            window.frame = CGRect(x: 0, y: 0, width: device.isPhone ? 1000 : 1180, height: device.isPhone ? 520 : 820)
            // iPad-Layout mit Seitenleiste auch auf dem iPhone-Simulator.
            window.traitOverrides.horizontalSizeClass = device.isPhone ? .compact : .regular
            window.rootViewController = UIHostingController(
                rootView: SeatingPlanView(route: SeatingPlanRoute(room: plan.room, schoolClass: plan.schoolClass))
                    .environment(AppSecurity())
                    .environment(ToastCenter())
                    .environment(SchoolSettings())
                    .environment(\.device, device)
                    .modelContext(plan.context)
            )
            window.isHidden = false
        }

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(700))
            window.layoutIfNeeded()
        }

        /// Mitte des Tisches im Fenster.
        func point(of tableID: UUID) throws -> CGPoint {
            let shapes = try #require(plan.active?.effectiveLayout).shapes
            let shape = try #require(shapes.first { $0.id == tableID })
            let centroid = try #require(RoomGeometry.centroid(of: shape.points))
            let page = try #require(allControllers(in: window.rootViewController).last { $0.navigationItem.title == "Sitzplan" }?.view)
            let frame = page.convert(page.bounds.inset(by: page.safeAreaInsets), to: window)
            let transform = try #require(SeatingPlanTransform(shapes: shapes, size: frame.size, padding: 24))
            let center = transform.point(centroid)
            return CGPoint(x: frame.minX + center.x, y: frame.minY + center.y)
        }

        private func allControllers(in controller: UIViewController?) -> [UIViewController] {
            guard let controller else { return [] }
            return [controller] + controller.children.flatMap(allControllers)
        }

        /// Ansichten unter dem Finger, oberste zuerst (nur sie bekommen die Berührung).
        private func views(at point: CGPoint) -> [UIView] {
            Array(sequence(first: window.hitTest(point, with: nil) ?? window) { $0.superview })
        }

        /// Was der Finger an dieser Stelle aufnimmt.
        func lift(at point: CGPoint) -> UIDragItem? {
            let session = SessionStub(point: point, window: window)
            for view in views(at: point) {
                for case let interaction as UIDragInteraction in view.interactions {
                    if let item = interaction.delegate?.dragInteraction(interaction, itemsForBeginning: session).first { return item }
                }
            }
            return nil
        }

        /// Legt den Eintrag an dieser Stelle ab; `false`, wenn dort nichts abgelegt werden kann.
        func drop(_ item: UIDragItem, at point: CGPoint) -> Bool {
            let session = SessionStub(point: point, window: window, items: [item])
            for view in views(at: point) {
                for case let interaction as UIDropInteraction in view.interactions {
                    guard let delegate = interaction.delegate,
                          delegate.dropInteraction?(interaction, canHandle: session) ?? true else { continue }
                    delegate.dropInteraction?(interaction, sessionDidEnter: session)
                    let proposal = delegate.dropInteraction?(interaction, sessionDidUpdate: session)
                    guard let proposal, proposal.operation != .cancel, proposal.operation != .forbidden else { continue }
                    delegate.dropInteraction?(interaction, performDrop: session)
                    delegate.dropInteraction?(interaction, sessionDidEnd: session)
                    return true
                }
            }
            return false
        }

        func studentID(of item: UIDragItem) async -> UUID? {
            let text: String? = await withCheckedContinuation { continuation in
                _ = item.itemProvider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
            }
            return text.flatMap(UUID.init(uuidString:))
        }
    }

    /// Zieht in der aktiven Version von jedem besetzten Tisch zum nächsten (Tausch oder freier Tisch) und prüft alle Versionen.
    private static func dragAround(_ screen: Screen, _ step: String) async throws {
        try await screen.settle()
        let version = try #require(screen.plan.active)
        let tables = SeatingPlan.tables(in: version.effectiveLayout).map(\.id)
        for (index, source) in tables.enumerated() {
            let target = tables[(index + 3) % tables.count]
            let before = screen.plan.seats
            guard let student = before[version.id]?[source] else { continue }
            let label = Comment(rawValue: "\(step), Tisch \(index)")
            let item = screen.lift(at: try screen.point(of: source))
            let lifted = try #require(item, label)
            #expect(await screen.studentID(of: lifted) == student, label)
            #expect(screen.drop(lifted, at: try screen.point(of: target)), label)
            try await screen.settle()
            var expected = before
            expected[version.id] = dropping(student, on: target, in: before[version.id] ?? [:])
            #expect(screen.plan.seats == expected, label)
        }
    }

    @Test("Ziehen im Sitzplan: erste, kopierte und leere Version, Notiz, eigener Grundriss, zurück zur älteren", arguments: [true, false])
    func dragInSeatingPlan(isPhone: Bool) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plan = try Self.makePlan(at: directory.appending(path: "test.store"))
        let first = try #require(plan.active)
        SeatingPlan.shuffle(in: first, context: plan.context)
        try plan.context.save()
        var device = Device(horizontalSizeClass: .regular)
        device.isPhone = isPhone
        let screen = try Screen(plan: plan, device: device)
        defer { screen.window.isHidden = true }

        try await Self.dragAround(screen, "Version 1")

        let second = try #require(SeatingPlanVersions.duplicate(first, context: plan.context))
        try plan.context.save()
        try await Self.dragAround(screen, "Version 2 (Kopie)")

        second.note = String(repeating: "Gruppenarbeit am Fenster, bitte leise. ", count: 4)
        try plan.context.save()
        try await Self.dragAround(screen, "Version 2 mit Notiz")

        // Eigener Grundriss: Tische an anderer Stelle mit neuen IDs.
        let moved = Self.shapes.map { shape in
            RoomShape(kind: shape.kind, points: shape.kind == .table ? shape.points.map { $0 + GridPoint(0, 1) } : shape.points)
        }
        RoomLayouts.detach(second, applying: moved, context: plan.context)
        SeatingPlan.shuffle(in: second, context: plan.context)
        try plan.context.save()
        try await Self.dragAround(screen, "Version 2 mit eigenem Grundriss")

        // Leere Version: Schüler aus der Liste auf freie Tische, dann umsetzen.
        let empty = SeatingPlanVersions.createEmpty(in: plan.room, schoolClass: plan.schoolClass, context: plan.context)
        try plan.context.save()
        try await screen.settle()
        for (student, table) in zip(plan.schoolClass.students, SeatingPlan.tables(in: empty.effectiveLayout)) {
            let item = UIDragItem(itemProvider: NSItemProvider(object: student.id.uuidString as NSString))
            #expect(screen.drop(item, at: try screen.point(of: table.id)))
            try await screen.settle()
            #expect(SeatingPlan.occupants(in: empty)[table.id]?.id == student.id)
        }
        try await Self.dragAround(screen, "Version 3 (leer angelegt)")

        SeatingPlanVersions.activate(first)
        try plan.context.save()
        try await Self.dragAround(screen, "zurück in Version 1")
    }
}

/// Zieh- und Ablege-Sitzung an einer festen Stelle des Fensters.
private final class SessionStub: NSObject, UIDragSession, UIDropSession {
    let point: CGPoint
    let window: UIWindow
    var localContext: Any?
    var items: [UIDragItem]
    let allowsMoveOperation = true
    let isRestrictedToDraggingApplication = false
    var localDragSession: (any UIDragSession)? { self }
    var progressIndicatorStyle = UIDropSessionProgressIndicatorStyle.none
    nonisolated let progress = Progress()

    init(point: CGPoint, window: UIWindow, items: [UIDragItem] = []) {
        self.point = point
        self.window = window
        self.items = items
    }

    func location(in view: UIView) -> CGPoint { view.convert(point, from: window) }

    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool {
        items.contains { item in typeIdentifiers.contains { item.itemProvider.hasItemConformingToTypeIdentifier($0) } }
    }

    func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool {
        items.contains { $0.itemProvider.canLoadObject(ofClass: aClass) }
    }

    func loadObjects(
        ofClass aClass: any NSItemProviderReading.Type, completion: @escaping ([any NSItemProviderReading]) -> Void
    ) -> Progress {
        completion([])
        return progress
    }
}
