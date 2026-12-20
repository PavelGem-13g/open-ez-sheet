import Foundation
import EZSheetCore

struct RunFormat: Equatable {
    var bold: Bool?
    var italic: Bool?
    var underline: Bool?
    var strike: Bool?
    var baseline: Int?
    var fontName: String?
    var fontSize: Double?
    var color: String?

    mutating func merge(_ other: RunFormat) {
        if let v = other.bold { bold = v }
        if let v = other.italic { italic = v }
        if let v = other.underline { underline = v }
        if let v = other.strike { strike = v }
        if let v = other.baseline { baseline = v }
        if let v = other.fontName { fontName = v }
        if let v = other.fontSize { fontSize = v }
        if let v = other.color { color = v }
    }

    func merged(with other: RunFormat) -> RunFormat {
        var copy = self
        copy.merge(other)
        return copy
    }

    var isMonospace: Bool {
        guard let fontName = fontName?.lowercased() else { return false }
        return BodyParser.monospaceFontMarkers.contains { fontName.contains($0) }
    }
}

struct ParagraphProperties: Equatable {
    var styleId: String?
    var outlineLevel: Int?
    var numId: Int?
    var ilvl: Int?
    var leftIndent: Int?
    var justification: String?

    mutating func merge(_ other: ParagraphProperties) {
        if let v = other.styleId { styleId = v }
        if let v = other.outlineLevel { outlineLevel = v }
        if let v = other.numId { numId = v }
        if let v = other.ilvl { ilvl = v }
        if let v = other.leftIndent { leftIndent = v }
        if let v = other.justification { justification = v }
    }

    func merged(with other: ParagraphProperties) -> ParagraphProperties {
        var copy = self
        copy.merge(other)
        return copy
    }
}

struct StyleDefinition {
    let id: String
    let type: String
    let name: String?
    let basedOn: String?
    let isDefault: Bool
    let paragraph: ParagraphProperties
    let run: RunFormat
}

struct ResolvedParagraphStyle {
    let properties: ParagraphProperties
    let run: RunFormat
    let headingLevel: Int?
}

final class DocxStyles {
    private(set) var styles: [String: StyleDefinition] = [:]
    private(set) var defaultParagraphStyleId: String?
    private var defaultParagraph = ParagraphProperties()
    private var defaultRun = RunFormat()
    private(set) var cycles: [String] = []

    init(root: XMLNode?) {
        guard let root else { return }
        if let docDefaults = root.child("docDefaults") {
            if let rPr = docDefaults.child("rPrDefault")?.child("rPr") {
                defaultRun = Self.parseRunFormat(rPr)
            }
            if let pPr = docDefaults.child("pPrDefault")?.child("pPr") {
                defaultParagraph = Self.parseParagraphProperties(pPr)
            }
        }
        for styleNode in root.childrenNamed("style") {
            guard let id = styleNode.attr("styleId") else { continue }
            let type = styleNode.attr("type") ?? "paragraph"
            let name = styleNode.child("name")?.attr("val")
            let basedOn = styleNode.child("basedOn")?.attr("val")
            let isDefault = (styleNode.attr("default") == "1" || styleNode.attr("default")?.lowercased() == "true")
            let pPr = styleNode.child("pPr").map(Self.parseParagraphProperties) ?? ParagraphProperties()
            let rPr = styleNode.child("rPr").map(Self.parseRunFormat) ?? RunFormat()
            let def = StyleDefinition(id: id, type: type, name: name, basedOn: basedOn, isDefault: isDefault, paragraph: pPr, run: rPr)
            styles[id] = def
            if type == "paragraph" && isDefault { defaultParagraphStyleId = id }
        }
    }

    static func parseRunFormat(_ node: XMLNode) -> RunFormat {
        var f = RunFormat()
        if let b = node.child("b") {
            f.bold = boolValue(b.attr("val"), default: true)
        }
        if let i = node.child("i") {
            f.italic = boolValue(i.attr("val"), default: true)
        }
        if let u = node.child("u") {
            let val = u.attr("val")?.lowercased()
            f.underline = val != "none" && val != "0" && val != "false"
        }
        if let s = node.child("strike") {
            f.strike = boolValue(s.attr("val"), default: true)
        }
        if let va = node.child("vertAlign")?.attr("val")?.lowercased() {
            if va == "superscript" { f.baseline = 1 }
            else if va == "subscript" { f.baseline = -1 }
            else { f.baseline = 0 }
        }
        if let rFonts = node.child("rFonts") {
            let candidates = ["ascii", "hAnsi", "cs", "eastAsia"].compactMap { rFonts.attr($0) }.filter { !$0.isEmpty }
            if let first = candidates.first { f.fontName = first }
        }
        if let sz = node.child("sz")?.attr("val"), let halfPoints = Double(sz) {
            f.fontSize = halfPoints / 2.0
        }
        if let color = node.child("color")?.attr("val") {
            f.color = color
        }
        return f
    }

    static func parseParagraphProperties(_ node: XMLNode) -> ParagraphProperties {
        var p = ParagraphProperties()
        if let style = node.child("pStyle") { p.styleId = style.attr("val") }
        if let outline = node.child("outlineLvl")?.attr("val"), let value = Int(outline) {
            p.outlineLevel = value
        }
        if let numPr = node.child("numPr") {
            if let numId = numPr.child("numId")?.attr("val"), let value = Int(numId) { p.numId = value }
            if let ilvl = numPr.child("ilvl")?.attr("val"), let value = Int(ilvl) { p.ilvl = value }
        }
        if let ind = node.child("ind"), let left = ind.attr("left") ?? ind.attr("start") {
            p.leftIndent = Int(left)
        }
        if let jc = node.child("jc")?.attr("val") { p.justification = jc }
        return p
    }

    private static func boolValue(_ raw: String?, default defaultValue: Bool) -> Bool {
        guard let raw = raw?.lowercased() else { return defaultValue }
        return !(raw == "0" || raw == "false" || raw == "off")
    }

    private func styleChain(_ id: String?) -> [StyleDefinition] {
        guard var current = id, !current.isEmpty else { return [] }
        var chain: [StyleDefinition] = []
        var seen = Set<String>()
        while let def = styles[current] {
            if seen.contains(current) {
                cycles.append(current)
                break
            }
            seen.insert(current)
            chain.append(def)
            current = def.basedOn ?? ""
            if current.isEmpty { break }
        }
        return chain.reversed()
    }

    func resolvedParagraph(styleId rawStyleId: String?, direct: ParagraphProperties) -> ResolvedParagraphStyle {
        let styleId = rawStyleId ?? defaultParagraphStyleId
        let chain = styleChain(styleId)
        var props = defaultParagraph
        var run = defaultRun
        for def in chain {
            props.merge(def.paragraph)
            run.merge(def.run)
        }
        // Direct paragraph properties must not replace the style id with nil.
        let explicitStyle = rawStyleId
        props.styleId = explicitStyle ?? styleId
        props.merge(direct)
        if direct.styleId == nil { props.styleId = explicitStyle ?? styleId }
        let heading = headingLevel(styleId: styleId, chain: chain, outlineLevel: props.outlineLevel)
        return ResolvedParagraphStyle(properties: props, run: run, headingLevel: heading)
    }

    private func headingLevel(styleId: String?, chain: [StyleDefinition], outlineLevel: Int?) -> Int? {
        if let level = outlineLevel, level >= 0, level <= 8 {
            return min(level + 1, 6)
        }
        var candidates: [String] = []
        if let styleId = styleId { candidates.append(styleId) }
        if let def = styleId.flatMap({ styles[$0] }) {
            if let name = def.name { candidates.append(name) }
            if let name = def.name {
                for item in chain where item.id != def.id {
                    if let n = item.name { candidates.append(n) }
                }
                _ = name
            }
        }
        for candidate in candidates {
            let normalized = candidate.lowercased().replacingOccurrences(of: " ", with: "")
            for prefix in ["heading", "заголовок"] {
                if normalized.hasPrefix(prefix) {
                    let suffix = normalized.dropFirst(prefix.count)
                    if let level = Int(suffix), (1...6).contains(level) { return level }
                }
            }
        }
        return nil
    }

    func resolvedRun(characterStyleId: String?, paragraphStyleId: String?, direct: RunFormat) -> RunFormat {
        var format = defaultRun
        let pChain = styleChain(paragraphStyleId ?? defaultParagraphStyleId)
        for def in pChain { format.merge(def.run) }
        let cChain = styleChain(characterStyleId)
        for def in cChain { format.merge(def.run) }
        format.merge(direct)
        return format
    }
}

struct ListLevelDefinition {
    let numFmt: String
    let lvlText: String
    let start: Int
}

final class DocxNumbering {
    private var abstractLevels: [Int: [Int: ListLevelDefinition]] = [:]
    private var numToAbstract: [Int: Int] = [:]
    private var counters: [Int: [Int: Int]] = [:]

    init(root: XMLNode?) {
        guard let root else { return }
        for absNode in root.childrenNamed("abstractNum") {
            guard let absId = absNode.attr("abstractNumId").flatMap(Int.init) else { continue }
            var levels: [Int: ListLevelDefinition] = [:]
            for lvl in absNode.childrenNamed("lvl") {
                guard let ilvl = lvl.attr("ilvl").flatMap(Int.init) else { continue }
                let fmt = lvl.child("numFmt")?.attr("val") ?? "bullet"
                let text = lvl.child("lvlText")?.attr("val") ?? "•"
                let start = lvl.child("start")?.attr("val").flatMap(Int.init) ?? 1
                levels[ilvl] = ListLevelDefinition(numFmt: fmt, lvlText: text, start: start)
            }
            abstractLevels[absId] = levels
        }
        for num in root.childrenNamed("num") {
            guard let numId = num.attr("numId").flatMap(Int.init),
                  let absId = num.child("abstractNumId")?.attr("val").flatMap(Int.init) else { continue }
            numToAbstract[numId] = absId
        }
    }

    func marker(numId: Int, ilvl: Int) -> (marker: String, ordered: Bool) {
        guard let absId = numToAbstract[numId], let levels = abstractLevels[absId],
              let level = levels[ilvl] ?? levels[0] else {
            return ("•", false)
        }
        if level.numFmt == "bullet" {
            let marker = ilvl == 0 ? "•" : "◦"
            return (marker, false)
        }
        let key = ilvl
        var perNum = counters[numId] ?? [:]
        let current = (perNum[key] ?? (level.start - 1)) + 1
        perNum[key] = current
        for deeper in perNum.keys where deeper > key { perNum.removeValue(forKey: deeper) }
        counters[numId] = perNum
        let rendered: String
        switch level.numFmt {
        case "lowerLetter": rendered = alphabetic(current).lowercased()
        case "upperLetter": rendered = alphabetic(current).uppercased()
        case "lowerRoman": rendered = roman(current).lowercased()
        case "upperRoman": rendered = roman(current).uppercased()
        default: rendered = String(current)
        }
        var marker = level.lvlText
        marker = marker.replacingOccurrences(of: "%\(ilvl + 1)", with: rendered)
        marker = marker.replacingOccurrences(of: "%\(ilvl + 1).", with: "\(rendered).")
        if marker.isEmpty { marker = "\(rendered)." }
        return (marker, true)
    }

    private func alphabetic(_ n: Int) -> String {
        var value = max(1, n)
        var result = ""
        while value > 0 {
            value -= 1
            result = String(UnicodeScalar(65 + value % 26)!) + result
            value /= 26
        }
        return result
    }

    private func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),(90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")]
        var value = max(1, n)
        var result = ""
        for (number, symbol) in table {
            while value >= number {
                result += symbol
                value -= number
            }
        }
        return result
    }
}
