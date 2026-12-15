//
//  URLExtensionsTests.swift
//  SwiduxTests
//
//  Public API and concurrency coverage for `URL.init(static:)`.
//

import Foundation
import Swidux
import Testing

@Suite("URL(static:)")
struct URLExtensionsTests {
    @Test("Constructs valid URLs from compile-time literals")
    func constructsValidURLs() throws {
        let https = URL(static: "https://example.com/killswitch.json")
        let expectedHTTPS = try #require(URL(string: "https://example.com/killswitch.json"))
        #expect(https == expectedHTTPS)

        let appStore = URL(static: "itms-apps://apps.apple.com/account/subscriptions")
        let expectedAppStore = try #require(URL(string: "itms-apps://apps.apple.com/account/subscriptions"))
        #expect(appStore == expectedAppStore)

        let withQueryAndFragment = URL(static: "https://example.com/path?a=1&b=two#frag")
        let expectedQueryAndFragment = try #require(URL(string: "https://example.com/path?a=1&b=two#frag"))
        #expect(withQueryAndFragment == expectedQueryAndFragment)
    }

    @Test("Is nonisolated and usable from @concurrent tasks")
    func worksFromNonisolatedAndConcurrentContexts() async {
        nonisolated func buildURL() -> URL {
            URL(static: "https://example.com/nonisolated")
        }

        let fromSync = buildURL()
        let fromConcurrent = await Task { @concurrent in
            URL(static: "https://example.com/nonisolated")
        }.value

        #expect(fromSync == fromConcurrent)
    }
}
