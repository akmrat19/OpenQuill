import NotebookCore
import PencilKit
import UIKit

/// Draws pages for the screen, thumbnails and PDF export. Safe to use from any thread.
struct PageRenderer: Sendable {
    let store: NotebookStore
    let notebook: UUID

    // MARK: Background

    func drawBackground(of page: Page, in context: CGContext) {
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(origin: .zero, size: page.size))
        switch page.background {
        case .template(let template):
            draw(template, size: page.size, in: context)
        case .pdf(let asset, let index):
            PDFCache.shared.draw(store.assetURL(asset, in: notebook), pageIndex: index, size: page.size, in: context)
        }
    }

    private func draw(_ template: PageTemplate, size: CGSize, in context: CGContext) {
        let spacing: CGFloat = template == .lined ? 36 : 28
        let color = UIColor(red: 0.70, green: 0.78, blue: 0.88, alpha: 1).cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(0.75)
        switch template {
        case .blank:
            break
        case .lined:
            for y in stride(from: spacing * 3, to: size.height - 8, by: spacing) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.strokePath()
        case .grid:
            for x in stride(from: spacing, to: size.width, by: spacing) {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: spacing, to: size.height, by: spacing) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.strokePath()
        case .dotted:
            for x in stride(from: spacing, to: size.width, by: spacing) {
                for y in stride(from: spacing, to: size.height, by: spacing) {
                    context.addEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4))
                }
            }
            context.fillPath()
        }
    }

    // MARK: Whole pages

    /// Draws the page, its items and its ink into the current UIKit context, in page coordinates.
    private func draw(_ page: Page, inkScale: CGFloat, in context: CGContext) throws {
        drawBackground(of: page, in: context)
        for item in page.items {
            switch item.content {
            case .image(let asset):
                UIImage(contentsOfFile: store.assetURL(asset, in: notebook).path)?.draw(in: item.frame)
            case .text(let text):
                NSAttributedString(string: text.string, attributes: text.attributes)
                    .draw(with: item.frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
        }
        guard let data = try store.drawing(page.id, in: notebook) else { return }
        let drawing = try PKDrawing(data: data)
        guard !drawing.strokes.isEmpty else { return }
        // Rendering only the inked area keeps exports small. Paper is always white, so ink must
        // not be adapted to dark mode.
        let area = drawing.bounds.insetBy(dx: -4, dy: -4).intersection(CGRect(origin: .zero, size: page.size))
        guard !area.isEmpty else { return }
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            drawing.image(from: area, scale: inkScale).draw(in: area)
        }
    }

    func thumbnail(of page: Page, width: CGFloat) -> UIImage? {
        let scale = width / page.size.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let size = CGSize(width: width, height: page.size.height * scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            renderer.cgContext.scaleBy(x: scale, y: scale)
            // A page whose ink cannot be read still gets a thumbnail of its background.
            try? draw(page, inkScale: scale * 2, in: renderer.cgContext)
        }
    }

    /// Writes the notebook as a PDF. Imported PDF pages keep their original size and stay sharp.
    func exportPDF(_ pages: [Page], to url: URL) throws {
        var failure: Error?
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).writePDF(to: url) { renderer in
            for page in pages {
                autoreleasepool {
                    var size = CGSize(width: 595, height: 595 * page.size.height / page.size.width)
                    if case .pdf(let asset, let index) = page.background,
                       let natural = PDFCache.shared.size(store.assetURL(asset, in: notebook), pageIndex: index) {
                        size = natural
                    }
                    renderer.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                    let scale = size.width / page.size.width
                    renderer.cgContext.scaleBy(x: scale, y: scale)
                    do { try draw(page, inkScale: 3, in: renderer.cgContext) } catch { failure = failure ?? error }
                }
            }
        }
        // Never hand over a PDF that is silently missing someone's notes.
        if let failure {
            try? FileManager.default.removeItem(at: url)
            throw failure
        }
    }
}

/// Keeps recently used PDFs open. Tiles are drawn on several threads, hence the lock.
private final class PDFCache: @unchecked Sendable {
    static let shared = PDFCache()

    private let lock = NSLock()
    private var recent: [(url: URL, document: CGPDFDocument)] = []

    private func page(_ url: URL, _ index: Int) -> CGPDFPage? {
        if let hit = recent.first(where: { $0.url == url }) { return hit.document.page(at: index + 1) }
        guard let document = CGPDFDocument(url as CFURL) else { return nil }
        recent.append((url, document))
        if recent.count > 3 { recent.removeFirst() }
        return document.page(at: index + 1)
    }

    func size(_ url: URL, pageIndex: Int) -> CGSize? {
        lock.withLock { page(url, pageIndex)?.displaySize }
    }

    func draw(_ url: URL, pageIndex: Int, size: CGSize, in context: CGContext) {
        lock.withLock {
            guard let page = page(url, pageIndex) else { return }
            let natural = page.displaySize
            guard natural.width > 0, natural.height > 0 else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: size.width / natural.width, y: size.height / natural.height)
            context.translateBy(x: 0, y: natural.height)
            context.scaleBy(x: 1, y: -1)
            context.concatenate(page.getDrawingTransform(
                .cropBox, rect: CGRect(origin: .zero, size: natural), rotate: 0, preserveAspectRatio: true))
            context.clip(to: page.getBoxRect(.cropBox))
            context.drawPDFPage(page)
        }
    }
}

extension TextContent {
    var attributes: [NSAttributedString.Key: Any] {
        [.font: UIFont.systemFont(ofSize: fontSize), .foregroundColor: UIColor(hex: colorHex)]
    }
}

extension UIColor {
    convenience init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
