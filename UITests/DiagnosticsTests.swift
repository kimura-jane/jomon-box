import XCTest

final class DiagnosticsTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private enum Screen: String {
        case files = "ファイル", browser = "ブラウザ", settings = "設定"

        func marker(in app: XCUIApplication) -> XCUIElement {
            switch self {
            case .files: return app.buttons["fileSort"]
            case .browser: return app.textFields["browserAddress"]
            case .settings: return app.buttons["wifiOnlyDownloads"]
            }
        }

        func tab(in app: XCUIApplication) -> XCUIElement {
            // The simulator may expose a different container or control type.
            let label = NSPredicate(format: "label == %@", rawValue)
            let scoped = app.tabBars.descendants(matching: .any).matching(label).firstMatch
            if scoped.exists { return scoped }
            let controls = NSPredicate(format: "label == %@ AND (elementType == %ld OR elementType == %ld)",
                                       rawValue, Int(XCUIElement.ElementType.button.rawValue),
                                       Int(XCUIElement.ElementType.popUpButton.rawValue))
            return app.descendants(matching: .any).matching(controls).firstMatch
        }
    }

    private func selectScreen(_ screen: Screen, in app: XCUIApplication,
                              file: StaticString = #filePath, line: UInt = #line) {
        let target = screen.marker(in: app)
        // After relaunch the app restores its last tab. A second tap is unnecessary.
        if target.exists && target.isHittable { return }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if target.exists && target.isHittable { return true }
            let tab = screen.tab(in: app)
            return tab.exists && tab.isHittable
        }, object: app)
        guard XCTWaiter.wait(for: [ready], timeout: 20) == .completed else {
            XCTFail("Tab unavailable: \(screen.rawValue)\n\(app.debugDescription)", file: file, line: line)
            return
        }
        if !target.exists || !target.isHittable { screen.tab(in: app).tap() }
        XCTAssertTrue(target.waitForExistence(timeout: 15), app.debugDescription, file: file, line: line)
    }

    private func confirmPermission(_ app: XCUIApplication) {
        let permission = app.buttons["permissionConfirm"]
        XCTAssertTrue(permission.waitForExistence(timeout: 10))
        XCTAssertEqual(permission.value as? String, "確認済み")
        XCTAssertTrue(app.buttons["saveMedia"].isEnabled)
        permission.tap()
        XCTAssertFalse(app.buttons["saveMedia"].isEnabled)
        XCTAssertEqual(permission.value as? String, "未確認")
        permission.tap()
        let confirmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "確認済み"), object: permission)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmed], timeout: 10), .completed)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["saveMedia"])
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
    }
    private func enterAddress(_ app: XCUIApplication, _ url: String) {
        selectScreen(.browser, in: app)
        let address = app.textFields["browserAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["URLから保存"].exists)
        replaceAddress(app, address: address, with: url)
    }
    private func replaceAddress(_ app: XCUIApplication, address: XCUIElement, with url: String) {
        let clear = app.buttons["clearBrowserAddress"]
        if clear.exists {
            XCTAssertTrue(clear.isHittable, app.debugDescription)
            clear.tap()
            XCTAssertTrue(["", "URL・検索"].contains(address.value as? String ?? ""), app.debugDescription)
        }
        address.tap()
        address.typeText(url + "\n")
    }

    private func openSample(_ app: XCUIApplication) {
        enterAddress(app, "https://cdn.jsdelivr.net/gh/kimura-jane/jomon-box@8f24ca125e782bee83079834ca44577d90a91766/Tests/fixtures/sample.mp4")
        XCTAssertTrue(app.buttons["saveMedia"].waitForExistence(timeout: 10))
    }
    private func acceptExistingSampleIfNeeded(_ app: XCUIApplication) {
        let alert = app.alerts["もう一度ダウンロードしますか？"]
        if alert.waitForExistence(timeout: 2) {
            alert.buttons["別ファイルとして保存"].tap()
        }
    }

    func testSavingDuplicateCanCancelOrKeepBoth() throws {
        let app = XCUIApplication()
        app.launch()
        selectScreen(.settings, in: app)
        let wifi = app.buttons["wifiOnlyDownloads"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        let wasOn = wifi.value as? String == "オン"
        if wasOn { wifi.tap() }
        let name = "Copy-" + String(UUID().uuidString.prefix(8))
        for attempt in 0...1 {
            if attempt == 1 {
                selectScreen(.browser, in: app)
                app.buttons["保存履歴"].tap()
                app.navigationBars["保存履歴"].buttons["消去"].tap()
                app.alerts.firstMatch.buttons["消去"].tap()
                XCTAssertTrue(app.staticTexts["保存履歴はありません"].waitForExistence(timeout: 10))
                app.navigationBars["保存履歴"].buttons["閉じる"].tap()
            }
            openSample(app)
            let field = app.textFields["ファイル名（自動）"]
            field.tap()
            field.typeText(name + "\n")
            let save = app.buttons["saveMedia"]
            save.tap()
            if attempt == 0 {
                acceptExistingSampleIfNeeded(app)
            } else {
                let alert = app.alerts["もう一度ダウンロードしますか？"]
                XCTAssertTrue(alert.waitForExistence(timeout: 10))
                XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "同じ動画が保存されています")).firstMatch.exists)
                alert.buttons["キャンセル"].tap()
                XCTAssertTrue(save.waitForExistence(timeout: 10))
                XCTAssertEqual(field.value as? String, name)
                save.tap()
                XCTAssertTrue(alert.waitForExistence(timeout: 10))
                alert.buttons["別ファイルとして保存"].tap()
            }
            let status = app.staticTexts["saveStatus"]
            let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存完了"), object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 90), .completed)
            selectScreen(.files, in: app)
            XCTAssertTrue(app.buttons["mediaFile-" + name + ".mp4"].waitForExistence(timeout: 10))
            if attempt == 1 {
                XCTAssertTrue(app.buttons["mediaFile-1-" + name + ".mp4"].waitForExistence(timeout: 10))
            }
        }
        if wasOn {
            selectScreen(.settings, in: app)
            wifi.tap()
        }
    }

    func testSaveRequiresPermissionAndValidURL() throws {
        let app = XCUIApplication()
        app.launch()
        enterAddress(app, "http://example.org/video.mp4")
        XCTAssertTrue(app.staticTexts["browserError"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["browserError"].label.contains("HTTPS"))
        XCTAssertFalse(app.buttons["saveMedia"].exists)
        app.terminate()
        app.launch()
        openSample(app)
        confirmPermission(app)
    }

    func testHTTPSDownloadStoresPlayableMP4() throws {
        let app = XCUIApplication()
        app.launch()
        openSample(app)
        confirmPermission(app)
        let save = app.buttons["saveMedia"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        acceptExistingSampleIfNeeded(app)
        let status = app.staticTexts["saveStatus"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存完了"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 90), .completed, status.exists ? status.label : "No status")
        selectScreen(.files, in: app)
        let stored = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "mediaFile-sample-", ".mp4")).firstMatch
        if !stored.exists { app.swipeUp() }
        XCTAssertTrue(stored.waitForExistence(timeout: 10))
        stored.tap()
        let options = app.buttons["playerSettings"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        let tools = app.buttons["landscapeTools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10))
        XCTAssertFalse(options.exists)
        tools.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        options.tap()
        XCTAssertTrue(app.staticTexts["再生速度"].waitForExistence(timeout: 10))
        app.buttons["1.5×"].firstMatch.tap()
        let rate = app.staticTexts["currentVideoRate"]
        XCTAssertTrue(rate.waitForExistence(timeout: 5))
        XCTAssertEqual(rate.label, "1.50倍")
        app.buttons["完了"].tap()
        app.buttons["閉じる"].firstMatch.tap()
        let actions = app.buttons[stored.identifier.replacingOccurrences(of: "mediaFile-", with: "mediaActions-")]
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        actions.tap()
        let reset = app.buttons["未再生に戻す"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        let unplayed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "未再生"), object: stored)
        XCTAssertEqual(XCTWaiter.wait(for: [unplayed], timeout: 5), .completed)
        actions.tap()
        let export = app.buttons["音声に変換（M4A）"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["ファイルに保存"].firstMatch.exists)
        XCTAssertTrue(app.buttons["削除"].firstMatch.exists)
        export.tap()
        let music = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "mediaFile-sample-", ".m4a")).firstMatch
        XCTAssertTrue(music.waitForExistence(timeout: 20))
        XCTAssertTrue(stored.exists)

        let select = app.buttons["selectFiles"]
        let pickVideo = app.buttons[stored.identifier.replacingOccurrences(of: "mediaFile-", with: "pick-")]
        let pickAudio = app.buttons[music.identifier.replacingOccurrences(of: "mediaFile-", with: "pick-")]
        select.tap()
        XCTAssertTrue(pickVideo.waitForExistence(timeout: 5))
        pickVideo.tap()
        pickAudio.tap()
        app.buttons["移動"].tap()
        app.buttons["新規フォルダ"].firstMatch.tap()
        let dialog = app.alerts.firstMatch
        dialog.textFields.firstMatch.typeText("Batch")
        dialog.buttons["作成して移動"].tap()
        let folder = app.buttons["folder-Batch"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        XCTAssertTrue(stored.waitForExistence(timeout: 5))
        XCTAssertTrue(music.exists)
        select.tap()
        app.buttons["すべて選択"].tap()
        app.buttons["音声に変換"].tap()
        dialog.buttons["変換"].tap()
        XCTAssertTrue(select.waitForExistence(timeout: 20))
        XCTAssertTrue(stored.exists)
        select.tap()
        app.buttons["すべて選択"].tap()
        app.buttons["削除"].tap()
        XCTAssertTrue(dialog.staticTexts["3件のファイルを削除しますか？"].exists)
        dialog.buttons["キャンセル"].tap()
        XCTAssertTrue(pickVideo.exists)
        app.buttons["削除"].tap()
        dialog.buttons["削除"].tap()
        XCTAssertTrue(app.staticTexts["ファイルがありません"].waitForExistence(timeout: 10))
    }

    func testBrowserPrefillsCurrentPageAndFolder() throws {
        let app = XCUIApplication()
        app.launch()
        selectScreen(.browser, in: app)
        let address = app.textFields["browserAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        replaceAddress(app, address: address, with: "https://raw.githubusercontent.com/kimura-jane/jomon-box/main/README.md")
        let menu = app.buttons["downloadPage"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        // The toolbar must remain accessible while navigation completes.
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["再読み込み"])
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 30), .completed)
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: menu
        )
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, app.debugDescription)
        // Tap the normal center of the button, including its label's empty space.
        menu.tap()
        XCTAssertTrue(app.buttons["saveMedia"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["saveMedia"].isEnabled)
        XCTAssertEqual(app.staticTexts["sourceHost"].label, "raw.githubusercontent.com")
        XCTAssertFalse(app.textFields["mediaURL"].exists)
        app.buttons["新規フォルダ"].tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText("Test-" + String(UUID().uuidString.prefix(8)))
        app.alerts.buttons["作成"].tap()
        XCTAssertTrue(app.buttons["saveMedia"].exists)
        app.buttons["キャンセル"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "https://raw.githubusercontent.com/kimura-jane/jomon-box/main/README.md"), object: address)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 15), .completed)
        // The address is restored before WebKit finishes navigation. Wait for the
        // toolbar to settle so the tab button cannot shift during the tap.
        let resumed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"),
                                                object: app.buttons["再読み込み"])
        XCTAssertEqual(XCTWaiter.wait(for: [resumed], timeout: 30), .completed, app.debugDescription)
        let tabs = app.buttons["browserTabs"]
        let tabsReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: tabs)
        XCTAssertEqual(XCTWaiter.wait(for: [tabsReady], timeout: 15), .completed, app.debugDescription)
        tabs.tap()
        let close = app.buttons["このタブを閉じる"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        close.tap()
        XCTAssertTrue(app.buttons["YouTube"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["YouTube"].waitForExistence(timeout: 10))
        XCTAssertTrue(["", "URL・検索"].contains(address.value as? String ?? ""), app.debugDescription)
        selectScreen(.files, in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "folder-Test-")).firstMatch.waitForExistence(timeout: 10))
    }

    func testCustomFilenameAndFolder() throws {
        let app = XCUIApplication()
        app.launch()
        openSample(app)
        let filename = app.textFields["ファイル名（自動）"]
        filename.tap()
        filename.typeText("custom.mp4\n")
        let folderName = "Folder-" + String(UUID().uuidString.prefix(8))
        app.buttons["新規フォルダ"].tap()
        let folder = app.alerts.textFields.firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.typeText(folderName)
        app.alerts.buttons["作成"].tap()
        confirmPermission(app)
        app.buttons["saveMedia"].tap()
        acceptExistingSampleIfNeeded(app)
        let status = app.staticTexts["saveStatus"]
        let complete = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存完了"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [complete], timeout: 90), .completed)
        selectScreen(.files, in: app)
        let savedFolder = app.buttons["folder-" + folderName]
        XCTAssertTrue(savedFolder.waitForExistence(timeout: 10))
        savedFolder.tap()
        let stored = app.buttons["mediaFile-custom.mp4"]
        XCTAssertTrue(stored.waitForExistence(timeout: 10))
        let actions = app.buttons["mediaActions-custom.mp4"]
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        actions.tap()
        app.buttons["削除"].firstMatch.tap()
        let alert = app.alerts["ファイルを削除しますか？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["キャンセル"].tap()
        XCTAssertTrue(stored.exists)
        actions.tap()
        app.buttons["削除"].firstMatch.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["削除"].tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: stored)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 10), .completed)
    }

    func testFolderDeletionAndEmptying() throws {
        let app = XCUIApplication()
        app.launch()
        selectScreen(.settings, in: app)
        let wifi = app.buttons["wifiOnlyDownloads"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        let wasOn = wifi.value as? String == "オン"
        if wasOn { wifi.tap() }
        let suffix = String(UUID().uuidString.prefix(8))
        for keep in [true, false] {
            let name = (keep ? "A-Empty-" : "A-Remove-") + suffix
            openSample(app)
            app.buttons["新規フォルダ"].tap()
            let input = app.alerts.textFields.firstMatch
            XCTAssertTrue(input.waitForExistence(timeout: 10))
            input.typeText(name)
            app.alerts.buttons["作成"].tap()
            app.buttons["saveMedia"].tap()
            acceptExistingSampleIfNeeded(app)
            let status = app.staticTexts["saveStatus"]
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存完了"), object: status)
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 90), .completed)
            selectScreen(.files, in: app)
            let row = app.buttons["folder-" + name]
            let actions = app.buttons["folderActions-" + name]
            let option = keep ? "中身だけ削除" : "フォルダごと削除"
            let alert = app.alerts[option + "しますか？"]
            for cancel in [true, false] {
                XCTAssertTrue(actions.waitForExistence(timeout: 10))
                actions.tap()
                let item = app.buttons[option].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 10))
                item.tap()
                XCTAssertTrue(alert.waitForExistence(timeout: 10))
                let message = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, "1件")
                XCTAssertTrue(alert.staticTexts.matching(message).firstMatch.exists)
                alert.buttons[cancel ? "キャンセル" : "削除"].tap()
                if cancel { XCTAssertTrue(row.exists) }
            }
            if keep {
                XCTAssertTrue(row.exists)
                row.tap()
                XCTAssertTrue(app.staticTexts["ファイルがありません"].waitForExistence(timeout: 10))
                app.navigationBars.buttons["ファイル"].firstMatch.tap()
                XCTAssertTrue(actions.waitForExistence(timeout: 10))
                actions.tap()
                app.buttons["フォルダごと削除"].firstMatch.tap()
                let empty = app.alerts["フォルダごと削除しますか？"]
                XCTAssertTrue(empty.waitForExistence(timeout: 10))
                empty.buttons["削除"].tap()
            }
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        }
        app.terminate()
        app.launch()
        selectScreen(.files, in: app)
        for prefix in ["A-Empty-", "A-Remove-"] {
            XCTAssertFalse(app.buttons["folder-" + prefix + suffix].exists)
        }
        if wasOn {
            selectScreen(.settings, in: app)
            wifi.tap()
        }
    }

    func testLibraryPreferences() throws {
        let app = XCUIApplication()
        app.launch()
        selectScreen(.files, in: app)
        let sort = app.buttons["fileSort"]
        XCTAssertTrue(sort.waitForExistence(timeout: 10))
        sort.tap()
        for option in ["名前（昇順）", "名前（降順）", "保存日時（新しい順）", "保存日時（古い順）", "容量（大きい順）", "容量（小さい順）"] {
            XCTAssertTrue(app.buttons[option].exists)
        }
        app.buttons["容量（大きい順）"].tap()
        let chosen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "容量（大きい順）"), object: sort)
        XCTAssertEqual(XCTWaiter.wait(for: [chosen], timeout: 10), .completed)
        selectScreen(.settings, in: app)
        let wifi = app.buttons["wifiOnlyDownloads"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        if wifi.value as? String == "オン" { wifi.tap() }
        wifi.tap()
        XCTAssertEqual(wifi.value as? String, "オン")
        app.terminate()
        app.launch()
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        XCTAssertEqual(wifi.value as? String, "オン")
        wifi.tap()
        XCTAssertEqual(wifi.value as? String, "オフ")
        selectScreen(.files, in: app)
        XCTAssertTrue(sort.waitForExistence(timeout: 10))
        XCTAssertEqual(sort.value as? String, "容量（大きい順）")
        sort.tap()
        app.buttons["名前（昇順）"].tap()
    }

    func testFailedDownloadReopensOriginalSource() throws {
        let app = XCUIApplication()
        app.launch()
        selectScreen(.settings, in: app)
        let wifi = app.buttons["wifiOnlyDownloads"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        let wasOn = wifi.value as? String == "オン"
        if wasOn { wifi.tap() }
        let host = "retry-" + UUID().uuidString.lowercased() + ".invalid"
        enterAddress(app, "https://" + host + "/" + host + ".mp4")
        XCTAssertTrue(app.buttons["saveMedia"].waitForExistence(timeout: 10))
        app.buttons["saveMedia"].tap()
        XCTAssertTrue(app.staticTexts["saveStatus"].waitForExistence(timeout: 10))
        app.buttons["保存履歴"].tap()
        XCTAssertTrue(app.staticTexts[host].waitForExistence(timeout: 60))
        XCTAssertTrue(app.staticTexts["失敗"].firstMatch.exists)
        app.buttons["openSaveReport"].tap()
        let report = app.staticTexts["saveReport"]
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        XCTAssertFalse(report.label.contains(host))
        XCTAssertFalse(report.label.contains("https://"))
        XCTAssertTrue(report.label.contains("最終失敗"))
        let copy = app.buttons["copySaveReport"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        copy.tap()
        XCTAssertEqual(copy.label, "コピーしました")
        app.navigationBars["保存の診断"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["retryDownload"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["retryDownload"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["sourceHost"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["sourceHost"].label, host)
        confirmPermission(app)
        app.buttons["キャンセル"].tap()
        if wasOn {
            selectScreen(.settings, in: app)
            wifi.tap()
        }
    }

    func testRetryHistoryAfterRelaunch() throws {
        let app = XCUIApplication()
        app.launchEnvironment["JOMONBOX_TEST_WIFI_UNAVAILABLE"] = "1"
        app.launch()
        selectScreen(.settings, in: app)
        let wifi = app.buttons["wifiOnlyDownloads"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        let wasOff = wifi.value as? String == "オフ"
        if wasOff { wifi.tap() }
        openSample(app)
        let name = "Retry-" + String(UUID().uuidString.prefix(8))
        let field = app.textFields["ファイル名（自動）"]
        field.tap()
        field.typeText(name + "\n")
        for attempt in 0...1 {
            if attempt == 1 {
                app.terminate()
                app.launch()
                selectScreen(.browser, in: app)
                app.buttons["保存履歴"].tap()
                let retry = app.buttons["retryDownload"].firstMatch
                XCTAssertTrue(retry.waitForExistence(timeout: 10))
                retry.tap()
                XCTAssertTrue(field.waitForExistence(timeout: 10))
                XCTAssertEqual(field.value as? String, name)
                confirmPermission(app)
            }
            app.buttons["saveMedia"].tap()
            acceptExistingSampleIfNeeded(app)
            let cancel = app.buttons["待機を取り消す"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 15))
            cancel.tap()
            let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "ダウンロードを取り消しました"), object: app.staticTexts["saveStatus"])
            XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 10), .completed)
        }
        if wasOff {
            selectScreen(.settings, in: app)
            wifi.tap()
        }
    }

    func testDeleteWhileAnotherDownloadWaitsForWiFi() throws {
        let app = XCUIApplication()
        app.launchEnvironment["JOMONBOX_TEST_WIFI_UNAVAILABLE"] = "1"
        app.launch()
        selectScreen(.settings, in: app)
        let wifi = app.buttons["wifiOnlyDownloads"]
        XCTAssertTrue(wifi.waitForExistence(timeout: 10))
        if wifi.value as? String == "オン" { wifi.tap() }
        openSample(app)
        let filename = app.textFields["ファイル名（自動）"]
        filename.tap()
        let name = "Busy-" + String(UUID().uuidString.prefix(8))
        filename.typeText(name + "\n")
        app.buttons["saveMedia"].tap()
        acceptExistingSampleIfNeeded(app)
        let status = app.staticTexts["saveStatus"]
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "保存完了"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 90), .completed)

        selectScreen(.settings, in: app)
        wifi.tap()
        XCTAssertEqual(wifi.value as? String, "オン")
        openSample(app)
        app.buttons["saveMedia"].tap()
        acceptExistingSampleIfNeeded(app)
        let waiting = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Wi-Fi接続待ち"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 15), .completed)
        selectScreen(.files, in: app)
        let stored = app.buttons["mediaFile-" + name + ".mp4"]
        let actions = app.buttons["mediaActions-" + name + ".mp4"]
        if !actions.isHittable { app.swipeUp() }
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        actions.tap()
        let delete = app.buttons["削除"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        XCTAssertTrue(delete.isEnabled)
        delete.tap()
        let alert = app.alerts["ファイルを削除しますか？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["削除"].tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: stored)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 10), .completed)
        selectScreen(.browser, in: app)
        XCTAssertEqual(status.label, "Wi-Fi接続待ち")
        app.buttons["待機を取り消す"].tap()
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "ダウンロードを取り消しました"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [cancelled], timeout: 10), .completed)
        selectScreen(.settings, in: app)
        wifi.tap()
        XCTAssertEqual(wifi.value as? String, "オフ")
    }

    func testBrowserCacheConfirmation() {
        let app = XCUIApplication()
        app.launch()
        selectScreen(.settings, in: app)
        let clear = app.buttons["clearBrowserCache"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        let prompt = app.alerts["キャッシュを削除しますか？"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.buttons["キャンセル"].tap()
        XCTAssertTrue(clear.isEnabled)
        clear.tap()
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        prompt.buttons["削除"].tap()
        let done = app.alerts["キャッシュを削除しました"]
        XCTAssertTrue(done.waitForExistence(timeout: 30))
        done.buttons["OK"].tap()
        XCTAssertTrue(clear.isEnabled)
    }

    func testEmbeddedRuntime() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        XCTAssertTrue(Screen.files.tab(in: app).waitForExistence(timeout: 15))
        XCTAssertTrue(Screen.browser.tab(in: app).exists)
        XCTAssertFalse(app.buttons["runDiagnostics"].exists)
        selectScreen(.settings, in: app)
        app.buttons["開発診断"].tap()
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
        XCTAssertEqual(json["yt_dlp"] as? String, "2026.12.12", raw)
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
