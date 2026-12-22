#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest
@testable import NotebookCore

final class ShapeTests: XCTestCase {
    /// Walks a path through `corners` with a small, repeatable wobble.
    private func rough(_ corners: [CGPoint], wobble: CGFloat = 2) -> [CGPoint] {
        var points: [CGPoint] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            for step in 0..<30 {
                let t = CGFloat(step) / 30, n = CGFloat(points.count)
                points.append(CGPoint(x: a.x + (b.x - a.x) * t + wobble * sin(n * 1.3),
                                      y: a.y + (b.y - a.y) * t + wobble * cos(n * 1.7)))
            }
        }
        return points
    }

    func testNearlyLevelLineBecomesLevel() {
        guard case .line(let a, let b)? = ShapeRecognizer.recognize(
            rough([CGPoint(x: 0, y: 0), CGPoint(x: 300, y: 8)])) else { return XCTFail("not a line") }
        XCTAssertEqual(a.y, b.y)
    }

    func testRectangleIsSquaredUp() {
        let shape = ShapeRecognizer.recognize(rough([
            CGPoint(x: 10, y: 10), CGPoint(x: 210, y: 16), CGPoint(x: 206, y: 122),
            CGPoint(x: 6, y: 116), CGPoint(x: 12, y: 14),
        ]))
        guard case .polygon(let c)? = shape else { return XCTFail("got \(String(describing: shape))") }
        XCTAssertEqual(c.count, 4)
        XCTAssertEqual(c[0].y, c[1].y, accuracy: 0.001)
        XCTAssertEqual(c[1].x, c[2].x, accuracy: 0.001)
        XCTAssertEqual(c[1].x - c[0].x, 200, accuracy: 12)
    }

    func testRectangleStartedMidEdge() {
        guard case .polygon(let c)? = ShapeRecognizer.recognize(rough([
            CGPoint(x: 100, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 200, y: 150),
            CGPoint(x: 0, y: 150), CGPoint(x: 0, y: 0), CGPoint(x: 96, y: 0),
        ])) else { return XCTFail("not a polygon") }
        XCTAssertEqual(c.count, 4)
    }

    func testTriangle() {
        guard case .polygon(let c)? = ShapeRecognizer.recognize(rough([
            CGPoint(x: 100, y: 0), CGPoint(x: 200, y: 170), CGPoint(x: 0, y: 170), CGPoint(x: 98, y: 4),
        ])) else { return XCTFail("not a polygon") }
        XCTAssertEqual(c.count, 3)
    }

    func testCircle() {
        let points = (0..<80).map { i -> CGPoint in
            let angle = CGFloat(i) / 80 * 2 * .pi, r = 60 + 3 * sin(CGFloat(i))
            return CGPoint(x: 100 + r * cos(angle), y: 100 + r * sin(angle))
        }
        guard case .ellipse(let center, let rx, let ry)? = ShapeRecognizer.recognize(points) else {
            return XCTFail("not an ellipse")
        }
        XCTAssertEqual(rx, ry)
        XCTAssertEqual(center.x, 100, accuracy: 4)
    }

    func testHandwritingIsLeftAlone() {
        let wave = (0..<90).map { CGPoint(x: CGFloat($0) * 2, y: 30 * sin(CGFloat($0) / 6)) }
        XCTAssertNil(ShapeRecognizer.recognize(wave))
        XCTAssertNil(ShapeRecognizer.recognize([.zero, CGPoint(x: 2, y: 2), CGPoint(x: 4, y: 1)]))
        let spiral = (0..<200).map { i -> CGPoint in
            let a = CGFloat(i) / 12
            return CGPoint(x: a * 6 * cos(a), y: a * 6 * sin(a))
        }
        XCTAssertNil(ShapeRecognizer.recognize(spiral))
    }
}

final class TimelineTests: XCTestCase {
    func testMarks() {
        let start = Date(), a = UUID(), b = UUID()
        let box = CGRect(x: 0, y: 0, width: 20, height: 20)
        let timeline = AudioTimeline(
            recording: Recording(asset: "x.m4a", startedAt: start, duration: 60),
            strokes: [(b, start.addingTimeInterval(30), 1, box), (a, start.addingTimeInterval(5), 1, box),
                      (a, start.addingTimeInterval(-5), 1, box), (a, start.addingTimeInterval(61), 1, box)])
        XCTAssertEqual(timeline.marks.map(\.start), timeline.marks.map(\.start).sorted())
        XCTAssertEqual(timeline.marks.count, 2)
        XCTAssertNil(timeline.page(at: 1))
        XCTAssertEqual(timeline.page(at: 20), a)
        XCTAssertEqual(timeline.page(at: 31), b)
        XCTAssertEqual(timeline.active(at: 6).count, 1)
        XCTAssertTrue(timeline.active(at: 20).isEmpty)
        XCTAssertEqual(timeline.time(at: CGPoint(x: 25, y: 5), on: b) ?? -1, 30, accuracy: 0.001)
        XCTAssertNil(timeline.time(at: CGPoint(x: 90, y: 5), on: b))
    }
}

final class StoreTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: temp) }

    private func makeStore(_ name: String = "a") throws -> NotebookStore {
        try NotebookStore(root: temp.appendingPathComponent(name))
    }

    private func write(_ data: Data, _ page: UUID, _ notebook: UUID, _ store: NotebookStore) {
        store.saveDrawing(page, in: notebook, encode: { data }, completion: { XCTAssertNil($0) })
    }

    func testBackupRoundTrip() throws {
        let store = try makeStore()
        var book = Notebook(title: "Fluid mechanics ∂")
        try store.save(book)
        let ink = Data((0..<5000).map { UInt8($0 % 251) })
        write(ink, book.pages[0].id, book.id, store)
        let asset = try store.addAsset(Data("photo".utf8), fileExtension: "jpg", to: book.id)
        book.pages[0].items = [PageItem(frame: CGRect(x: 1, y: 2, width: 3, height: 4), content: .image(asset: asset))]
        try store.save(book)

        let backup = temp.appendingPathComponent("b.openquill")
        try store.exportBackup(of: [book.id], to: backup)

        let other = try makeStore("b")
        XCTAssertEqual(try other.restoreBackup(from: backup), [book])
        XCTAssertEqual(try other.loadAll().notebooks, [book])
        XCTAssertEqual(try other.drawing(book.pages[0].id, in: book.id), ink)
        XCTAssertEqual(try Data(contentsOf: other.assetURL(asset, in: book.id)), Data("photo".utf8))

        // Restoring over an existing notebook keeps both.
        let copy = try XCTUnwrap(store.restoreBackup(from: backup).first)
        XCTAssertNotEqual(copy.id, book.id)
        XCTAssertEqual(try store.loadAll().notebooks.count, 2)
        XCTAssertEqual(try store.drawing(book.pages[0].id, in: copy.id), ink)
    }

    func testDamagedBackupChangesNothing() throws {
        let store = try makeStore()
        let book = Notebook(title: "A")
        try store.save(book)
        write(Data(repeating: 7, count: 400), book.pages[0].id, book.id, store)
        let backup = temp.appendingPathComponent("b.openquill")
        try store.exportBackup(of: [book.id], to: backup)

        let intact = try Data(contentsOf: backup)
        var flipped = intact
        flipped[try XCTUnwrap(flipped.range(of: Data(repeating: 7, count: 400))).lowerBound] = 8
        let other = try makeStore("b")
        for bad in [flipped, intact.prefix(intact.count / 2), Data("hello".utf8), Data(count: 100)] {
            try Data(bad).write(to: backup)
            XCTAssertThrowsError(try other.restoreBackup(from: backup))
            XCTAssertTrue(try other.loadAll().notebooks.isEmpty)
        }
    }

    func testUnsafePaths() {
        for path in ["../x", "a/../../x", "/etc/x", "a//b", "a\\b", ""] {
            XCTAssertFalse(ZipArchive.isSafe(path), path)
        }
        XCTAssertTrue(ZipArchive.isSafe("id/pages/x.drawing"))
    }

    func testChecksum() {
        XCTAssertEqual(ZipArchive.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testUnreadableNotebookIsReportedAndKept() throws {
        let store = try makeStore()
        let id = UUID()
        try FileManager.default.createDirectory(at: store.folder(id), withIntermediateDirectories: true)
        let file = store.folder(id).appendingPathComponent("notebook.json")
        try Data("{".utf8).write(to: file)
        XCTAssertEqual(try store.loadAll().unreadable, [id.uuidString])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testUnusedAssetsAreRemoved() throws {
        let store = try makeStore()
        var book = Notebook(title: "A")
        try store.save(book)
        let used = try store.addAsset(Data([1]), fileExtension: "m4a", to: book.id)
        let unused = try store.addAsset(Data([2]), fileExtension: "jpg", to: book.id)
        book.recordings = [Recording(asset: used, startedAt: Date(), duration: 1)]
        store.removeUnusedAssets(of: book)
        store.waitForWrites()
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL(used, in: book.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.assetURL(unused, in: book.id).path))
    }
}
