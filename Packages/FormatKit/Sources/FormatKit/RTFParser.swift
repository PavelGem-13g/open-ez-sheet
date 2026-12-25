import Foundation
import CoreFoundation
import EZSheetCore

enum RTFToken {
    case groupStart
    case groupEnd
    case control(String, Int?)
    case symbol(Character)
    case hex(UInt8)
    case text(String)
}

final class RTFTokenizer {
    private let chars: [Character]
    private var index = 0

    init(_ text: String) {
        self.chars = Array(text)
    }

    func next() -> RTFToken? {
        guard index < chars.count else { return nil }
        let ch = chars[index]
        if ch == "{" {
            index += 1
            return .groupStart
        }
        if ch == "}" {
            index += 1
            return .groupEnd
        }
        if ch == "\\" {
            index += 1
            guard index < chars.count else { return nil }
            let nextChar = chars[index]
            if nextChar == "'" {
                index += 1
                var hex = ""
                for _ in 0..<2 where index < chars.count {
                    hex.append(chars[index])
                    index += 1
                }
                if let value = UInt8(hex, radix: 16) { return .hex(value) }
                return .text(hex)
            }
            if nextChar.isLetter {
                var word = ""
                while index < chars.count && chars[index].isLetter {
                    word.append(chars[index])
                    index += 1
                }
                var param: Int?
                var sign = 1
                if index < chars.count && chars[index] == "-" {
                    sign = -1
                    index += 1
                }
                var digits = ""
                while index < chars.count && chars[index].isNumber {
                    digits.append(chars[index])
                    index += 1
                }
                if !digits.isEmpty { param = sign * (Int(digits) ?? 0) }
                if index < chars.count && chars[index] == " " { index += 1 }
                let lower = word.lowercased()
                if lower == "bin", let count = param, count > 0 {
                    index = min(chars.count, index + count)
                    return next()
                }
                return .control(lower, param)
            }
            index += 1
            return .symbol(nextChar)
        }
        if ch == "\r" || ch == "\n" {
            index += 1
            return next()
        }
        var text = ""
        while index < chars.count {
            let c = chars[index]
            if c == "\\" || c == "{" || c == "}" || c == "\r" || c == "\n" { break }
            text.append(c)
            index += 1
        }
        return .text(text)
    }
}

final class RTFBuilder {
    private let options: DocumentImportOptions
    private let diagnostics: FormatDiagnosticBag
    private let footnotes: FormatFootnoteStore
    private(set) var items: [ContentItem] = []
    private var currentSpans: [InlineSpan] = []
    private var cellSpans: [InlineSpan] = []
    private var footnoteCounter = 0
    private var currentCells: [TableCell] = []
    private var tableRows: [TableRow] = []
    var lastFieldInstruction: String?
    private var placeholderEmittedForDestination = false

    init(options: DocumentImportOptions, diagnostics: FormatDiagnosticBag, footnotes: FormatFootnoteStore) {
        self.options = options
        self.diagnostics = diagnostics
        self.footnotes = footnotes
    }

    func appendText(_ text: String, state: RTFState) {
        if state.destination == .fieldInstruction {
            return
        }
        if state.skip { return }
        if !state.inTable { flushTableIfNeeded() }
        let normalized = text
        guard !normalized.isEmpty else { return }
        let span = InlineSpan(
            text: normalized,
            bold: state.bold ? true : nil,
            italic: state.italic ? true : nil,
            underline: state.underline ? true : nil,
            strike: state.strike ? true : nil,
            link: state.link,
            baseline: state.baseline
        )
        currentSpans.append(span)
        currentSpans = currentSpans.merged()
    }

    func appendUnicode(_ scalar: UnicodeScalar, state: RTFState) {
        appendText(String(scalar), state: state)
    }

    func appendFootnoteReference(id: String, state: RTFState) {
        if state.skip || state.destination == .fieldInstruction { return }
        if !state.inTable { flushTableIfNeeded() }
        currentSpans.append(footnotes.reference(id))
    }

    func defineFootnote(_ text: String, state: RTFState) {
        let clean = text.trimmed
        guard !clean.isEmpty, !state.skip, state.destination != .fieldInstruction else { return }
        footnoteCounter += 1
        let id = "rtf-\(footnoteCounter)"
        footnotes.define(id, text: clean)
        appendFootnoteReference(id: id, state: state)
    }

    func flushParagraph(state: RTFState) {
        let spans = normalizeInline(currentSpans)
        currentSpans.removeAll()
        if state.inTable {
            if !cellSpans.isEmpty {
                cellSpans.append(InlineSpan(text: "\n"))
            }
            cellSpans.append(contentsOf: spans)
            return
        }
        flushTableIfNeeded()
        guard !spans.plainText.trimmed.isEmpty else { return }
        let trimmed = trimOuterWhitespace(spans)
        if let heading = state.headingLevel, heading > 0 {
            items.append(.heading(level: min(6, heading), text: trimmed.plainText.trimmed))
            return
        }
        if let list = listInfo(from: trimmed, state: state) {
            items.append(.listItem(list.item, ordered: list.ordered))
        } else {
            items.append(.block(.paragraph(trimmed)))
        }
    }

    private func listInfo(from spans: [InlineSpan], state: RTFState) -> (item: ListItem, ordered: Bool)? {
        let text = spans.plainText
        let trimmed = text.trimmed
        let regex = try! NSRegularExpression(pattern: #"^([•◦▪▫‣\-–—*]|\d{1,9}[.)]|[а-яa-z][.)])\s+(.+)$"#, options: [.caseInsensitive])
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let match = regex.firstMatch(in: trimmed, options: [], range: range) {
            let marker = ns.substring(with: match.range(at: 1))
            let ordered = marker.first?.isNumber == true || marker.first?.isLetter == true
            let bodyRange = match.range(at: 2)
            var remainingSpans = spans
            let prefixCount = (text.count - trimmed.count) + match.range(at: 1).length + 1
            remainingSpans = dropCharacters(prefixCount, from: remainingSpans)
            remainingSpans = trimOuterWhitespace(remainingSpans)
            let level = max(0, min(6, state.listLevel > 0 ? state.listLevel - 1 : 0))
            let displayMarker: String? = ordered ? nil : (marker == "◦" || marker == "▪" || marker == "▫" ? marker : (level == 0 ? "•" : "◦"))
            _ = bodyRange
            return (ListItem(level: level, marker: displayMarker, spans: remainingSpans), ordered)
        }
        if state.listLevel > 0 {
            let level = max(0, min(6, state.listLevel - 1))
            return (ListItem(level: level, marker: level == 0 ? "•" : "◦", spans: spans), false)
        }
        return nil
    }

    private func trimOuterWhitespace(_ spans: [InlineSpan]) -> [InlineSpan] {
        var result = spans.merged()
        if let first = result.first {
            var copy = first
            copy.text = String(copy.text.drop(while: { $0.isWhitespace }))
            result[0] = copy
        }
        if let last = result.last {
            var copy = last
            while let ch = copy.text.last, ch.isWhitespace { copy.text.removeLast() }
            result[result.count - 1] = copy
        }
        return result.filter { !$0.text.isEmpty }
    }

    private func dropCharacters(_ count: Int, from spans: [InlineSpan]) -> [InlineSpan] {
        var remaining = count
        var result: [InlineSpan] = []
        for span in spans {
            if remaining <= 0 {
                result.append(span)
                continue
            }
            let chars = Array(span.text)
            if remaining >= chars.count {
                remaining -= chars.count
                continue
            }
            var copy = span
            copy.text = String(chars[remaining...])
            remaining = 0
            if !copy.text.isEmpty { result.append(copy) }
        }
        return result
    }

    func finishCell() {
        let spans = normalizeInline(cellSpans)
        cellSpans.removeAll()
        currentCells.append(TableCell(spans: trimOuterWhitespace(spans)))
    }

    func finishRow() {
        if !cellSpans.isEmpty || !currentCells.isEmpty {
            if !cellSpans.isEmpty { finishCell() }
            if !currentCells.isEmpty {
                tableRows.append(TableRow(cells: currentCells))
                currentCells.removeAll()
            }
        }
    }

    func flushTableIfNeeded() {
        guard !tableRows.isEmpty else { return }
        let rows = tableRows
        tableRows.removeAll()
        let columnCount = max(1, rows.map(\.cells.count).max() ?? 1)
        let header = rows.first
        let body = Array(rows.dropFirst())
        items.append(.block(.table(TableBlock(header: header, rows: body, columnCount: columnCount))))
    }

    func finish() {
        flushTableIfNeeded()
    }

    func emitPlaceholder(_ text: String, kind: String, code: String, state: RTFState) {
        if state.skip { return }
        if state.destination == .fieldInstruction { return }
        diagnostics.add(code, severity: .warning, message: "\(kind): содержимое заменено заглушкой.", location: "rtf")
        appendText(text, state: state)
    }
}

struct RTFState {
    enum Destination {
        case none
        case fieldInstruction
        case fieldResult
        case footnote
    }
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var baseline: Int?
    var link: String?
    var headingLevel: Int?
    var listLevel = 0
    var inTable = false
    var skip = false
    var destination: Destination = .none
    var fieldBuffer = ""
    var codepage: String.Encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0500)))
    var unicodeSkip = 1
    var fallbackSkip = 0
    var pendingHex = Data()
}

final class RTFParser {
    private let diagnostics = FormatDiagnosticBag()
    private var styles: [Int: String] = [:]

    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url)
        if data.count > options.maxTextBytes {
            throw ParserError.limitExceeded("размер RTF-файла")
        }
        guard let raw = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) else {
            throw ParserError.encodingUnsupported
        }
        let trimmedPrefix = raw.trimmed
        guard trimmedPrefix.hasPrefix("{\\rtf") else {
            throw ParserError.corruptedContainer
        }
        styles = extractStyles(from: raw)
        let footnotes = FormatFootnoteStore()
        let builder = RTFBuilder(options: options, diagnostics: diagnostics, footnotes: footnotes)
        let tokenizer = RTFTokenizer(raw)
        let parser = RTFParserEngine(tokenizer: tokenizer, builder: builder, styles: styles, diagnostics: diagnostics, options: options)
        try parser.parseDocument()
        builder.finish()
        var items = builder.items
        if items.isEmpty { throw ParserError.emptyFile }
        items = try limitItems(items, options: options)
        try checkCharacterAndBlockLimits(text: raw, items: items, options: options)
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        return finalizeImport(
            format: .rtf,
            parserVersion: FormatRegistry.descriptor(for: .rtf).parserVersion,
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            footnotes: footnotes.resolvedFootnotes(),
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
    }

    private func limitItems(_ items: [ContentItem], options: DocumentImportOptions) throws -> [ContentItem] {
        if items.count > options.maxBlocks { throw ParserError.limitExceeded("число блоков") }
        return items
    }

    private func extractStyles(from raw: String) -> [Int: String] {
        guard let range = raw.range(of: "{\\stylesheet", options: [.caseInsensitive]) else { return [:] }
        var depth = 0
        var end = range.lowerBound
        var escaped = false
        var index = range.lowerBound
        while index < raw.endIndex {
            let ch = raw[index]
            if escaped { escaped = false }
            else if ch == "\\" { escaped = true }
            else if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 { end = raw.index(after: index); break }
            }
            index = raw.index(after: index)
        }
        let block = String(raw[range.lowerBound..<end])
        guard let regex = try? NSRegularExpression(pattern: #"\\s(\d+)\b([^{}]*?);"#, options: [.caseInsensitive]) else { return [:] }
        let ns = block as NSString
        let matches = regex.matches(in: block, options: [], range: NSRange(location: 0, length: ns.length))
        var result: [Int: String] = [:]
        let controlRegex = try? NSRegularExpression(pattern: #"\\[a-zA-Z]+-?\d* ?|\*|\\"#)
        for match in matches {
            guard match.numberOfRanges > 2, let num = Int(ns.substring(with: match.range(at: 1))) else { continue }
            var text = ns.substring(with: match.range(at: 2))
            if let controlRegex {
                text = controlRegex.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length), withTemplate: " ")
            }
            let clean = text.replacingOccurrences(of: ";", with: " ").replacingOccurrences(of: "{", with: " ").replacingOccurrences(of: "}", with: " ").trimmed
            if !clean.isEmpty { result[num] = clean }
        }
        return result
    }
}

private final class RTFParserEngine {
    let tokenizer: RTFTokenizer
    let builder: RTFBuilder
    let styles: [Int: String]
    let diagnostics: FormatDiagnosticBag
    let options: DocumentImportOptions
    private var currentState = RTFState()
    private var depth = 0

    private static let skipDestinations: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "header", "footer", "headerl", "headerr",
        "headerf", "footerl", "footerr", "footerf", "listtable", "listoverridetable", "rsidtbl", "generator",
        "xmlnstbl", "themedata", "colorschememapping", "latentstyles", "datastore", "filetbl", "revtbl",
        "pntext", "pn", "pntxta", "pntxtb", "listtext", "fldinst", "bkmkstart", "bkmkend", "nonshppict", "shpinst",
        "shprslt", "docvar", "wgrffmtfilter", "mmathPr", "fchars", "lchars", "atnid", "atnauthor", "annotation",
        "companionfont", "falt", "panose", "fname", "fcharset", "fprq", "fbias", "cpg", "loch", "hich", "dbch",
        "charscalex", "picw", "pich", "picwgoal", "pichgoal", "picscalex", "picscaley", "pngblip", "jpegblip",
        "wmetafile", "emfblip", "macpict", "pmmetafile", "dibitmap", "wbitmap", "wbmbitspixel", "wbmplanes",
        "wbmwidthbytes", "picprop", "blipuid", "piccropl", "piccropr", "piccropt", "piccropb"
    ]

    init(tokenizer: RTFTokenizer, builder: RTFBuilder, styles: [Int: String], diagnostics: FormatDiagnosticBag, options: DocumentImportOptions) {
        self.tokenizer = tokenizer
        self.builder = builder
        self.styles = styles
        self.diagnostics = diagnostics
        self.options = options
    }

    func parseDocument() throws {
        _ = try parseGroup(untilEnd: true, state: currentState)
    }

    private func parseGroup(untilEnd: Bool, state: RTFState) throws -> RTFState {
        var state = state
        while let token = tokenizer.next() {
            if Task.isCancelled { throw ParserError.cancelled }
            switch token {
            case .groupStart:
                flushHex(&state)
                depth += 1
                if depth > options.maxNestingDepth {
                    throw ParserError.limitExceeded("глубина групп RTF")
                }
                var childState = state
                childState.fallbackSkip = 0
                childState.pendingHex = Data()
                let resultState = try parseGroup(untilEnd: false, state: childState)
                if resultState.destination == .fieldInstruction {
                    state.fieldBuffer = resultState.fieldBuffer
                    builder.lastFieldInstruction = resultState.fieldBuffer
                } else if resultState.destination == .footnote {
                    builder.defineFootnote(resultState.fieldBuffer, state: state)
                } else if state.destination == .fieldInstruction {
                    state.fieldBuffer = resultState.fieldBuffer
                }
                depth -= 1
            case .groupEnd:
                flushHex(&state)
                if state.destination == .fieldInstruction {
                    builder.lastFieldInstruction = state.fieldBuffer
                }
                if !untilEnd { return state }
            case .symbol(let ch):
                flushHex(&state)
                if state.fallbackSkip > 0 { continue }
                switch ch {
                case "*":
                    // Ignorable destination marker: skip until the end of the current group unless already in a known field destination.
                    if state.destination == .none && state.fieldBuffer.isEmpty { state.skip = true }
                case "\\", "{", "}":
                    if state.destination == .fieldInstruction { state.fieldBuffer.append(ch) }
                    else if !state.skip { builder.appendText(String(ch), state: state) }
                case "~":
                    if state.destination == .fieldInstruction { state.fieldBuffer.append(" ") }
                    else if !state.skip { builder.appendText("\u{00A0}", state: state) }
                case "_":
                    if state.destination == .fieldInstruction { state.fieldBuffer.append("-") }
                    else if !state.skip { builder.appendText("\u{2011}", state: state) }
                case "-":
                    break
                default:
                    break
                }
            case .hex(let byte):
                if state.fallbackSkip > 0 {
                    state.fallbackSkip -= 1
                    continue
                }
                if state.skip && state.destination != .fieldInstruction { continue }
                state.pendingHex.append(byte)
            case .text(let text):
                flushHex(&state)
                var remaining = text
                if state.fallbackSkip > 0 {
                    let drop = min(state.fallbackSkip, remaining.count)
                    remaining = String(remaining.dropFirst(drop))
                    state.fallbackSkip -= drop
                }
                guard !remaining.isEmpty else { continue }
                if state.destination == .fieldInstruction {
                    state.fieldBuffer += remaining
                } else if state.destination == .footnote {
                    state.fieldBuffer += remaining
                } else if !state.skip {
                    builder.appendText(remaining, state: state)
                }
            case .control(let word, let param):
                flushHex(&state)
                try handleControl(word, param: param, state: &state)
            }
        }
        flushHex(&state)
        return state
    }

    private func flushHex(_ state: inout RTFState) {
        guard !state.pendingHex.isEmpty else { return }
        let data = state.pendingHex
        state.pendingHex = Data()
        if state.destination == .fieldInstruction || state.destination == .footnote {
            if let text = String(data: data, encoding: state.codepage) ?? String(data: data, encoding: .isoLatin1) {
                state.fieldBuffer += text
            }
            return
        }
        if state.skip { return }
        if let text = String(data: data, encoding: state.codepage) ?? String(data: data, encoding: .isoLatin1) {
            builder.appendText(text, state: state)
        }
    }

    private func handleControl(_ word: String, param: Int?, state: inout RTFState) throws {
        if state.fallbackSkip > 0 {
            if word == "u" { /* fall through to process new unicode */ }
            else { return }
        }
        switch word {
        case "b": state.bold = (param ?? 1) != 0
        case "i": state.italic = (param ?? 1) != 0
        case "ul": state.underline = (param ?? 1) != 0
        case "ulnone": state.underline = false
        case "strike", "strikethrough": state.strike = (param ?? 1) != 0
        case "super": state.baseline = 1
        case "sub": state.baseline = -1
        case "nosupersub": state.baseline = nil
        case "plain":
            state.bold = false; state.italic = false; state.underline = false; state.strike = false; state.baseline = nil; state.link = nil
        case "pard":
            state.headingLevel = nil
            state.listLevel = 0
            state.inTable = false
        case "intbl":
            state.inTable = true
        case "par", "sect":
            if state.destination == .fieldInstruction || state.skip { break }
            builder.flushParagraph(state: state)
        case "line":
            if !state.skip, state.destination != .fieldInstruction { builder.appendText("\n", state: state) }
        case "tab":
            if !state.skip, state.destination != .fieldInstruction { builder.appendText("\t", state: state) }
        case "cell":
            if !state.inTable { state.inTable = true }
            builder.flushParagraph(state: state)
            builder.finishCell()
        case "row":
            builder.flushParagraph(state: state)
            builder.finishRow()
            state.inTable = false
        case "trowd":
            state.inTable = true
        case "cellx", "trgaph", "trleft", "trrh", "trftsWidth", "trautofit", "trhdr", "clbrdrt", "clbrdrl", "clbrdrb", "clbrdrr", "clcbpat", "cltxlrtb", "clvertalt", "clpadl", "clpadr", "clpadt", "clpadb", "clftsWidth":
            break
        case "outlinelevel":
            if let param, param >= 0, param < 9 { state.headingLevel = param + 1 }
        case "s":
            if let param {
                if let style = styles[param] {
                    state.headingLevel = headingLevel(fromStyleName: style)
                }
            }
        case "ls", "listid":
            state.listLevel = max(1, (param ?? 0) + 1)
        case "ilvl":
            state.listLevel = max(1, (param ?? 0) + 1)
        case "bullet":
            if !state.skip, state.destination != .fieldInstruction { builder.appendText("• ", state: state) }
        case "ansicpg":
            if let param { state.codepage = encoding(forCodePage: param) }
        case "uc":
            state.unicodeSkip = max(0, param ?? 1)
        case "u":
            guard let param else { break }
            let value = param < 0 ? param + 65536 : param
            if let scalar = UnicodeScalar(value) {
                if state.destination == .fieldInstruction || state.destination == .footnote {
                    state.fieldBuffer.append(Character(scalar))
                } else if !state.skip {
                    builder.appendUnicode(scalar, state: state)
                }
                state.fallbackSkip = state.unicodeSkip
            }
        case "fldinst":
            state.destination = .fieldInstruction
            state.skip = false
            state.fieldBuffer = ""
        case "fldrslt":
            state.destination = .fieldResult
            state.skip = false
            if let instruction = builder.lastFieldInstruction,
               let url = parseHyperlink(from: instruction),
               let normalized = FormatText.normalizeURL(url) {
                state.link = normalized
            } else if let instruction = builder.lastFieldInstruction, !instruction.trimmed.isEmpty {
                let lower = instruction.uppercased()
                if !lower.contains("HYPERLINK") && !lower.contains("PAGE") && !lower.contains("DATE") && !lower.contains("TOC") && !lower.contains("REF") && !lower.contains("SEQ") {
                    diagnostics.add("link_unsupported", severity: .warning, message: "Поле RTF с неподдерживаемой схемой оставлено текстом.", location: "rtf")
                }
            }
        case "field":
            state.skip = false
        case "footnote":
            if state.destination == .footnote {
                diagnostics.add("unsupported_object", severity: .warning, message: "Вложенная сноска RTF заменена заглушкой.", location: "rtf")
            } else {
                state.destination = .footnote
                state.skip = false
                state.fieldBuffer = ""
            }
        case "pict":
            diagnostics.add("unsupported_object", severity: .warning, message: "Изображение RTF заменено заглушкой.", location: "rtf")
            builder.emitPlaceholder("[изображение]", kind: "Изображение", code: "unsupported_object", state: state)
            state.skip = true
        case "object":
            diagnostics.add("unsupported_object", severity: .warning, message: "OLE-объект RTF заменён заглушкой.", location: "rtf")
            builder.emitPlaceholder("[OLE-объект]", kind: "OLE-объект", code: "unsupported_object", state: state)
            state.skip = true
        default:
            if Self.skipDestinations.contains(word) {
                state.skip = true
            }
            // Unknown control words are ignored; their text arguments are still processed.
        }
    }

    private func headingLevel(fromStyleName name: String) -> Int? {
        let lower = name.lowercased()
        guard let regex = try? NSRegularExpression(pattern: #"(?:heading|заголовок)\s*(\d)"#, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(location: 0, length: (lower as NSString).length)
        if let match = regex.firstMatch(in: lower, options: [], range: range), let level = Int((lower as NSString).substring(with: match.range(at: 1))) {
            return level
        }
        if lower.contains("title") || lower.contains("название") { return 1 }
        return nil
    }

    private func parseHyperlink(from instruction: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"HYPERLINK\s+(?:"([^"]+)"|([^\s]+))"#, options: [.caseInsensitive]) else { return nil }
        let ns = instruction as NSString
        guard let match = regex.firstMatch(in: instruction, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
        if match.range(at: 1).location != NSNotFound { return ns.substring(with: match.range(at: 1)) }
        if match.range(at: 2).location != NSNotFound { return ns.substring(with: match.range(at: 2)) }
        return nil
    }

    private func encoding(forCodePage codePage: Int) -> String.Encoding {
        switch codePage {
        case 65001: return .utf8
        case 1251: return FormatText.windows1251
        case 866: return FormatText.cp866
        case 20866: return FormatText.koi8R
        default:
            let cf = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0500))
            return String.Encoding(rawValue: cf)
        }
    }
}

