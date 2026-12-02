#if canImport(System) && !canImport(Darwin)
import System
#else
import SystemPackage
#endif

#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import CSocket
import ucrt
#elseif canImport(Glibc)
import CSocket
import Glibc
#elseif canImport(Musl)
import CSocket
import Musl
#elseif canImport(WASILibc)
import CSocket
import WASILibc
#elseif canImport(Android)
import CSystem
import Android
#else
#error("Unsupported Platform")
#endif

@inline(__always)
internal var mockingEnabled: Bool {
  // Fast constant-foldable check for release builds
  #if ENABLE_MOCKING
    return contextualMockingEnabled
  #else
    return false
  #endif
}


#if ENABLE_MOCKING
// Strip the mock_system prefix and the arg list suffix
private func originalSyscallName(_ function: String) -> String {
  // `function` must be of format `system_<name>(<parameters>)`
  precondition(function.starts(with: "system_"))
  return String(function.dropFirst("system_".count).prefix { $0 != "(" })
}

private func mockImpl(
  name: String,
  path: UnsafePointer<CInterop.PlatformChar>?,
  _ args: [AnyHashable]
) -> CInt {
  precondition(mockingEnabled)
  let origName = originalSyscallName(name)
  guard let driver = currentMockingDriver else {
    fatalError("Mocking requested from non-mocking context")
  }
  var mockArgs: Array<AnyHashable> = []
  if let p = path {
    mockArgs.append(String(validatingPlatformString: p) ?? "")
  }
  mockArgs.append(contentsOf: args)
  driver.trace.add(Trace.Entry(name: origName, mockArgs))

  switch driver.forceErrno {
  case .none: break
  case .always(let e):
    system_errno = e
    return -1
  case .counted(let e, let count):
    assert(count >= 1)
    system_errno = e
    driver.forceErrno = count > 1 ? .counted(errno: e, count: count-1) : .none
    return -1
  }

  return 0
}

internal func _mock(
  name: String = #function, path: UnsafePointer<CInterop.PlatformChar>? = nil, _ args: AnyHashable...
) -> CInt {
  return mockImpl(name: name, path: path, args)
}
internal func _mockInt(
  name: String = #function, path: UnsafePointer<CInterop.PlatformChar>? = nil, _ args: AnyHashable...
) -> Int {
  Int(mockImpl(name: name, path: path, args))
}

#endif // ENABLE_MOCKING

#if canImport(Darwin)
internal var system_errno: CInt {
  get { Darwin.errno }
  set { Darwin.errno = newValue }
}
#elseif os(Windows)
internal var system_errno: CInt {
  get {
    var value: CInt = 0
    // TODO(compnerd) handle the error?
    _ = ucrt._get_errno(&value)
    return value
  }
  set {
    _ = ucrt._set_errno(newValue)
  }
}
#elseif canImport(Glibc)
internal var system_errno: CInt {
  get { Glibc.errno }
  set { Glibc.errno = newValue }
}
#elseif canImport(Musl)
internal var system_errno: CInt {
  get { Musl.errno }
  set { Musl.errno = newValue }
}
#elseif canImport(WASILibc)
internal var system_errno: CInt {
  get { WASILibc.errno }
  set { WASILibc.errno = newValue }
}
#elseif canImport(Android)
internal var system_errno: CInt {
  get { Android.errno }
  set { Android.errno = newValue }
}
#endif

// close
internal func system_close(_ fd: Int32) -> Int32 {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd) }
#endif
  return close(fd)
}

// write
internal func system_write(
  _ fd: Int32, _ buf: UnsafeRawPointer!, _ nbyte: Int
) -> Int {
#if ENABLE_MOCKING
  if mockingEnabled { return _mockInt(fd, buf, nbyte) }
#endif
  return write(fd, buf, nbyte)
}

// read
internal func system_read(
  _ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ nbyte: Int
) -> Int {
#if ENABLE_MOCKING
  if mockingEnabled { return _mockInt(fd, buf, nbyte) }
#endif
  return read(fd, buf, nbyte)
}

internal func system_inet_pton(
    _ family: Int32,
    _ cString: UnsafePointer<CInterop.PlatformChar>,
    _ address: UnsafeMutableRawPointer) -> Int32 {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(family, cString, address) }
  #endif
  return inet_pton(family, cString, address)
}

internal func system_inet_ntop(_ family: Int32, _ pointer : UnsafeRawPointer, _ string: UnsafeMutablePointer<CChar>, _ length: socklen_t) -> UnsafePointer<CChar>? {
  #if ENABLE_MOCKING
  //if mockingEnabled { return _mock(family, pointer, string, length) }
  #endif
  return inet_ntop(family, pointer, string, length)
}

internal func system_socket(_ fd: Int32, _ fd2: Int32, _ fd3: Int32) -> Int32 {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, fd2, fd3) }
  #endif
  return socket(fd, fd2, fd3)
}

internal func system_setsockopt(_ fd: Int32, _ fd2: Int32, _ fd3: Int32, _ pointer: UnsafeRawPointer, _ dataLength: socklen_t) -> Int32 {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, fd2, fd3, pointer, dataLength) }
  #endif
  return setsockopt(fd, fd2, fd3, pointer, dataLength)
}

internal func system_getsockopt(
  _ socket: CInt,
  _ level: CInt,
  _ option: CInt,
  _ value: UnsafeMutableRawPointer?,
  _ length: UnsafeMutablePointer<socklen_t>
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(socket, level, option, value, length) }
  #endif
  return getsockopt(socket, level, option, value, length)
}

internal func system_bind(
    _ socket: CInt,
    _ address: UnsafePointer<CInterop.SocketAddress>,
    _ length: socklen_t
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(socket, address, length) }
  #endif
  return bind(socket, address, length)
}

internal func system_connect(
  _ socket: CInt,
  _ addr: UnsafePointer<sockaddr>,
  _ len: socklen_t
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(socket, addr, len) }
  #endif
  return connect(socket, addr, len)
}

internal func system_accept(
  _ socket: CInt,
  _ addr: UnsafeMutablePointer<sockaddr>?,
  _ len: UnsafeMutablePointer<socklen_t>?
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(socket, addr, len) }
  #endif
  return accept(socket, addr, len)
}

internal func system_getaddrinfo(
  _ hostname: UnsafePointer<CChar>?,
  _ servname: UnsafePointer<CChar>?,
  _ hints: UnsafePointer<CInterop.AddressInfo>?,
  _ res: UnsafeMutablePointer<UnsafeMutablePointer<CInterop.AddressInfo>?>
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled {
    return _mock(hostname,
                 servname,
                 hints, res)
  }
  #endif
  return getaddrinfo(hostname, servname, hints, res)
}

internal func system_getnameinfo(
  _ sa: UnsafePointer<CInterop.SocketAddress>,
  _ salen: socklen_t,
  _ host: UnsafeMutablePointer<CChar>?,
  _ hostlen: socklen_t,
  _ serv: UnsafeMutablePointer<CChar>?,
  _ servlen: socklen_t,
  _ flags: CInt
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled {
    return _mock(sa, salen, host, hostlen, serv, servlen, flags)
  }
  #endif
  return getnameinfo(sa, salen, host, numericCast(hostlen), serv, numericCast(servlen), flags)
}

internal func system_freeaddrinfo(
  _ addrinfo: UnsafeMutablePointer<CInterop.AddressInfo>?
) {
  #if ENABLE_MOCKING
  if mockingEnabled {
    _ = _mock(addrinfo)
    return
  }
  #endif
  return freeaddrinfo(addrinfo)
}

internal func system_gai_strerror(_ error: CInt) -> UnsafePointer<CChar> {
  #if ENABLE_MOCKING
  // FIXME
  #endif
  return gai_strerror(error)
}

internal func system_shutdown(_ socket: CInt, _ how: CInt) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(socket, how) }
  #endif
  return shutdown(socket, how)
}

internal func system_listen(_ socket: CInt, _ backlog: CInt) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(socket, backlog) }
  #endif
  return listen(socket, backlog)
}

internal func system_send(
  _ socket: Int32, 
  _ buffer: UnsafeRawPointer,
  _ len: Int,
  _ flags: Int32
) -> Int {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mockInt(socket, buffer, len, flags) }
  #endif
  return send(socket, buffer, len, flags)
}

internal func system_recv(
  _ socket: Int32,
  _ buffer: UnsafeMutableRawPointer?,
  _ len: Int,
  _ flags: Int32
) -> Int {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mockInt(socket, buffer, len, flags) }
  #endif
  return recv(socket, buffer, len, flags)
}

internal func system_sendto(
  _ socket: CInt,
  _ buffer: UnsafeRawPointer,
  _ length: Int,
  _ flags: CInt,
  _ dest_addr: UnsafePointer<CInterop.SocketAddress>?,
  _ dest_len: socklen_t
) -> Int {
  #if ENABLE_MOCKING
  if mockingEnabled {
    return _mockInt(socket, buffer, length, flags, dest_addr, dest_len)
  }
  #endif
  return sendto(socket, buffer, length, flags, dest_addr, dest_len)
}

internal func system_recvfrom(
  _ socket: CInt,
  _ buffer: UnsafeMutableRawPointer?,
  _ length: Int,
  _ flags: CInt,
  _ address: UnsafeMutablePointer<CInterop.SocketAddress>?,
  _ addres_len: UnsafeMutablePointer<socklen_t>?
) -> Int {
  #if ENABLE_MOCKING
  if mockingEnabled {
    return _mockInt(socket, buffer, length, flags, address, addres_len)
  }
  #endif
  return recvfrom(socket, buffer, length, flags, address, addres_len)
}

internal func system_poll(
    _ fileDescriptors: UnsafeMutablePointer<CInterop.PollFileDescriptor>,
    _ fileDescriptorsCount: CInterop.FileDescriptorCount,
    _ timeout: CInt
) -> CInt {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mock(fileDescriptors, fileDescriptorsCount, timeout) }
  #endif
  return poll(fileDescriptors, fileDescriptorsCount, timeout)
}

internal func system_sendmsg(
  _ socket: CInt,
  _ message: UnsafePointer<CInterop.MessageHeader>,
  _ flags: CInt
) -> Int {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mockInt(socket, message, flags) }
  #endif
  return sendmsg(socket, message, flags)
}

internal func system_recvmsg(
  _ socket: CInt,
  _ message: UnsafeMutablePointer<CInterop.MessageHeader>,
  _ flags: CInt
) -> Int {
  #if ENABLE_MOCKING
  if mockingEnabled { return _mockInt(socket, message, flags) }
  #endif
  return recvmsg(socket, message, flags)
}

#if canImport(Darwin)
internal func system_kqueue() -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock() }
#endif
  return kqueue()
}

internal func system_kevent(
  _ kq: CInt,
  _ changes: UnsafePointer<CInterop.KernelEvent>?,
  _ changeCount: CInt,
  _ events: UnsafeMutablePointer<CInterop.KernelEvent>?,
  _ eventCount: CInt,
  _ timeout: UnsafePointer<timespec>?
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(kq, changes, changeCount, events, eventCount, timeout) }
#endif
  return kevent(kq, changes, changeCount, events, eventCount, timeout)
}
#endif

#if os(Linux) || os(Android)
internal func system_epoll_create1(_ flags: CInt) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(flags) }
#endif
  return epoll_create1(flags)
}

internal func system_epoll_ctl(
  _ epoll: CInt,
  _ operation: CInt,
  _ fd: CInt,
  _ event: UnsafeMutablePointer<CInterop.EPollEvent>?
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(epoll, operation, fd, event) }
#endif
  return epoll_ctl(epoll, operation, fd, event)
}

internal func system_epoll_wait(
  _ epoll: CInt,
  _ events: UnsafeMutablePointer<CInterop.EPollEvent>,
  _ maxEvents: CInt,
  _ timeout: CInt
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(epoll, events, maxEvents, timeout) }
#endif
  return epoll_wait(epoll, events, maxEvents, timeout)
}
#endif

#if os(Linux) || os(Android)
internal func system_eventfd(
  _ initval: CUnsignedInt,
  _ flags: CInt
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(initval, flags) }
#endif
  return eventfd(initval, flags)
}
#endif

internal func system_fcntl(
  _ fd: Int32,
  _ cmd: Int32
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, cmd) }
#endif
  return _fcntl(fd, cmd)
}

internal func system_fcntl(
  _ fd: Int32,
  _ cmd: Int32,
  _ value: Int32
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, cmd, value) }
#endif
  return _fcntl(fd, cmd, value)
}

internal func system_fcntl(
  _ fd: Int32,
  _ cmd: Int32,
  _ pointer: UnsafeMutableRawPointer
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, cmd, pointer) }
#endif
  return _fcntl(fd, cmd, pointer)
}

// ioctl
internal func system_ioctl(
  _ fd: Int32,
  _ request: CInterop.IOControlID
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, request) }
#endif
  return _ioctl(fd, request)
}

// ioctl
internal func system_ioctl(
  _ fd: Int32,
  _ request: CInterop.IOControlID,
  _ value: CInt
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, request, value) }
#endif
  return _ioctl(fd, request, value)
}

// ioctl
internal func system_ioctl(
  _ fd: Int32,
  _ request: CInterop.IOControlID,
  _ pointer: UnsafeMutableRawPointer
) -> CInt {
#if ENABLE_MOCKING
  if mockingEnabled { return _mock(fd, request, pointer) }
#endif
  return _ioctl(fd, request, pointer)
}

// if_nameindex
internal func system_if_nameindex() -> UnsafeMutablePointer<CInterop.InterfaceNameIndex>? {
#if ENABLE_MOCKING
  if mockingEnabled {
    _ = _mock()
    return nil
  }
#endif
    return if_nameindex()
}

// if_nameindex
internal func system_if_freenameindex(_ pointer: UnsafeMutablePointer<CInterop.InterfaceNameIndex>?) {
#if ENABLE_MOCKING
  if mockingEnabled {
    _ = _mock(pointer)
    return
  }
#endif
    return if_freenameindex(pointer)
}

internal func system_getifaddrs(_ pointer: UnsafeMutablePointer<UnsafeMutablePointer<CInterop.InterfaceLinkedList>?>) -> CInt {
#if ENABLE_MOCKING
    if mockingEnabled { return _mock(pointer) }
#endif
    return getifaddrs(pointer)
}

internal func system_freeifaddrs(_ pointer: UnsafeMutablePointer<CInterop.InterfaceLinkedList>?) {
#if ENABLE_MOCKING
    if mockingEnabled {
      _ = _mock(pointer)
      return
    }
#endif
    return freeifaddrs(pointer)
}

#if canImport(Darwin)
internal func system_link_addr(_ cString: UnsafePointer<CChar>, _ address: UnsafeMutablePointer<sockaddr_dl>) {
#if ENABLE_MOCKING
    if mockingEnabled {
      _ = _mock(cString)
      return
    }
#endif
    return link_addr(cString, address)
}

internal func system_link_ntoa(_ address: UnsafePointer<sockaddr_dl>) -> UnsafeMutablePointer<CChar> {
#if ENABLE_MOCKING
    // records the call but still formats, there is no value to fabricate
    if mockingEnabled { _ = _mock(address) }
#endif
    return link_ntoa(address)
}
#endif

internal func system_getsockname(_ fd: CInt, _ address: UnsafeMutablePointer<CInterop.SocketAddress>, _ length: UnsafeMutablePointer<socklen_t>) -> CInt {
#if ENABLE_MOCKING
    if mockingEnabled { return _mock(fd, address) }
#endif
    return getsockname(fd, address, length)
}

internal func system_getpeername(_ fd: CInt, _ address: UnsafeMutablePointer<CInterop.SocketAddress>, _ length: UnsafeMutablePointer<socklen_t>) -> CInt {
#if ENABLE_MOCKING
    if mockingEnabled { return _mock(fd, address) }
#endif
    return getpeername(fd, address, length)
}

#if os(Android)
func _fcntl(_ fd: Int32, _ cmd: Int32) -> Int32 {
    android_fcntl(fd, cmd)
}

func _fcntl(_ fd: Int32, _ cmd: Int32, _ value: Int32) -> Int32 {
    android_fcntl_value(fd, cmd, value)
}

func _fcntl(_ fd: Int32, _ cmd: Int32, _ ptr: UnsafeMutableRawPointer) -> Int32 {
    android_fcntl_ptr(fd, cmd, ptr)
}

func _ioctl(_ fd: CInt, _ request: CInterop.IOControlID, _ value: CInt) -> CInt {
    android_ioctl_value(fd, request, value)
}

func _ioctl(_ fd: CInt, _ request: CInterop.IOControlID, _ ptr: UnsafeMutableRawPointer) -> CInt {
    android_ioctl_ptr(fd, request, ptr)
}

func _ioctl(_ fd: CInt, _ request: CInterop.IOControlID) -> CInt {
    android_ioctl(fd, request)
}

@_silgen_name("android_fcntl")
func android_fcntl(_ fd: Int32, _ cmd: Int32) -> Int32

@_silgen_name("android_fcntl_value")
func android_fcntl_value(_ fd: Int32, _ cmd: Int32, _ value: Int32) -> Int32

@_silgen_name("android_fcntl_ptr")
func android_fcntl_ptr(_ fd: Int32, _ cmd: Int32, _ ptr: UnsafeMutableRawPointer) -> Int32

@_silgen_name("android_ioctl_value")
func android_ioctl_value(_ fd: CInt, _ request: CInterop.IOControlID, _ value: CInt) -> CInt

@_silgen_name("android_ioctl_ptr")
func android_ioctl_ptr(_ fd: CInt, _ request: CInterop.IOControlID, _ ptr: UnsafeMutableRawPointer) -> CInt

@_silgen_name("android_ioctl")
func android_ioctl(_ fd: CInt, _ request: CInterop.IOControlID) -> CInt

#else
func _fcntl(_ fd: Int32, _ cmd: Int32) -> Int32 {
    fcntl(fd, cmd)
}

func _fcntl(_ fd: Int32, _ cmd: Int32, _ value: Int32) -> Int32 {
    fcntl(fd, cmd, value)
}

func _fcntl(_ fd: Int32, _ cmd: Int32, _ ptr: UnsafeMutableRawPointer) -> Int32 {
    fcntl(fd, cmd, ptr)
}

func _ioctl(_ fd: CInt, _ request: CInterop.IOControlID, _ value: CInt) -> CInt {
    ioctl(fd, request, value)
}

func _ioctl(_ fd: CInt, _ request: CInterop.IOControlID, _ ptr: UnsafeMutableRawPointer) -> CInt {
    ioctl(fd, request, ptr)
}

func _ioctl(_ fd: CInt, _ request: CInterop.IOControlID) -> CInt {
    ioctl(fd, request)
}
#endif
