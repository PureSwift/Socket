import Foundation
import Testing
#if canImport(System) && !canImport(Darwin)
import System
#else
import SystemPackage
#endif
import Logging
@testable import Socket

// a socket test that blocks forever should fail, not run out the job timeout
@Suite("Socket Tests", .timeLimit(.minutes(1)))
struct SocketTests {
    
    static let logger = Logger(label: "logger") { label in
        var handler = StreamLogHandler.standardOutput(label: label)
        // handler.logLevel = .debug
        return handler
    }
    
    #if os(Linux)
    @Test("Unix Socket Communication")
    func testUnixSocket() async throws {
        // each socket needs its own path, a bound path cannot be shared,
        // and a unique name avoids colliding with a file left by an earlier run
        let name = UUID().uuidString.prefix(8)
        let addressA = UnixSocketAddress(path: FilePath("/tmp/testsocket-a-\(name).sock"))
        let addressB = UnixSocketAddress(path: FilePath("/tmp/testsocket-b-\(name).sock"))
        Self.logger.info("Using paths \(addressA.path.description) and \(addressB.path.description)")
        defer {
            try? FileManager.default.removeItem(atPath: addressA.path.description)
            try? FileManager.default.removeItem(atPath: addressB.path.description)
        }
        let socketA = try await Socket(
            UnixProtocol.raw
        )
        Self.logger.info("Created socket A")
        try socketA.fileDescriptor.bind(addressA)
        defer { Task { await socketA.close() } }

        let socketB = try await Socket(
            UnixProtocol.raw
        )
        Self.logger.info("Created socket B")
        try socketB.fileDescriptor.bind(addressB)
        defer { Task { await socketB.close() } }

        let data = Data("Test \(UUID())".utf8)

        // unconnected datagram sockets must name their destination
        try await socketA.sendMessage(data, to: addressB)
        Self.logger.info("Socket A sent data")
        let read = try await socketB.read(data.count)
        Self.logger.info("Socket B read data")
        #expect(data == read)
    }
    #endif
    
    @Test("IPv4 TCP Socket Communication")
    func testIPv4TCPSocket() async throws {
        // let the kernel assign a free port, a hardcoded one may already be taken
        let address = IPv4SocketAddress(address: .any, port: 0)
        let data = Data("Test \(UUID())".utf8)
        let server = try await Socket(
            IPv4Protocol.tcp,
            bind: address
        )
        let serverAddress = try server.fileDescriptor.address(IPv4SocketAddress.self)
        Self.logger.info("Using port \(serverAddress.port)")
        let destination = IPv4SocketAddress(address: .loopback, port: serverAddress.port)
        #expect(serverAddress.port != 0)
        Self.logger.info("Server: Created server socket \(server.fileDescriptor)")
        // listen before the client connects, otherwise the connection is refused
        try await server.listen()
        let newConnectionTask = Task {
            Self.logger.info("Server: Waiting on incoming connection")
            let newConnection = try await server.accept()
            Self.logger.info("Server: Got incoming connection \(newConnection.fileDescriptor)")
            #expect(try newConnection.fileDescriptor.address(IPv4SocketAddress.self).address.rawValue == "127.0.0.1")
            let eventsTask = Task {
                var events = [Socket.Event]()
                for try await event in newConnection.event {
                    events.append(event)
                    Self.logger.info("Server Connection: \(event)")
                }
                return events
            }
            try await Task.sleep(nanoseconds: 10_000_000)
            let _ = try await newConnection.write(data)
            Self.logger.info("Server: Wrote outgoing data")
            // close once the client is done, waiting on the peer to disconnect
            // only ends the stream on platforms that report end of file as a hangup
            try await Task.sleep(nanoseconds: 2_500_000_000)
            await newConnection.close()
            return try await eventsTask.value
        }
        let serverEventsTask = Task {
            var events = [Socket.Event]()
            for try await event in server.event {
                events.append(event)
                Self.logger.info("Server: \(event)")
            }
            return events
        }
        
        let client = try await Socket(
            IPv4Protocol.tcp
        )
        let clientEventsTask = Task {
            var events = [Socket.Event]()
            for try await event in client.event {
                events.append(event)
                Self.logger.info("Client: \(event)")
            }
            return events
        }
        #expect(try client.fileDescriptor.address(IPv4SocketAddress.self).address == .any)
        Self.logger.info("Client: Created client socket \(client.fileDescriptor)")
        
        Self.logger.info("Client: Will connect to server")
        do { try await client.connect(to: destination) }
        catch Errno.socketIsConnected { }
        Self.logger.info("Client: Connected to server")
        #expect(try client.fileDescriptor.address(IPv4SocketAddress.self).address.rawValue == "127.0.0.1")
        #expect(try client.fileDescriptor.peerAddress(IPv4SocketAddress.self).address.rawValue == "127.0.0.1")
        let read = try await client.read(data.count)
        Self.logger.info("Client: Read incoming data")
        #expect(data == read)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        await client.close()
        // whether the connect notification survives the single element buffer depends on timing
        let clientEvents = try await clientEventsTask.value.filter {
            if case .connection = $0 { return false } else { return true }
        }
        // the client never writes, so it is never notified of write readiness
        expectEvents(clientEvents, in: [.read, .didRead(data.count), .close])
        await server.close()
        let serverEvents = try await serverEventsTask.value
        expectEvents(serverEvents, in: [.connection, .close])
        let newConnectionEvents = try await newConnectionTask.value
        // write readiness is only reported for the pending write
        expectEvents(newConnectionEvents, in: [.write, .didWrite(data.count), .read, .close])
    }

    /// Check the events reported for a socket, as far as the event stream guarantees them.
    ///
    /// The stream only buffers the newest event, so a consumer that falls behind misses any
    /// event that was replaced, and readiness can be reported again by a stale poll. Events
    /// must come from `expected`, with transfers in order, but only the final `close` is
    /// certain to arrive because nothing can replace it.
    private func expectEvents(
        _ events: [Socket.Event],
        in expected: [Socket.Event],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        func isReadiness(_ event: Socket.Event) -> Bool {
            switch event {
            case .connection, .read, .write:
                return true
            case .didRead, .didWrite, .error, .close:
                return false
            }
        }
        let reported = events.map { "\($0)" }
        #expect(Set(reported).isSubset(of: expected.map { "\($0)" }), "\(reported)", sourceLocation: sourceLocation)
        #expect(reported.last == "\(Socket.Event.close)", "\(reported)", sourceLocation: sourceLocation)
        var remaining = expected.filter { !isReadiness($0) }.map { "\($0)" }[...]
        let isOrdered = events.filter { !isReadiness($0) }.map { "\($0)" }.allSatisfy { event in
            guard let index = remaining.firstIndex(of: event) else {
                return false
            }
            remaining = remaining[(index + 1)...]
            return true
        }
        #expect(isOrdered, "\(reported)", sourceLocation: sourceLocation)
    }

    @Test("IPv4 UDP Socket Communication")
    func testIPv4UDPSocket() async throws {
        // let the kernel assign a free port, a hardcoded one may already be taken
        let address = IPv4SocketAddress(
            address: .any,
            port: 0
        )
        let data = Data("Test \(UUID())".utf8)

        // bind before sending, a datagram to an unbound port is dropped
        let server = try await Socket(
            IPv4Protocol.udp,
            bind: address
        )
        // datagrams are sent to loopback, `.any` is not a destination address
        let boundPort = try server.fileDescriptor.address(IPv4SocketAddress.self).port
        let serverAddress = IPv4SocketAddress(
            address: .loopback,
            port: boundPort
        )
        Self.logger.info("Server: Created server socket \(server.fileDescriptor) on port \(boundPort)")

        Task {
            defer { Task { await server.close() } }
            do {
                Self.logger.info("Server: Waiting to receive incoming message")
                let (read, clientAddress) = try await server.receiveMessage(data.count, fromAddressOf: type(of: address))
                Self.logger.info("Server: Received incoming message")
                #expect(data == read)
                
                Self.logger.info("Server: Waiting to send outgoing message")
                try await server.sendMessage(data, to: clientAddress)
                Self.logger.info("Server: Sent outgoing message")
            } catch {
                Self.logger.error("Server error: \(error)")
                Issue.record("Server error: \(error)")
            }
        }
        
        let client = try await Socket(
            IPv4Protocol.udp
        )
        defer { Task { await client.close() } }
        Self.logger.info("Client: Created client socket \(client.fileDescriptor)")
        
        Self.logger.info("Client: Waiting to send outgoing message")
        try await client.sendMessage(data, to: serverAddress)
        Self.logger.info("Client: Sent outgoing message")
        
        Self.logger.info("Client: Waiting to receive incoming message")
        let (read, _) = try await client.receiveMessage(data.count, fromAddressOf: type(of: address))
        Self.logger.info("Client: Received incoming message")
        #expect(data == read)
    }
    
    @Test("Network Interface IPv4 Enumeration")
    func testNetworkInterfaceIPv4() throws {
        let interfaces = try NetworkInterface<IPv4SocketAddress>.interfaces
        if !isRunningInCI {
            #expect(!interfaces.isEmpty)
        }
        for interface in interfaces {
            Self.logger.info("\(interface.id.index). \(interface.id.name)")
            Self.logger.info("\(interface.address.address) \(interface.address.port)")
            if let netmask = interface.netmask {
                Self.logger.info("\(netmask.address) \(netmask.port)")
            }
        }
    }
    
    @Test("Network Interface IPv6 Enumeration")
    func testNetworkInterfaceIPv6() throws {
        let interfaces = try NetworkInterface<IPv6SocketAddress>.interfaces
        if !isRunningInCI {
            #expect(!interfaces.isEmpty)
        }
        for interface in interfaces {
            Self.logger.info("\(interface.id.index). \(interface.id.name)")
            Self.logger.info("\(interface.address.address) \(interface.address.port)")
            if let netmask = interface.netmask {
                Self.logger.info("\(netmask.address) \(netmask.port)")
            }
        }
    }
    
    #if canImport(Darwin) || os(Linux)
    @Test("Network Interface Link Layer Enumeration")
    func testNetworkInterfaceLinkLayer() throws {
        let interfaces = try NetworkInterface<LinkLayerSocketAddress>.interfaces
        for interface in interfaces {
            Self.logger.info("\(interface.id.index). \(interface.id.name)")
            Self.logger.info("\(interface.address.address)")
            assert(interface.id.index == numericCast(interface.address.index))
        }
    }
    #endif
    
    @Test("IPv4 Loopback Address Byte Order Fix", .tags(.bugfix))
    func testIPv4LoopbackAddress() async throws {
        // Test the loopback address byte order issue from GitHub issue #18
        let loopback = IPv4Address.loopback
        #expect(loopback.rawValue == "127.0.0.1", "IPv4Address.loopback should return '127.0.0.1', not '1.0.0.127'")
        
        // Test that loopback is equivalent to manually constructed 127.0.0.1
        let manualLoopback = IPv4Address(127, 0, 0, 1)
        #expect(loopback == manualLoopback, "IPv4Address.loopback should equal manually constructed IPv4Address(127, 0, 0, 1)")
        
        // Test that loopback is equivalent to string-constructed address
        let stringLoopback = IPv4Address(rawValue: "127.0.0.1")!
        #expect(loopback == stringLoopback, "IPv4Address.loopback should equal string-constructed address")
        
        // Test that we can actually bind to loopback for TCP
        // This should not throw "Can't assign requested address" error
        let tcpAddress = IPv4SocketAddress(address: .loopback, port: 0)
        let tcpSocket = try await Socket(IPv4Protocol.tcp, bind: tcpAddress)
        defer { Task { await tcpSocket.close() } }
        
        // Test that we can also bind to loopback for UDP
        let udpAddress = IPv4SocketAddress(address: .loopback, port: 0)
        let udpSocket = try await Socket(IPv4Protocol.udp, bind: udpAddress)
        defer { Task { await udpSocket.close() } }
        
        // Verify the bound addresses are actually loopback
        let boundTcpAddress = try tcpSocket.fileDescriptor.address(IPv4SocketAddress.self)
        #expect(boundTcpAddress.address.rawValue == "127.0.0.1", "Bound TCP socket should be on loopback address")
        
        let boundUdpAddress = try udpSocket.fileDescriptor.address(IPv4SocketAddress.self)
        #expect(boundUdpAddress.address.rawValue == "127.0.0.1", "Bound UDP socket should be on loopback address")
    }
  
    @Test
    func tcpNoDelay() async throws {
        // Create a TCP socket
        let socket = try await Socket(IPv4Protocol.tcp)
        defer { Task { await socket.close() } }
        
        // Test setting TCP_NODELAY option
        let nodelay = TCPSocketOption.NoDelay(true)
        try socket.setOption(nodelay)
        
        // Test getting TCP_NODELAY option
        let retrievedOption = try socket[TCPSocketOption.NoDelay.self]
        #expect(retrievedOption.boolValue == true)
        
        // Test disabling TCP_NODELAY
        let disableNodelay = TCPSocketOption.NoDelay(false)
        try socket.setOption(disableNodelay)
        
        let retrievedDisabled = try socket[TCPSocketOption.NoDelay.self]
        #expect(retrievedDisabled.boolValue == false)
        
        // Test with boolean literal
        let literalOption: TCPSocketOption.NoDelay = true
        try socket.setOption(literalOption)
        
        let retrievedLiteral = try socket[TCPSocketOption.NoDelay.self]
        #expect(retrievedLiteral.boolValue == true)
    }
    
    @Test
    func tcpNoDelayBehavior() async throws {
        // This test verifies that TCP_NODELAY option works by testing with a connected socket pair
        let port = UInt16.random(in: 8080 ..< .max)
        print("Testing TCP_NODELAY behavior on port \(port)")
        let address = IPv4SocketAddress(address: .any, port: port)
        
        // Create server
        let server = try await Socket(IPv4Protocol.tcp, bind: address)
        defer { Task { await server.close() } }
        
        // Start server listening
        try await server.listen()
        
        // Connect client and verify TCP_NODELAY can be set
        let client = try await Socket(IPv4Protocol.tcp)
        defer { Task { await client.close() } }
        
        // Test that we can set TCP_NODELAY before connecting
        try client.setOption(TCPSocketOption.NoDelay(true))
        let nodeDelayBeforeConnect = try client[TCPSocketOption.NoDelay.self]
        #expect(nodeDelayBeforeConnect.boolValue == true)
        
        // Connect to server
        do { try await client.connect(to: address) }
        catch Errno.socketIsConnected { }
        
        // Accept connection on server side
        let serverConnection = try await server.accept()
        defer { Task { await serverConnection.close() } }
        
        // Verify TCP_NODELAY is still set after connection
        let nodeDelayAfterConnect = try client[TCPSocketOption.NoDelay.self]
        #expect(nodeDelayAfterConnect.boolValue == true)
        
        // Test setting TCP_NODELAY on the server's accepted connection
        try serverConnection.setOption(TCPSocketOption.NoDelay(false))
        let serverNodeDelay = try serverConnection[TCPSocketOption.NoDelay.self]
        #expect(serverNodeDelay.boolValue == false)
        
        // Demonstrate that small writes work with TCP_NODELAY
        // (The actual latency difference is hard to measure reliably on localhost)
        let testData = Data("Hello".utf8)
        try await client.write(testData)
        
        let receivedData = try await serverConnection.read(testData.count)
        #expect(testData == receivedData)
        
        print("Successfully tested TCP_NODELAY option setting and data transmission")
    }
}

var isRunningInCI: Bool {
    let environmentVariables = [
        "GITHUB_ACTIONS",
        "TRAVIS",
        "CIRCLECI",
        "GITLAB_CI"
    ]
    for variable in environmentVariables {
        guard ProcessInfo.processInfo.environment[variable] == nil else {
            return true
        }
    }
    return false
}

extension Tag {
    @Tag static var bugfix: Self
}
