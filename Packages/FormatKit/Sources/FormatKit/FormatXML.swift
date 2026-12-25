import Foundation
import EZSheetCore

enum FormatXMLSegment {
    case text(String)
    case element(FormatXMLNode)
}

final class FormatXMLNode {
    let name: String
    let attributes: [String: String]
    var children: [FormatXMLNode] = []
    var segments: [FormatXMLSegment] = []
    var text: String = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func attr(_ key: String) -> String? {
        attributes[key] ?? attributes[key.lowercased()]
    }

    func appendText(_ value: String) {
        text += value
        if case .text(let existing)? = segments.last {
            segments[segments.count - 1] = .text(existing + value)
        } else {
            segments.append(.text(value))
        }
    }

    var stringValue: String {
        if segments.isEmpty { return text }
        return segments.map { segment in
            switch segment {
            case .text(let value): return value
            case .element(let node): return node.stringValue
            }
        }.joined()
    }

    var trimmedText: String { stringValue.trimmed }

    func child(_ name: String) -> FormatXMLNode? { children.first { $0.name == name } }
    func childrenNamed(_ name: String) -> [FormatXMLNode] { children.filter { $0.name == name } }
    func descendants(_ name: String) -> [FormatXMLNode] {
        var result: [FormatXMLNode] = []
        for child in children {
            if child.name == name { result.append(child) }
            result.append(contentsOf: child.descendants(name))
        }
        return result
    }
    func firstDescendant(_ name: String) -> FormatXMLNode? {
        for child in children {
            if child.name == name { return child }
            if let found = child.firstDescendant(name) { return found }
        }
        return nil
    }
}

enum FormatXMLParser {
    static func parse(data: Data, partName: String, maxBytes: Int = 50 * 1024 * 1024, maxDepth: Int = 256) throws -> FormatXMLNode {
        if data.isEmpty { throw ParserError.xmlMalformed("\(partName): пустая часть") }
        if data.count > maxBytes { throw ParserError.limitExceeded("размер XML \(partName)") }
        let decodedText: String
        if let text = String(data: data, encoding: .utf8) {
            decodedText = text
        } else {
            do {
                decodedText = try FormatText.decode(data: data).text
            } catch {
                throw ParserError.encodingUnsupported
            }
        }
        if decodedText.uppercased().contains("<!ENTITY") {
            throw ParserError.xmlMalformed("\(partName): ENTITY запрещены")
        }
        var preparedText = stripDoctype(decodedText)
        // Re-encode to UTF-8 and neutralize any original encoding declaration.
        if let regex = try? NSRegularExpression(pattern: #"<\?xml[^>]*\?>"#, options: [.caseInsensitive]) {
            let ns = preparedText as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let match = regex.firstMatch(in: preparedText, options: [], range: range) {
                preparedText = regex.stringByReplacingMatches(in: preparedText, options: [], range: match.range, withTemplate: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
            }
        }
        let prepared = Data(preparedText.utf8)
        let delegate = FormatTreeDelegate(maxDepth: maxDepth)
        let parser = XMLParser(data: prepared)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), let root = delegate.root, !delegate.depthExceeded else {
            let reason = parser.parserError?.localizedDescription ?? delegate.failure ?? "неизвестная ошибка"
            throw ParserError.xmlMalformed("\(partName): \(reason)")
        }
        return root
    }

    private static func stripDoctype(_ text: String) -> String {
        let upper = text.uppercased()
        guard let start = upper.range(of: "<!DOCTYPE")?.lowerBound else { return text }
        var index = start
        var inBracket = false
        var quote: Character?
        while index < text.endIndex {
            let ch = text[index]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "[" {
                inBracket = true
            } else if ch == "]" {
                inBracket = false
            } else if ch == ">" && !inBracket {
                index = text.index(after: index)
                break
            }
            index = text.index(after: index)
        }
        var result = text
        result.removeSubrange(start..<index)
        return result
    }

    static func localName(_ qName: String) -> String {
        qName.split(separator: ":").last.map(String.init) ?? qName
    }
}

private final class FormatTreeDelegate: NSObject, XMLParserDelegate {
    let maxDepth: Int
    var root: FormatXMLNode?
    var stack: [FormatXMLNode] = []
    var failure: String?
    var depthExceeded = false

    init(maxDepth: Int) {
        self.maxDepth = maxDepth
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if stack.count >= maxDepth {
            depthExceeded = true
            failure = "превышена глубина XML"
            parser.abortParsing()
            return
        }
        var attrs: [String: String] = [:]
        for (key, value) in attributeDict {
            let local = FormatXMLParser.localName(key)
            attrs[local] = value
        }
        let node = FormatXMLNode(name: FormatXMLParser.localName(elementName), attributes: attrs)
        if let parent = stack.last {
            parent.children.append(node)
            parent.segments.append(.element(node))
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.appendText(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            stack.last?.appendText(text)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failure = parseError.localizedDescription
    }
}
