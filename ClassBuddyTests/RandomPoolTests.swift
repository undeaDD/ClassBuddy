import Foundation
import Testing
import UIKit
@testable import ClassBuddy

@Suite("Zufallsauswahl: Topf und durchgestrichene SF-Symbole")
struct RandomPoolTests {
    @Test("Topf: Gezogene fallen heraus, neue Schüler sind dabei, leer wenn alle dran waren")
    func remaining() {
        let anna = UUID(), ben = UUID(), cleo = UUID()
        #expect(RandomPool.remaining(of: [anna, ben, cleo], drawn: []) == [anna, ben, cleo])
        #expect(RandomPool.remaining(of: [anna, ben, cleo], drawn: [ben]) == [anna, cleo])
        #expect(RandomPool.remaining(of: [anna, ben], drawn: [anna, ben]).isEmpty)
        // Gezogene, die nicht mehr in der Klasse sind, stören nicht.
        #expect(RandomPool.remaining(of: [cleo], drawn: [anna, ben]) == [cleo])
    }

    @Test("Gezogene überstehen Speichern und Laden, Müll wird ignoriert")
    func encoding() {
        let ids: Set<UUID> = [UUID(), UUID(), UUID()]
        #expect(RandomPool.decode(RandomPool.encode(ids)) == ids)
        #expect(RandomPool.decode("").isEmpty)
        #expect(RandomPool.decode("kein-uuid,\(ids.first!.uuidString)") == [ids.first!])
    }

    @Test("Schlüssel je Klasse verschieden")
    func keysPerClass() {
        #expect(RandomPool.drawnKey(classID: UUID()) != RandomPool.drawnKey(classID: UUID()))
    }

    @Test("Durchgestrichene SF-Varianten gibt es, und nur für Icons ohne eigenes Symbol")
    func slashedSymbols() {
        for (icon, name) in IconTheme.sfSymbolSlashedNames {
            #expect(UIImage(systemName: name) != nil, "\(name) fehlt")
            #expect(IconTheme.sfSymbolNames[icon] == nil)
            let image = IconTheme.sfSlashedImages[icon]
            #expect(image?.size == CGSize(width: 24, height: 24))
            #expect(image?.renderingMode == .alwaysTemplate)
        }
    }
}
