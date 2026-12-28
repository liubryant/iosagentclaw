//
//  agentClawTests.swift
//  agentClawTests
//
//  Created by MAC on 2026/5/16.
//

import XCTest
@testable import agentClaw

class agentClawTests: XCTestCase {
    func testCalendarAgent() throws {
        guard case .write(let wake, nil) = CalendarAction.route("明天上午7点起床", last: nil) else {
            return XCTFail("起床指令必须直接写入日历")
        }
        XCTAssertEqual(wake.title, "起床")
        XCTAssertEqual(Calendar.current.component(.hour, from: wake.start), 7)
        XCTAssertEqual(wake.alarm, wake.start)
        XCTAssertEqual(wake.end.timeIntervalSince(wake.start), 3600)
        guard case .write(let water, nil) = CalendarAction.route("明天下午1点喝水，提前半小时提醒我", last: nil) else {
            return XCTFail("提前提醒指令应继续生效")
        }
        XCTAssertEqual(water.leadMinutes, 30)
        XCTAssertNil(CalendarAction.route("明天上午7点起床好吗？", last: nil))
        guard case .interpret = CalendarAction.route("明天上午8点去机场接朋友", last: nil) else { return XCTFail() }
        let imitation = "已添加到系统日历 · 起床\n时间：12月14日 07:00 至 08:00\n提醒：无"
        for fake in [imitation, "已添加", "已为你创建日程", "提醒已设置"] {
            XCTAssertTrue(CalendarAction.checkedModelText(fake).hasPrefix("添加失败"))
        }
        for text in ["明天三点提醒我开会", "帮我定个明天早上八点的提醒", "十分钟后提醒我喝水",
                     "每周一上午九点提醒我开例会", "下周五提醒我交房租", "帮我把这件事记到日历里", "刚才的会议改到下午五点"] {
            guard case .interpret = CalendarAction.route(text, last: nil) else { return XCTFail(text) }
        }
        XCTAssertNil(CalendarAction.route("写一篇关于会议的文章", last: nil))
        let now = Date(timeIntervalSince1970: 1800000000)
        let raw = #"{"action":"create","title":"喝水","afterMinutes":10}"#
        let reply = CalendarAction.interpret(raw, previous: nil, now: now)
        let restored = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(reply))
        guard case .write(let command, nil) = CalendarAction.route("确认", last: restored) else { return XCTFail() }
        XCTAssertEqual(command.alarm, now.addingTimeInterval(600))
        guard case .reply = CalendarAction.route("取消", last: restored) else { return XCTFail() }
        let weekly = #"{"action":"create","title":"例会","start":"2030-01-07 09:00","recurrence":"weekly"}"#
        guard case .draft(let event, nil) = CalendarAction.interpret(weekly, previous: nil, now: now).calendarState else { return XCTFail() }
        XCTAssertEqual(event.recurrence, "weekly")
        let move = #"{"action":"move","afterMinutes":20}"#
        let saved = CalendarCommand.Saved(command: command, identifier: "test")
        guard case .draft(let moved, let original) = CalendarAction.interpret(move, previous: saved, now: now).calendarState else { return XCTFail() }
        XCTAssertEqual(original, saved)
        XCTAssertEqual(moved.title, "喝水")
        for invalid in [move, "OK", #"{"action":"create","title":"开会","start":"2025-02-30 13:20"}"#] {
            XCTAssertNil(CalendarAction.interpret(invalid, previous: nil, now: now).calendarState)
        }
    }

    func testCalendarChatCommand() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 18)))
        func parse(_ input: String) -> CalendarCommand.Intent? {
            CalendarCommand.parse(input, now: now, calendar: calendar)
        }
        guard case .create(let event) = parse("明天下午3点开会，提前半小时提醒我") else {
            return XCTFail("Expected calendar event")
        }
        XCTAssertEqual(event.title, "开会")
        XCTAssertEqual(event.start, calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 15)))
        XCTAssertEqual(event.alarm, event.start.addingTimeInterval(-1800))
        XCTAssertEqual(event.end, event.start.addingTimeInterval(3600))
        XCTAssertEqual(parse("请帮我明天15:00开会，提前30分钟提醒我。"), .create(event))
        XCTAssertEqual(parse("明天下午三点开会提前三十分钟提醒我"), .create(event))
        XCTAssertNil(parse("明天下午3点开会，帮我写一份发言稿"))
        XCTAssertNil(parse("明天下午3点开会，提前半小时提醒我可以吗？"))
        for text in ["今天下午3点开会，提前半小时提醒我", "明天25:00开会，提前10分钟提醒我",
                     "明天下午3点取消会议，提前半小时提醒我", "明天开会，提前半小时提醒我"] {
            guard case .clarify = parse(text) else { return XCTFail(text) }
        }
    }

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
