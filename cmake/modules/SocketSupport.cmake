# Where Socket installs.

# The Swift resource directory's name for the system: `linux`, `macosx`.
if(NOT SWIFT_SYSTEM_NAME)
  if(CMAKE_SYSTEM_NAME STREQUAL Darwin)
    set(SWIFT_SYSTEM_NAME macosx)
  else()
    string(TOLOWER "${CMAKE_SYSTEM_NAME}" SWIFT_SYSTEM_NAME)
  endif()
endif()

# The directory of the resource directory that holds modules for the
# target's architecture. When cross compiling, set this (or
# CMAKE_SYSTEM_PROCESSOR) to the target's.
if(NOT SWIFT_SYSTEM_ARCH)
  set(SWIFT_SYSTEM_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
endif()

set(SOCKET_INSTALL_LIBDIR "lib/swift/${SWIFT_SYSTEM_NAME}" CACHE STRING
  "Where libraries install, under the prefix")
set(SOCKET_INSTALL_SWIFTMODULEDIR "${SOCKET_INSTALL_LIBDIR}/${SWIFT_SYSTEM_ARCH}" CACHE STRING
  "Where Swift modules install, under the prefix")
set(SOCKET_INSTALL_CMODULEDIR "lib/swift" CACHE STRING
  "Where C modules install, each in a directory of its name, under the prefix")
