#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public struct Notebook: Codable, Identifiable, Equatable, Sendable {
    public static let currentFormat = 1

    public var formatVersion = Notebook.currentFormat
    public var id: UUID
    public var title: String
    public var coverHex: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var pages: [Page]
    public var recordings: [Recording]
    public var lastPageID: UUID?

    public init(title: String, coverHex: String = "#2F6FDE", pages: [Page] = [Page()]) {
        id = UUID()
        self.title = title
        self.coverHex = coverHex
        createdAt = Date()
        modifiedAt = createdAt
        self.pages = pages
        recordings = []
    }

    /// Names of every asset file the notebook still uses.
    public var referencedAssets: Set<String> {
        var names = Set(recordings.map(\.asset))
        for page in pages {
            if case .pdf(let asset, _) = page.background { names.insert(asset) }
            for item in page.items {
                if case .image(let asset) = item.content { names.insert(asset) }
            }
        }
        return names
    }
}

public struct Page: Codable, Identifiable, Equatable, Sendable {
    /// Every portrait page is this wide, so a pen has the same apparent width on all of them.
    public static let standardWidth: CGFloat = 834
    public static let standardSize = CGSize(width: standardWidth, height: 1180)

    public var id: UUID
    public var size: CGSize
    public var background: PageBackground
    public var items: [PageItem]

    public init(size: CGSize = Page.standardSize, background: PageBackground = .template(.lined)) {
        id = UUID()
        self.size = size
        self.background = background
        items = []
    }

    /// Page size for an imported PDF page, keeping its aspect ratio.
    public static func size(forPDFPage natural: CGSize) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return standardSize }
        let width = natural.width > natural.height ? standardSize.height : standardWidth
        return CGSize(width: width, height: width * natural.height / natural.width)
    }
}

public enum PageTemplate: String, Codable, CaseIterable, Sendable {
    case blank, lined, grid, dotted
}

public enum PageBackground: Codable, Equatable, Sendable {
    case template(PageTemplate)
    case pdf(asset: String, pageIndex: Int)
}

public struct PageItem: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var frame: CGRect
    public var content: ItemContent

    public init(frame: CGRect, content: ItemContent) {
        id = UUID()
        self.frame = frame
        self.content = content
    }
}

public enum ItemContent: Codable, Equatable, Sendable {
    case image(asset: String)
    case text(TextContent)
}

public struct TextContent: Codable, Equatable, Sendable {
    public var string: String
    public var fontSize: CGFloat
    public var colorHex: String

    public init(string: String = "", fontSize: CGFloat = 20, colorHex: String = "#000000") {
        self.string = string
        self.fontSize = fontSize
        self.colorHex = colorHex
    }
}

public struct Recording: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var asset: String
    public var startedAt: Date
    public var duration: TimeInterval

    public init(asset: String, startedAt: Date, duration: TimeInterval) {
        id = UUID()
        self.asset = asset
        self.startedAt = startedAt
        self.duration = duration
    }
}
