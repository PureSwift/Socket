# Mach message transport

Mach ports are kernel IPC rights, distinct from the file descriptors used by the POSIX `Socket` type. The existing event-queue registry expects file descriptors, so a port name must never be inserted into it. This transport uses Swift System's move-only `Mach.Port` for rights ownership and a Darwin Mach receive dispatch source for asynchronous readiness.

`MachMessagePort` can allocate a receive right or adopt an owned receive right from another API. It accepts one receive at a time, supports cancellation and reports oversized messages before consuming them. A borrowed send right can send a simple message without changing its ownership.

```swift
let receiver = try MachMessagePort()
let sender = try await receiver.makeSendRight()
try MachMessage(id: 42, data: Data([1, 2, 3, 4])).send(using: sender)
let message = try await receiver.receive()
await receiver.close()
```

For an IOKit data queue, register the receive name through `withBorrowedName`, wait for `waitForMessage()`, and consume the notification with `receive()` before draining the shared data queue. The notification is a wakeup; the HCI payload remains in the mapped queue. The receive-right scope also keeps the name valid while the readiness source is cancelled.

The message transport exposes simple inline payloads and message IDs. Structured Mach descriptors, port-right transfer, out-of-line memory and request/reply protocols need separate typed APIs. Native XPC can handle the higher-level dictionary and service operations independently.
