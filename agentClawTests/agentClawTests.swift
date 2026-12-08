//
//  agentClawTests.swift
//  agentClawTests
//
//  Created by MAC on 2026/5/16.
//

import XCTest
@testable import agentClaw

class agentClawTests: XCTestCase {

    func testConversationReviewLimitsAndPersistence() throws {
        let suite = "review-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var requests = 0
        var available = true
        let request: () -> Bool = {
            guard available else { return false }
            requests += 1
            return true
        }
        let manager = ConversationReviewManager(defaults: defaults, requestReview: request)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        manager.recordSuccessfulConversation(now: today, calendar: calendar)
        XCTAssertEqual(requests, 0)
        available = false
        manager.recordSuccessfulConversation(now: today, calendar: calendar)
        XCTAssertEqual(requests, 0)
        available = true
        manager.recordSuccessfulConversation(now: today, calendar: calendar)
        XCTAssertEqual(requests, 1)
        manager.recordSuccessfulConversation(now: today.addingTimeInterval(60), calendar: calendar)
        XCTAssertEqual(requests, 1)
        let reopened = ConversationReviewManager(defaults: defaults, requestReview: request)
        reopened.recordSuccessfulConversation(now: today.addingTimeInterval(120), calendar: calendar)
        XCTAssertEqual(requests, 1)
        reopened.recordSuccessfulConversation(now: today.addingTimeInterval(86400), calendar: calendar)
        XCTAssertEqual(requests, 2)
        reopened.recordSuccessfulConversation(now: today.addingTimeInterval(86400 * 30), calendar: calendar)
        XCTAssertEqual(requests, 2)
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testLocalizationResourcesAndInterpolation() throws {
        for language in ["zh-Hans", "en", "ja", "de", "fr", "es", "zh-Hant-HK", "ko", "ar"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            let settings = L10n.text("设置", bundle: bundle)
            XCTAssertFalse(settings.isEmpty)
            if ["en", "de", "fr", "es", "ko", "ar"].contains(language) {
                XCTAssertNotEqual(settings, "设置", language)
            }
            // Inserted user values must remain literal, including percent signs and placeholder-like text.
            let filename = "100%{1}.pdf"
            XCTAssertTrue(L10n.text("文件不存在：\(filename)", bundle: bundle).contains(filename))
        }
    }

    func testLocalizationDoesNotChangeProductIdentity() {
        let product = VipProduct(from: ["id": "month", "name": "月会员", "description": "月会员", "price": "25"])
        XCTAssertEqual(product.appleProductId, "cn.agent.vip.month")
        XCTAssertEqual(product.name, "月会员")
        XCTAssertEqual(product.price, "25")
    }

    func testStoredPresetGreetingUsesCurrentLanguageWithoutChangingHistory() throws {
        let source = "你好，我是你的智能体助手。你可以直接说话，也可以输入文字。"
        let saved = AvatarConversationTurn(id: "saved-greeting", role: .assistant, content: source, createdAt: Date(timeIntervalSince1970: 100))
        for language in ["zh-Hans", "en", "ja", "de", "fr", "es", "zh-Hant-HK", "ko", "ar"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            let displayed = AvatarGreetingPresentation.displayTurn(saved, isFirst: true, bundle: bundle)
            XCTAssertEqual(displayed.content, bundle.localizedString(forKey: source, value: nil, table: "Localizable"))
            XCTAssertEqual(displayed.id, saved.id)
            XCTAssertEqual(displayed.createdAt, saved.createdAt)
            XCTAssertEqual(saved.content, source)
            XCTAssertEqual(AvatarGreetingPresentation.displayTurn(saved, isFirst: false, bundle: bundle), saved)
            let user = AvatarConversationTurn(role: .user, content: source)
            XCTAssertEqual(AvatarGreetingPresentation.displayTurn(user, isFirst: true, bundle: bundle), user)
            // A previously localized preset can be displayed in Chinese again.
            let chinesePath = try XCTUnwrap(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
            let chinese = try XCTUnwrap(Bundle(path: chinesePath))
            XCTAssertEqual(AvatarGreetingPresentation.displayTurn(displayed, isFirst: true, bundle: chinese).content, source)
        }
        let actualReply = AvatarConversationTurn(role: .assistant, content: "This is an actual answer.")
        XCTAssertEqual(AvatarGreetingPresentation.displayTurn(actualReply, isFirst: true), actualReply)
    }

    func testExample() throws {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

}
