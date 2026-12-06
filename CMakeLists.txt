cmake_minimum_required(VERSION 3.16)
project(duckclinsemantics VERSION 0.0.1 LANGUAGES C CXX)

if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
  message(FATAL_ERROR "The distribution currently verifies Linux POSIX hosts only")
endif()

# Model runtime: the vendored llama.cpp as static, hidden-visibility libraries.
# Its symbols stay private to the extension, so another copy of ggml or
# llama.cpp in the host process cannot collide with it.
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_MTMD OFF CACHE BOOL "" FORCE)
# Portable artifact: x86-64 builds assume AVX2, not the build host's CPU.
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_CCACHE OFF CACHE BOOL "" FORCE)
# The artifact links the generic CPU backend only; ggml enables these by
# default on macOS.
set(GGML_METAL OFF CACHE BOOL "" FORCE)
set(GGML_BLAS OFF CACHE BOOL "" FORCE)
set(GGML_ACCELERATE OFF CACHE BOOL "" FORCE)
set(LLAMA_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/llama.cpp")
add_subdirectory("${LLAMA_DIR}" llama EXCLUDE_FROM_ALL)

# The only code that includes llama.cpp headers; the extension sees dcs_llm.h.
file(GLOB DCS_JINJA_SOURCES "${LLAMA_DIR}/common/jinja/*.cpp")
add_library(dcs_llm STATIC
  src/dcs_llm.cpp
  ${DCS_JINJA_SOURCES}
  "${LLAMA_DIR}/common/json.cpp"
  "${LLAMA_DIR}/common/unicode.cpp")
set_target_properties(dcs_llm PROPERTIES
  CXX_STANDARD 17
  CXX_STANDARD_REQUIRED YES)
target_include_directories(dcs_llm PRIVATE src "${LLAMA_DIR}/common" "${LLAMA_DIR}/vendor" "${LLAMA_DIR}/src")
target_link_libraries(dcs_llm PRIVATE llama)

# Native Make and distribution CMake compile the same canonical translation units.
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/src/sources.list" DCS_SOURCES)
add_library(duckclinsemantics SHARED ${DCS_SOURCES})
set_target_properties(duckclinsemantics PROPERTIES
  C_STANDARD 11
  C_STANDARD_REQUIRED YES
  C_EXTENSIONS NO)
target_include_directories(duckclinsemantics PRIVATE duckdb_capi)
target_compile_definitions(duckclinsemantics PRIVATE
  _POSIX_C_SOURCE=200809L
  DUCKDB_EXTENSION_NAME=duckclinsemantics
  DUCKDB_EXTENSION_API_VERSION_MAJOR=1
  DUCKDB_EXTENSION_API_VERSION_MINOR=5
  DUCKDB_EXTENSION_API_VERSION_PATCH=6)
target_compile_options(duckclinsemantics PRIVATE
  -ffp-contract=off -Wall -Wextra -Wpedantic -Wshadow -Wno-unused-parameter)
find_package(Threads REQUIRED)
target_link_libraries(duckclinsemantics PRIVATE dcs_llm m Threads::Threads ${CMAKE_DL_LIBS})
target_link_options(duckclinsemantics PRIVATE -Wl,--exclude-libs,ALL)

# extension-ci-tools appends the stable-C-ABI footer to this shared library.
