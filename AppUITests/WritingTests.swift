import XCTest

/// Walks through the app as a person would, keeping a screenshot of each stage.
final class WritingTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-allowsFingerDrawing", "YES"]
        app.launch()
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }

    private func press(_ name: String, line: UInt = #line) {
        XCTAssertTrue(button(name).waitForExistence(timeout: 10), "no button \(name)", line: line)
        button(name).tap()
    }

    private func draw(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: x1, dy: y1)).press(
            forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: x2, dy: y2)))
    }

    func testCreateWriteAndReopen() {
        press("Add")
        press("New Notebook")
        let title = app.textFields["Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Physics")
        press("Create")

        XCTAssertTrue(app.staticTexts["1 / 1"].waitForExistence(timeout: 15))
        sleep(1)
        XCTAssertEqual(app.navigationBars["Physics"].frame.width, app.windows.firstMatch.frame.width,
                       "the editor does not fill the screen")
        draw(0.3, 0.3, 0.6, 0.35)
        draw(0.6, 0.35, 0.4, 0.5)
        sleep(1)
        snapshot("1-ink")

        press("More")
        press("Text Box")
        sleep(1)
        // Fails if text on the page is invisible to VoiceOver.
        let text = app.textViews.firstMatch
        // A failure here still fails the test, but the later screens get checked too.
        continueAfterFailure = true
        if text.waitForExistence(timeout: 10) {
            text.typeText("Typed text")
            XCTAssertEqual(text.value as? String, "Typed text")
        } else {
            XCTFail("the text box is not accessible")
            for key in ["H", "i"] { app.keys[key].firstMatch.tap() }
        }
        continueAfterFailure = false
        snapshot("2-text")

        press("Next Page")
        XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 10))
        press("Pages")
        sleep(2)
        snapshot("3-pages")
        press("Done")
        press("Previous Page")
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 10))
        press("Notebooks")

        let cover = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Physics'")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("4-library")
        cover.tap()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 10))
        sleep(1)
        snapshot("5-reopened")
    }
}
