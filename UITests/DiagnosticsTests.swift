import XCTest

final class DiagnosticsTests: XCTestCase {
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
        XCTAssertEqual(json["javascriptcore"] as? Bool, true, raw)
        XCTAssertEqual(json["yt_dlp_javascript_connected"] as? Bool, false, raw)
        // The test deliberately performs no network traffic and makes no
        // claims about HTTPS trust, YouTube extraction, or physical devices.
    }
}
