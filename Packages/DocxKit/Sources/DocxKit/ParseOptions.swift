import Foundation

public struct ParseOptions: Sendable {
    public var maxCompressedBytes: Int
    public var maxUncompressedBytes: Int
    public var maxEntries: Int
    public var maxCompressionRatio: Double
    public var maxXMLBytes: Int
    public var maxXMLDepth: Int
    public var maxImageBytes: Int
    public var maxImagePixels: Int
    public var maxTotalImageBytes: Int
    public var pedanticLimitsForTests: Bool
    /// Whether H1 headings become separate topics (preview toggle, default true).
    public var h1AsTopics: Bool

    public init(
        maxCompressedBytes: Int = 50 * 1024 * 1024,
        maxUncompressedBytes: Int = 200 * 1024 * 1024,
        maxEntries: Int = 2_000,
        maxCompressionRatio: Double = 100,
        maxXMLBytes: Int = 50 * 1024 * 1024,
        maxXMLDepth: Int = 256,
        maxImageBytes: Int = 20 * 1024 * 1024,
        maxImagePixels: Int = 4096,
        maxTotalImageBytes: Int = 100 * 1024 * 1024,
        pedanticLimitsForTests: Bool = false,
        h1AsTopics: Bool = true
    ) {
        self.maxCompressedBytes = maxCompressedBytes
        self.maxUncompressedBytes = maxUncompressedBytes
        self.maxEntries = maxEntries
        self.maxCompressionRatio = maxCompressionRatio
        self.maxXMLBytes = maxXMLBytes
        self.maxXMLDepth = maxXMLDepth
        self.maxImageBytes = maxImageBytes
        self.maxImagePixels = maxImagePixels
        self.maxTotalImageBytes = maxTotalImageBytes
        self.pedanticLimitsForTests = pedanticLimitsForTests
        self.h1AsTopics = h1AsTopics
    }

    public static let `default` = ParseOptions()
}
