import Foundation
import StoreKit
import UIKit

/// Counts request attempts, since StoreKit does not report whether its prompt was displayed.
final class ConversationReviewManager {
    static let shared = ConversationReviewManager()
    private let defaults: UserDefaults
    private let requestReview: () -> Bool
    private let prefix = "conversationReview."

    init(defaults: UserDefaults = .standard, requestReview: @escaping () -> Bool = ConversationReviewManager.requestSystemReview) {
        self.defaults = defaults
        self.requestReview = requestReview
    }

    func recordSuccessfulConversation(now: Date = Date(), calendar: Calendar = .current) {
        let count = min(defaults.integer(forKey: prefix + "successCount") + 1, 2)
        defaults.set(count, forKey: prefix + "successCount")
        let attempts = defaults.integer(forKey: prefix + "requestCount")
        guard count >= 2, attempts < 2 else { return }
        if let last = defaults.object(forKey: prefix + "lastRequestDate") as? Date {
            guard now > last, !calendar.isDate(last, inSameDayAs: now) else { return }
        }
        guard requestReview() else { return }
        defaults.set(attempts + 1, forKey: prefix + "requestCount")
        defaults.set(now, forKey: prefix + "lastRequestDate")
    }

    private static func requestSystemReview() -> Bool {
        guard UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.windows.contains(where: { $0.isKeyWindow }) }) else {
            return false
        }
        if #available(iOS 14.0, *) {
            SKStoreReviewController.requestReview(in: scene)
        } else {
            SKStoreReviewController.requestReview()
        }
        return true
    }
}
