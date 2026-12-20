import XCTest

final class OpenEZSheetUITests: XCTestCase {
    /// A tiny generated DOCX (title, two H1 topics, two H2 sections, paragraphs).
    /// It is stored as base64 so no source document is committed to the repository.
    private static let syntheticFixtureBase64 = "UEsDBBQAAAAIACePlF2KUntm+QAAADICAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbK2Ru07DMBSGd57C8lolDgwIoaYduIzAUB7gyD5JLHyTj1uat+ekgQyowMJo/5fvl73eHr0TB8xkY2jlZd1IgUFHY0PfytfdY3UjBRUIBlwM2MoRSW43F+vdmJAEhwO1cigl3SpFekAPVMeEgZUuZg+Fj7lXCfQb9KiumuZa6RgKhlKVqUNy2T12sHdFPBz5fl6S0ZEUd7NzgrUSUnJWQ2FdHYL5hqk+ETUnTx4abKIVG6Q6j5iknwlfwWd+nGwNihfI5Qk829R7zEaZqPeeo/XvPWeWxq6zGpf81JZy1EjEr+5dvSgebFj9OYTK6JD+f8bcu/DV6cs3H1BLAwQUAAAACAAnj5RdP63++q8AAAAsAQAACwAAAF9yZWxzLy5yZWxzjc87DsIwDADQnVNE3mlaBoRQQxeE1BWVA0SJm1Y0H8Xh09uTgQEqBkb/nu26edqJ3THS6J2AqiiBoVNej84IuHSn9Q4YJem0nLxDATMSNIdVfcZJpjxDwxiIZcSRgCGlsOec1IBWUuEDulzpfbQy5TAaHqS6SoN8U5ZbHj8NWKCs1QJiqytg3RzwH9z3/ajw6NXNoks/diw6siyjwSTg4aPm+p0uMgs8n8O/njy8AFBLAwQUAAAACAAnj5RdJ3xD+oQBAABwAwAAEQAAAHdvcmQvZG9jdW1lbnQueG1szVNLSgNBEN17iqL3ppMsREImbkR0J6gHGGdaE5jpHqZbY3ZJxIV/EFfuxAvEaDDGmFyh+gqexOp8CIq6EAQ3xavuV+91PWaKSwdxBPsi1RUlPZbLZBkIGaiwInc9trW5Mr/IQBtfhn6kpPBYTWi2VJorVguhCvZiIQ2QgtSFqsfKxiQFznVQFrGvMyoRku52VBr7htp0l1dVGiapCoTWZBBHPJ/NLvDYr0g20txWYW0EkhKV1BVT2lqDTaENLE8Mi9ydupqOajKbSNZHM8mGqUUCqoV9P/LYqvDdOjnGx/QxZyKOVzjAoa3jwDYglwG8wx628AlbtokdfMHuL+3yX9vdkJWT7mEXn4Fcm9jGjm3+4DId/fQyewb2yKnhK3ZtEwg8UtuhPWile3tCpB5RW4BtwCFd9+0l9d3M3wWYpwBvbcOeUnC9fxTd7E0teKtfgz2n4QGlYhuUUhsfaQdKEftAxEN77FJ08oQvXIcPjv0h1W9S1CIw6yknzCefswPTf6X0DlBLAwQUAAAACAAnj5Rdyy8Hsc8AAACTAQAADwAAAHdvcmQvc3R5bGVzLnhtbJWOsWrEMAyG9z6F0X7nJEMp4ZzbjhY6dGgfQCRqErBlY/mS5u1r0xydjtJJFt+v//Pp/OWsWijK7NlAfaxAEfd+mHk08PF+OTyBkoQ8oPVMBjYSOHcPp7WVtFkSle9Z2tXAlFJotZZ+Iody9IE4s08fHaa8xlGvPg4h+p5Ecr2zuqmqR+1wZvhtVGubtpBNASOOEcMEakcvg4FnwvK3Grp8wOhKfkGb9T9A1aALCm+xDH9NdmZ6XewtVxWu94Dem/+rb+7qmz/09R397SndN1BLAQIUAxQAAAAIACePlF2KUntm+QAAADICAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQDFAAAAAgAJ4+UXT+t/vqvAAAALAEAAAsAAAAAAAAAAAAAAIABKgEAAF9yZWxzLy5yZWxzUEsBAhQDFAAAAAgAJ4+UXSd8Q/qEAQAAcAMAABEAAAAAAAAAAAAAAIABAgIAAHdvcmQvZG9jdW1lbnQueG1sUEsBAhQDFAAAAAgAJ4+UXcsvB7HPAAAAkwEAAA8AAAAAAAAAAAAAAIABtQMAAHdvcmQvc3R5bGVzLnhtbFBLBQYAAAAABAAEAPYAAACxBAAAAAA="

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testImportSyntheticDocxPreviewAndConfirm() throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.syntheticFixtureBase64))
        let app = launch(reset: true, importData: data)
        let confirm = app.buttons["import.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 30), "Import preview should appear")
        XCTAssertTrue(app.staticTexts["import.previewTitle"].exists)
        XCTAssertEqual(app.staticTexts["import.previewTitle"].label, "UI Test Document")
        XCTAssertTrue(app.staticTexts["import.previewStats"].exists)

        confirm.tap()
        let done = app.buttons["import.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Import success screen should appear")
        done.tap()
        XCTAssertTrue(app.buttons["library.subject"].waitForExistence(timeout: 10), "Imported subject should be listed")
    }

    func testDuplicateImportOffersReplaceCopyAndCancel() throws {
        let data = try XCTUnwrap(Data(base64Encoded: Self.syntheticFixtureBase64))
        let first = launch(reset: true, importData: data)
        XCTAssertTrue(first.buttons["import.confirm"].waitForExistence(timeout: 30))
        first.buttons["import.confirm"].tap()
        XCTAssertTrue(first.buttons["import.done"].waitForExistence(timeout: 10))
        first.buttons["import.done"].tap()
        XCTAssertTrue(first.buttons["library.subject"].waitForExistence(timeout: 10))
        first.terminate()

        let second = launch(reset: false, importData: data)
        XCTAssertTrue(second.buttons["import.replace"].waitForExistence(timeout: 30), "Conflict must offer Replace")
        XCTAssertTrue(second.buttons["import.copy"].exists, "Conflict must offer Create copy")
        XCTAssertTrue(second.buttons["import.cancel"].exists, "Conflict must offer Cancel")
        second.buttons["import.copy"].tap()
        XCTAssertTrue(second.buttons["import.done"].waitForExistence(timeout: 10))
        second.buttons["import.done"].tap()
        XCTAssertEqual(second.buttons.matching(identifier: "library.subject").count, 2, "Copy must create a second subject")
    }

    func testTargetDocxImportPreviewWhenFixtureIsAvailable() throws {
        let path = ProcessInfo.processInfo.environment["EZSHEET_GOLDEN_DOCX"] ?? ""
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("Set EZSHEET_GOLDEN_DOCX to run the target DOCX UI test")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let app = launch(reset: true, importData: data)
        let confirm = app.buttons["import.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 40), "Target DOCX preview should appear")
        XCTAssertEqual(app.staticTexts["import.previewTitle"].label, "Ответы к экзамену")
        let stats = app.staticTexts["import.previewStats"].label
        XCTAssertTrue(stats.contains("18"), "Expected 18 topics in preview summary: \(stats)")
        XCTAssertTrue(stats.contains("42"), "Expected 42 tables in preview summary: \(stats)")
        XCTAssertTrue(stats.contains("73"), "Expected 73 code blocks in preview summary: \(stats)")
        XCTAssertTrue(stats.contains("749"), "Expected 749 list items in preview summary: \(stats)")
        confirm.tap()
        XCTAssertTrue(app.buttons["import.done"].waitForExistence(timeout: 15))
        app.buttons["import.done"].tap()
        XCTAssertTrue(app.buttons["library.subject"].waitForExistence(timeout: 10))
    }

    func testReadingFontAndOpacityChangesPersistAcrossLaunches() throws {
        let app = launch(reset: true, importData: nil)
        let settingsButton = app.buttons["library.settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        settingsButton.tap()

        let fontSlider = app.sliders["settings.fontSize"]
        let opacitySlider = app.sliders["settings.opacity"]
        XCTAssertTrue(fontSlider.waitForExistence(timeout: 10))
        XCTAssertTrue(opacitySlider.exists)
        let initialFont = app.staticTexts["settings.fontSizeValue"].label
        let initialOpacity = app.staticTexts["settings.opacityValue"].label

        fontSlider.adjust(toNormalizedSliderPosition: 0.8)
        let changedFont = waitForLabel(app.staticTexts["settings.fontSizeValue"], differentFrom: initialFont)
        XCTAssertNotEqual(changedFont, initialFont, "Font size label should update immediately")

        opacitySlider.adjust(toNormalizedSliderPosition: 0.35)
        let changedOpacity = waitForLabel(app.staticTexts["settings.opacityValue"], differentFrom: initialOpacity)
        XCTAssertNotEqual(changedOpacity, initialOpacity, "Opacity label should update immediately")

        let done = app.buttons["settings.done"]
        XCTAssertTrue(done.exists)
        done.tap()
        app.terminate()

        let relaunched = launch(reset: false, importData: nil)
        XCTAssertTrue(relaunched.buttons["library.settings"].waitForExistence(timeout: 10))
        relaunched.buttons["library.settings"].tap()
        XCTAssertTrue(relaunched.sliders["settings.fontSize"].waitForExistence(timeout: 10))
        XCTAssertEqual(relaunched.staticTexts["settings.fontSizeValue"].label, changedFont, "Font size must persist")
        XCTAssertEqual(relaunched.staticTexts["settings.opacityValue"].label, changedOpacity, "Opacity must persist")
    }

    // MARK: - Helpers

    private func launch(reset: Bool, importData: Data?) -> XCUIApplication {
        let app = XCUIApplication()
        if reset {
            app.launchEnvironment["EZSHEET_UI_TEST_RESET"] = "1"
        }
        if let importData {
            app.launchEnvironment["EZSHEET_UI_TEST_IMPORT_BASE64"] = importData.base64EncodedString()
        }
        app.launch()
        return app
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
