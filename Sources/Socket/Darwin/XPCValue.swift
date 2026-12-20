#if os(macOS) && canImport(XPC)
import Foundation
import XPC

/// A value in a native XPC dictionary. The Swift representation owns its
/// data independently of the mutable, reference-counted XPC objects.
public indirect enum XPCMessageValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int64(Int64)
    case uint64(UInt64)
    case double(Double)
    case string(String)
    case data(Data)
    case dateNanoseconds(Int64)
    case uuid(UUID)
    case array([XPCMessageValue])
    case dictionary(XPCMessageDictionary)
}

/// Typed values supported by the XPC dictionary transport.
public struct XPCMessageDictionary: Equatable, Sendable, ExpressibleByDictionaryLiteral {
    public var values: [String: XPCMessageValue]

    public init(_ values: [String: XPCMessageValue] = [:]) { self.values = values }
    public init(dictionaryLiteral elements: (String, XPCMessageValue)...) { self.values = Dictionary(elements, uniquingKeysWith: { _, last in last }) }
    public subscript(_ key: String) -> XPCMessageValue? {
        get { values[key] }
        set { values[key] = newValue }
    }
}

/// Failures from the XPC transport and its bounded message codec.
public enum XPCTransportError: Error, Equatable, Sendable {
    case closed
    case interrupted
    case invalidated
    case malformedMessage
    case unsupportedValue
    case messageTooLarge
    case noReply
    case timedOut
    case invalidTimeout
    case busy
    case invalidService
    case listenerNotStarted
}

private final class XPCValueBudget {
    private var values = 4_096
    private var bytes = 16 * 1024 * 1024
    func consume(depth: Int, bytes count: Int = 0) throws {
        guard depth <= 32, values > 0, count >= 0, count <= bytes else { throw XPCTransportError.messageTooLarge }
        values -= 1
        bytes -= count
    }
}

extension XPCMessageDictionary {
    func encode() throws -> xpc_object_t { try XPCCodec.encode(.dictionary(self), budget: XPCValueBudget(), depth: 0) }

    static func decode(_ object: xpc_object_t) throws -> XPCMessageDictionary {
        guard case .dictionary(let value) = try XPCCodec.decode(object, budget: XPCValueBudget(), depth: 0) else { throw XPCTransportError.malformedMessage }
        return value
    }

    func populate(_ reply: xpc_object_t) throws {
        let encoded = try encode()
        xpc_dictionary_apply(encoded) { key, value in
            xpc_dictionary_set_value(reply, key, value)
            return true
        }
    }
}

private enum XPCCodec {
    static func encode(_ value: XPCMessageValue, budget: XPCValueBudget, depth: Int) throws -> xpc_object_t {
        try budget.consume(depth: depth)
        switch value {
        case .null: return xpc_null_create()
        case .bool(let value): return xpc_bool_create(value)
        case .int64(let value): return xpc_int64_create(value)
        case .uint64(let value): return xpc_uint64_create(value)
        case .double(let value): return xpc_double_create(value)
        case .string(let value):
            try budget.consume(depth: depth, bytes: value.utf8.count)
            guard !value.utf8.contains(0) else { throw XPCTransportError.malformedMessage }
            return xpc_string_create(value)
        case .data(let value):
            try budget.consume(depth: depth, bytes: value.count)
            return value.withUnsafeBytes { xpc_data_create($0.baseAddress, $0.count) }
        case .dateNanoseconds(let value): return xpc_date_create(value)
        case .uuid(let value):
            var raw = value.uuid
            return withUnsafeBytes(of: &raw) { xpc_uuid_create($0.bindMemory(to: UInt8.self).baseAddress!) }
        case .array(let values):
            let array = xpc_array_create(nil, 0)
            for value in values { xpc_array_append_value(array, try encode(value, budget: budget, depth: depth + 1)) }
            return array
        case .dictionary(let dictionary):
            let object = xpc_dictionary_create(nil, nil, 0)
            for (key, value) in dictionary.values {
                try budget.consume(depth: depth, bytes: key.utf8.count)
                guard !key.utf8.contains(0) else { throw XPCTransportError.malformedMessage }
                xpc_dictionary_set_value(object, key, try encode(value, budget: budget, depth: depth + 1))
            }
            return object
        }
    }

    static func decode(_ object: xpc_object_t, budget: XPCValueBudget, depth: Int) throws -> XPCMessageValue {
        try budget.consume(depth: depth)
        let type = xpc_get_type(object)
        if type == XPC_TYPE_NULL { return .null }
        if type == XPC_TYPE_BOOL { return .bool(xpc_bool_get_value(object)) }
        if type == XPC_TYPE_INT64 { return .int64(xpc_int64_get_value(object)) }
        if type == XPC_TYPE_UINT64 { return .uint64(xpc_uint64_get_value(object)) }
        if type == XPC_TYPE_DOUBLE { return .double(xpc_double_get_value(object)) }
        if type == XPC_TYPE_STRING {
            try budget.consume(depth: depth, bytes: xpc_string_get_length(object))
            guard let chars = xpc_string_get_string_ptr(object), let value = String(validatingCString: chars) else { throw XPCTransportError.malformedMessage }
            return .string(value)
        }
        if type == XPC_TYPE_DATA {
            let count = xpc_data_get_length(object)
            try budget.consume(depth: depth, bytes: count)
            if count == 0 { return .data(Data()) }
            guard let bytes = xpc_data_get_bytes_ptr(object) else { throw XPCTransportError.malformedMessage }
            return .data(Data(bytes: bytes, count: count))
        }
        if type == XPC_TYPE_DATE { return .dateNanoseconds(xpc_date_get_value(object)) }
        if type == XPC_TYPE_UUID {
            guard let bytes = xpc_uuid_get_bytes(object) else { throw XPCTransportError.malformedMessage }
            return .uuid(UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                   bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])))
        }
        if type == XPC_TYPE_ARRAY {
            var values: [XPCMessageValue] = []
            for index in 0..<xpc_array_get_count(object) {
                let value = xpc_array_get_value(object, index)
                values.append(try decode(value, budget: budget, depth: depth + 1))
            }
            return .array(values)
        }
        if type == XPC_TYPE_DICTIONARY {
            var values: [String: XPCMessageValue] = [:]
            var failure: (any Error)?
            xpc_dictionary_apply(object) { key, value in
                do {
                    guard let key = String(validatingCString: key) else { throw XPCTransportError.malformedMessage }
                    try budget.consume(depth: depth, bytes: key.utf8.count)
                    values[key] = try decode(value, budget: budget, depth: depth + 1)
                    return true
                } catch { failure = error; return false }
            }
            if let failure { throw failure }
            return .dictionary(XPCMessageDictionary(values))
        }
        throw XPCTransportError.unsupportedValue
    }
}
#endif
