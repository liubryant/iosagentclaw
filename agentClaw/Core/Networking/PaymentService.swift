import Foundation

struct VipProduct: Identifiable, Codable {
    let id: String
    let name: String
    let price: String
    let description: String
    /// App Store Connect 内购商品 ID。优先取后端下发字段；缺省时按套餐时长本地推断。
    let appleProductId: String

    /// 在购买页明确展示自动续订周期，避免只显示价格而缺少“每周/每月/每年”。
    var subscriptionPeriodText: String {
        let value = "\(appleProductId) \(name) \(description)".lowercased()
        if value.contains("year") || value.contains("年") || value.contains("annual") { return L10n.text("年") }
        if value.contains("month") || value.contains("月") { return L10n.text("月") }
        return L10n.text("周")
    }

    // Keep server IDs and raw values intact for receipt verification and period inference.
    var localizedName: String {
        switch appleProductId {
        case "cn.agent.vip.week": return L10n.text("Agent周会员")
        case "cn.agent.vip.month": return L10n.text("月会员")
        case "cn.agent.vip.year": return L10n.text("年会员")
        default: return name
        }
    }

    var localizedDescription: String {
        switch appleProductId {
        case "cn.agent.vip.week": return L10n.text("短期体验 · 灵活续费")
        case "cn.agent.vip.month": return L10n.text("热门之选 · 畅享全月")
        case "cn.agent.vip.year": return L10n.text("超值长期 · 尊享一整年")
        default: return description
        }
    }

    init(from dict: [String: Any]) {
        let pid = dict["id"] as? String ?? ""
        id = pid
        name = dict["name"] as? String ?? ""
        if let text = dict["price"] as? String {
            price = text
        } else if let number = dict["price"] as? NSNumber {
            price = number.stringValue
        } else {
            price = ""
        }
        description = dict["description"] as? String ?? ""

        let fromServer = (dict["appleProductId"] as? String)
            ?? (dict["iosProductId"] as? String)
            ?? (dict["appstoreProductId"] as? String)
            ?? (dict["sku"] as? String)
        if let s = fromServer, !s.isEmpty {
            appleProductId = s
        } else {
            appleProductId = VipProduct.inferAppleProductId(
                id: pid, name: dict["name"] as? String ?? "", desc: dict["description"] as? String ?? ""
            )
        }
    }

    /// 骨架占位套餐：接口返回前先撑起列表布局，只展示名称与介绍，不展示价格。
    init(placeholderName: String, description: String) {
        id = ""
        name = placeholderName
        price = ""
        self.description = description
        appleProductId = ""
    }

    /// 后端未下发 appleProductId 时的兜底映射：按周/月/年关键字匹配。
    static func inferAppleProductId(id: String, name: String, desc: String) -> String {
        let haystack = "\(id) \(name) \(desc)".lowercased()
        if haystack.contains("year") || haystack.contains("年") || haystack.contains("annual") {
            return "cn.agent.vip.year"
        }
        if haystack.contains("month") || haystack.contains("月") {
            return "cn.agent.vip.month"
        }
        if haystack.contains("week") || haystack.contains("周") || haystack.contains("星期") {
            return "cn.agent.vip.week"
        }
        return ""
    }
}

struct MembershipStatus {
    let active: Bool
    let expiresAt: String?
    let freeVideoDaily: Int?
    let freeImageDaily: Int?
    let vipVideoDaily: Int?
    let vipImageDaily: Int?
    let vipRemindDays: Int?
}

struct ApplePurchaseVerification {
    let membership: MembershipStatus
    let guestAccessToken: String?
    let appleActive: Bool
    let appleExpiresAt: String?
    let appleProductId: String?
    let transactionAlreadyProcessed: Bool
}

struct AppleMembershipStatus {
    let active: Bool
    let expiresAt: String?
    let productId: String?
}

final class PaymentService {
    static let shared = PaymentService()

    private var baseURL: String {
        let url = EnvironmentManager.shared.currentEnvironment.baseURL
        let stripped = url.hasSuffix("/v1") ? String(url.dropLast(3)) : url
        return "\(stripped)/im/bot/navi/vip"
    }

    private func makeRequest(_ path: String, method: String = "GET", token: String? = nil, body: [String: Any]? = nil) async throws -> [String: Any] {
        let url = URL(string: "\(baseURL)\(path)")!
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        if let token = token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body = body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = json["code"]
        let success = (code as? Int == 0) || (code as? String == "0")
        if !success {
            let msg = json["msg"] as? String ?? L10n.text("请求失败")
            throw NSError(domain: "PaymentService", code: 0, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return json
    }

    func loadProducts() async throws -> [VipProduct] {
        let json = try await makeRequest("/products")
        let data = json["data"]
        var arr: [[String: Any]] = []
        if let list = data as? [[String: Any]] {
            arr = list
        } else if let obj = data as? [String: Any] {
            arr = (obj["list"] ?? obj["products"] ?? obj["items"]) as? [[String: Any]] ?? []
        }
        return arr.map { VipProduct(from: $0) }
    }

    func loadMembership(token: String) async throws -> MembershipStatus {
        let json = try await makeRequest("/membership", token: token)
        return membershipStatus(from: json)
    }

    func loadPublicMembership() async throws -> MembershipStatus {
        let json = try await makeRequest("/membership")
        return membershipStatus(from: json)
    }

    func bindAppleGuestMembership(userToken: String, guestToken: String) async throws -> MembershipStatus {
        let json = try await makeRequest(
            "/apple/bind",
            method: "POST",
            token: userToken,
            body: ["guestAccessToken": guestToken]
        )
        return membershipStatus(from: json)
    }

    func loadAppleMembership(token: String) async throws -> AppleMembershipStatus {
        let json = try await makeRequest("/apple/membership", token: token)
        let data = json["data"] as? [String: Any] ?? [:]
        return appleMembershipStatus(from: data)
    }

    private func appleMembershipStatus(from data: [String: Any]) -> AppleMembershipStatus {
        AppleMembershipStatus(
            active: data["appleActive"] as? Bool ?? false,
            expiresAt: (data["appleExpiresAt"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            productId: (data["appleProductId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private func membershipStatus(from json: [String: Any]) -> MembershipStatus {
        let data = json["data"] as? [String: Any] ?? [:]
        let active = (data["active"] as? Bool) ?? (data["isVip"] as? Bool) ?? (data["isMember"] as? Bool) ?? false
        let expires = (data["expiresAt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let quota = data["quota"] as? [String: Any]
        return MembershipStatus(
            active: active,
            expiresAt: expires,
            freeVideoDaily: quota?["freeVideoDaily"] as? Int,
            freeImageDaily: quota?["freeImageDaily"] as? Int,
            vipVideoDaily: quota?["vipVideoDaily"] as? Int,
            vipImageDaily: quota?["vipImageDaily"] as? Int,
            vipRemindDays: quota?["vipRemindDays"] as? Int
        )
    }

    /// 苹果内购校验：把 StoreKit 返回的已签名交易(JWS)交给后端，
    /// 后端向 Apple 校验后发放会员并返回最新会员状态。
    /// 后端接口：POST {baseURL}/im/bot/navi/vip/apple/verify
    func verifyApplePurchase(
        token: String?,
        productId: String,
        appleProductId: String,
        transactionId: String,
        jws: String
    ) async throws -> ApplePurchaseVerification {
        let body: [String: Any] = [
            "productId": productId,
            "appleProductId": appleProductId,
            "transactionId": transactionId,
            "jws": jws,
            "platform": "ios",
            "bundleId": Bundle.main.bundleIdentifier ?? ""
        ]
        let json = try await makeRequest("/apple/verify", method: "POST", token: token, body: body)
        let data = json["data"] as? [String: Any] ?? [:]
        let active = (data["active"] as? Bool) ?? (data["isVip"] as? Bool) ?? (data["isMember"] as? Bool) ?? true
        let expires = (data["expiresAt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let quota = data["quota"] as? [String: Any]
        let membership = MembershipStatus(
            active: active,
            expiresAt: expires,
            freeVideoDaily: quota?["freeVideoDaily"] as? Int,
            freeImageDaily: quota?["freeImageDaily"] as? Int,
            vipVideoDaily: quota?["vipVideoDaily"] as? Int,
            vipImageDaily: quota?["vipImageDaily"] as? Int,
            vipRemindDays: quota?["vipRemindDays"] as? Int
        )
        return ApplePurchaseVerification(
            membership: membership,
            guestAccessToken: (data["guestAccessToken"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            appleActive: data["appleActive"] as? Bool ?? false,
            appleExpiresAt: (data["appleExpiresAt"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            appleProductId: (data["appleProductId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            transactionAlreadyProcessed: data["transactionAlreadyProcessed"] as? Bool ?? false
        )
    }

    func queryOrder(token: String, orderId: String) async throws -> String {
        let json = try await makeRequest("/orders/\(orderId)", token: token)
        let data = json["data"] as? [String: Any] ?? [:]
        return data["status"] as? String ?? ""
    }
}
