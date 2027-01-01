import Foundation
import CryptoKit
import XCTest
@testable import PulseCore

final class AccountTests: XCTestCase {
    let value = String(repeating: "a", count: 43)

    func testStorePricesOnlyLoadForAccountsThatCanSubscribe() {
        for state: AccountPlan.State in [.owner, .pro, .beta, .payment, .free, .trial, .expired] {
            for portal in [false, true] {
                let plan = AccountPlan(state: state, sandbox: true, portal: portal, until: nil, ending: nil, interval: nil)
                switch state {
                case .free, .trial, .expired: XCTAssertEqual(plan.showsStoreOffers, !portal)
                case .owner, .pro, .beta, .payment: XCTAssertFalse(plan.showsStoreOffers)
                }
            }
        }
    }

    func testCollectorPairingBoundToAccountAndFixedOrigin() throws {
        let account = AccountAccess(account: value, token: value)
        XCTAssertTrue(account.acceptsCollectorCode(value + "." + value))
        XCTAssertFalse(account.acceptsCollectorCode(value + "." + value + ".extra"))
        XCTAssertFalse(account.acceptsCollectorCode(String(repeating: "x", count: 43) + "." + value))
        XCTAssertNil(AccountAccess.collectorURL(challenge: value + "&override=1"))
        XCTAssertEqual(AccountAccess.collectorURL(challenge: value)?.host, AccountAccess.host)
    }

    func testInvoiceLinksStayOnStripe() throws {
        for candidate in ["https://invoice.stripe.com/i/abc", "https://invoice.stripe.com.bad/i/abc",
                          "https://user@invoice.stripe.com/i/abc", "https://invoice.stripe.com:8000/i/abc",
                          "http://invoice.stripe.com/i/abc", "https://invoice.stripe.com/other"] {
            let data = Data("""
                {"card":{"brand":"visa","last4":"1234","subscriptionDefault":true},
                 "invoices":[{"created":100,"cents":499,"paid":true,"url":"\(candidate)"}]}
                """.utf8)
            let details = try JSONDecoder().decode(BillingDetails.self, from: data)
            XCTAssertEqual(details.card?.label, "Visa  ••••  1234")
            XCTAssertEqual(details.invoices.first?.link != nil, candidate == "https://invoice.stripe.com/i/abc")
        }
    }

    func testStripeDestinations() throws {
        for action in [BillingAction.payment, .cancel] {
            XCTAssertNoThrow(try action.destination("https://billing.stripe.com/p/session/test"))
            XCTAssertThrowsError(try action.destination("https://checkout.stripe.com/c/pay/test"))
        }
        XCTAssertEqual(try BillingAction.portal.destination("https://billing.stripe.com/p/session/test").host, "billing.stripe.com")
        XCTAssertEqual(try BillingAction.year.destination("https://checkout.stripe.com/c/pay/test").host, "checkout.stripe.com")
        for url in ["https://billing.stripe.com", "https://checkout.stripe.com.invalid", "http://checkout.stripe.com",
                    "https://other@checkout.stripe.com", "https://checkout.stripe.com:8543", "file:///tmp/test"] {
            XCTAssertThrowsError(try BillingAction.month.destination(url))
        }
        XCTAssertThrowsError(try BillingAction.trial.destination("https://checkout.stripe.com"))
    }

    func testOnlyAcceptsExpectedCallback() throws {
        let login = AccountSignIn()
        let query = "?account=\(value)&code=\(value)"
        let valid = URL(string: "agentpulse://signed-in" + query)!
        let (access, code) = try login.grant(valid)
        XCTAssertEqual(code, value)
        XCTAssertEqual(access.account, value)
        XCTAssertNotEqual(access.token, try AccountSignIn().grant(valid).0.token)
        XCTAssertNotEqual(login.url, AccountSignIn().url)
        XCTAssertFalse(login.url.absoluteString.contains(access.token))
        for invalid in ["https://signed-in" + query, "agentpulse://wrong" + query,
                        "agentpulse://signed-in" + query + "&code=" + value, "agentpulse://signed-in?code=x"] {
            XCTAssertThrowsError(try login.grant(URL(string: invalid)!))
        }
    }

    func testSavedAccountCannotBeImportedAsPairingFile() throws {
        let access = AccountAccess(account: value, token: value)
        let key = Data(repeating: 55, count: 32)
        let config = Pairing(endpoint: access.socket, token: value, key: key)
        let bytes = try JSONEncoder().encode(config)
        XCTAssertThrowsError(try Pairing.load(bytes))
        XCTAssertEqual(try Pairing.load(bytes, allowAccount: true).accountAccess?.deviceID, access.deviceID)
        let other = Pairing(endpoint: URL(string: "wss://other.workers.dev/v2/\(value)/sync")!, token: value, key: key)
        XCTAssertThrowsError(try Pairing.load(JSONEncoder().encode(other), allowAccount: true))
    }

    func testDeviceKeyTransfer() throws {
        let receiver = AccountAccess(account: value, token: value)
        let sender = AccountAccess(account: value, token: String(repeating: "b", count: 43))
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let encoded = privateKey.publicKey.rawRepresentation.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let device = AccountDevice(id: receiver.deviceID, name: "Test Mac", pending: true, publicKey: encoded)
        let key = Data(repeating: 42, count: 32)
        let envelope = try sender.wrap(key, for: device)
        XCTAssertEqual(envelope.count, 123)
        XCTAssertEqual(try receiver.unwrap(envelope, using: privateKey), key)
        XCTAssertThrowsError(try sender.unwrap(envelope, using: privateKey))
        XCTAssertThrowsError(try receiver.unwrap(envelope, using: .init()))
    }
}
