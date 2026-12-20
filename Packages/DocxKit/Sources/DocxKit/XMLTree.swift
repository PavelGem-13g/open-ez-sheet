import Foundation
import EZSheetCore

/// Lightweight namespace-agnostic XML tree used by the DOCX parser.
/// Prefixes are stripped so `w:val`, `r:id`, `a:blip` work with any namespace prefix.
final class XMLNode {
    let name: String
    let attributes: [String: String]
    var children: [XMLNode] = []
    var text: String = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    func attr(_ key: String) -> String? { attributes[key] }

    var stringValue: String {
        if children.isEmpty { return text }
        return text + children.map(\.stringValue).joined()
    }

    func child(_ name: String) -> XMLNode? { children.first { $0.name == name } }
    func childrenNamed(_ name: String) -> [XMLNode] { children.filter { $0.name == name } }
    func descendants(_ name: String) -> [XMLNode] {
        var result: [XMLNode] = []
        for child in children {
            if child.name == name { result.append(child) }
            result.append(contentsOf: child.descendants(name))
        }
        return result
    }
    func firstDescendant(_ name: String) -> XMLNode? {
        for child in children {
            if child.name == name { return child }
            if let found = child.firstDescendant(name) { return found }
        }
        return nil
    }
}

enum XMLTreeParser {
    static func parse(data: Data, partName: String, maxDepth: Int = 256) throws -> XMLNode {
        if data.isEmpty { throw ParserError.xmlMalformed("\(partName): пустая часть") }
        // Defend against DTD / entity expansion before handing the data to XMLParser.
        let prefix = String(decoding: data.prefix(64 * 1024), as: UTF8.self).uppercased()
        if prefix.contains("<!DOCTYPE") || prefix.contains("<!ENTITY") {
            throw ParserError.xmlMalformed("\(partName): DTD и ENTITY запрещены")
        }
        let delegate = TreeDelegate(maxDepth: maxDepth)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = delegate.root, !delegate.depthExceeded else {
            let reason = parser.parserError?.localizedDescription ?? delegate.failure ?? "неизвестная ошибка"
            throw ParserError.xmlMalformed("\(partName): \(reason)")
        }
        return root
    }
}

private final class TreeDelegate: NSObject, XMLParserDelegate {
    let maxDepth: Int
    var root: XMLNode?
    var stack: [XMLNode] = []
    var failure: String?
    var depthExceeded = false

    init(maxDepth: Int) {
        self.maxDepth = maxDepth
    }

    private func localName(_ qName: String) -> String {
        qName.split(separator: ":").last.map(String.init) ?? qName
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
            attrs[localName(key)] = value
        }
        let node = XMLNode(name: localName(elementName), attributes: attrs)
        if let parent = stack.last {
            parent.children.append(node)
        } else {
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            stack.last?.text += text
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failure = parseError.localizedDescription
    }
}
