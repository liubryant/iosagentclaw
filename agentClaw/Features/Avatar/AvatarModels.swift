import Foundation

enum AvatarMood: Equatable {
    case idle
    case listening
    case thinking
    case speaking
    case happy
    case error

    var title: String {
        switch self {
        case .idle: return L10n.text("待命")
        case .listening: return L10n.text("聆听")
        case .thinking: return L10n.text("思考")
        case .speaking: return L10n.text("讲述")
        case .happy: return L10n.text("完成")
        case .error: return L10n.text("异常")
        }
    }
}

enum AvatarMotion: Equatable {
    case idle
    case listen
    case think
    case talk
    case nod
    case wave

    var title: String {
        switch self {
        case .idle: return L10n.text("自然待机")
        case .listen: return L10n.text("倾听")
        case .think: return L10n.text("思考")
        case .talk: return L10n.text("口型联动")
        case .nod: return L10n.text("点头")
        case .wave: return L10n.text("招手")
        }
    }
}

struct AvatarConversationTurn: Identifiable, Equatable, Codable {
    let id: String
    let role: ChatRole
    let content: String
    let createdAt: Date

    var displayContent: String { AssistantReplyPresentation.text(content, role: role) }

    init(
        id: String = UUID().uuidString,
        role: ChatRole,
        content: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
    }
}

/// Localize only the built-in opening message for presentation. Stored history and request context stay intact.
enum AvatarGreetingPresentation {
    private static let source = "你好，我是你的智能体助手。你可以直接说话，也可以输入文字。"
    private static let knownGreetings: Set<String> = {
        var values: Set<String> = [source]
        for language in Bundle.main.localizations {
            guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
                  let bundle = Bundle(path: path) else { continue }
            values.insert(bundle.localizedString(forKey: source, value: source, table: "Localizable"))
        }
        return values
    }()

    static func displayTurn(_ turn: AvatarConversationTurn, isFirst: Bool, bundle: Bundle = .main) -> AvatarConversationTurn {
        guard isFirst, turn.role == .assistant, knownGreetings.contains(turn.content) else { return turn }
        return AvatarConversationTurn(
            id: turn.id,
            role: turn.role,
            content: L10n.text("你好，我是你的智能体助手。你可以直接说话，也可以输入文字。", bundle: bundle),
            createdAt: turn.createdAt
        )
    }
}
