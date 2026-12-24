#if canImport(UIKit)
import UIKit

/// What an answer is styled and laid out for. Fonts, colours and trait
/// collections do not change once made.
public struct MarkitLook: @unchecked Sendable, Equatable {
    let theme: MarkitTheme
    let traits: UITraitCollection
    let codeCollapse: MarkitCodeCollapse?
    let tasksEnabled: Bool
    /// A finished diagram gets room for a picture once the host asks for it, instead of its source.
    let hostDraws: Bool
    public let width: CGFloat

    /// Traits without a light or dark style give colours that follow the view they are drawn in.
    public init(theme: MarkitTheme = .standard, traits: UITraitCollection, width: CGFloat, codeCollapse: MarkitCodeCollapse? = nil,
                tasksEnabled: Bool = false, hostDraws: Bool = false) {
        self.theme = theme; self.traits = traits; self.width = width
        self.codeCollapse = codeCollapse; self.tasksEnabled = tasksEnabled; self.hostDraws = hostDraws
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.width == b.width && a.traits.preferredContentSizeCategory == b.traits.preferredContentSizeCategory
            && a.traits.userInterfaceStyle == b.traits.userInterfaceStyle && a.traits.displayScale == b.traits.displayScale
            && a.tasksEnabled == b.tasksEnabled && a.hostDraws == b.hostDraws && a.codeCollapse == b.codeCollapse && a.theme == b.theme
    }

    var styler: MarkitStyler {
        var styler = MarkitStyler(theme: theme, traits: traits)
        styler.tasksEnabled = tasksEnabled
        return styler
    }

    // MARK: Pixels

    var scale: CGFloat { traits.displayScale > 0 ? traits.displayScale : 3 }
    func down(_ value: CGFloat) -> CGFloat { (value * scale + 0.01).rounded(.down) / scale }
    func up(_ value: CGFloat) -> CGFloat { (value * scale - 0.01).rounded(.up) / scale }
}
#endif
