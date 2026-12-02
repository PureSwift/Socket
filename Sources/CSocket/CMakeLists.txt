# The C shims, compiled into libSocket. Socket is built without library
# evolution, so whatever imports it imports CSocket as well: its headers and
# module map install beside the Swift modules.

add_library(CSocket OBJECT
  shims.c
  android.c
  ancillary.c)

target_include_directories(CSocket PUBLIC
  ${CMAKE_CURRENT_SOURCE_DIR}/include)

install(DIRECTORY include/
  DESTINATION ${SOCKET_INSTALL_CMODULEDIR}/CSocket)
