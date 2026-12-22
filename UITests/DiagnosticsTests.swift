import XCTest

final class DiagnosticsTests: XCTestCase {
    func testSaveRequiresPermissionAndValidURL() throws {
        let app = XCUIApplication()
        app.launch()
        let save = app.buttons["saveMedia"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        XCTAssertFalse(save.isEnabled)
        let field = app.textFields["mediaURL"]
        field.tap()
        field.typeText("http://example.org/video.mp4")
        field.typeText("\n")
        XCTAssertFalse(save.isEnabled)
        let permission = app.switches.firstMatch
        permission.tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["saveStatus"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["saveStatus"].label.contains("HTTPS"))
    }

    func testHTTPSDownloadStoresPlayableMP4() throws {
        let app = XCUIApplication()
        app.launch()
        let field = app.textFields["mediaURL"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("https://raw.githubusercontent.com/kimura-jane/jomon-box/main/Tests/fixtures/sample.mp4")
        field.typeText("\n")
        app.switches.firstMatch.tap()
        let save = app.buttons["saveMedia"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let status = app.staticTexts["saveStatus"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存完了"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 90), .completed, status.exists ? status.label : "No status")
        let stored = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "sample-", ".mp4")).firstMatch
        if !stored.exists { app.swipeUp() }
        XCTAssertTrue(stored.waitForExistence(timeout: 10))
        stored.tap()
    }

    func testEmbeddedRuntime() throws {
        let app = XCUIApplication()
        app.launch()
        let run = app.buttons["runDiagnostics"]
        XCTAssertTrue(run.waitForExistence(timeout: 15))
        run.tap()
        let output = app.staticTexts["diagnosticOutput"]
        XCTAssertTrue(output.waitForExistence(timeout: 60))
        let raw = output.label
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertNil(json["bridge_error"], raw)
        XCTAssertEqual(json["platform"] as? String, "ios", raw)
        XCTAssertTrue((json["python"] as? String ?? "").hasPrefix("3.14."), raw)
        XCTAssertEqual(json["yt_dlp"] as? String, "2026.11.23", raw)
        XCTAssertEqual(json["initialized"] as? Bool, true, raw)
        XCTAssertEqual(json["ssl"] as? Bool, true, raw)
        XCTAssertEqual(json["ssl_context"] as? Bool, true, raw)
        XCTAssertGreaterThan(json["ssl_ca_count"] as? Int ?? 0, 0, raw)
        XCTAssertEqual(json["javascriptcore"] as? Bool, true, raw)
        XCTAssertEqual(json["yt_dlp_javascript_connected"] as? Bool, false, raw)
        // The test deliberately performs no network traffic and makes no
        // claims about HTTPS trust, YouTube extraction, or physical devices.
    }
}
