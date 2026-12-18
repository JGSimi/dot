import AppKit

extension NSAttributedString.Key {
    /// Sinal de markdown (`**`, `#`, endereço do link): some da tela fora da linha do cursor, sem sair do texto.
    static let markdownMark = NSAttributedString.Key("DotMarkdownMark")
}

/// Markdown lido como texto pronto, no mesmo lugar em que se edita.
enum MarkdownStyle {
    static let extensions: Set<String> = ["md", "markdown", "mdx"]
    static let size: CGFloat = 13
    static let body = NSColor(white: 0.86, alpha: 1)
    static let code = NSColor(srgbRed: 0.6, green: 0.8, blue: 0.75, alpha: 1)

    static let paragraph: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineSpacing = 4; return p }()
    static let base: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                                                      .foregroundColor: body, .paragraphStyle: paragraph]

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) }
    private static let fence = re("^ {0,3}(```|~~~)[^\\n]*\\n[\\s\\S]*?(^ {0,3}\\1[ \\t]*$|\\z)")
    private static let heading = re("^(#{1,6}[ \\t]+)(\\S.*)$")
    private static let bold = re("(\\*\\*)(?=\\S)([^*\\n]+?)(\\*\\*)")
    private static let inlineCode = re("(`)([^`\\n]+)(`)")
    private static let bullet = re("^([ \\t]*)([-*+]|\\d+[.)])([ \\t]+(?:\\[[ xX]\\][ \\t]+)?)")
    private static let quote = re("^[ \\t]*>.*$")
    private static let link = re("(!?\\[)([^\\]\\n]+)(\\]\\()([^)\\s]+)(\\))")
    private static let address = re("(?<![(\\w])https?://[^\\s)>\\]`]+")

    static func apply(to storage: NSTextStorage) {
        let s = storage.string, ns = s as NSString, full = NSRange(location: 0, length: ns.length)
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(base, range: full)
        guard full.length < 400_000 else { return }

        let fences = fence.matches(in: s, range: full).map(\.range)
        func each(_ r: NSRegularExpression, _ use: (NSTextCheckingResult) -> Void) {
            for m in r.matches(in: s, range: full) where !fences.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { use(m) }
        }
        func mark(_ r: NSRange) { storage.addAttributes([.markdownMark: true, .foregroundColor: Theme.textSecondary], range: r) }

        // Itens de lista: a continuação da linha alinha com o texto, não com o traço.
        let advance = ("0" as NSString).size(withAttributes: base).width
        each(bullet) { m in
            let p = paragraph.mutableCopy() as! NSMutableParagraphStyle
            p.headIndent = CGFloat(m.range.length) * advance
            storage.addAttribute(.paragraphStyle, value: p, range: ns.paragraphRange(for: m.range))
            storage.addAttribute(.foregroundColor, value: Theme.caret, range: m.range(at: 2))
        }
        each(quote) { storage.addAttribute(.foregroundColor, value: Theme.textSecondary, range: $0.range) }
        each(heading) { m in
            let level = ns.substring(with: m.range(at: 1)).prefix { $0 == "#" }.count
            let p = paragraph.mutableCopy() as! NSMutableParagraphStyle
            p.paragraphSpacing = 6
            p.paragraphSpacingBefore = m.range.location == 0 ? 0 : level <= 2 ? 10 : 4
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: level == 1 ? 20 : level == 2 ? 16 : 14, weight: .bold),
                                   .foregroundColor: NSColor.white, .paragraphStyle: p], range: ns.paragraphRange(for: m.range))
            mark(m.range(at: 1))
        }
        each(bold) { m in
            let at = storage.attribute(.font, at: m.range.location, effectiveRange: nil) as? NSFont
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: at?.pointSize ?? size, weight: .bold), .foregroundColor: NSColor.white], range: m.range)
            mark(m.range(at: 1)); mark(m.range(at: 3))
        }
        each(address) { storage.addAttribute(.link, value: ns.substring(with: $0.range), range: $0.range) }
        each(link) { m in
            storage.addAttribute(.link, value: ns.substring(with: m.range(at: 4)), range: m.range(at: 2))
            for i in [1, 3, 4, 5] { mark(m.range(at: i)) }
        }
        each(inlineCode) { m in
            storage.removeAttribute(.link, range: m.range)
            storage.addAttribute(.foregroundColor, value: code, range: m.range)
            mark(m.range(at: 1)); mark(m.range(at: 3))
        }
        for r in fences { storage.addAttribute(.foregroundColor, value: code, range: r) }
    }
}
