#if canImport(Darwin) && canImport(SystemPackage)
import Foundation
import XCTest
@testable import Socket

final class MachMessageTests: XCTestCase {
    func testSendReceiveAndClose() async throws {
        let port = try MachMessagePort()
        let sender = try await port.makeSendRight()
        let message = MachMessage(id: 42, data: Data([1, 2, 3, 4]))
        try message.send(using: sender)
        let received = try await port.receive()
        XCTAssertEqual(received, message)
        await port.close()
        do { _ = try await port.receive(); XCTFail("Closed port accepted a receive") }
        catch let error as MachMessageError { XCTAssertEqual(error, .closed) }
    }

    func testReadinessAndOversizedMessageCanBeRetried() async throws {
        let port = try MachMessagePort()
        let sender = try await port.makeSendRight()
        async let ready: Void = port.waitForMessage()
        let message = MachMessage(id: 11, data: Data(repeating: 0x42, count: 64))
        try message.send(using: sender)
        try await ready
        do { _ = try await port.receive(maximumPayloadSize: 4); XCTFail("Oversized message was accepted") }
        catch let error as MachMessageError { XCTAssertEqual(error, .messageTooLarge(required: 64)) }
        let received = try await port.receive(maximumPayloadSize: 64)
        XCTAssertEqual(received, message)
        await port.close()
    }

    func testReceiveWakeupAndCancellation() async throws {
        let port = try MachMessagePort()
        let sender = try await port.makeSendRight()
        let pending = Task { try await port.receive() }
        try await Task.sleep(nanoseconds: 10_000_000)
        let message = MachMessage(id: 7, data: Data([5, 6, 7, 8]))
        try message.send(using: sender)
        let received = try await pending.value
        XCTAssertEqual(received, message)
        let cancelled = Task { try await port.receive() }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled receive succeeded") }
        catch is CancellationError { }
        try message.send(using: sender)
        let afterCancellation = try await port.receive()
        XCTAssertEqual(afterCancellation, message)
        await port.close()
    }
}
#endif
