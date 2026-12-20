#if os(macOS) && canImport(XPC)
import Foundation
import Dispatch
import XPC

/// ARC retains the opaque object while it crosses the native callback queue.
/// The connection actor is the only consumer of mutable incoming dictionaries.
final class NativeXPCObject: @unchecked Sendable {
    let object: xpc_object_t
    var replied = false // confined to the accepting connection actor
    init(_ object: xpc_object_t) { self.object = object }
}

/// An endpoint for an anonymous XPC listener.
public struct XPCTransportEndpoint: Sendable {
    fileprivate let raw: NativeXPCObject
}

/// An incoming message keeps its native reply context intact independently of
/// the decoded Swift value dictionary.
public struct XPCIncomingMessage: Sendable {
    public let dictionary: XPCMessageDictionary
    fileprivate let raw: NativeXPCObject
    fileprivate let connectionID: UUID
}

/// Messages and lifecycle changes delivered by an XPC connection.
public enum XPCTransportEvent: Sendable {
    case message(XPCIncomingMessage)
    case interrupted
    case invalidated
    case error(XPCTransportError)
}

/// A native XPC connection with structured requests and asynchronous events.
/// The transport retains the launchd and kernel-authenticated XPC semantics.
public actor XPCTransportConnection {
    private struct Pending: Sendable {
        let continuation: CheckedContinuation<XPCMessageDictionary, any Error>
        let timeout: Task<Void, Never>
    }
    private let raw: NativeXPCObject
    private let id = UUID()
    private var started = false
    private var closed = false
    private var pending: [UUID: Pending] = [:]
    private var eventsContinuation: AsyncStream<XPCTransportEvent>.Continuation?
    private var receiver: Task<Void, Never>?

    /// Connect to a launchd Mach service.
    public init(machService: String) throws {
        guard !machService.isEmpty, !machService.utf8.contains(0) else { throw XPCTransportError.invalidService }
        raw = NativeXPCObject(xpc_connection_create_mach_service(machService, nil, 0))
    }

    /// Connect to an anonymous listener endpoint.
    public init(endpoint: XPCTransportEndpoint) {
        raw = NativeXPCObject(xpc_connection_create_from_endpoint(endpoint.raw.object))
    }

    init(accepted connection: NativeXPCObject) { raw = connection }

    deinit {
        receiver?.cancel()
        if !closed {
            if !started {
                xpc_connection_set_event_handler(raw.object) { _ in }
                xpc_connection_resume(raw.object)
            }
            xpc_connection_cancel(raw.object)
        }
        eventsContinuation?.finish()
    }

    /// Effective user and process identifiers supplied by the XPC connection.
    public var effectiveUserID: uid_t { xpc_connection_get_euid(raw.object) }
    public var processID: pid_t { xpc_connection_get_pid(raw.object) }

    /// Subscribe once per connection to unsolicited messages and lifecycle events.
    public func events() -> AsyncStream<XPCTransportEvent> {
        eventsContinuation?.finish()
        let (stream, continuation) = AsyncStream.makeStream(of: XPCTransportEvent.self, bufferingPolicy: .bufferingOldest(256))
        if closed { continuation.finish(); return stream }
        eventsContinuation = continuation
        start()
        return stream
    }

    /// Send a one-way dictionary.
    public func send(_ dictionary: XPCMessageDictionary) throws {
        guard !closed else { throw XPCTransportError.closed }
        start()
        xpc_connection_send_message(raw.object, try dictionary.encode())
    }

    /// Send a dictionary and await its native XPC reply. Cancellation terminates
    /// the local wait; an application protocol may additionally cancel remote work.
    public func request(_ dictionary: XPCMessageDictionary, timeout: TimeInterval = 30) async throws -> XPCMessageDictionary {
        guard !closed else { throw XPCTransportError.closed }
        guard pending.count < 256 else { throw XPCTransportError.busy }
        guard timeout.isFinite, timeout >= 0, timeout < Double(UInt64.max) / 1_000_000_000 else { throw XPCTransportError.invalidTimeout }
        let nanoseconds = UInt64(timeout * 1_000_000_000)
        start()
        let message = try dictionary.encode()
        let identifier = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                let timer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
                    await self?.finish(identifier, result: .failure(XPCTransportError.timedOut))
                }
                pending[identifier] = Pending(continuation: continuation, timeout: timer)
                xpc_connection_send_message_with_reply(raw.object, message, nil) { @Sendable [weak self] reply in
                    let result = Result<XPCMessageDictionary, any Error> { try Self.decodeReply(reply) }
                    // Results contain only owned Swift values, never borrowed XPC objects.
                    guard let self else { return }
                    Task { await self.finish(identifier, result: result) }
                }
            }
        } onCancel: { Task { await self.finish(identifier, result: .failure(CancellationError())) } }
    }

    /// Reply to a request received on this same connection.
    public func reply(to incoming: XPCIncomingMessage, with dictionary: XPCMessageDictionary) throws {
        guard !closed else { throw XPCTransportError.closed }
        guard incoming.connectionID == id, !incoming.raw.replied, let reply = xpc_dictionary_create_reply(incoming.raw.object) else { throw XPCTransportError.noReply }
        try dictionary.populate(reply)
        incoming.raw.replied = true
        xpc_connection_send_message(raw.object, reply)
    }

    private func start() {
        guard !started else { return }
        started = true
        let (stream, queue) = AsyncStream.makeStream(of: NativeXPCObject.self, bufferingPolicy: .bufferingOldest(256))
        xpc_connection_set_event_handler(raw.object) { @Sendable event in
            if case .dropped = queue.yield(NativeXPCObject(event)) { queue.finish() }
            if xpc_equal(event, XPC_ERROR_CONNECTION_INVALID) { queue.finish() }
        }
        receiver = Task { [weak self] in
            for await event in stream { await self?.receive(event) }
            await self?.close()
        }
        xpc_connection_resume(raw.object)
    }

    private func receive(_ event: NativeXPCObject) {
        guard !closed else { return }
        let object = event.object
        if xpc_equal(object, XPC_ERROR_CONNECTION_INTERRUPTED) { publish(.interrupted); return }
        if xpc_equal(object, XPC_ERROR_CONNECTION_INVALID) { publish(.invalidated); close(); return }
        do {
            let message = XPCIncomingMessage(dictionary: try XPCMessageDictionary.decode(object), raw: event, connectionID: id)
            publish(.message(message))
        } catch let error as XPCTransportError { publish(.error(error)) }
        catch { publish(.error(.malformedMessage)) }
    }

    private func publish(_ event: XPCTransportEvent) {
        if let eventsContinuation, case .dropped = eventsContinuation.yield(event) { close() }
    }

    private static func decodeReply(_ reply: xpc_object_t) throws -> XPCMessageDictionary {
        if xpc_equal(reply, XPC_ERROR_CONNECTION_INTERRUPTED) { throw XPCTransportError.interrupted }
        if xpc_equal(reply, XPC_ERROR_CONNECTION_INVALID) { throw XPCTransportError.invalidated }
        return try XPCMessageDictionary.decode(reply)
    }

    private func finish(_ identifier: UUID, result: Result<XPCMessageDictionary, any Error>) {
        guard let operation = pending.removeValue(forKey: identifier) else { return }
        operation.timeout.cancel()
        operation.continuation.resume(with: result)
    }

    /// Cancel pending requests and end the event stream.
    public func close() {
        guard !closed else { return }
        closed = true
        receiver?.cancel()
        receiver = nil
        if !started {
            xpc_connection_set_event_handler(raw.object) { _ in }
            xpc_connection_resume(raw.object)
        }
        xpc_connection_cancel(raw.object)
        for operation in pending.values { operation.timeout.cancel(); operation.continuation.resume(throwing: XPCTransportError.closed) }
        pending.removeAll()
        eventsContinuation?.finish()
        eventsContinuation = nil
    }
}

/// A launchd or anonymous native XPC listener producing independent peers.
public actor XPCTransportListener {
    private let raw: NativeXPCObject
    private let anonymous: Bool
    private var started = false
    private var closed = false
    private var continuation: AsyncStream<XPCTransportConnection>.Continuation?

    /// Create an anonymous listener for endpoint-based connections.
    public init() {
        raw = NativeXPCObject(xpc_connection_create(nil, nil))
        anonymous = true
    }

    /// Create the listener for a Mach service registered with launchd.
    public init(machService: String) throws {
        guard !machService.isEmpty, !machService.utf8.contains(0) else { throw XPCTransportError.invalidService }
        raw = NativeXPCObject(xpc_connection_create_mach_service(machService, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER)))
        anonymous = false
    }

    deinit {
        if !closed {
            if !started {
                xpc_connection_set_event_handler(raw.object) { _ in }
                xpc_connection_resume(raw.object)
            }
            xpc_connection_cancel(raw.object)
        }
        continuation?.finish()
    }

    /// Begin listening and obtain an asynchronous stream of accepted connections.
    public func connections() -> AsyncStream<XPCTransportConnection> {
        let (stream, continuation) = AsyncStream.makeStream(of: XPCTransportConnection.self, bufferingPolicy: .bufferingOldest(64))
        guard !closed, !started else { continuation.finish(); return stream }
        self.continuation = continuation
        started = true
        xpc_connection_set_event_handler(raw.object) { @Sendable event in
            guard xpc_get_type(event) == XPC_TYPE_CONNECTION else {
                if xpc_equal(event, XPC_ERROR_CONNECTION_INVALID) { continuation.finish() }
                return
            }
            let peer = XPCTransportConnection(accepted: NativeXPCObject(event))
            switch continuation.yield(peer) {
            case .dropped, .terminated:
                Task { await peer.close() }
            default: break
            }
        }
        xpc_connection_resume(raw.object)
        return stream
    }

    /// Export an endpoint from a running anonymous listener.
    public func endpoint() throws -> XPCTransportEndpoint {
        guard started, !closed, anonymous else { throw XPCTransportError.listenerNotStarted }
        return XPCTransportEndpoint(raw: NativeXPCObject(xpc_endpoint_create(raw.object)))
    }

    /// Stop accepting new peers. Previously accepted connections are independent.
    public func close() {
        guard !closed else { return }
        closed = true
        if !started {
            xpc_connection_set_event_handler(raw.object) { _ in }
            xpc_connection_resume(raw.object)
        }
        xpc_connection_cancel(raw.object)
        continuation?.finish()
        continuation = nil
    }
}
#endif
