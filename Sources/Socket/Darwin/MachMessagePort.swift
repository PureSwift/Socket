#if canImport(Darwin) && canImport(SystemPackage)
import Foundation
import Darwin.Mach
import Dispatch
import SystemPackage

/// An error from a Mach message operation, distinct from a POSIX socket error.
public enum MachMessageError: Error, Equatable, Sendable {
    case kernel(kern_return_t)
    case closed
    case busy
    case invalidSize
    case messageTooLarge(required: Int)
    case complexMessageUnsupported
}

/// A simple Mach message carrying an identifier and inline bytes.
/// Mach rounds the transmitted size to four bytes; received payloads include
/// any zero padding. Port and out-of-line memory descriptors are not exposed.
public struct MachMessage: Equatable, Sendable {
    public let id: mach_msg_id_t
    public let data: Data

    public init(id: mach_msg_id_t, data: Data) {
        self.id = id
        self.data = data
    }

    /// Send through a borrowed send right without consuming its ownership.
    /// The operation is nonblocking and reports a full queue as a kernel error.
    public func send(using right: borrowing Mach.Port<Mach.SendRight>) throws {
        let headerSize = MemoryLayout<mach_msg_header_t>.size
        guard data.count <= 16 * 1024 * 1024 else { throw MachMessageError.invalidSize }
        let size = (headerSize + data.count + 3) & ~3
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<mach_msg_header_t>.alignment)
        defer { storage.deallocate() }
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let header = storage.bindMemory(to: mach_msg_header_t.self, capacity: 1)
        header.pointee.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND)
        header.pointee.msgh_size = mach_msg_size_t(size)
        header.pointee.msgh_id = id
        data.withUnsafeBytes { bytes in
            if let baseAddress = bytes.baseAddress { storage.advanced(by: headerSize).copyMemory(from: baseAddress, byteCount: bytes.count) }
        }
        let status = right.withBorrowedName { name in
            header.pointee.msgh_remote_port = name
            return mach_msg(header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, mach_msg_size_t(size), 0, mach_port_t(MACH_PORT_NULL), 0, mach_port_t(MACH_PORT_NULL))
        }
        guard status == MACH_MSG_SUCCESS else { throw MachMessageError.kernel(status) }
    }
}

/// Keeps the receive right alive while an asynchronous readiness source is
/// being cancelled. The only mutable state is the receiving actor's state.
private final class ReceiveRightStorage: @unchecked Sendable {
    let right: Mach.Port<Mach.ReceiveRight>
    init(_ right: consuming Mach.Port<Mach.ReceiveRight>) { self.right = consume right }
}

/// An asynchronously readable Mach receive right. Uses kernel wakeups rather
/// than polling, and uses Swift System to own the underlying receive right.
public actor MachMessagePort {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
        let source: DispatchSourceMachReceive
    }
    private var storage: ReceiveRightStorage?
    private var waiter: Waiter?
    private var receiving = false

    /// Allocate a new receive right.
    public init() throws {
        var name: mach_port_name_t = 0
        let status = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &name)
        guard status == KERN_SUCCESS else { throw MachMessageError.kernel(status) }
        storage = ReceiveRightStorage(Mach.Port<Mach.ReceiveRight>(name: name))
    }

    /// Adopt an existing owned right, such as an IOKit notification port.
    public init(receiveRight: consuming Mach.Port<Mach.ReceiveRight>) {
        self.storage = ReceiveRightStorage(consume receiveRight)
    }

    /// Create an independently owned send right for this receive port.
    public func makeSendRight() throws -> sending Mach.Port<Mach.SendRight> {
        guard let storage else { throw MachMessageError.closed }
        return storage.right.makeSendRight()
    }

    /// Wait until a Mach message is received. At most one receive may be active.
    /// Task cancellation interrupts the wait without destroying the receive right.
    public func receive(maximumPayloadSize: Int = 65_536) async throws -> MachMessage {
        guard !receiving else { throw MachMessageError.busy }
        guard maximumPayloadSize >= 0, maximumPayloadSize <= 16 * 1024 * 1024 else { throw MachMessageError.invalidSize }
        receiving = true
        defer { receiving = false }
        while true {
            try Task.checkCancellation()
            guard let storage else { throw MachMessageError.closed }
            if let message = try read(storage: storage, maximumPayloadSize: maximumPayloadSize) { return message }
            try await waitForReadiness(storage)
        }
    }

    /// Wait for a receive notification without consuming a message. Callers
    /// that drain a queue themselves can use this as a readiness primitive.
    public func waitForMessage() async throws {
        guard !receiving else { throw MachMessageError.busy }
        guard let storage else { throw MachMessageError.closed }
        receiving = true
        defer { receiving = false }
        try await waitForReadiness(storage)
    }

    /// Borrow the receive name for non-consuming registration with another API.
    public func withBorrowedName<T: Sendable>(_ body: @Sendable (mach_port_name_t) -> T) throws -> T {
        guard let storage else { throw MachMessageError.closed }
        return storage.right.withBorrowedName(body: body)
    }

    /// End any pending receive and release the owned Mach right.
    public func close() {
        if let waiter { finish(waiter.id, result: .failure(MachMessageError.closed)) }
        storage = nil
    }

    private func waitForReadiness(_ storage: ReceiveRightStorage) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                let source = storage.right.withBorrowedName { DispatchSource.makeMachReceiveSource(port: $0) }
                // The right must outlive cancellation of the dispatch source.
                source.setCancelHandler { _ = storage }
                source.setEventHandler { @Sendable [weak self] in
                    guard let self else { return }
                    Task { await self.finish(id, result: .success(())) }
                }
                waiter = Waiter(id: id, continuation: continuation, source: source)
                source.resume()
            }
        } onCancel: { Task { await self.finish(id, result: .failure(CancellationError())) } }
    }

    private func finish(_ id: UUID, result: Result<Void, any Error>) {
        guard let waiter, waiter.id == id else { return }
        self.waiter = nil
        waiter.source.cancel()
        waiter.continuation.resume(with: result)
    }

    private func read(storage: ReceiveRightStorage, maximumPayloadSize: Int) throws -> MachMessage? {
        let headerSize = MemoryLayout<mach_msg_header_t>.size
        let messageSize = (headerSize + maximumPayloadSize + 3) & ~3
        let capacity = messageSize + MemoryLayout<mach_msg_trailer_t>.size
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<mach_msg_header_t>.alignment)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: capacity)
        let header = buffer.bindMemory(to: mach_msg_header_t.self, capacity: 1)
        let status = storage.right.withBorrowedName { name in
            mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | MACH_RCV_LARGE, 0, mach_msg_size_t(capacity), name, 0, mach_port_t(MACH_PORT_NULL))
        }
        if status == MACH_RCV_TIMED_OUT { return nil }
        if status == MACH_RCV_TOO_LARGE { throw MachMessageError.messageTooLarge(required: Int(header.pointee.msgh_size) - headerSize) }
        guard status == MACH_MSG_SUCCESS else { throw MachMessageError.kernel(status) }
        defer { mach_msg_destroy(header) }
        guard header.pointee.msgh_bits & mach_msg_bits_t(MACH_MSGH_BITS_COMPLEX) == 0 else { throw MachMessageError.complexMessageUnsupported }
        let size = Int(header.pointee.msgh_size)
        guard size >= headerSize, size <= messageSize else { throw MachMessageError.messageTooLarge(required: max(0, size - headerSize)) }
        return MachMessage(id: header.pointee.msgh_id, data: Data(bytes: buffer.advanced(by: headerSize), count: size - headerSize))
    }
}
#endif
