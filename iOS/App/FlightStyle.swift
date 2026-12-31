// Changed from Mobile Dive by PallavAg (Apache 2.0): a new look and other changes. See NOTICE.
import SwiftUI

/// The palette of Nebula, its owner's other app: ink, slate, copper and sand.
/// Copper marks what to press and what is going on now, nothing else.
enum FlightPalette {
    /// The page.
    static let ground = shade(0x0B0F12)
    /// Groups and fields.
    static let surface = shade(0x141A1E)
    /// The quieter buttons and small marks.
    static let soft = shade(0x1C2429)
    static let line = shade(0x28323A)
    /// Words and symbols.
    static let ink = shade(0xF1EDE6)
    static let detail = shade(0xA3ACB0)
    static let lamp = shade(0xE39A6A)
    /// Words and symbols on copper.
    static let onLamp = shade(0x1A0F08)
    static let slate = shade(0x8FB4C2)
    static let good = shade(0x86C9A2)
    /// Behind white words.
    static let stop = shade(0xB5403A)
    /// The same warning as words on the page.
    static let alarm = shade(0xF08A80)

    private static func shade(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The page behind everything, with one soft warm light at the top.
struct FlightBackdrop: View {
    var body: some View {
        ZStack {
            FlightPalette.ground
            RadialGradient(colors: [FlightPalette.lamp.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

struct FlightButton: ButtonStyle {
    enum Tone { case primary, quiet, stop }
    var tone = Tone.primary
    init(_ tone: Tone = .primary) { self.tone = tone }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var words: Color {
        switch tone {
        case .primary: FlightPalette.onLamp
        case .quiet: FlightPalette.ink
        case .stop: .white
        }
    }
    private var fill: Color {
        switch tone {
        case .primary: FlightPalette.lamp
        case .quiet: FlightPalette.soft
        case .stop: FlightPalette.stop
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        return configuration.label
            .font(.headline).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 58)
            .foregroundStyle(words)
            .background(fill, in: Capsule())
            .overlay { if tone == .quiet { Capsule().strokeBorder(FlightPalette.line, lineWidth: 0.5) } }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .animation(reduced ? nil : .smooth(duration: 0.17), value: configuration.isPressed)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// The smaller choice beside a main button.
struct FlightTextButton: ButtonStyle {
    var color = FlightPalette.ink
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A round control in the corner of a page or beside a main button.
struct FlightIconButton: ButtonStyle {
    var filled = false
    var size: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: size * 0.41, weight: .medium)).foregroundStyle(FlightPalette.ink)
            .frame(width: size, height: size)
            .background(filled ? FlightPalette.soft : FlightPalette.surface, in: Circle())
            .overlay { Circle().strokeBorder(FlightPalette.line, lineWidth: 0.5) }.contentShape(Circle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// A sound wave of five bars. The same drawing is in the header, in the icon
/// and in Control Center.
struct FlightMark: Shape {
    /// The logo looks the same way in every language.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0.0425, y: 0.3775))
        p.addCurve(to: CGPoint(x: 0.1, y: 0.32), control1: CGPoint(x: 0.0425, y: 0.3457), control2: CGPoint(x: 0.0682, y: 0.32))
        p.addCurve(to: CGPoint(x: 0.1575, y: 0.3775), control1: CGPoint(x: 0.1318, y: 0.32), control2: CGPoint(x: 0.1575, y: 0.3457))
        p.addLine(to: CGPoint(x: 0.1575, y: 0.6225))
        p.addCurve(to: CGPoint(x: 0.1, y: 0.68), control1: CGPoint(x: 0.1575, y: 0.6543), control2: CGPoint(x: 0.1318, y: 0.68))
        p.addCurve(to: CGPoint(x: 0.0425, y: 0.6225), control1: CGPoint(x: 0.0682, y: 0.68), control2: CGPoint(x: 0.0425, y: 0.6543))
        p.closeSubpath()
        p.move(to: CGPoint(x: 0.2425, y: 0.2175))
        p.addCurve(to: CGPoint(x: 0.3, y: 0.16), control1: CGPoint(x: 0.2425, y: 0.1857), control2: CGPoint(x: 0.2682, y: 0.16))
        p.addCurve(to: CGPoint(x: 0.3575, y: 0.2175), control1: CGPoint(x: 0.3318, y: 0.16), control2: CGPoint(x: 0.3575, y: 0.1857))
        p.addLine(to: CGPoint(x: 0.3575, y: 0.7825))
        p.addCurve(to: CGPoint(x: 0.3, y: 0.84), control1: CGPoint(x: 0.3575, y: 0.8143), control2: CGPoint(x: 0.3318, y: 0.84))
        p.addCurve(to: CGPoint(x: 0.2425, y: 0.7825), control1: CGPoint(x: 0.2682, y: 0.84), control2: CGPoint(x: 0.2425, y: 0.8143))
        p.closeSubpath()
        p.move(to: CGPoint(x: 0.4425, y: 0.0675))
        p.addCurve(to: CGPoint(x: 0.5, y: 0.01), control1: CGPoint(x: 0.4425, y: 0.0357), control2: CGPoint(x: 0.4682, y: 0.01))
        p.addCurve(to: CGPoint(x: 0.5575, y: 0.0675), control1: CGPoint(x: 0.5318, y: 0.01), control2: CGPoint(x: 0.5575, y: 0.0357))
        p.addLine(to: CGPoint(x: 0.5575, y: 0.9325))
        p.addCurve(to: CGPoint(x: 0.5, y: 0.99), control1: CGPoint(x: 0.5575, y: 0.9643), control2: CGPoint(x: 0.5318, y: 0.99))
        p.addCurve(to: CGPoint(x: 0.4425, y: 0.9325), control1: CGPoint(x: 0.4682, y: 0.99), control2: CGPoint(x: 0.4425, y: 0.9643))
        p.closeSubpath()
        p.move(to: CGPoint(x: 0.6425, y: 0.2675))
        p.addCurve(to: CGPoint(x: 0.7, y: 0.21), control1: CGPoint(x: 0.6425, y: 0.2357), control2: CGPoint(x: 0.6682, y: 0.21))
        p.addCurve(to: CGPoint(x: 0.7575, y: 0.2675), control1: CGPoint(x: 0.7318, y: 0.21), control2: CGPoint(x: 0.7575, y: 0.2357))
        p.addLine(to: CGPoint(x: 0.7575, y: 0.7325))
        p.addCurve(to: CGPoint(x: 0.7, y: 0.79), control1: CGPoint(x: 0.7575, y: 0.7643), control2: CGPoint(x: 0.7318, y: 0.79))
        p.addCurve(to: CGPoint(x: 0.6425, y: 0.7325), control1: CGPoint(x: 0.6682, y: 0.79), control2: CGPoint(x: 0.6425, y: 0.7643))
        p.closeSubpath()
        p.move(to: CGPoint(x: 0.8425, y: 0.4075))
        p.addCurve(to: CGPoint(x: 0.9, y: 0.35), control1: CGPoint(x: 0.8425, y: 0.3757), control2: CGPoint(x: 0.8682, y: 0.35))
        p.addCurve(to: CGPoint(x: 0.9575, y: 0.4075), control1: CGPoint(x: 0.9318, y: 0.35), control2: CGPoint(x: 0.9575, y: 0.3757))
        p.addLine(to: CGPoint(x: 0.9575, y: 0.5925))
        p.addCurve(to: CGPoint(x: 0.9, y: 0.65), control1: CGPoint(x: 0.9575, y: 0.6243), control2: CGPoint(x: 0.9318, y: 0.65))
        p.addCurve(to: CGPoint(x: 0.8425, y: 0.5925), control1: CGPoint(x: 0.8682, y: 0.65), control2: CGPoint(x: 0.8425, y: 0.6243))
        p.closeSubpath()
        return p.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height))
    }
}

/// The voice as ten bars. They sway a little while nothing is said, and grow
/// with the voice during a call.
private struct WaveShape: Shape {
    var phase: Double
    var power: Double
    var live: Bool
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
    private static let bars = [0.18, 0.34, 0.56, 0.84, 1.0, 0.72, 0.92, 0.60, 0.38, 0.22]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let step = Double(rect.width) / (Double(Self.bars.count) - 0.32), wide = step * 0.68
        for (index, bar) in Self.bars.enumerated() {
            let sway = 0.5 + 0.5 * sin(phase * 2.2 + Double(index) * 0.9)
            let share = live ? (0.24 + 0.76 * power) * (0.66 + 0.34 * sway) : 0.84 + 0.16 * sway
            let tall = max(wide, Double(rect.height) * bar * share)
            let box = CGRect(x: Double(rect.minX) + Double(index) * step, y: Double(rect.midY) - tall / 2, width: wide, height: tall)
            p.addRoundedRect(in: box, cornerSize: CGSize(width: wide / 2, height: wide / 2))
        }
        return p
    }
}

/// A slow, slight float for a cloud at rest. It moves the finished drawing, so the glass isn't redrawn.
struct FlightBob: ViewModifier {
    let on: Bool
    @State private var driver = VoiceLight()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        let still = reduced || !on
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { clock in
            let sample = driver.sample(
                time: clock.date.timeIntervalSinceReferenceDate, level: 0, live: false, paused: still, reduced: reduced)
            content.offset(y: reduced ? 0 : 2 * sin(sample.elapsed * 2.25))
        }
    }
}

struct FlightCloud: View {
    var symbol: String? = nil
    var level: Double = 0
    var live = false
    var moving = false
    var paused = false
    @State private var driver = VoiceLight()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let still = reduced || paused || scene != .active || !(live || moving)
        TimelineView(.animation(minimumInterval: live ? 1 / 30 : 1 / 18, paused: still)) { clock in
            let sample = driver.sample(
                time: clock.date.timeIntervalSinceReferenceDate, level: level,
                live: live, paused: still, reduced: reduced)
            let wave = still ? 0 : sin(sample.elapsed * 2.25)
            let power = reduced && live ? level : sample.amplitude
            let phase = reduced ? 0.6 : 0.6 + sample.elapsed * 0.8
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                Group {
                    if let symbol {
                        ZStack {
                            Circle().fill(FlightPalette.surface)
                            Circle().strokeBorder(FlightPalette.lamp, lineWidth: side * 0.02)
                            Image(systemName: symbol).font(.system(size: side * 0.34, weight: .semibold)).foregroundStyle(FlightPalette.lamp)
                        }
                        .padding(side * 0.12)
                    } else {
                        WaveShape(phase: phase, power: power, live: live)
                            .fill(LinearGradient(colors: [FlightPalette.lamp, FlightPalette.slate], startPoint: UnitPoint(x: 0.1, y: 0.35), endPoint: UnitPoint(x: 0.95, y: 0.7)))
                            .shadow(color: FlightPalette.lamp.opacity(0.22 + 0.3 * power), radius: side * 0.12)
                            .frame(height: side * 0.78)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
                .frame(width: side, height: side)
                .scaleEffect(reduced ? 1 : 1 + 0.05 * power + 0.01 * wave)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(level * 100)) percent").accessibilityHidden(!live)
    }
}
