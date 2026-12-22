import NotebookCore
import PDFKit
import PencilKit
import XCTest
@testable import OpenQuill

@MainActor
final class AppTests: XCTestCase {
    private var temp: URL!

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: temp) }

    private func stroke(_ locations: [CGPoint], at date: Date = Date()) -> PKStroke {
        let points = locations.enumerated().map {
            PKStrokePoint(location: $1, timeOffset: Double($0) * 0.01, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: date))
    }

    private func line(wobble: CGFloat = 1) -> [CGPoint] {
        (0...40).map { CGPoint(x: 100 + CGFloat($0) * 8, y: 200 + wobble * sin(CGFloat($0))) }
    }

    private func makePDF(_ sizes: [CGSize]) throws -> URL {
        let url = temp.appending(path: "slides.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: sizes[0])).writePDF(to: url) { context in
            for (index, size) in sizes.enumerated() {
                context.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                ("Slide \(index + 1)" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: nil)
            }
        }
        return url
    }

    func testSnappedLineIsStraightAndKeepsItsDate() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let clean = try XCTUnwrap(ShapeSnapper.snap(stroke(line(wobble: 3), at: date)))
        XCTAssertEqual(clean.path.creationDate.timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 0.01)
        let ys = clean.path.map(\.location.y)
        XCTAssertEqual(try XCTUnwrap(ys.min()), try XCTUnwrap(ys.max()), accuracy: 0.01)
    }

    func testImportAnnotateAndExportPDF() async throws {
        let library = Library(root: temp.appending(path: "library"))
        let sizes = [CGSize(width: 960, height: 540), CGSize(width: 595, height: 842)]
        let imported = await library.importPDF(try makePDF(sizes))
        let notebook = try XCTUnwrap(imported, library.errorMessage ?? "")
        XCTAssertEqual(notebook.pages.count, 2)

        let ink = PKDrawing(strokes: [stroke(line())])
        library.store.saveDrawing(notebook.pages[0].id, in: notebook.id, encode: { ink.dataRepresentation() },
                                  completion: { XCTAssertNil($0) })
        let output = temp.appending(path: "out.pdf")
        try PageRenderer(store: library.store, notebook: notebook.id).exportPDF(notebook.pages, to: output)

        let document = try XCTUnwrap(PDFDocument(url: output))
        XCTAssertEqual(document.pageCount, 2)
        for (index, size) in sizes.enumerated() {
            let bounds = try XCTUnwrap(document.page(at: index)).bounds(for: .mediaBox)
            XCTAssertEqual(bounds.width, size.width, accuracy: 1)
            XCTAssertEqual(bounds.height, size.height, accuracy: 1)
        }
        // The original text must stay selectable.
        XCTAssertTrue(document.page(at: 1)?.string?.contains("Slide 2") == true)
    }

    func testInkSurvivesClosingAndReopening() throws {
        let library = Library(root: temp.appending(path: "library"))
        let notebook = try XCTUnwrap(library.create(title: "A", template: .grid, cover: "#2F6FDE"))
        let model = EditorModel(notebook: notebook, library: library)
        let controller = model.makeController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.configure(allowsFinger: true, snapsShapes: false, editsItems: false)

        controller.canvas.drawing = PKDrawing(strokes: [stroke(line())])
        controller.canvasViewDrawingDidChange(controller.canvas)
        model.close()

        let saved = try XCTUnwrap(library.store.loadAll().notebooks.first)
        let reopened = EditorModel(notebook: saved, library: library).makeController()
        reopened.loadViewIfNeeded()
        XCTAssertEqual(reopened.canvas.drawing.strokes.count, 1)
    }

    func testUnreadableInkIsNeverOverwritten() throws {
        let library = Library(root: temp.appending(path: "library"))
        let notebook = try XCTUnwrap(library.create(title: "A", template: .blank, cover: "#2F6FDE"))
        let page = notebook.pages[0].id, damaged = Data("not a drawing".utf8)
        library.store.saveDrawing(page, in: notebook.id, encode: { damaged }, completion: { XCTAssertNil($0) })

        let model = EditorModel(notebook: notebook, library: library)
        let controller = model.makeController()
        controller.loadViewIfNeeded()
        XCTAssertFalse(controller.canvas.isUserInteractionEnabled)
        model.close()
        XCTAssertEqual(try library.store.drawing(page, in: notebook.id), damaged)
    }

    func testItemsCanBeAddedAndUndone() throws {
        let library = Library(root: temp.appending(path: "library"))
        let notebook = try XCTUnwrap(library.create(title: "A", template: .blank, cover: "#2F6FDE"))
        let model = EditorModel(notebook: notebook, library: library)
        let controller = model.makeController()
        controller.view.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        controller.view.layoutIfNeeded()
        controller.addImage(asset: "missing.jpg", pixelSize: CGSize(width: 3000, height: 1500))
        XCTAssertEqual(model.currentPage.items.count, 1)
        let frame = model.currentPage.items[0].frame
        XCTAssertEqual(frame.width / frame.height, 2, accuracy: 0.01)
        XCTAssertTrue(CGRect(origin: .zero, size: model.currentPage.size).contains(frame))
        model.undo()
        XCTAssertTrue(model.currentPage.items.isEmpty)
    }
}
