import Foundation

public struct AccountPlan: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Sendable {
        case beta, free, trial, pro, owner, expired, payment
    }
    public let state: State
    public let sandbox: Bool
    public let portal: Bool
    #if !APP_STORE
    public var storeOnly: Bool? = nil
    #endif
    public let until: Double?
    public let ending: Bool?
    public let interval: String?

    public var endDate: Date? { until.map { Date(timeIntervalSince1970: $0 / 1000) } }
    public var syncPaused: Bool { [.free, .expired, .payment].contains(state) }
    public var showsStoreOffers: Bool { !portal && [.free, .expired, .trial].contains(state) }
    static let beta = AccountPlan(state: .beta, sandbox: false, portal: false, until: nil, ending: nil, interval: nil)
}

public struct BillingDetails: Decodable, Sendable {
    public struct Card: Decodable, Sendable {
        public let brand: String
        public let last4: String
        public let subscriptionDefault: Bool

        public var label: String {
            let name = ["amex": "American Express", "mastercard": "Mastercard", "jcb": "JCB"][brand] ?? brand.capitalized
            return "\(name)  ••••  \(last4)"
        }
    }
    public struct Invoice: Decodable, Sendable {
        private let created: TimeInterval
        private let cents: Int
        private let url: String?
        public let paid: Bool
        public var date: Date { Date(timeIntervalSince1970: created) }
        public var amount: String { (Decimal(cents) / 100).formatted(.currency(code: "USD")) }
        public var link: URL? {
            guard let url, let value = URL(string: url), value.scheme == "https",
                  value.host == "invoice.stripe.com", value.path.hasPrefix("/i/"),
                  value.user == nil, value.password == nil, value.port == nil else { return nil }
            return value
        }
    }
    public let card: Card?
    public let invoices: [Invoice]
}

public enum BillingAction: String, Sendable {
    case trial, month, year, portal, payment, cancel

    fileprivate var usesPortal: Bool { [.portal, .payment, .cancel].contains(self) }

    func destination(_ value: String) throws -> URL {
        guard self != .trial, let url = URL(string: value),
              url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              url.host == (usesPortal ? "billing.stripe.com" : "checkout.stripe.com") else {
            throw AccountError.unavailable
        }
        return url
    }
}

public extension AccountAccess {
    func overview() async throws -> (devices: [AccountDevice], plan: AccountPlan) {
        struct Response: Decodable { let devices: [AccountDevice]; let plan: AccountPlan? }
        let data = try JSONDecoder().decode(Response.self, from: await post("devices"))
        // An older account Worker predates subscriptions and keeps its beta access.
        return (data.devices, data.plan ?? .beta)
    }

    func startTrial() async throws -> AccountPlan {
        try JSONDecoder().decode(AccountPlan.self, from: await post("trial"))
    }

    func billingDetails() async throws -> BillingDetails {
        try JSONDecoder().decode(BillingDetails.self, from: await post("billing"))
    }

    func billingURL(for action: BillingAction) async throws -> URL {
        struct Link: Decodable { let url: String }
        guard action != .trial else { throw AccountError.unavailable }
        let data = try await action.usesPortal
            ? post("portal", ["flow": action.rawValue])
            : post("checkout", ["interval": action.rawValue])
        return try action.destination(JSONDecoder().decode(Link.self, from: data).url)
    }
}

public extension AccountAccess {
    func deleteAccount() async throws {
        _ = try await post("delete-account", ["confirmation": "delete"])
    }
}

#if APP_STORE
public extension AccountAccess {
    func purchaseIdentity() async throws -> UUID {
        struct Identity: Decodable { let appAccountToken: UUID }
        return try JSONDecoder().decode(Identity.self, from: await post("apple-account")).appAccountToken
    }

    func verifyPurchase(_ transaction: UInt64) async throws -> AccountPlan {
        try JSONDecoder().decode(AccountPlan.self, from: await post("apple-purchase", ["transaction": String(transaction)]))
    }
}
#endif
