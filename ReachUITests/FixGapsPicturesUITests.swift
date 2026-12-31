import XCTest

/// Pictures of the two steps that could not be photographed without taps.
///
/// Four of the six steps were captured by launching with arguments and
/// taking a screenshot from outside, because each of those is a state the
/// app can be put into on launch. The last two are not: confirming a route
/// and then taking it back are things somebody does, so getting a picture
/// of what they leave behind means doing them. That is what a UI test is
/// for, and it is also a test — if YES does not produce a row under ADDED
/// BY YOU, this fails whether anybody looks at the picture or not.
///
/// Everything here runs over generated walks in test mode. No real trip is
/// ever on screen, which is why the pictures can go in a public repo.
final class FixGapsPicturesUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchWithGeneratedGaps() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-onboardingComplete", "YES",
            "-buildPreset", "realStreets",
            "-buildWithGaps", "YES",
            "-openSection", "fixGaps",
        ]
        app.launch()
        return app
    }

    /// Saves a picture both ways: as an attachment, which is how it is
    /// looked at, and under a name that says which step it is.
    private func picture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Waits for the generated history to be built and the first walk to
    /// appear. Building a year of walks on the real street network takes a
    /// few seconds, and none of this exists until it is done.
    private func firstWalk(in app: XCUIApplication) throws -> XCUIElement {
        let waiting = app.staticTexts["Looking at the gaps"]
        _ = waiting.waitForExistence(timeout: 20)
        let plates = app.scrollViews.buttons
        let appeared = NSPredicate(format: "count > 0")
        expectation(for: appeared, evaluatedWith: plates)
        waitForExpectations(timeout: 120)
        return plates.firstMatch
    }

    /// YES, and what it leaves behind: the route counted, listed under
    /// ADDED BY YOU, with Undo beside it.
    func testConfirmingARouteAndTakingItBack() throws {
        let app = launchWithGeneratedGaps()
        let walk = try firstWalk(in: app)
        XCTAssertTrue(walk.waitForExistence(timeout: 120),
                      "a generated walk with gaps has to be waiting")
        walk.tap()

        let yes = app.buttons["YES, I WALKED THIS"]
        guard yes.waitForExistence(timeout: 30) else {
            // Nothing was offered for this gap, which is a legitimate
            // answer and not a picture of confirming one.
            throw XCTSkip("no route was offered for the first generated gap")
        }
        picture("5-the-question-answered", app)
        yes.tap()

        // Back to the list, where the answer is now listed as yours.
        let back = app.buttons["BACK TO THE LIST"]
        if back.waitForExistence(timeout: 10) { back.tap() }
        else { app.navigationBars.buttons.element(boundBy: 0).tap() }

        let added = app.staticTexts["ADDED BY YOU"]
        XCTAssertTrue(added.waitForExistence(timeout: 20),
                      "a confirmed route has to appear as yours")
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.exists, "and it has to be takeable back")
        picture("6-added-by-you", app)

        // And taking it back puts the question back.
        undo.tap()
        XCTAssertTrue(app.staticTexts["ADDED BY YOU"].waitForNonExistence(timeout: 20),
                      "undo takes the answer back")
    }
}

private extension XCUIElement {
    /// There is a `waitForExistence`; there is no counterpart for something
    /// going away, and that is what undo has to be checked by.
    func waitForNonExistence(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !exists { return true }
            _ = XCTWaiter.wait(for: [XCTestExpectation(description: "tick")], timeout: 0.5)
        }
        return !exists
    }
}
