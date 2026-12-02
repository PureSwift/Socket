file(GLOB_RECURSE sources CONFIGURE_DEPENDS *.swift)

add_library(Socket
  ${sources}
  $<TARGET_OBJECTS:CSocket>)

set_target_properties(Socket PROPERTIES
  INTERFACE_INCLUDE_DIRECTORIES ${CMAKE_Swift_MODULE_DIRECTORY})

target_include_directories(Socket PRIVATE
  $<TARGET_PROPERTY:CSocket,INTERFACE_INCLUDE_DIRECTORIES>)

target_compile_definitions(Socket PRIVATE
  $<$<CONFIG:Debug>:ENABLE_MOCKING>)

if(TARGET SwiftSystem::SystemPackage)
  target_link_libraries(Socket PUBLIC SwiftSystem::SystemPackage)
else()
  target_link_libraries(Socket PUBLIC System)
endif()

install(TARGETS Socket
  ARCHIVE DESTINATION ${SOCKET_INSTALL_LIBDIR}
  LIBRARY DESTINATION ${SOCKET_INSTALL_LIBDIR}
  RUNTIME DESTINATION bin)
install(FILES
    ${CMAKE_Swift_MODULE_DIRECTORY}/Socket.swiftmodule
    ${CMAKE_Swift_MODULE_DIRECTORY}/Socket.swiftdoc
  DESTINATION ${SOCKET_INSTALL_SWIFTMODULEDIR}
  OPTIONAL)
