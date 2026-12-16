import XCTest

final class RouteUITests: XCTestCase {
    func testExcludePositionUndoAndExport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["Library options"].waitForExistence(timeout: 12))
        app.buttons["Library options"].tap()
        app.buttons["Synthetic examples"].tap()
        let example = app.buttons.containing(.staticText, identifier: "Full recording").firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 8))
        example.tap()
        let history = app.buttons["Version history and actions"]
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        history.tap()
        app.buttons["Original recording"].tap()
        let repair = app.buttons["route.fix"]
        XCTAssertTrue(repair.waitForExistence(timeout: 8))
        if !repair.isHittable { app.swipeUp(velocity: .slow) }
        repair.tap()
        let remove = app.buttons["route.remove"]
        let save = app.buttons["route.save"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        remove.tap()
        XCTAssertTrue(save.isEnabled)
        app.buttons["route.undo"].tap()
        XCTAssertFalse(save.isEnabled)
        remove.tap()
        save.tap()
        XCTAssertTrue(app.buttons["Export"].waitForExistence(timeout: 8))
        app.buttons["Export"].tap()
        XCTAssertTrue(app.staticTexts["FIT validation passed"].waitForExistence(timeout: 8))
    }
}
