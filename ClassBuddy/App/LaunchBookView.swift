import SwiftUI

/// Grünes Klassenbuch über der ganzen App. Solange die App gesperrt ist, dient der Einband als Sperrbildschirm;
/// danach klappt er um den Buchrücken links auf und gibt den Blick auf die App frei.
struct LaunchBookView: View {
    @Environment(AppSecurity.self) private var security
    @Environment(LaunchBook.self) private var book
    /// App im Vordergrund und bedienbar (nicht während der Face-ID-Abfrage).
    let isActive: Bool

    @State private var areDetailsVisible = false
    @State private var showsUnlockButton = false

    private var isOpening: Bool { book.phase != .closed }

    var body: some View {
        GeometryReader { proxy in
            OpeningBoard(progress: isOpening ? 1 : 0) {
                BookCover(areDetailsVisible: areDetailsVisible)
                    .equatable()
                    .overlay(alignment: .bottom) {
                        if showsUnlockButton, security.isLocked {
                            unlockControls
                                .padding(.bottom, max(proxy.safeAreaInsets.bottom, 12) + 12)
                                .transition(.opacity)
                        }
                    }
            }
            .animation(openingAnimation, value: isOpening)
            .ignoresSafeArea()
            .accessibilityHidden(!security.isLocked)
        }
        .contentShape(.rect)
        .onTapGesture {
            if book.phase == .opening { book.finish() }
        }
        .onAppear {
            // Beim Start erst reines Grün wie der Startbildschirm, dann Leinen und Etikett einblenden.
            withAnimation(book.isFirstOpening ? .easeOut(duration: 0.25) : nil) { areDetailsVisible = true }
        }
        // Knopf erst, wenn keine Abfrage (mehr) läuft, damit er beim Start nicht aufblitzt.
        .task(id: isActive && !security.isAuthenticating) {
            guard isActive, !security.isAuthenticating else {
                showsUnlockButton = false
                return
            }
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { showsUnlockButton = true }
        }
    }

    /// Nur das Aufklappen ist animiert, Zuklappen passiert sofort.
    private var openingAnimation: Animation? {
        isOpening ? .spring(book.spring).delay(book.delay) : nil
    }

    private var unlockControls: some View {
        VStack(spacing: 10) {
            if let error = security.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await security.unlock() }
            } label: {
                Text("Mit \(security.biometryName) entsperren")
                    .font(.headline)
                    .foregroundStyle(BookCover.ink)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 13)
                    .background(BookCover.paper, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
        }
        .padding(.horizontal, 24)
    }
}

/// Geometrie des Buchdeckels: eine dicke Platte, die sich um ihre linke hintere Kante dreht.
/// Koordinaten: x nach rechts ab dem Rücken, z auf den Betrachter zu; die Kamera steht mittig vor dem Bildschirm.
nonisolated struct BoardGeometry {
    let size: CGSize
    /// 0 = zu, 1 = ganz offen (Deckel links aus dem Bild gedreht).
    let progress: Double

    static let maximumAngle = Double.pi * 85 / 180

    var angle: Double { Self.maximumAngle * progress }
    /// Stärke der Pappe: deutlich sichtbar, auf dem iPad etwas mehr.
    var thickness: Double { min(max(min(size.width, size.height) * 0.045, 18), 34) }
    private var cameraDistance: Double { size.width * 2.2 }

    /// Vorderseite des Deckels.
    var front: CATransform3D {
        projected(CATransform3DMakeTranslation(0, 0, thickness))
    }

    /// Schnittkante rechts: Fläche der Breite `thickness`, steht senkrecht auf der Vorderseite.
    var edge: CATransform3D {
        let upright = CATransform3DMakeRotation(.pi / 2, 0, 1, 0)
        return projected(CATransform3DConcat(upright, CATransform3DMakeTranslation(size.width, 0, thickness)))
    }

    /// Rechter Rand des Deckels auf dem Bildschirm; rechts davon ist die App zu sehen.
    var visibleEdgeX: Double {
        let front = project(x: size.width, depth: thickness)
        let back = project(x: size.width, depth: 0)
        return max(front, back)
    }

    private func project(x: Double, depth: Double) -> Double {
        let rotatedX = x * cos(angle) - depth * sin(angle)
        let rotatedZ = x * sin(angle) + depth * cos(angle)
        let center = size.width / 2
        return center + (rotatedX - center) * cameraDistance / (cameraDistance - rotatedZ)
    }

    private func projected(_ local: CATransform3D) -> CATransform3D {
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / cameraDistance
        let rotated = CATransform3DConcat(local, CATransform3DMakeRotation(-angle, 0, 1, 0))
        let centered = CATransform3DConcat(rotated, CATransform3DMakeTranslation(-size.width / 2, -size.height / 2, 0))
        let seen = CATransform3DConcat(centered, perspective)
        return CATransform3DConcat(seen, CATransform3DMakeTranslation(size.width / 2, size.height / 2, 0))
    }
}

/// Zeichnet Deckel, Schnittkante und Schatten für einen Fortschritt; `progress` wird von SwiftUI animiert.
private struct OpeningBoard<Cover: View>: View, Animatable {
    var progress: Double
    @ViewBuilder let cover: Cover

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let geometry = BoardGeometry(size: proxy.size, progress: progress)
            ZStack(alignment: .topLeading) {
                if progress > 0 {
                    shadow(geometry)
                }
                cover
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    // Vom Licht weggedreht wird der Deckel dunkler.
                    .overlay { Color.black.opacity(0.3 * sin(geometry.angle)) }
                    .projectionEffect(ProjectionTransform(geometry.front))
                if progress > 0 {
                    BookEdge()
                        .frame(width: geometry.thickness, height: proxy.size.height)
                        .projectionEffect(ProjectionTransform(geometry.edge))
                }
            }
        }
    }

    /// Schatten des Deckels auf der App: überall leicht, neben der Kante kräftig, verschwindet beim Öffnen.
    private func shadow(_ geometry: BoardGeometry) -> some View {
        // Die Feder schwingt leicht über 1 hinaus.
        let remaining = max(1 - progress, 0)
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(0.35 * remaining)
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: geometry.size.width * (0.12 + 0.25 * progress))
                .offset(x: geometry.visibleEdgeX)
                .opacity(min(remaining * 2, 1))
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        .clipped()
    }
}

/// Schnittkante des Deckels: mit Leinen bezogen, zur Vorderseite hin eine helle Kante.
private struct BookEdge: View {
    var body: some View {
        Color(.classbookGreen)
            .overlay { LinenTexture() }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.45), location: 0),
                        .init(color: .white.opacity(0.14), location: 0.18),
                        .init(color: .black.opacity(0.1), location: 0.6),
                        .init(color: .black.opacity(0.45), location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            }
    }
}

/// Vorderseite des Klassenbuchs: grünes Leinen, dunkler Rücken mit Falz, verstärkte Ecken und Etikett.
private struct BookCover: View, Equatable {
    static let ink = Color(red: 0.12, green: 0.27, blue: 0.19)
    static let paper = Color(red: 0.98, green: 0.96, blue: 0.9)

    let areDetailsVisible: Bool

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let unit = min(max(min(size.width, size.height) / 390, 0.9), 1.7)
            let spine = 34 * unit
            ZStack(alignment: .topLeading) {
                Color(.classbookGreen)
                ZStack(alignment: .topLeading) {
                    LinenTexture()
                    corners(size: size, length: 58 * unit)
                    spineBand(width: spine)
                    LinearGradient(
                        colors: [.white.opacity(0.1), .clear, .black.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    BookLabel(unit: unit, isCompact: size.height < 500)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Etikett sitzt wie bei echten Büchern etwas über der Mitte; quer bleibt unten Platz für den Knopf.
                        .padding(.bottom, size.height * 0.14)
                        .padding(.leading, spine)
                }
                .opacity(areDetailsVisible ? 1 : 0)
            }
        }
    }

    private func spineBand(width: Double) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.4), .black.opacity(0.2)], startPoint: .leading, endPoint: .trailing)
                .frame(width: width)
            // Falz: Rille mit Schatten und Lichtkante.
            LinearGradient(
                colors: [.black.opacity(0.45), .black.opacity(0.12), .white.opacity(0.2), .clear],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: width * 0.35)
        }
    }

    private func corners(size: CGSize, length: Double) -> some View {
        Path { path in
            path.move(to: CGPoint(x: size.width - length, y: 0))
            path.addLine(to: CGPoint(x: size.width, y: 0))
            path.addLine(to: CGPoint(x: size.width, y: length))
            path.closeSubpath()
            path.move(to: CGPoint(x: size.width - length, y: size.height))
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.addLine(to: CGPoint(x: size.width, y: size.height - length))
            path.closeSubpath()
        }
        .fill(.black.opacity(0.22))
        .shadow(color: .black.opacity(0.35), radius: 1.5)
    }
}

/// Aufgeklebtes Etikett: App-Icon, „Klassenbuch“, Schuljahr und App-Name. Feste Größen wie gedruckt.
private struct BookLabel: View {
    let unit: Double
    /// Querformat auf dem iPhone: Icon neben dem Text.
    let isCompact: Bool

    var body: some View {
        content
            .padding(.horizontal, 30 * unit)
            .padding(.vertical, (isCompact ? 18 : 26) * unit)
            .overlay {
                RoundedRectangle(cornerRadius: 5 * unit).strokeBorder(BookCover.ink.opacity(0.7), lineWidth: 1.5 * unit)
                    .padding(7 * unit)
            }
            // Schatten nur am Papier, sonst bekäme auch die Schrift einen.
            .background {
                RoundedRectangle(cornerRadius: 9 * unit)
                    .fill(BookCover.paper)
                    .shadow(color: .black.opacity(0.35), radius: 3 * unit, y: 2 * unit)
            }
            .foregroundStyle(BookCover.ink)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("ClassBuddy ist gesperrt"))
    }

    @ViewBuilder
    private var content: some View {
        if isCompact {
            HStack(spacing: 22 * unit) {
                icon
                texts
            }
        } else {
            VStack(spacing: 16 * unit) {
                icon
                texts
            }
        }
    }

    private var icon: some View {
        Image(UIApplication.shared.alternateIconName == AppIconRow.classicIconName ? .launchIconClassic : .launchIconBuddy)
            .resizable()
            .scaledToFit()
            .frame(width: 84 * unit, height: 84 * unit)
            .shadow(color: .black.opacity(0.2), radius: 2 * unit, y: unit)
    }

    private var texts: some View {
        VStack(spacing: 7 * unit) {
            Text("Klassenbuch")
                .font(.system(size: 33 * unit, weight: .bold, design: .serif))
            Rectangle()
                .fill(BookCover.ink.opacity(0.45))
                .frame(width: 150 * unit, height: unit)
            Text("Schuljahr \(SchoolClass.currentSchoolYear)")
                .font(.system(size: 17 * unit, design: .serif))
            Text(verbatim: "ClassBuddy")
                .font(.system(size: 14 * unit, weight: .semibold, design: .rounded))
                .opacity(0.75)
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// Gewebe aus waagerechten und senkrechten Fäden, einmal erzeugt und gekachelt.
private struct LinenTexture: View {
    var body: some View {
        if let tile = Self.tile {
            Image(decorative: tile, scale: 2)
                .resizable(resizingMode: .tile)
        }
    }

    private static let tile: CGImage? = {
        let side = 320
        var random = SystemRandomNumberGenerator()
        let columns = (0..<side).map { _ in Double.random(in: -1...1, using: &random) }
        let rows = (0..<side).map { _ in Double.random(in: -1...1, using: &random) }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                // Fäden liegen abwechselnd oben: je zwei Pixel breit, im Schachbrett versetzt.
                let isWarp = (x / 2 + y / 2).isMultiple(of: 2)
                let thread = isWarp ? columns[x / 2] + 0.35 : rows[y / 2] - 0.35
                let value = thread * 0.09 + Double.random(in: -0.04...0.04, using: &random)
                let alpha = UInt8(min(abs(value), 1) * 255)
                let index = (y * side + x) * 4
                // Vormultipliziert: Weiß trägt den Alphawert, Schwarz bleibt 0.
                let level = value > 0 ? alpha : 0
                pixels[index] = level
                pixels[index + 1] = level
                pixels[index + 2] = level
                pixels[index + 3] = alpha
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }()
}
