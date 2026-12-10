#if os(macOS)
import Foundation
import AppKit

enum TextAlign: String, Codable, CaseIterable, Identifiable, Hashable {
    case left = "Izquierda", center = "Centro", right = "Derecha"
    var id: String { rawValue }
    var ns: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        }
    }
}

/// How a text over the output looks (saved inside its overlay).
struct TextStyle: Codable, Equatable {
    var text = String(localized: "Texto")
    /// Optional second line, smaller (name + role captions).
    var subtitle = ""
    /// Font family ("" = the system font).
    var font = ""
    var bold = true
    var italic = false
    var color: [Double] = [1, 1, 1]
    var align: TextAlign = .left
    /// A box behind the text.
    var box = false
    var boxColor: [Double] = [0, 0, 0]
    var boxOpacity = 0.6
    var shadow = true

    init() {}

    /// Tolerant decoding: fields added later keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TextStyle()
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? d.text
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? d.subtitle
        font = try c.decodeIfPresent(String.self, forKey: .font) ?? d.font
        bold = try c.decodeIfPresent(Bool.self, forKey: .bold) ?? d.bold
        italic = try c.decodeIfPresent(Bool.self, forKey: .italic) ?? d.italic
        color = try c.decodeIfPresent([Double].self, forKey: .color) ?? d.color
        align = try c.decodeIfPresent(TextAlign.self, forKey: .align) ?? d.align
        box = try c.decodeIfPresent(Bool.self, forKey: .box) ?? d.box
        boxColor = try c.decodeIfPresent([Double].self, forKey: .boxColor) ?? d.boxColor
        boxOpacity = try c.decodeIfPresent(Double.self, forKey: .boxOpacity) ?? d.boxOpacity
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
    }
}

/// Ready-made texts.
enum TextTemplate: String, CaseIterable, Identifiable {
    case title = "Título", lowerThird = "Rótulo inferior", banner = "Cartel"
    var id: String { rawValue }
    /// Short name for the "Añadir" buttons.
    var short: String { self == .lowerThird ? "Rótulo" : rawValue }
    var symbol: String {
        switch self {
        case .title: return "textformat.size.larger"
        case .lowerThird: return "rectangle.bottomhalf.inset.filled"
        case .banner: return "rectangle.inset.filled"
        }
    }
}

/// Draws a text style into a transparent image, at a size that stays sharp on a 1080p output
/// even when the text is made large (it is scaled down to its place by the compositor).
enum TextRenderer {
    static let titleSize: CGFloat = 140

    static func render(_ s: TextStyle) -> CGImage? {
        let main = attributed(s.text.isEmpty ? " " : s.text, size: titleSize, style: s, secondary: false)
        let sub = s.subtitle.isEmpty ? nil : attributed(s.subtitle, size: titleSize * 0.55, style: s, secondary: true)
        let text = NSMutableAttributedString(attributedString: main)
        if let sub {
            text.append(NSAttributedString(string: "\n"))
            text.append(sub)
        }
        let bounds = text.boundingRect(with: CGSize(width: 6000, height: 6000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let padX: CGFloat = s.box ? titleSize * 0.45 : titleSize * 0.12
        let padY: CGFloat = s.box ? titleSize * 0.25 : titleSize * 0.08
        let w = Int(ceil(bounds.width + padX * 2)), h = Int(ceil(bounds.height + padY * 2))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        if s.box {
            let c = s.boxColor + [0, 0, 0]
            ctx.setFillColor(CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: min(max(s.boxOpacity, 0), 1)))
            ctx.addPath(CGPath(roundedRect: full, cornerWidth: titleSize * 0.18, cornerHeight: titleSize * 0.18, transform: nil))
            ctx.fillPath()
        }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        text.draw(with: CGRect(x: padX, y: padY, width: bounds.width, height: bounds.height),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.current = previous
        return ctx.makeImage()
    }

    private static func attributed(_ string: String, size: CGFloat, style s: TextStyle, secondary: Bool) -> NSAttributedString {
        var font = s.font.isEmpty ? NSFont.systemFont(ofSize: size) : (NSFont(name: s.font, size: size) ?? NSFontManager.shared.font(withFamily: s.font, traits: [], weight: 5, size: size) ?? NSFont.systemFont(ofSize: size))
        var traits: NSFontTraitMask = []
        if s.bold && !secondary { traits.insert(.boldFontMask) }
        if s.italic { traits.insert(.italicFontMask) }
        if !traits.isEmpty { font = NSFontManager.shared.convert(font, toHaveTrait: traits) }
        let p = NSMutableParagraphStyle()
        p.alignment = s.align.ns
        let c = s.color + [1, 1, 1]
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: secondary ? 0.85 : 1),
            .paragraphStyle: p,
        ]
        if s.shadow {
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.6)
            sh.shadowBlurRadius = size * 0.06
            sh.shadowOffset = NSSize(width: size * 0.02, height: -size * 0.03)
            attrs[.shadow] = sh
        }
        return NSAttributedString(string: string, attributes: attrs)
    }

    /// The style a template starts with.
    static func style(_ t: TextTemplate) -> TextStyle {
        var s = TextStyle()
        switch t {
        case .title:
            s.text = String(localized: "Título")
            s.align = .center
        case .lowerThird:
            s.text = String(localized: "Tu nombre")
            s.subtitle = String(localized: "Cargo o tema")
            s.box = true
            s.boxColor = [0.05, 0.25, 0.55]
            s.boxOpacity = 0.85
            s.shadow = false
        case .banner:
            s.text = String(localized: "Ahora volvemos")
            s.align = .center
            s.box = true
            s.boxColor = [0, 0, 0]
            s.boxOpacity = 0.7
        }
        return s
    }
}
#endif
