import XCTest

final class OpenEZSheetWatchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testOfflineReadingShowsTopicTableAndCodeWithoutPhone() throws {
        let app = launch(reset: true, seed: true)
        openSeededTopic(in: app)

        let tableToggle = app.buttons["watch.table.toggle"]
        XCTAssertTrue(tableToggle.waitForExistence(timeout: 10), "Table card/matrix toggle should be visible")
        XCTAssertTrue(app.staticTexts["Поле"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["0x7FFE"].exists)
        tableToggle.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "watch.table.matrix").firstMatch.waitForExistence(timeout: 5))
        tableToggle.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "watch.table.cards").firstMatch.waitForExistence(timeout: 5))

        let codePredicate = NSPredicate(format: "label CONTAINS %@", "int main()")
        let codeText = app.staticTexts.containing(codePredicate).firstMatch
        for _ in 0..<4 where !codeText.exists {
            app.swipeUp()
        }
        XCTAssertTrue(codeText.waitForExistence(timeout: 10), "Code block should be readable offline")
    }

    func testOfflineReadingAll18SyncedQuestionsWithoutPhone() throws {
        let app = launch(reset: true, seed: true)
        openSeededTopic(in: app)

        for ordinal in 1...18 {
            let prefix = String(format: "Вопрос %02d.", ordinal)
            let readerTitle = app.descendants(matching: .any)
                .matching(identifier: "watch.reader.title")
                .matching(NSPredicate(format: "label BEGINSWITH %@", prefix))
                .firstMatch
            XCTAssertTrue(
                readerTitle.waitForExistence(timeout: 10),
                "Question \(ordinal) should be readable offline on Watch"
            )

            let marker: String
            switch ordinal {
            case 1:
                marker = "Указатель хранит адрес объекта"
            case 2:
                marker = "Ссылка — это псевдоним существующего объекта."
            default:
                marker = "Материал по вопросу \(ordinal) доступен офлайн."
            }
            let markerText = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch
            if !markerText.waitForExistence(timeout: 2) {
                app.swipeUp()
            }
            XCTAssertTrue(
                markerText.waitForExistence(timeout: 5),
                "Answer for question \(ordinal) should be readable offline"
            )

            guard ordinal < 18 else { continue }
            let next = app.descendants(matching: .any).matching(identifier: "watch.reader.next").firstMatch
            for _ in 0..<8 where !next.exists || !next.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(next.exists && next.isHittable, "Next question link should be reachable for \(ordinal)")
            next.tap()
        }

        let previous = app.descendants(matching: .any).matching(identifier: "watch.reader.previous").firstMatch
        for _ in 0..<8 where !previous.exists || !previous.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(previous.exists && previous.isHittable, "Last question should have a previous link")
    }

    func testWatchFontAndOpacitySettingsPersistAcrossRelaunch() throws {
        let app = launch(reset: true, seed: true)
        XCTAssertTrue(app.staticTexts["UI предмет"].waitForExistence(timeout: 15))
        openSettings(in: app)

        let fontValue = app.descendants(matching: .any).matching(identifier: "watch.settings.fontValue").firstMatch
        let opacityValue = app.descendants(matching: .any).matching(identifier: "watch.settings.opacityValue").firstMatch
        XCTAssertTrue(fontValue.waitForExistence(timeout: 10))
        XCTAssertTrue(opacityValue.exists)
        let initialFont = fontValue.label
        let initialOpacity = opacityValue.label

        let fontPlus = app.buttons["watch.settings.fontPlus"]
        XCTAssertTrue(fontPlus.exists)
        fontPlus.tap()
        fontPlus.tap()
        let changedFont = waitForLabel(fontValue, differentFrom: initialFont)
        XCTAssertNotEqual(changedFont, initialFont)

        let opacityMinus = app.buttons["watch.settings.opacityMinus"]
        for _ in 0..<11 {
            opacityMinus.tap()
        }
        let changedOpacity = waitForLabel(opacityValue, differentFrom: initialOpacity)
        XCTAssertNotEqual(changedOpacity, initialOpacity)
        let warning = app.descendants(matching: .any).matching(identifier: "watch.settings.lowContrast").firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5), "Low contrast warning should appear below 50%")
        app.terminate()

        let relaunched = launch(reset: false, seed: true)
        XCTAssertTrue(relaunched.staticTexts["UI предмет"].waitForExistence(timeout: 15))
        openSettings(in: relaunched)
        let persistedFont = relaunched.descendants(matching: .any).matching(identifier: "watch.settings.fontValue").firstMatch
        let persistedOpacity = relaunched.descendants(matching: .any).matching(identifier: "watch.settings.opacityValue").firstMatch
        XCTAssertTrue(persistedFont.waitForExistence(timeout: 10))
        XCTAssertEqual(persistedFont.label, changedFont, "Watch font size must persist locally")
        XCTAssertEqual(persistedOpacity.label, changedOpacity, "Watch opacity must persist locally")
    }

    // MARK: - Helpers

    private func launch(reset: Bool, seed: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        if reset {
            app.launchEnvironment["EZSHEET_WATCH_UI_TEST_RESET"] = "1"
        }
        if seed {
            app.launchEnvironment["EZSHEET_WATCH_UI_TEST_SEED"] = "1"
        }
        app.launch()
        return app
    }

    private func openSeededTopic(in app: XCUIApplication) {
        let subject = app.staticTexts["UI предмет"]
        XCTAssertTrue(subject.waitForExistence(timeout: 15), "Seeded subject should be available offline")
        subject.tap()
        let topic = app.buttons["watch.topic.watch-ui-t1"]
        XCTAssertTrue(topic.waitForExistence(timeout: 10), "Seeded question row should be available offline")
        topic.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "watch.reader.title").firstMatch.waitForExistence(timeout: 10))
    }

    private func openSettings(in app: XCUIApplication) {
        // watchOS exposes a toolbar NavigationLink as nested accessibility
        // elements that all inherit the identifier, so take the first match.
        let settings = app.buttons.matching(identifier: "watch.settings").firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Settings button should be visible")
        settings.tap()
        let fontValue = app.descendants(matching: .any).matching(identifier: "watch.settings.fontValue").firstMatch
        XCTAssertTrue(fontValue.waitForExistence(timeout: 10), "Reading settings screen should open")
    }

    private func waitForLabel(_ element: XCUIElement, differentFrom old: String, timeout: TimeInterval = 5) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label != old {
                return element.label
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists ? element.label : ""
    }
}
