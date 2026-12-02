import AppUpdates
import SwiftUI

enum LibraryStyle {
    static let masthead = adaptive(0x1F264A, 0x141416)
    static let primaryButton = adaptive(0x1F264A, 0x3C497D)
    static let bookcloth = Color(red: 1, green: 0.73, blue: 0.41)
    static let accent = adaptive(0x354DA8, 0xA6B9FF)
    static let navigation = adaptive(0xEBEFFB, 0x1B1B1D)
    static let catalogue = adaptive(0xFAFBFF, 0x121214)
    static let paper = adaptive(0xFFFCF5, 0x212123)
    static let citation = adaptive(0x89421D, 0xEDAA79)
    static let destructive = adaptive(0xA12E3D, 0xFF9F9E)
    static let spotlightBadge = (ink: adaptive(0x6E5000, 0xF5D66C), fill: adaptive(0xFFF1C3, 0x44381C))
    static let oralBadge = (ink: adaptive(0x8D360C, 0xFFAA73), fill: adaptive(0xFFE5D3, 0x472B1D))

    static func preview(_ scheme: ColorScheme) -> AppearancePreviewColors {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        func sample(_ color: Color) -> Color {
            Color(color.resolve(in: environment))
        }
        return AppearancePreviewColors(sidebar: sample(navigation), canvas: sample(paper),
                                       ink: sample(.primary), rule: sample(.secondary.opacity(0.45)),
                                       accent: sample(accent))
    }

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

struct LibraryActionStyle: ButtonStyle {
    var prominent = false
    var width: CGFloat? = nil
    var tint: Color? = nil
    var compact = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let tint = configuration.role == .destructive ? LibraryStyle.destructive : tint ?? LibraryStyle.accent
        return configuration.label
            .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, compact ? 8 : 10)
            .frame(width: width, height: compact ? 26 : 31)
            .foregroundStyle(prominent ? Color.white : tint)
            .background(prominent ? LibraryStyle.primaryButton : tint.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: compact ? 6 : 7))
            .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.72 : 1)
    }
}
