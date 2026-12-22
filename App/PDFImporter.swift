import NotebookCore
import UIKit

enum PDFImporter {
    enum Failure: LocalizedError {
        case unreadable, locked

        var errorDescription: String? {
            switch self {
            case .unreadable: return "This PDF could not be opened."
            case .locked: return "This PDF is password-protected. Remove the password and import it again."
            }
        }
    }

    /// Copies a PDF into a notebook and returns one page for each of its pages.
    static func pages(from url: URL, into notebook: UUID, store: NotebookStore) throws -> [Page] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let document = CGPDFDocument(url as CFURL) else { throw Failure.unreadable }
        guard document.isUnlocked else { throw Failure.locked }
        guard document.numberOfPages > 0 else { throw Failure.unreadable }

        let asset = try store.addAsset(copying: url, to: notebook)
        return (0..<document.numberOfPages).map { index in
            let natural = document.page(at: index + 1)?.displaySize ?? Page.standardSize
            return Page(size: Page.size(forPDFPage: natural), background: .pdf(asset: asset, pageIndex: index))
        }
    }
}

extension CGPDFPage {
    /// Size of the visible page once its rotation is applied.
    var displaySize: CGSize {
        let box = getBoxRect(.cropBox)
        return rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }
}
