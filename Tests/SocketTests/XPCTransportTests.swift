#if os(macOS) && canImport(XPC)
import Foundation
import XCTest
@testable import Socket

final class XPCTransportTests: XCTestCase {
    func testDictionaryRoundTrip() throws {
        let message: XPCMessageDictionary = ["name": .string("Bluetooth"), "value": .data(Data([0, 1, 255])), "nested": .array([.bool(true), .int64(-1), .uuid(UUID())]), "date": .dateNanoseconds(1234)]
        XCTAssertEqual(try XPCMessageDictionary.decode(message.encode()), message)
    }

    func testAnonymousNativeRequestAndReply() async throws {
        let listener = XPCTransportListener()
        let connections = await listener.connections()
        let endpoint = try await listener.endpoint()
        let client = XPCTransportConnection(endpoint: endpoint)
        async let response = client.request(["request": .uint64(7)])
        var peers = connections.makeAsyncIterator()
        let peer = await peers.next()
        guard let server = peer else { XCTFail("No accepted connection"); return }
        let events = await server.events()
        var received = events.makeAsyncIterator()
        guard case .message(let incoming)? = await received.next() else { XCTFail("No request"); return }
        XCTAssertEqual(incoming.dictionary["request"], .uint64(7))
        try await server.reply(to: incoming, with: ["reply": .data(Data([1, 2, 3]))])
        do {
            try await server.reply(to: incoming, with: [:])
            XCTFail("Duplicate reply accepted")
        } catch let error as XPCTransportError {
            XCTAssertEqual(error, .noReply)
        }
        let result = try await response
        XCTAssertEqual(result["reply"], .data(Data([1, 2, 3])))
        await client.close()
        await server.close()
        await listener.close()
    }
    func testRequestTimeout() async throws {
        let listener = XPCTransportListener()
        let connections = await listener.connections()
        let client = XPCTransportConnection(endpoint: try await listener.endpoint())
        let request = Task { try await client.request(["request": .bool(true)], timeout: 0.05) }
        var peers = connections.makeAsyncIterator()
        guard let server = await peers.next() else { XCTFail("No accepted connection"); return }
        let events = await server.events()
        var received = events.makeAsyncIterator()
        guard case .message(let incoming)? = await received.next() else { XCTFail("No request"); return }
        do {
            _ = try await request.value
            XCTFail("Request did not time out")
        } catch let error as XPCTransportError {
            XCTAssertEqual(error, .timedOut)
        }
        try await server.reply(to: incoming, with: [:])
        await client.close()
        await server.close()
        await listener.close()
    }
}
#endif
