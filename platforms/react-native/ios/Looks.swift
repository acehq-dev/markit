import UIKit

/// Themes that came from JavaScript, and the looks made of them.
@objc(MarkitLooks) public final class Looks: NSObject, @unchecked Sendable {
    @objc public static let shared = Looks()

    private struct State { var themes: [(theme: MarkitTheme, style: UIUserInterfaceStyle)] = []; var size = UIContentSizeCategory.large; var scale: CGFloat = 3 }
    private let state = Locked(State())

    /// Learns the screen and the reader's text size. Main thread, before anything is laid out.
    @MainActor @objc public func start() {
        learn()
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.learn() }
        }
    }
    @MainActor private func learn() {
        let size = UIApplication.shared.preferredContentSizeCategory, scale = UIScreen.main.scale
        state.withLock { $0.size = size; $0.scale = scale }
    }

    /// Number of `json`'s theme; 0 is the plain one, which follows the system's light or dark appearance.
    @objc public func add(_ json: String) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return 0 }
        let theme = Self.read(object), style: UIUserInterfaceStyle = object["dark"] as? Bool == true ? .dark : .light
        return state.withLock { state in
            if let known = state.themes.firstIndex(where: { $0.style == style && $0.theme == theme }) { return known + 1 }
            state.themes.append((theme, style))
            return state.themes.count
        }
    }

    func look(width: CGFloat, theme: Int, collapseAbove: Int, visibleLines: Int, tasks: Bool, draws: Bool) -> MarkitLook {
        let (themes, size, scale) = state.withLock { ($0.themes, $0.size, $0.scale) }
        let known = themes.indices.contains(theme - 1) ? themes[theme - 1] : nil
        let traits = UITraitCollection(traitsFrom: [.init(preferredContentSizeCategory: size), .init(displayScale: scale), .init(userInterfaceStyle: known?.style ?? .unspecified)])
        return MarkitLook(theme: known?.theme ?? .standard, traits: traits, width: width,
                          codeCollapse: collapseAbove > 0 ? MarkitCodeCollapse(collapseAbove: collapseAbove, visibleLines: visibleLines) : nil,
                          tasksEnabled: tasks, hostDraws: draws)
    }

    // MARK: Reading

    private static let colors: [(String, WritableKeyPath<MarkitTheme, UIColor>)] = [
        ("text", \.textColor), ("secondaryText", \.secondaryTextColor), ("inlineCodeBackground", \.inlineCodeBackground),
        ("codeBackground", \.codeBlockBackground), ("codeHeaderBackground", \.codeHeaderBackground), ("codeBorder", \.codeBorder),
        ("quoteBar", \.quoteBar), ("tableBorder", \.tableBorder), ("tableHeaderBackground", \.tableHeaderBackground), ("rule", \.ruleColor),
        ("diffAddition", \.diffAddition), ("diffDeletion", \.diffDeletion), ("alertNote", \.alertNote), ("alertTip", \.alertTip),
        ("alertImportant", \.alertImportant), ("alertWarning", \.alertWarning), ("alertCaution", \.alertCaution),
    ]
    private static let lengths: [(String, WritableKeyPath<MarkitTheme, CGFloat>)] = [
        ("lineSpacing", \.lineSpacing), ("codeLineSpacing", \.codeLineSpacing), ("paragraphSpacing", \.paragraphSpacing), ("blockSpacing", \.blockSpacing),
        ("listIndent", \.listIndent), ("listMarkerWidth", \.listMarkerWidth), ("quoteIndent", \.quoteIndent), ("quoteBarWidth", \.quoteBarWidth),
        ("borderWidth", \.borderWidth), ("codeInsetTop", \.codeInsets.top), ("codeInsetSide", \.codeInsets.left), ("codeInsetSide", \.codeInsets.right),
        ("codeInsetBottom", \.codeInsets.bottom), ("codeCornerRadius", \.codeCornerRadius), ("codeHeaderHeight", \.codeHeaderHeight),
        ("inlineCodeRadius", \.inlineCodeRadius), ("tableInsetVertical", \.tableCellInsets.top), ("tableInsetVertical", \.tableCellInsets.bottom),
        ("tableInsetSide", \.tableCellInsets.left), ("tableInsetSide", \.tableCellInsets.right), ("tableMaxColumnWidth", \.tableMaxColumnWidth),
        ("maxFormulaWidth", \.maxAttachmentWidth),
    ]

    private static func read(_ json: [String: Any]) -> MarkitTheme {
        var theme = MarkitTheme()
        func number(_ name: String) -> CGFloat? { (json[name] as? NSNumber).map { CGFloat($0.doubleValue) } }
        func color(_ value: Any?) -> UIColor? {
            guard let argb = (value as? NSNumber)?.uint32Value else { return nil }
            func part(_ shift: UInt32) -> CGFloat { CGFloat(argb >> shift & 255) / 255 }
            return UIColor(red: part(16), green: part(8), blue: part(0), alpha: part(24))
        }
        // The system's colours, as they are in this theme's appearance whatever the phone's is.
        let style = UITraitCollection(userInterfaceStyle: json["dark"] as? Bool == true ? .dark : .light)
        for (name, path) in colors { theme[keyPath: path] = color(json[name]) ?? theme[keyPath: path].resolvedColor(with: style) }
        theme.linkColor = color(json["link"]) ?? UIColor.link.resolvedColor(with: style)
        for (name, path) in lengths { if let length = number(name) { theme[keyPath: path] = length } }
        if json["tableColumns"] as? String == "fitted" { theme.tableColumns = .fitted }
        // Plain code is text like any other.
        theme.syntaxPalette[0] = MarkitColorPair(light: theme.textColor, dark: theme.textColor)
        if let syntax = json["syntax"] as? [Any] {
            for (at, ink) in syntax.enumerated() where theme.syntaxPalette.indices.contains(at) {
                if let ink = color(ink) { theme.syntaxPalette[at] = MarkitColorPair(light: ink, dark: ink) }
            }
        }

        let fonts = json["fonts"] as? [String: Any]
        let text = Faces(fonts?["text"]), mono = Faces(fonts?["mono"])
        func font(_ faces: Faces, _ size: CGFloat, _ weight: Int = 400, mono: Bool = false) -> MarkitFont { .scaled(faces.font(size: size, weight: weight, mono: mono)) }
        if fonts?["text"] != nil || json["textSize"] != nil { theme.bodyFont = font(text, number("textSize") ?? 17) }
        let sizes = (json["headingSizes"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? [30, 25, 21, 19, 17, 16]
        theme.headingFonts = sizes.map { font(text, $0, Int(number("headingWeight") ?? 600)) }
        theme.monospaceFont = font(mono, number("codeSize") ?? 13, mono: true)
        let plain = json["tableMono"] as? Bool == false
        theme.tableFont = font(plain ? text : mono, number("tableSize") ?? 13, mono: !plain)
        theme.captionFont = font(text, number("captionSize") ?? 12)
        theme.footnoteFont = font(text, number("footnoteSize") ?? 13)
        for faces in [text, mono] { if let (regular, bold) = faces.bold { theme.boldFaces[regular] = bold } }
        return theme
    }
}

/// The fonts an app names for each weight. A name is a family or one face of it.
private struct Faces {
    private let names: [Int: String]
    init(_ json: Any?) {
        names = Dictionary(uniqueKeysWithValues: (json as? [String: String] ?? [:]).compactMap { key, name in Int(key).map { ($0, name) } })
    }

    func font(size: CGFloat, weight: Int, mono: Bool) -> UIFont {
        if let name = nearest(weight), let font = Self.named(name, size: size, weight: weight) { return font }
        let weight = Self.system(weight)
        return mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }

    /// The regular and bold faces, when the app names both.
    var bold: (String, String)? {
        guard let regular = nearest(400), let bold = nearest(700), regular != bold,
              let one = Self.named(regular, size: 16, weight: 400), let other = Self.named(bold, size: 16, weight: 700) else { return nil }
        return (one.fontName, other.fontName)
    }

    private func nearest(_ weight: Int) -> String? { names.min { abs($0.key - weight) < abs($1.key - weight) }?.value }

    private static func named(_ name: String, size: CGFloat, weight: Int) -> UIFont? {
        let faces = UIFont.fontNames(forFamilyName: name)
        guard !faces.isEmpty else { return UIFont(name: name, size: size) }
        let upright = faces.compactMap { UIFont(name: $0, size: size) }.filter { !$0.fontDescriptor.symbolicTraits.contains(.traitItalic) }
        func distance(_ font: UIFont) -> CGFloat {
            let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
            return abs(CGFloat((traits?[.weight] as? NSNumber)?.doubleValue ?? 0) - system(weight).rawValue)
        }
        return upright.min { distance($0) < distance($1) } ?? UIFont(name: name, size: size)
    }

    private static func system(_ weight: Int) -> UIFont.Weight {
        switch weight {
        case ..<150: return .ultraLight
        case ..<250: return .thin
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        case ..<850: return .heavy
        default: return .black
        }
    }
}
