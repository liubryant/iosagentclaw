import Combine
import Foundation
import UIKit

final class ChatViewModel: ObservableObject {
    @Published private(set) var sessions: [LocalChatSession]
    @Published var selectedSessionID: String
    @Published var draft: String = ""
    @Published private(set) var isSending = false
    @Published var errorMessage: String?
    @Published private(set) var quotaExceededMode: ChatEntryMode?
    @Published var attachedImages: [UIImage] = []
    @Published var showAIDataSharingConsent = false

    private let gatewayClient: GatewayClient
    private let preferences: AppPreferences
    let generatedDocumentStore: GeneratedDocumentStore
    private var messagesBySession: [String: [ChatMessage]] = [:]
    private var entryModesBySession: [String: ChatEntryMode] = [:]
    /// 每次发送自增；用于在生成期间切换/新建对话后作废“在途”的回复，避免落到别的对话里。
    private var sendGeneration = 0
    private var streamingTask: Task<Void, Never>?

    init(
        gatewayClient: GatewayClient,
        preferences: AppPreferences,
        generatedDocumentStore: GeneratedDocumentStore = GeneratedDocumentStore()
    ) {
        self.gatewayClient = gatewayClient
        self.preferences = preferences
        self.generatedDocumentStore = generatedDocumentStore

        if let snapshot = preferences.chatHistorySnapshot,
           snapshot.sessions.isEmpty == false {
            self.sessions = snapshot.sessions
            self.selectedSessionID = snapshot.sessions.contains(where: { $0.id == snapshot.selectedSessionID })
                ? snapshot.selectedSessionID
                : snapshot.sessions[0].id
            self.messagesBySession = snapshot.messagesBySession
            self.entryModesBySession = snapshot.entryModesBySession
            snapshot.sessions.forEach { session in
                if self.messagesBySession[session.id] == nil {
                    self.messagesBySession[session.id] = []
                }
                if self.entryModesBySession[session.id] == nil {
                    self.entryModesBySession[session.id] = .default
                }
            }
        } else {
            let initialSession = LocalChatSession(title: L10n.text("新对话"))
            self.sessions = [initialSession]
            self.selectedSessionID = initialSession.id
            self.messagesBySession[initialSession.id] = []
            self.entryModesBySession[initialSession.id] = .default
            saveHistory()
        }
    }

    var messages: [ChatMessage] {
        messagesBySession[selectedSessionID] ?? []
    }

    var allDocuments: [GeneratedDocument] {
        let messageFiles = messagesBySession.values.flatMap { messages in
            messages.flatMap { $0.generatedDocuments }
        }
        var seen = Set<String>()
        return (generatedDocumentStore.allExportedFiles() + messageFiles).filter {
            seen.insert($0.relativePath).inserted
        }
    }

    var selectedSession: LocalChatSession? {
        sessions.first { $0.id == selectedSessionID }
    }

    var selectedEntryMode: ChatEntryMode {
        entryModesBySession[selectedSessionID] ?? .default
    }

    func saveGeneratedVideo(
        from url: URL,
        completion: @escaping (Result<GeneratedDocument, Error>) -> Void
    ) {
        generatedDocumentStore.downloadAndSaveMedia(
            from: url,
            defaultPrefix: "generated-video",
            mimeType: "video/mp4"
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if case .success = result {
                    self.objectWillChange.send()
                }
                completion(result)
            }
        }
    }

    func createSession(entryMode: ChatEntryMode = .default) {
        let session = LocalChatSession()
        sessions = [session] + sessions
        selectedSessionID = session.id
        messagesBySession[session.id] = []
        entryModesBySession[session.id] = entryMode
        draft = ""
        errorMessage = nil
        saveHistory()
    }

    func createSession(withDraft draft: String, entryMode: ChatEntryMode = .default) {
        createSession(entryMode: entryMode)
        self.draft = draft
    }

    /// 切换到纯文本模式：清除当前 session 的图文/视频选中状态，并清除已附加的图片。
    /// 用于点击"今日热点"等场景——不创建新对话，只重置输入区状态。
    func resetToDefaultMode() {
        entryModesBySession[selectedSessionID] = .default
        attachedImages = []
        saveHistory()
        objectWillChange.send()
    }

    func selectSession(_ session: LocalChatSession) {
        selectedSessionID = session.id
        draft = ""
        errorMessage = nil
        saveHistory()
        objectWillChange.send()
    }

    /// 中断当前生成：作废在途回复并结束加载态。
    /// 用于生成期间切换/新建对话时，先停止当前生成再切走（与安卓 abortCurrent 一致）。
    func cancelGeneration() {
        streamingTask?.cancel()
        streamingTask = nil
        saveHistory()
        guard isSending else { return }
        sendGeneration &+= 1
        isSending = false
    }

    func deleteSession(_ session: LocalChatSession) {
        guard sessions.count > 1 else {
            messagesBySession[session.id] = []
            saveHistory()
            objectWillChange.send()
            return
        }

        sessions = sessions.filter { $0.id != session.id }
        messagesBySession.removeValue(forKey: session.id)
        entryModesBySession.removeValue(forKey: session.id)
        if selectedSessionID == session.id {
            selectedSessionID = sessions[0].id
        }
        saveHistory()
        objectWillChange.send()
    }

    func attachImage(_ image: UIImage) {
        attachedImages.append(image)
    }

    func removeAttachedImage(at index: Int) {
        guard attachedImages.indices.contains(index) else { return }
        attachedImages.remove(at: index)
    }

    func send() {
        #if DEBUG
        let sendStarted = ProcessInfo.processInfo.systemUptime
        let measureLatency = ProcessInfo.processInfo.arguments.contains("-MeasureChatLatency")
        var loggedFirstText = false
        #endif
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = attachedImages
        let entryMode = selectedEntryMode
        guard (text.isEmpty == false || images.isEmpty == false), isSending == false else {
            return
        }

        let calendarAction = entryMode == .default && images.isEmpty
            ? CalendarAction.route(text, last: messages.last) : nil
        let requiresAI: Bool
        switch calendarAction {
        case .write, .reply: requiresAI = false
        case .interpret, nil: requiresAI = true
        }
        guard !requiresAI || preferences.hasAIDataSharingConsent else {
            showAIDataSharingConsent = true
            return
        }

        let quota = QuotaManager.shared
        let preferences = AppPreferences()
        switch entryMode {
        case .image:
            #if DEBUG
            print("duix quota image_check count=\(quota.todayImageCount()) limit=\(quota.imageLimit()) loggedIn=\(preferences.isLoggedIn) vip=\(preferences.isVipActive)")
            #endif
            guard quota.canGenerateImage() else {
                #if DEBUG
                print("duix quota image_blocked count=\(quota.todayImageCount()) limit=\(quota.imageLimit())")
                #endif
                quotaExceededMode = .image
                return
            }
            quota.consumeImage()
            #if DEBUG
            print("duix quota image_consumed count=\(quota.todayImageCount()) limit=\(quota.imageLimit())")
            #endif
        case .video:
            #if DEBUG
            print("duix quota video_check count=\(quota.todayVideoCount()) limit=\(quota.videoLimit()) loggedIn=\(preferences.isLoggedIn) vip=\(preferences.isVipActive)")
            #endif
            guard quota.canGenerateVideo() else {
                #if DEBUG
                print("duix quota video_blocked count=\(quota.todayVideoCount()) limit=\(quota.videoLimit())")
                #endif
                quotaExceededMode = .video
                return
            }
            quota.consumeVideo()
            #if DEBUG
            print("duix quota video_consumed count=\(quota.todayVideoCount()) limit=\(quota.videoLimit())")
            #endif
        case .default:
            break
        }

        draft = ""
        attachedImages = []
        errorMessage = nil
        let displayText = text.isEmpty ? "发送了\(images.count)张图片" : text
        let userMessage = ChatMessage(
            role: .user,
            content: displayText,
            attachedImageData: images.compactMap(chatPreviewData)
        )
        append(userMessage)
        updateSelectedSessionTitleIfNeeded(displayText)
        saveHistory()
        isSending = true

        // 记录本次生成所属的对话与代次；若期间被取消或切换到别的对话，回复将被丢弃。
        sendGeneration &+= 1
        let generation = sendGeneration
        let targetSessionID = selectedSessionID
        if let calendarAction {
            let history = Array(messages.dropLast().suffix(6))
            let gateway = gatewayClient
            let previous = messages.reversed().compactMap { message -> CalendarCommand.Saved? in
                if case .saved(let saved) = message.calendarState { return saved }
                return nil
            }.first
            streamingTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                let reply: ChatMessage
                switch calendarAction {
                case .write(let command, let original):
                    reply = await command.save(replacing: original)
                case .reply(let hint):
                    reply = ChatMessage(role: .assistant, content: hint)
                case .interpret:
                    let now = Date()
                    let input = CalendarAction.request(text, history: history, now: now)
                    do {
                        let raw: String = try await withCheckedThrowingContinuation { continuation in
                            gateway.sendChat(messages: input) { continuation.resume(with: $0) }
                        }
                        reply = CalendarAction.interpret(raw, previous: previous, now: now)
                    } catch {
                        reply = ChatMessage(role: .assistant, content: "添加失败，\(error.localizedDescription)")
                    }
                }
                guard let self, generation == self.sendGeneration else { return }
                self.append(reply, to: targetSessionID)
                self.isSending = false
                self.streamingTask = nil
            }
            return
        }
        let streamingID = UUID().uuidString

        let handleResult: (Result<String, Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else {
                    return
                }
                // 已被取消/切换：作废在途结果，避免落入其它对话
                guard generation == self.sendGeneration else {
                    return
                }
                switch result {
                case .success(let reply):
                    self.messagesBySession[targetSessionID]?.removeAll { $0.id == streamingID }
                    let fallbackTitle = self.sessions.first(where: { $0.id == targetSessionID })?.title ?? "document"
                    let saveResult = self.generatedDocumentStore.saveGeneratedDocuments(
                        from: entryMode == .default ? CalendarAction.checkedModelText(reply) : reply,
                        fallbackTitle: fallbackTitle
                    )
                    self.append(ChatMessage(
                        role: .assistant,
                        content: saveResult.displayContent,
                        generatedDocuments: saveResult.documents
                    ), to: targetSessionID)
                case .failure(let error):
                    self.errorMessage = self.friendlyErrorMessage(error)
                }
                self.saveHistory()
                self.isSending = false
                if entryMode == .default, case .success(let reply) = result,
                   !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ConversationReviewManager.shared.recordSuccessfulConversation()
                }
            }
        }

        // 视频生成是异步任务：直接提交 /videos/generations 并轮询结果，
        // 与 Android 保持一致，避免 chat/completions 只返回任务提交状态。
        if entryMode == .video {
            gatewayClient.generateVideo(prompt: text, completion: handleResult)
            return
        }

        // 与 Android 保持一致：图片模式携带源图时使用独立图生图接口，
        // 不再落入 glm-image 的文生图聊天请求。
        if entryMode == .image, let sourceImage = images.first {
            guard let imageBase64 = encodedUploadImageBase64(for: sourceImage) else {
                handleResult(.failure(NSError(
                    domain: "ChatViewModel.ImageEdit",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: L10n.text("所选图片无法处理，请重新选择")]
                )))
                return
            }
            let editPrompt = text.isEmpty ? "基于这张图片生成一张新图片" : text
            gatewayClient.editImage(
                prompt: editPrompt,
                imageBase64: imageBase64,
                completion: handleResult
            )
            return
        }

        let outbound = outboundContent(for: text, images: images, entryMode: entryMode)
        let requestMessages = messages.map { message -> ChatMessage in
            guard message.id == userMessage.id else {
                return message
            }
            var outboundMessage = message
            outboundMessage.content = outbound
            return outboundMessage
        }
        #if DEBUG
        if measureLatency {
            print("CHAT_LATENCY send_to_dispatch=\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime - sendStarted))s messages=\(requestMessages.count)")
        }
        #endif
        gatewayClient.sendChat(messages: requestMessages, onUpdate: { [weak self] content in
            DispatchQueue.main.async {
                guard let self = self, generation == self.sendGeneration, !content.isEmpty else { return }
                let content = entryMode == .default ? CalendarAction.checkedModelText(content) : content
                if let index = self.messagesBySession[targetSessionID]?.firstIndex(where: { $0.id == streamingID }) {
                    self.messagesBySession[targetSessionID]?[index].content = content
                    self.objectWillChange.send()
                } else {
                    self.append(ChatMessage(id: streamingID, role: .assistant, content: content), to: targetSessionID)
                }
                #if DEBUG
                if measureLatency, !loggedFirstText, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    loggedFirstText = true
                    print("CHAT_LATENCY first_text_in_view_model=\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime - sendStarted))s")
                }
                #endif
            }
        }, onStreamTask: { [weak self] task in self?.streamingTask = task }, completion: handleResult)
    }

    func agreeToAIDataSharingAndSend() {
        preferences.grantAIDataSharingConsent()
        showAIDataSharingConsent = false
        send()
    }

    func declineAIDataSharing() {
        showAIDataSharingConsent = false
    }

    func clearQuotaExceeded() {
        quotaExceededMode = nil
    }

    /// 把底层网络错误（尤其是「the request timed out」超时）转成更友好的中文提示。
    /// 后端返回的业务错误（HTTP 状态码 + 报文）仍保留原文，便于用户理解具体原因。
    private func friendlyErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return error.localizedDescription
        }
        switch nsError.code {
        case NSURLErrorTimedOut:
            return L10n.text("网络有点慢，这次生成超时了，请稍后重试～")
        case NSURLErrorNotConnectedToInternet:
            return L10n.text("似乎没有网络，请检查网络连接后重试")
        case NSURLErrorNetworkConnectionLost:
            return L10n.text("网络连接中断了，请稍后重试")
        case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return L10n.text("暂时连不上服务器，请稍后再试")
        case NSURLErrorCancelled:
            return L10n.text("本次生成已取消")
        default:
            return L10n.text("网络似乎不太稳定，请稍后重试")
        }
    }

    private func outboundContent(for text: String, images: [UIImage] = [], entryMode: ChatEntryMode) -> String {
        let imageParts: [String] = images.compactMap { img in
            guard let data = encodedUploadImageData(for: img) else { return nil }
            return "![图片](data:image/jpeg;base64,\(data.base64EncodedString()))"
        }
        switch entryMode {
        case .image:
            let parts = imageParts + (text.isEmpty ? [] : [text])
            return "[[IMAGE_MODE]] " + parts.joined(separator: "\n")
        case .video:
            let parts = imageParts + (text.isEmpty ? [] : [text])
            return "[[VIDEO_MODE]] " + parts.joined(separator: "\n")
        case .default:
            if shouldRequestDocumentFile(for: text) {
                return "[[DOCUMENT_MODE]] \(documentGenerationInstruction)\n\n用户需求：\(text)"
            }
            if imageParts.isEmpty { return text }
            return (imageParts + (text.isEmpty ? [] : [text])).joined(separator: "\n")
        }
    }

    private func chatPreviewData(for image: UIImage) -> Data? {
        let maxDimension: CGFloat = 800
        let originalSize = image.size
        let scale = min(maxDimension / max(originalSize.width, originalSize.height), 1)
        let preview: UIImage

        if scale < 1 {
            let targetSize = CGSize(width: originalSize.width * scale, height: originalSize.height * scale)
            UIGraphicsBeginImageContextWithOptions(targetSize, false, 1)
            image.draw(in: CGRect(origin: .zero, size: targetSize))
            preview = UIGraphicsGetImageFromCurrentImageContext() ?? image
            UIGraphicsEndImageContext()
        } else {
            preview = image
        }
        return preview.jpegData(compressionQuality: 0.68)
    }

    private func encodedUploadImageData(for image: UIImage) -> Data? {
        let maxBytes = 420 * 1024
        let originalSize = image.size
        let longestSide = max(originalSize.width, originalSize.height)
        let maxDimensions: [CGFloat] = [1024, 896, 768, 640]
        let qualities: [CGFloat] = [0.68, 0.58, 0.48, 0.38, 0.30, 0.24]

        for maxDimension in maxDimensions {
            let scale = longestSide > 0 ? min(maxDimension / longestSide, 1) : 1
            let targetSize = CGSize(
                width: max(1, originalSize.width * scale),
                height: max(1, originalSize.height * scale)
            )
            let resized: UIImage
            if targetSize == originalSize {
                resized = image
            } else {
                let renderer = UIGraphicsImageRenderer(size: targetSize)
                resized = renderer.image { _ in
                    image.draw(in: CGRect(origin: .zero, size: targetSize))
                }
            }

            for quality in qualities {
                guard let data = resized.jpegData(compressionQuality: quality) else { continue }
                if data.count <= maxBytes {
                    return data
                }
            }
        }

        let fallbackSize: CGSize
        if longestSide > 0 {
            let scale = min(512 / longestSide, 1)
            fallbackSize = CGSize(width: max(1, originalSize.width * scale), height: max(1, originalSize.height * scale))
        } else {
            fallbackSize = CGSize(width: 512, height: 512)
        }
        let fallback = UIGraphicsImageRenderer(size: fallbackSize).image { _ in
            image.draw(in: CGRect(origin: .zero, size: fallbackSize))
        }
        return fallback.jpegData(compressionQuality: 0.20)
    }

    private func encodedUploadImageBase64(for image: UIImage) -> String? {
        guard let data = encodedUploadImageData(for: image) else { return nil }
        #if DEBUG
        let base64Length = data.base64EncodedString().count
        print("image_edit_payload_image_bytes=\(data.count) base64_chars=\(base64Length)")
        #endif
        return data.base64EncodedString()
    }

    private var documentGenerationInstruction: String {
        """
        你正在为 iOS 客户端生成可导出的文档文件。
        当用户要求生成文档、报告、文章、Markdown、HTML、README 或文件时，必须把最终文件内容放进代码块，不要只在聊天里输出正文。
        如果用户没有指定格式，默认生成 HTML。
        文件内容控制在适合手机预览的长度，优先完整、简洁、可打开，不要输出超长正文。
        格式必须是：
        ```file path="文件名.html"
        <!doctype html>
        ...
        ```
        或：
        ```file path="文件名.md"
        # Markdown 内容
        ```
        代码块外只保留一句简短说明。
        """
    }

    private func shouldRequestDocumentFile(for text: String) -> Bool {
        let lower = text.lowercased()
        let keywords = [
            "文档", "报告", "简报", "文章", "文件", "导出",
            "html", "markdown", ".md", "md文件", "readme",
            "document", "report", "file"
        ]
        return keywords.contains { lower.contains($0) }
    }

    private func append(_ message: ChatMessage) {
        append(message, to: selectedSessionID)
    }

    private func append(_ message: ChatMessage, to sessionID: String) {
        var next = messagesBySession[sessionID] ?? []
        next.append(message)
        messagesBySession[sessionID] = next
        touchSession(sessionID)
        saveHistory()
        objectWillChange.send()
    }

    private func updateSelectedSessionTitleIfNeeded(_ text: String) {
        guard let index = sessions.firstIndex(where: { $0.id == selectedSessionID }) else {
            return
        }
        var nextSessions = sessions
        if sessions[index].title == L10n.text("新对话") {
            nextSessions[index].title = text.count > 18 ? String(text.prefix(18)) + "..." : text
        }
        nextSessions[index].updatedAt = Date()
        sessions = nextSessions
    }

    private func touchSelectedSession() {
        touchSession(selectedSessionID)
    }

    private func touchSession(_ sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else {
            return
        }
        var nextSessions = sessions
        nextSessions[index].updatedAt = Date()
        sessions = nextSessions.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func saveHistory() {
        preferences.chatHistorySnapshot = ChatHistorySnapshot(
            sessions: sessions,
            selectedSessionID: selectedSessionID,
            messagesBySession: messagesBySession,
            entryModesBySession: entryModesBySession
        )
    }

    func clearAllData() {
        cancelGeneration()
        // 重置为初始状态
        let initialSession = LocalChatSession(title: L10n.text("新对话"))
        self.sessions = [initialSession]
        self.selectedSessionID = initialSession.id
        self.messagesBySession = [initialSession.id: []]
        self.entryModesBySession = [initialSession.id: .default]
        self.draft = ""
        self.errorMessage = nil

        // 清除持久化数据
        preferences.chatHistorySnapshot = nil

        // 通知视图更新
        objectWillChange.send()
    }
}
