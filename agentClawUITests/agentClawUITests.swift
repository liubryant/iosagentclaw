//
//  agentClawUITests.swift
//  agentClawUITests
//
//  Created by MAC on 2026/5/16.
//

import XCTest

class agentClawUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testLocalizedNavigationAndRTL() throws {
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (language, region) in [("en", "en_US"), ("de", "de_DE"), ("ar", "ar_SA")] {
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", region,
                                   "-onboarding_completed", "YES"]
            app.launch()
            if springboard.alerts.firstMatch.waitForExistence(timeout: 3) {
                springboard.alerts.firstMatch.buttons.firstMatch.tap()
            }
            let creation = app.buttons["main.tab.0"]
            let profile = app.buttons["main.tab.3"]
            XCTAssertTrue(creation.waitForExistence(timeout: 30), language)
            XCTAssertTrue(profile.exists, language)
            let expectedTitle = ["en": "Create", "de": "Bilder", "ar": "إنشاء"][language]!
            XCTAssertEqual(creation.label, expectedTitle)
            if language == "ar" {
                XCTAssertGreaterThan(creation.frame.midX, profile.frame.midX)
            } else {
                XCTAssertLessThan(creation.frame.midX, profile.frame.midX)
            }
            let home = XCTAttachment(screenshot: app.screenshot())
            home.name = "\(language)-creation"
            home.lifetime = .keepAlways
            add(home)
            profile.tap()
            let account = XCTAttachment(screenshot: app.screenshot())
            account.name = "\(language)-profile"
            account.lifetime = .keepAlways
            add(account)
            app.terminate()
        }
    }

    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use recording to get started writing UI tests.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }
}
