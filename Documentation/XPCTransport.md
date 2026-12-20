# Native Darwin XPC transport

XPC is a system-managed message transport built on Mach IPC. It uses launchd for service discovery and carries native, typed dictionaries, asynchronous events and request/reply context. Its connection and endpoint objects have different ownership and lifecycle semantics from POSIX file descriptors.

`XPCTransportListener` accepts independent peers from a registered launchd Mach service or an anonymous endpoint. `XPCTransportConnection` exposes an asynchronous stream of messages and lifecycle events, native replies, bounded request timeouts and peer identity. `XPCMessageDictionary` and `XPCMessageValue` allow Swift values to cross actor boundaries without sharing mutable native objects. Authorization remains a service decision using the peer identity supplied by XPC.

For a userspace Bluetooth daemon, the service can register `org.pureswift.bluetoothd` and accept a connection for each client. The existing versioned request and response dictionaries can be carried directly, including IDs and binary payloads. The daemon owns the controller and GATT state while clients receive asynchronous notifications. A legacy launchd service alias can use a second listener. The transport does not need to change the existing application message schema.

The implementation uses the native C XPC API, including connection cancellation and reply dictionaries, to support macOS and Darwin environments providing libxpc. The native integration test uses an anonymous listener, which does not require an installed launchd service. Testing a registered system service on PureDarwin additionally requires its launchd and libxpc runtime.

Payloads are bounded to 16 MiB, 4,096 values and 32 levels of nesting. The initial transport supports typed scalar values, data, UUIDs, dates, arrays and dictionaries. Descriptor and endpoint transfer inside messages can be added as separate typed value cases when required.
