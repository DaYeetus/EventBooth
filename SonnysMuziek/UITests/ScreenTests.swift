import XCTest

final class ScreenTests: XCTestCase {
    var app: XCUIApplication!

    private func launch(_ extra: [String] = [], hideAfter: String = "600") {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-demo", "-AppleLanguages", "(nl)", "-AppleLocale", "nl_NL", "-hideAfter", hideAfter] + extra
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
    private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }
    private func expect(_ title: String, line: UInt = #line) {
        let p = NSPredicate(format: "label == %@", title)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: app.staticTexts["huidigNummer"])], timeout: 8), .completed, line: line)
    }

    func testSetlistPlayAndSearch() {
        launch()
        sleep(1); shot("02 alle nummers")
        let bar = app.otherElements["letterbalk"].firstMatch
        XCTAssertTrue(bar.exists, "letterbalk zichtbaar")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).tap()   // ongeveer de H
        XCTAssertTrue(row("Havenlicht").exists)
        row("Avondrood").swipeLeft()
        app.buttons["Verwijder"].firstMatch.tap()
        let confirm = app.buttons["Verwijder nummer"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 4)); shot("02b verwijderen"); confirm.tap()
        XCTAssertTrue(row("Avondrood").waitForNonExistence(timeout: 4), "nummer verwijderd")
        app.staticTexts["Zaterdag Feestzaal"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Spelen"].waitForExistence(timeout: 5))
        shot("03 setlist")
        app.buttons["Spelen"].tap()
        expect("Havenlicht"); sleep(1); shot("04 spelen")
        app.buttons["Volgend nummer"].tap(); expect("Café de Hoek")
        app.scrollViews["songtekst"].swipeLeft(); expect("Brug naar Huis")
        app.scrollViews["songtekst"].swipeUp(); sleep(1); shot("05 gescrold")
        app.scrollViews["songtekst"].swipeRight(); expect("Café de Hoek")
        app.buttons["Nummer zoeken"].tap()
        let field = app.textFields["Zoek in alle nummers"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.typeText("regen"); sleep(1); shot("06 zoeken tijdens spelen")
        row("Gitaar in de Regen").tap(); expect("Gitaar in de Regen"); sleep(1); shot("07 tussendoor")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Terug naar Café'")).firstMatch.tap(); expect("Café de Hoek")
        // Bladervenster linksonder
        app.buttons["Nummers"].tap()
        XCTAssertTrue(app.buttons["Alle nummers"].waitForExistence(timeout: 5)); sleep(1); shot("06b bladeren setlist nummers")
        XCTAssertTrue(row("Brug naar Huis").exists, "nummers van de huidige setlist")
        app.buttons["Setlists"].firstMatch.tap(); sleep(1); shot("06b2 setlists")
        app.buttons["Setlists"].firstMatch.tap()
        app.buttons["Alle nummers"].tap(); sleep(1); shot("06c bladeren alle nummers")
        row("Feest in de Straat").tap(); expect("Feest in de Straat")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Terug naar Café'")).firstMatch.tap(); expect("Café de Hoek")
        app.buttons["Sluiten"].tap()
        let s = app.searchFields.firstMatch; XCTAssertTrue(s.waitForExistence(timeout: 5))
        s.tap(); s.typeText("blad 2"); sleep(1); shot("08 zoeken in tekst")
        XCTAssertTrue(row("Brug naar Huis").exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Brug naar Huis'")).count, 1, "resultaat maar één keer in beeld")
    }

    func testFullScreenAndTapZones() {
        XCUIDevice.shared.orientation = .portrait
        launch(hideAfter: "5")
        app.staticTexts["Zaterdag Feestzaal"].firstMatch.tap()
        app.buttons["Spelen"].tap()
        let close = app.buttons["Sluiten"], t = app.scrollViews["songtekst"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(close.waitForNonExistence(timeout: 15), "balken verdwijnen vanzelf"); sleep(1); shot("30 beeldvullend")
        t.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(close.waitForExistence(timeout: 4), "tik in het midden toont de balken")
        t.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3), "tik in het midden verbergt ze")
        t.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap(); usleep(700_000); shot("31 tik rechts")
        app.scrollViews["songtekst"].firstMatch.swipeLeft(); sleep(1)
        app.scrollViews["songtekst"].firstMatch.swipeUp(); sleep(1); shot("32 gescrold beeldvullend")
        app.scrollViews["songtekst"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expect("Brug naar Huis")
        app.scrollViews["songtekst"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        expect("Café de Hoek")
    }

    func testTVFollowsAndDrawing() {
        XCUIDevice.shared.orientation = .portrait
        launch(["-demoTV"])
        app.staticTexts["Zaterdag Feestzaal"].firstMatch.tap()
        app.buttons["Spelen"].tap(); expect("Havenlicht"); sleep(1); shot("10 tv begin")
        app.scrollViews["songtekst"].swipeUp(); sleep(1); shot("11 tv omlaag")
        for _ in 0..<4 { app.scrollViews["songtekst"].swipeUp(); usleep(500_000) }
        sleep(1); shot("12 tv einde")
        for _ in 0..<6 { app.scrollViews["songtekst"].swipeDown(); usleep(400_000) }; sleep(1)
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

    func testPhone() {
        launch()
        sleep(1); shot("20 iphone overzicht")
        let s = app.searchFields.firstMatch
        XCTAssertTrue(s.waitForExistence(timeout: 5)); s.tap(); s.typeText("hoek"); sleep(1); shot("21 iphone zoeken")
        row("Café de Hoek").tap(); expect("Café de Hoek"); app.buttons["Sluiten"].tap()
        s.buttons.firstMatch.tap()
        for name in ["Annuleer", "Cancel", "Sluit", "Close", "close"] where app.buttons[name].exists { app.buttons[name].tap(); break }
        app.staticTexts["Zaterdag Feestzaal"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Spelen"].waitForExistence(timeout: 5)); shot("22 iphone setlist")
        app.buttons["Spelen"].tap(); expect("Havenlicht"); sleep(1); shot("23 iphone spelen")
        app.buttons["Volgend nummer"].tap(); expect("Café de Hoek")
        app.scrollViews["songtekst"].swipeUp(); sleep(1); shot("24 iphone gescrold")
        app.buttons["Meer"].tap(); app.buttons["Tekenen"].tap(); sleep(1); shot("25 iphone tekenen")
        app.buttons["Klaar met tekenen"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft; sleep(2); shot("26 iphone liggend")
        XCUIDevice.shared.orientation = .portrait
    }
}
