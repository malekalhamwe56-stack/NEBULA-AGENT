#if os(iOS)
import SwiftUI
import UIKit

/// Nebula's palette is taken from real dust clouds: ink, slate, copper and sand. One warm accent,
/// used only for the thing that matters most on a screen.
public enum Palette {
    public static let background = dynamic(light: 0xF5F2ED, dark: 0x0B0F12)
    public static let surface = dynamic(light: 0xFFFDFA, dark: 0x141A1E)
    public static let raised = dynamic(light: 0xFFFFFF, dark: 0x1C2429)
    public static let line = dynamic(light: 0xE2DCD2, dark: 0x28323A)
    public static let ink = dynamic(light: 0x1B1F22, dark: 0xF1EDE6)
    public static let secondary = dynamic(light: 0x5C625F, dark: 0xA3ACB0)
    public static let accent = dynamic(light: 0x93481F, dark: 0xE39A6A)
    /// Text and symbols on top of the accent.
    public static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x1A0F08)
    public static let slate = dynamic(light: 0x3F6472, dark: 0x8FB4C2)
    public static let good = dynamic(light: 0x2F6B4A, dark: 0x86C9A2)
    public static let caution = dynamic(light: 0x855A00, dark: 0xE6BD62)
    public static let bad = dynamic(light: 0xA3312B, dark: 0xF08A80)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Multiples of four.
public enum Space {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 36
}

public enum Radius {
    public static let small: CGFloat = 12
    public static let card: CGFloat = 22
}

/// All sizes are text styles, so Dynamic Type works everywhere.
extension Font {
    public static let nebulaDisplay = Font.system(.largeTitle, weight: .semibold)
    public static let nebulaTitle = Font.system(.title2, weight: .semibold)
    public static let nebulaHeadline = Font.system(.headline, weight: .semibold)
    public static let nebulaBody = Font.system(.body)
    public static let nebulaCallout = Font.system(.callout)
    public static let nebulaCaption = Font.system(.footnote)
    public static let nebulaNumber = Font.system(.title3, design: .rounded, weight: .semibold).monospacedDigit()
}

extension Animation {
    public static let nebula = Animation.smooth(duration: 0.35)
}
#endif
