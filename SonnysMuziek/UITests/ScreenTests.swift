import XCTest

final class ScreenTests: XCTestCase {
    var app: XCUIApplication!

    private func launch(_ extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-demo", "-AppleLanguages", "(nl)", "-AppleLocale", "nl_NL"] + extra
        app.launch()
        let done = app.buttons["Klaar"]
        XCTAssertTrue(done.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Import klaar"].exists)
        shot("01 import")
        done.tap()
    }
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private var current: String { app.staticTexts["huidigNummer"].label }
    private func expect(_ title: String, line: UInt = #line) {
        let p = NSPredicate(format: "label == %@", title)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: app.staticTexts["huidigNummer"])], timeout: 8), .completed, line: line)
    }

    func testSetlistPlayAndSearch() {
        launch()
        sleep(1); shot("02 alle nummers")
        app.staticTexts["Zaterdag Feestzaal"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Spelen"].waitForExistence(timeout: 5))
        shot("03 setlist")
        app.buttons["Spelen"].tap()
        expect("Havenlicht"); sleep(1); shot("04 spelen")
        app.buttons["Volgend nummer"].tap(); expect("Café de Hoek")
        app.scrollViews["songtekst"].swipeLeft(); expect("Brug naar Huis")
        app.buttons["Omlaag"].tap(); sleep(1); shot("05 gescrold")
        app.scrollViews["songtekst"].swipeRight(); expect("Café de Hoek")
        app.buttons["Nummer zoeken"].tap()
        let field = app.textFields["Zoek in alle nummers"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.typeText("regen"); sleep(1); shot("06 zoeken tijdens spelen")
        app.staticTexts["Gitaar in de Regen"].firstMatch.tap(); expect("Gitaar in de Regen"); sleep(1); shot("07 tussendoor")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Terug naar Café'")).firstMatch.tap(); expect("Café de Hoek")
        app.buttons["Sluiten"].tap()
        let s = app.searchFields.firstMatch; XCTAssertTrue(s.waitForExistence(timeout: 5))
        s.tap(); s.typeText("blad 2"); sleep(1); shot("08 zoeken in tekst")
        XCTAssertTrue(app.staticTexts["Brug naar Huis"].exists)
    }

    func testTVFollowsAndDrawing() {
        XCUIDevice.shared.orientation = .portrait
        launch(["-demoTV"])
        app.staticTexts["Zaterdag Feestzaal"].firstMatch.tap()
        app.buttons["Spelen"].tap(); expect("Havenlicht"); sleep(1); shot("10 tv begin")
        app.buttons["Omlaag"].tap(); sleep(1); shot("11 tv omlaag")
        for _ in 0..<4 { app.buttons["Omlaag"].tap(); usleep(500_000) }
        sleep(1); shot("12 tv einde")
        app.buttons["Omhoog"].tap(); app.buttons["Omhoog"].tap(); app.buttons["Omhoog"].tap(); app.buttons["Omhoog"].tap(); sleep(1)
        app.buttons["Tekenen"].tap(); sleep(1)
        let t = app.scrollViews["songtekst"].firstMatch
        t.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.15)).press(forDuration: 0.05, thenDragTo: t.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.2)))
        sleep(1); shot("13 tekenen")
        app.buttons["Klaar met tekenen"].tap(); sleep(1); shot("14 tekening klaar")
        app.buttons["Volgend nummer"].tap(); expect("Café de Hoek")
        app.buttons["Vorig nummer"].tap(); expect("Havenlicht"); sleep(1); shot("15 tekening bewaard")
        app.buttons["Sluiten"].tap()
        app.buttons["Instellingen"].firstMatch.tap(); sleep(1); shot("16 instellingen")
        let sw = app.switches["Tekenen op de tekst"].firstMatch
        sw.switches.firstMatch.exists ? sw.switches.firstMatch.tap() : sw.tap()
        app.buttons["Klaar"].tap()
        app.buttons["Spelen"].tap(); expect("Havenlicht"); sleep(1); shot("17 tekenen uit")
        XCTAssertFalse(app.buttons["Tekenen"].exists)
    }
}
