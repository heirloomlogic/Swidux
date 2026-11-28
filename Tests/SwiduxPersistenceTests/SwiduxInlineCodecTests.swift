//
//  SwiduxInlineCodecTests.swift
//  SwiduxPersistenceTests
//

import Foundation
import Testing

@testable import SwiduxPersistence

@Suite("SwiduxInlineCodec")
struct SwiduxInlineCodecTests {
    private struct Payload: Codable, Equatable {
        var value: Int
    }

    @Test("decodes a valid blob")
    func decodesValidBlob() throws {
        let data = try JSONEncoder().encode(Payload(value: 7))
        let decoded = try SwiduxInlineCodec.decode(
            Payload.self, from: data, decoder: JSONDecoder(), model: "TestModel", property: "payload"
        )
        #expect(decoded == Payload(value: 7))
    }

    @Test("empty data is a quiet nil — the CloudKit column default")
    func emptyDataIsNil() throws {
        let decoded = try SwiduxInlineCodec.decode(
            Payload.self, from: Data(), decoder: JSONDecoder(), model: "TestModel", property: "payload"
        )
        #expect(decoded == nil)
    }

    @Test("an undecodable non-empty blob throws instead of replacing data with a default")
    func undecodableBlobThrows() {
        #expect(throws: DecodingError.self) {
            try SwiduxInlineCodec.decode(
                Payload.self, from: Data("garbage".utf8), decoder: JSONDecoder(),
                model: "TestModel", property: "payload")
        }
    }

    @Test("payloads exceeding maxBytes are rejected before decoding")
    func oversizedBlobThrows() throws {
        let data = try JSONEncoder().encode(Payload(value: 7))
        #expect(
            try SwiduxInlineCodec.decode(
                Payload.self, from: data, decoder: JSONDecoder(),
                model: "TestModel", property: "payload", maxBytes: data.count) == Payload(value: 7)
        )
        #expect(throws: DecodingError.self) {
            try SwiduxInlineCodec.decode(
                Payload.self, from: data, decoder: JSONDecoder(),
                model: "TestModel", property: "payload", maxBytes: data.count - 1)
        }
        let overDefaultLimit = Data(repeating: 0x20, count: 10_000_001)
        #expect(throws: DecodingError.self) {
            try SwiduxInlineCodec.decode(
                Payload.self, from: overDefaultLimit, decoder: JSONDecoder(),
                model: "TestModel", property: "payload")
        }
    }
}
