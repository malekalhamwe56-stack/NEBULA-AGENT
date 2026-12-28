#if os(iOS)
import SwiftUI

/// The voice orb. Drawn by a Metal shader; stands still when Reduce Motion is on.
public struct OrbView: View {
    private let energy: Double
    private let heat: Double
    private let isAnimating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(energy: Double, heat: Double, isAnimating: Bool = true) {
        self.energy = energy
        self.heat = heat
        self.isAnimating = isAnimating
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !isAnimating)) { timeline in
            // The clock is wrapped so the shader's 32-bit floats stay precise.
            let time = reduceMotion ? 12 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            GeometryReader { proxy in
                Rectangle()
                    .fill(.white)
                    .colorEffect(
                        ShaderLibrary.bundle(.module).nebulaOrb(
                            .float2(proxy.size), .float(time), .float(energy), .float(heat), .float(colorScheme == .light ? 1 : 0)))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.nebula, value: energy)
        .accessibilityHidden(true)
    }
}

public struct Card<Content: View>: View {
    private let content: Content
    private let padding: CGFloat

    public init(padding: CGFloat = Space.l, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Palette.surface, in: .rect(cornerRadius: Radius.card))
            .overlay { RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Palette.line, lineWidth: 0.5) }
    }
}

public struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.nebulaHeadline)
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, Space.xl)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.accent, in: .capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .animation(.nebula, value: configuration.isPressed)
    }
}

public struct QuietButtonStyle: ButtonStyle {
    private let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    public init(tint: Color = Palette.ink) { self.tint = tint }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.nebulaHeadline)
            .foregroundStyle(tint)
            .padding(.horizontal, Space.l)
            .frame(minHeight: 44)
            .background(Palette.raised, in: .capsule)
            .overlay { Capsule().strokeBorder(Palette.line, lineWidth: 0.5) }
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

public struct StatusPill: View {
    private let text: String
    private let symbol: String
    private let tint: Color

    public init(_ text: String, symbol: String, tint: Color = Palette.secondary) {
        self.text = text
        self.symbol = symbol
        self.tint = tint
    }

    public var body: some View {
        Label(text, systemImage: symbol)
            .font(.nebulaCaption)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.m)
            .padding(.vertical, 6)
            .background(tint.opacity(0.12), in: .capsule)
    }
}

public struct SectionTitle: View {
    private let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text)
            .font(.nebulaHeadline)
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

public struct EmptyNote: View {
    private let symbol: String
    private let title: String
    private let message: String

    public init(symbol: String, title: String, message: String) {
        self.symbol = symbol
        self.title = title
        self.message = message
    }

    public var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(Palette.slate).accessibilityHidden(true)
            Text(title).font(.nebulaTitle).foregroundStyle(Palette.ink)
            Text(message).font(.nebulaCallout).foregroundStyle(Palette.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 340)
        .padding(Space.xl)
        .frame(maxWidth: .infinity)
    }
}

/// Wraps its children onto new lines, in reading direction.
public struct FlowLayout: Layout {
    private let spacing: CGFloat
    public init(spacing: CGFloat = Space.s) { self.spacing = spacing }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for (index, x) in row.items {
                let size = Self.size(subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
            }
        }
    }

    private struct Row {
        var items: [(Int, CGFloat)] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// Whole points, because a width that is a fraction too small cuts off the last word.
    private static func size(_ view: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: min(width, ideal.width.rounded(.up) + 1), height: ideal.height.rounded(.up))
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = Self.size(subviews[index], width: width)
            if let last = rows.last, !last.items.isEmpty, last.width + spacing + size.width > width {
                rows.append(Row(y: last.y + last.height + spacing))
            }
            let start = rows[rows.count - 1].items.isEmpty ? 0 : rows[rows.count - 1].width + spacing
            rows[rows.count - 1].items.append((index, start))
            rows[rows.count - 1].width = start + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }
}

extension View {
    /// The screen background, with one soft warm light at the top.
    public func nebulaBackground() -> some View {
        background {
            ZStack {
                Palette.background
                RadialGradient(colors: [Palette.accent.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 420)
            }
            .ignoresSafeArea()
        }
    }
}
#endif
