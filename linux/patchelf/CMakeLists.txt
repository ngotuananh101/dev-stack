# Private command-line helper, never linked into the Flutter runner. Keep the
# exact corresponding upstream source and license alongside every distribution.
cmake_minimum_required(VERSION 3.13)
project(ponta_patchelf LANGUAGES CXX)

set(release patchelf-0.18.0)
set(archive "${CMAKE_CURRENT_BINARY_DIR}/download/${release}.tar.gz")
set(source_dir "${CMAKE_CURRENT_BINARY_DIR}/source")
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/download" "${source_dir}")
file(DOWNLOAD
  "https://github.com/NixOS/patchelf/releases/download/0.18.0/${release}.tar.gz"
  "${archive}" TLS_VERIFY ON
  EXPECTED_HASH SHA256=64de10e4c6b8b8379db7e87f58030f336ea747c0515f381132e810dbf84a86e7)
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xzf "${archive}"
  "${release}/src" "${release}/COPYING"
  WORKING_DIRECTORY "${source_dir}" RESULT_VARIABLE result)
if(NOT result EQUAL 0)
  message(FATAL_ERROR "Could not extract ${release}")
endif()

add_executable(patchelf "${source_dir}/${release}/src/patchelf.cc")
target_compile_features(patchelf PRIVATE cxx_std_17)
target_compile_definitions(patchelf PRIVATE PACKAGE_STRING="patchelf 0.18.0")
install(TARGETS patchelf RUNTIME DESTINATION libexec COMPONENT Runtime)
install(FILES "${archive}" "${source_dir}/${release}/COPYING" "${CMAKE_CURRENT_SOURCE_DIR}/CMakeLists.txt"
  DESTINATION data/licenses/patchelf COMPONENT Runtime)
