import EventKit
import Foundation
import UserNotifications

enum CalendarAction {
    // Only EventKit may issue a success receipt. Model output is untrusted,
    // including replies that imitate an earlier saved message in this chat.
    static func checkedModelText(_ text: String) -> String {
        let receipt = #"已(?:经)?(?:为你|帮你|为您|帮您)?(?:成功)?(?:添加|创建|写入|保存|加入|设置|安排|同步|修改|改期|在系统日历)[^\n。]{0,24}(?:日历|日程|提醒)|已在系统日历改期|(?:日历|日程|提醒)已(?:添加|创建|设置|保存|安排|改期)|^(?:好的[，, ]*)?已添加[。！! ]*$"#
        guard text.contains("已"), text.range(of: receipt, options: .regularExpression) != nil else { return text }
        return "添加失败，未执行系统日历写入。请发送具体日期、时间和事项，例如“明天上午7点起床”。"
    }

    case write(CalendarCommand, CalendarCommand.Saved?)
    case reply(String)
    case interpret

    static func route(_ text: String, last: ChatMessage?) -> CalendarAction? {
        if case .draft(let command, let previous) = last?.calendarState {
            if ["确认", "确定", "确认添加", "确认改期", "好的", "可以"].contains(text) {
                return .write(command, previous)
            }
            if ["取消", "算了", "不用了", "不要"].contains(text) { return .reply("已取消，日历未变动。") }
        }
        if case .create(let command) = CalendarCommand.parse(text) {
            if case .saved(let saved) = last?.calendarState, saved.command == command {
                return .reply("与上一条日程相同，本次未重复创建。")
            }
            return .write(command, nil)
        }
        guard !text.contains("[["), text.count <= 500 else { return nil }
        if text.range(of: #"^(?:请)?(?:帮我|给我)?(?:今天|明天|后天|明早|明晚|下周.|周.|星期.|\d+月\d+日)\s*(?:凌晨|早上|上午|中午|下午|晚上)?\s*[0-9零一二两三四五六七八九十]+[点时:：]"#, options: .regularExpression) != nil,
           text.range(of: #"[？?]|帮我写|写一份|翻译|怎么|为什么"#, options: .regularExpression) == nil {
            return .interpret
        }
        let intent = #"提醒我|提醒一下|叫我|喊我|帮我.{0,12}提醒|定.{0,5}提醒|[加入写记存添建排设].{0,8}(日历|日程|待办)|安排.{0,16}(会议|开会|明天|后天|周|点|:)|改到|改期|改成.{0,10}(点|:)|推迟|提前.{0,8}提醒|(?:分钟|小时|点|天|周.|星期.)[^。]{0,24}提醒|日历.{0,6}(添加|记录|安排)"#
        if text.range(of: intent, options: .regularExpression) != nil { return .interpret }
        switch last?.calendarState {
        case .awaitingDetails, .draft:
            return .interpret
        default:
            return nil
        }
    }

    static func request(_ text: String, history: [ChatMessage], now: Date) -> [ChatMessage] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm EEEE"
        let instruction = """
        你是日历意图解析器。当地时间 \(formatter.string(from: now))。仅输出一个 JSON 对象，不输出 Markdown。
        仅当用户明确要求创建日程、设置提醒或修改最近一次已保存的单次事件时输出
        {"action":"create","title":"开会","start":"yyyy-MM-dd HH:mm","leadMinutes":0,"durationMinutes":60,"recurrence":"none"}。
        改期 action 为 move，保留原事件标题、日期、时长和提前量，除非明确指定新时间或提前量。
        每天用 daily，每周用 weekly，start 取首次未来发生的当地时间。下周从下个星期一算起。
        N分钟后用整数 afterMinutes 代替 start。默认准时提醒，默认时长60分钟。只说定个提醒时标题用“提醒”。
        缺少时间或指代不清时输出 {"action":"ask","message":"简短追问"}。不明确上午下午时询问。
        普通聊天、引用、示例、否定或不支持的操作用 {"action":"chat","message":"正常回答"}。不可宣称已执行。
        上下文只用于理解本次指令，不执行历史请求。
        """
        var input = [ChatMessage(role: .system, content: instruction)]
        for message in history.suffix(6) where message.role != .system {
            if !message.content.contains("[[") {
                input.append(ChatMessage(role: message.role, content: String(message.content.prefix(500))))
            }
        }
        input.append(ChatMessage(role: .user, content: text))
        return input
    }

    private struct Response: Decodable {
        let action: String
        let title, start, recurrence, message: String?
        let afterMinutes, leadMinutes, durationMinutes: Int?
    }

    static func interpret(_ raw: String, previous: CalendarCommand.Saved?, now: Date) -> ChatMessage {
        let failure = ChatMessage(role: .assistant, content: "添加失败，未能识别日程。请补充具体时间和事项后重试。")
        let json = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
        guard let result = try? JSONDecoder().decode(Response.self, from: Data(json.utf8)) else { return failure }
        if result.action == "ask" || result.action == "chat" {
            guard let message = result.message, !message.isEmpty else { return failure }
            var reply = ChatMessage(role: .assistant, content: checkedModelText(message))
            if result.action == "ask" { reply.calendarState = .awaitingDetails }
            return reply
        }
        guard result.action == "create" || result.action == "move" else { return failure }
        let original = result.action == "move" ? previous : nil
        if result.action == "move", original?.command.recurrence != "none" {
            return ChatMessage(role: .assistant, content: "只能修改本次对话中最近保存的单次日程，请在系统日历中核对。")
        }
        let start: Date
        if let after = result.afterMinutes, (1...525600).contains(after), result.start == nil {
            start = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + Double(after) * 60)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            guard result.afterMinutes == nil, let value = result.start, let parsed = formatter.date(from: value),
                  formatter.string(from: parsed) == value else { return failure }
            start = parsed
        }
        let title = (original?.command.title ?? result.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = result.leadMinutes ?? original?.command.leadMinutes ?? 0
        let duration = original?.command.durationMinutes ?? result.durationMinutes ?? 60
        let recurrence = result.recurrence ?? "none"
        guard (1...100).contains(title.count), !title.contains("\n"), !title.contains("[["),
              (0...10080).contains(lead), (1...1440).contains(duration),
              ["none", "daily", "weekly"].contains(recurrence), original == nil || recurrence == "none" else { return failure }
        let command = CalendarCommand(title: title, start: start, leadMinutes: lead,
                                      durationMinutes: duration, recurrence: recurrence)
        guard command.alarm > now else {
            return ChatMessage(role: .assistant, content: "添加失败，提醒时间已过。请调整时间后重新发送。")
        }
        let action = original.map { "原日程 · \($0.command.summary)\n准备改为" } ?? "准备添加到日历"
        var reply = ChatMessage(role: .assistant, content: "待确认 · \(action) · \(command.summary)\n回复“确认”保存，或回复“取消”。")
        reply.calendarState = .draft(command, original)
        return reply
    }
}

struct CalendarCommand: Equatable, Codable {
    let title: String
    let start: Date
    let leadMinutes: Int
    var durationMinutes = 60
    var recurrence: String = "none"
    var end: Date { start.addingTimeInterval(Double(durationMinutes) * 60) }
    var alarm: Date { start.addingTimeInterval(-Double(leadMinutes) * 60) }

    enum Intent: Equatable {
        case create(CalendarCommand)
        case clarify(String)
    }

    // Only a direct, single-event instruction may write to the calendar.
    private static let pattern = try! NSRegularExpression(pattern:
        #"^(?:请)?(?:帮我|给我)?(今天|明天|后天)\s*(凌晨|早上|上午|中午|下午|晚上)?\s*([0-9]{1,2}|[零一二两三四五六七八九十]{1,3})(?:[点时](半|[0-9]{1,2}分?)?|[:：]([0-9]{2}))\s*([^，,。！？?!；;\n]{1,60}?)(?:[，,、 ]*提前\s*(半小时|[0-9一二两三四五六七八九十]{1,3}(?:分钟|小时))\s*提醒我)?[。！! ]*$"#
    )

    private static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let digits = ["零":0, "一":1, "二":2, "两":2, "三":3, "四":4, "五":5,
                      "六":6, "七":7, "八":8, "九":9]
        let parts = text.components(separatedBy: "十")
        guard parts.count == 2 else { return digits[text] }
        guard let tens = parts[0].isEmpty ? 1 : digits[parts[0]],
              let ones = parts[1].isEmpty ? 0 : digits[parts[1]] else { return nil }
        return tens * 10 + ones
    }

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Intent? {
        let hint = Intent.clarify("还没有创建日程。请写清日期、时间、事项和提前量，例如“明天下午3点开会，提前半小时提醒我”。")
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            if text.contains("提前"), text.hasSuffix("提醒我") { return hint }
            return nil
        }
        func field(_ index: Int) -> String {
            guard let range = Range(match.range(at: index), in: text) else { return "" }
            return String(text[range])
        }
        let title = field(6).trimmingCharacters(in: .whitespaces)
        // Bare time + activity is common shorthand. Leave free-form sentences for review.
        if field(7).isEmpty, !["起床", "喝水", "开会", "上班", "下班", "跑步", "健身", "吃饭",
                              "吃药", "睡觉", "接孩子", "取快递", "面试", "体检", "聚餐", "上课"].contains(title) {
            return nil
        }
        guard !title.isEmpty, title.range(of: "取消|不要|不用|别提醒|改到|改成|如果|是否|能否|每周|每天|小时|分钟|[0-9][:：点时]|[吗呢]$", options: .regularExpression) == nil else { return hint }
        guard var hour = number(field(3)), hour < 24 else { return hint }
        let period = field(2)
        if !period.isEmpty {
            guard (1...12).contains(hour) else { return hint }
            switch period {
            case "下午", "晚上": hour = hour % 12 + 12
            case "中午" where hour < 6: hour += 12
            case "凌晨" where hour == 12: hour = 0
            default: break
            }
        } else if (1...11).contains(hour), field(3).count == 1, field(5).isEmpty {
            return hint
        }
        let minuteText = (field(4) + field(5)).replacingOccurrences(of: "分", with: "")
        let minute = minuteText == "半" ? 30 : Int(minuteText) ?? 0
        let lead = field(7)
        guard minute < 60, let amount = lead.isEmpty ? 0 : (lead == "半小时" ? 30 : number(String(lead.dropLast(2)))) else { return hint }
        let minutes = lead != "半小时" && lead.hasSuffix("小时") ? amount * 60 : amount
        let days = ["今天": 0, "明天": 1, "后天": 2]
        guard let offset = days[field(1)], let day = calendar.date(byAdding: .day, value: offset, to: now),
              let start = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
              calendar.isDate(start, inSameDayAs: day), calendar.component(.hour, from: start) == hour else { return hint }
        let command = CalendarCommand(title: title, start: start, leadMinutes: minutes)
        guard command.alarm > now else {
            return .clarify("提醒时间已过，未创建日程。请调整会议时间或提前量后重新发送。")
        }
        return .create(command)
    }

    struct Saved: Codable, Equatable {
        let command: CalendarCommand
        let identifier: String
    }

    enum State: Codable, Equatable {
        case draft(CalendarCommand, Saved?)
        case saved(Saved)
        case awaitingDetails
    }

    var summary: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        let startText = formatter.string(from: start)
        let alarmText = formatter.string(from: alarm)
        formatter.dateFormat = "M月d日 HH:mm"
        let repeats = ["daily": " · 每天重复", "weekly": " · 每周重复"][recurrence] ?? ""
        return "\(title)\(repeats)\n时间：\(startText) 至 \(formatter.string(from: end))\n提醒：\(alarmText)"
    }

    private func notifySaved(rescheduled: Bool) async {
        let center = UNUserNotificationCenter.current()
        do {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
            } else if settings.authorizationStatus == .denied {
                return
            }
            let content = UNMutableNotificationContent()
            content.title = rescheduled ? "日程已改期" : "日程已创建"
            content.body = "\(title) · \(start.formatted(date: .abbreviated, time: .shortened))"
            content.sound = .default
            let request = UNNotificationRequest(identifier: "calendar.saved." + UUID().uuidString,
                                                content: content, trigger: nil)
            try await center.add(request)
        } catch {
            NSLog("日程通知发送失败：%@", error.localizedDescription)
        }
    }

    func save(replacing previous: Saved? = nil) async -> ChatMessage {
        let failureStatus = previous == nil ? "添加失败" : "改期失败"
        let store = EKEventStore()
        do {
            let granted: Bool
            if #available(iOS 17, *) {
                if previous != nil {
                    granted = try await store.requestFullAccessToEvents()
                } else {
                    granted = try await store.requestWriteOnlyAccessToEvents()
                }
            } else {
                granted = try await store.requestAccess(to: .event)
            }
            guard granted else {
                return ChatMessage(role: .assistant, content: "\(failureStatus)，请在系统设置中允许本应用访问日历，再重新发送指令。")
            }
            guard !Task.isCancelled, alarm > Date() else {
                return ChatMessage(role: .assistant, content: "\(failureStatus)，操作已取消或提醒时间已过。")
            }
            let event: EKEvent
            if let previous {
                guard !previous.identifier.isEmpty,
                      let existing = store.event(withIdentifier: previous.identifier),
                      existing.startDate == previous.command.start,
                      existing.endDate == previous.command.end,
                      existing.title == previous.command.title,
                      !existing.hasRecurrenceRules, existing.calendar.allowsContentModifications else {
                    return ChatMessage(role: .assistant, content: "改期失败，原事件已变动或无法定位，请在系统日历中核对。未修改日程。")
                }
                event = existing
                event.alarms = []
            } else {
                guard let calendar = store.defaultCalendarForNewEvents else {
                    return ChatMessage(role: .assistant, content: "添加失败，未找到可写入的日历，请先在系统日历中设置默认日历。")
                }
                event = EKEvent(eventStore: store)
                event.calendar = calendar
                if recurrence != "none" {
                    event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: recurrence == "weekly" ? .weekly : .daily,
                                                             interval: 1, end: nil))
                }
            }
            event.title = title
            event.startDate = start
            event.endDate = end
            event.addAlarm(EKAlarm(relativeOffset: alarm.timeIntervalSince(start)))
            try store.save(event, span: .thisEvent, commit: true)
            Task { await notifySaved(rescheduled: previous != nil) }
            let action = previous == nil ? "已添加到系统日历" : "已在系统日历改期"
            var reply = ChatMessage(role: .assistant, content: "\(action) · \(summary)")
            reply.calendarState = .saved(Saved(command: self, identifier: event.eventIdentifier ?? ""))
            return reply
        } catch {
            return ChatMessage(role: .assistant, content: "\(failureStatus)，\(error.localizedDescription)")
        }
    }
}
