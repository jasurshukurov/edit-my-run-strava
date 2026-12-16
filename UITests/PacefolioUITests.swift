import XCTest

final class PacefolioUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testGuidedDistanceCorrection() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let guide = app.buttons["library.guide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 12))
        guide.tap()
        let lesson = app.buttons["guide.distance"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 8))
        capture(app, "QuickGuide")
        lesson.tap()
        let next = app.buttons["lesson.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        next.tap()
        let help = app.buttons["Help with Pace"]
        XCTAssertTrue(help.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Save as copy"].isEnabled)
        help.tap()
        let close = app.buttons["Got it"]
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        capture(app, "PaceTip")
        close.tap()
        app.buttons["editor.example"].tap()
        XCTAssertTrue(app.staticTexts["New pace · 9:32 /mi · Timer"].waitForExistence(timeout: 6))
        capture(app, "GuidedEditor")
        app.buttons["Save as copy"].tap()
        XCTAssertTrue(app.staticTexts["Copy saved"].waitForExistence(timeout: 8))
        next.tap()
        XCTAssertTrue(app.staticTexts["FIT validation passed"].waitForExistence(timeout: 8))
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testConnectionDestinationsWithoutCredentials() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let button = app.buttons["library.connections"]
        XCTAssertTrue(button.waitForExistence(timeout: 12))
        button.tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 6))
        let automation = app.buttons["automation.settings"]
        XCTAssertTrue(automation.waitForExistence(timeout: 8))
        automation.tap()
        XCTAssertTrue(app.navigationBars["Automatic export"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.switches["automation.folder"].exists)
        app.navigationBars["Automatic export"].buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["File upload available"].waitForExistence(timeout: 8))
        if !app.buttons["Import FIT or Garmin ZIP"].isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.buttons["Import FIT or Garmin ZIP"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(button.waitForExistence(timeout: 6))
    }

    func testFullRecordingEditAndFITExportPreview() {
        let app = openExample("Full recording")
        XCTAssertTrue(app.staticTexts["Bay Loop"].waitForExistence(timeout: 8))
        enterDistance(in: app)
        app.buttons["Distance samples and metadata"].tap()
        let scale = app.switches["Rescale recorded distances"]
        if scale.value as? String == "0" { scale.tap() }
        app.buttons["Save as copy"].tap()
        XCTAssertTrue(app.staticTexts["3.20 mi"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["9:32 /mi"].exists)
        app.buttons["Export"].tap()
        XCTAssertTrue(app.staticTexts["FIT validation passed"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Save file to Files"].exists)
        XCTAssertTrue(app.buttons["Open share sheet"].exists)
        app.buttons["export.strava.quick"].tap()
        XCTAssertTrue(app.navigationBars["Upload on Strava"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Prepare files and open Strava"].exists)
    }

    func testPartialRecordingWithUnknownDurationKeepsSource() {
        let app = openExample("Partial recording")
        XCTAssertTrue(app.staticTexts["Ridge Run"].waitForExistence(timeout: 8))
        enterDistance(in: app)
        app.buttons["Save as copy"].tap()
        XCTAssertTrue(app.staticTexts["Partial recording kept separately"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No GPS points available for this version."].exists)
        app.buttons["View source recording"].tap()
        XCTAssertTrue(app.staticTexts["Ridge Run"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["No GPS points available for this version."].exists)
    }

    func testTapToDrawWithoutCentering() {
        let app = openExample("Partial recording")
        let add = app.buttons["route.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        if !add.isHittable { app.swipeUp(velocity: .slow) }
        add.tap()
        app.buttons["compose.draw"].tap()
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 12))
        let undo = app.buttons["compose.undo"]
        let save = app.buttons["compose.save"]
        XCTAssertFalse(undo.isEnabled)
        let first = map.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.64))
        let second = map.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0.33))
        first.press(forDuration: 0.1, thenDragTo: second)
        map.pinch(withScale: 1.6, velocity: 1.0)
        XCTAssertFalse(undo.isEnabled, "Moving the map must not add a point")
        first.tap()
        XCTAssertTrue(undo.isEnabled)
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(app.buttons["Snap to roads"].isSelected)
        app.buttons["Straight lines"].tap()
        second.tap()
        XCTAssertTrue(save.isEnabled)
        undo.tap()
        XCTAssertFalse(save.isEnabled)
        app.buttons["compose.redo"].tap()
        XCTAssertTrue(save.isEnabled)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.68)).tap()
        capture(app, "TapToDraw")
        undo.tap()
        XCTAssertTrue(save.isEnabled)
        first.tap()
        XCTAssertFalse(app.buttons["compose.redo"].isEnabled)
    }

    func testAddRouteToManualCopyAndExportUntimedGPX() {
        let app = openExample("Partial recording")
        enterDistance(in: app)
        app.buttons["Save as copy"].tap()
        let add = app.buttons["route.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        if !add.isHittable { app.swipeUp(velocity: .slow) }
        add.tap()
        let extend = app.buttons["compose.extend"]
        XCTAssertTrue(extend.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["compose.draw"].exists)
        XCTAssertTrue(app.buttons["compose.import"].exists)
        XCTAssertTrue(app.buttons["compose.reuse"].exists)
        capture(app, "AddRoute")
        extend.tap()
        let save = app.buttons["compose.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let map = app.maps.firstMatch
        XCTAssertTrue(map.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["compose.center"].exists)
        XCTAssertTrue(app.textFields["compose.search"].exists)
        XCTAssertTrue(app.buttons["compose.locate"].exists)
        let roads = app.buttons["Snap to roads"]
        XCTAssertTrue(roads.waitForExistence(timeout: 8))
        XCTAssertTrue(roads.isSelected)
        XCTAssertTrue(app.staticTexts["Tap ahead to follow walking paths and roads."].waitForExistence(timeout: 8))
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.65)).tap()
        let straight = app.buttons["compose.useStraight"].firstMatch
        XCTAssertTrue(straight.waitForExistence(timeout: 8))
        straight.tap()
        XCTAssertTrue(app.buttons["Straight lines"].isSelected)
        XCTAssertTrue(save.isEnabled)
        app.buttons["compose.undo"].tap()
        XCTAssertFalse(save.isEnabled)
        app.buttons["compose.redo"].tap()
        XCTAssertTrue(save.isEnabled)
        capture(app, "CompleteRoute")
        save.tap()
        let replace = app.buttons["route.replace"]
        XCTAssertTrue(replace.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["3.20 mi"].exists)
        app.buttons["Export"].tap()
        XCTAssertTrue(app.staticTexts["An untimed route for viewing. Strava and Health activity transfers exclude this map."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["export.strava.quick"].exists)
        XCTAssertTrue(app.buttons["Save file to Files"].isEnabled)
    }

    func testRecoverExampleFromPhoneHistory() {
        let app = openExample("Partial recording")
        app.buttons["Edit workout"].tap()
        let recovery = app.buttons["editor.recover"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 12))
        if !recovery.isHittable { app.swipeUp(velocity: .slow) }
        recovery.tap()
        let read = app.buttons["recovery.read"]
        XCTAssertTrue(read.waitForExistence(timeout: 8))
        read.tap()
        let confirm = app.buttons["recovery.confirm"]
        for _ in 0..<3 where !confirm.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        let use = app.buttons["Use 3.16 mi"]
        XCTAssertTrue(use.waitForExistence(timeout: 8))
        use.tap()
        app.buttons["Save as copy"].tap()
        XCTAssertTrue(app.staticTexts["Partial recording kept separately"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["3.16 mi"].exists)
        XCTAssertTrue(app.staticTexts["No GPS points available for this version."].exists)
    }

    private func openExample(_ title: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        // The practice guide always selects the original, regardless of how many
        // historical examples have accumulated on a shared test simulator.
        let guide = app.buttons["library.guide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 15))
        guide.tap()
        let lesson = app.buttons[title == "Partial recording" ? "guide.recovery" : "guide.distance"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 10))
        lesson.tap()
        let close = app.buttons["End practice"]
        XCTAssertTrue(close.waitForExistence(timeout: 12))
        close.tap()
        return app
    }

    private func enterDistance(in app: XCUIApplication) {
        app.buttons["Edit workout"].tap()
        let field = app.textFields["editor.distance"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("3.2")
        let done = app.toolbars.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        else { app.swipeUp(velocity: .slow) }
    }
}
