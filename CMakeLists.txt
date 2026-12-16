cmake_minimum_required(VERSION 3.16)
cmake_policy(SET CMP0122 NEW)
# Use CMAKE_CUDA_ARCHITECTURES (not the legacy CUDA_ARCHITECTURES) for the CUDA compiler
cmake_policy(SET CMP0104 NEW)

# Check for CUDA support before declaring project
option(ENABLE_CUDA "Enable CUDA GPU acceleration" OFF)

if(ENABLE_CUDA)
    # Modern CMake approach: check for CUDA compiler first
    find_program(CUDA_NVCC_EXECUTABLE nvcc PATHS
        $ENV{CUDA_PATH}/bin
        $ENV{CUDA_TOOLKIT_ROOT_DIR}/bin
        /usr/local/cuda/bin
        /usr/bin
    )
    
    if(CUDA_NVCC_EXECUTABLE)
        message(STATUS "Found nvcc at: ${CUDA_NVCC_EXECUTABLE}")
        # C is required: the target compiles external/xxhash/xxhash.c
        project(anari_usd_middleware VERSION 1.0.0 LANGUAGES C CXX CUDA)
        set(CUDA_ARCHITECTURES "60;61;70;75;80;86" CACHE STRING "CUDA architectures to build for")
        # Must be set before add_library() — targets capture it at creation time.
        # (CUDA 13 dropped sm_60/61/70; pass -DCUDA_ARCHITECTURES=<your arch>, e.g. 89.)
        set(CMAKE_CUDA_ARCHITECTURES "${CUDA_ARCHITECTURES}")
        set(CUDA_FOUND TRUE)
    else()
        message(WARNING "CUDA requested but nvcc not found - GPU acceleration disabled")
        project(anari_usd_middleware VERSION 1.0.0 LANGUAGES C CXX)
        set(ENABLE_CUDA OFF)
        set(CUDA_FOUND FALSE)
    endif()
else()
    project(anari_usd_middleware VERSION 1.0.0 LANGUAGES C CXX)
    set(CUDA_FOUND FALSE)
endif()

# Set C++ standard
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# GLIBC 2.35 compatibility settings for Linux
if(UNIX AND NOT APPLE)
    add_compile_definitions(
        _GLIBCXX_USE_CXX11_ABI=1
        _GNU_SOURCE
        _FORTIFY_SOURCE=2
    )

    # Enhanced build flags for compatibility
    set(CMAKE_CXX_FLAGS_RELEASE "${CMAKE_CXX_FLAGS_RELEASE} -O3 -pipe -fPIC")
    set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -Wl,--as-needed -Wl,--no-undefined")
endif()

# ------------------------------
# ZeroMQ Configuration
# ------------------------------

# Build ZMQ as static library from bundled source
message(STATUS "Building ZeroMQ as static library from source...")

# The upstream ZeroMQ submodule still declares a very old cmake_minimum_required().
# Modern CMake can configure it without editing the submodule by raising the
# policy-version minimum for the compatibility check only.
set(CMAKE_POLICY_VERSION_MINIMUM 3.5 CACHE STRING
    "Minimum CMake policy version for legacy bundled dependencies" FORCE)

# Configure ZMQ build options for static linking
set(BUILD_STATIC ON CACHE BOOL "Build static library" FORCE)
set(BUILD_SHARED OFF CACHE BOOL "Build shared library" FORCE)
set(WITH_LIBSODIUM OFF CACHE BOOL "Use libsodium" FORCE)
set(ENABLE_CPACK OFF CACHE BOOL "Disable CPack" FORCE)
set(ZMQ_BUILD_TESTS OFF CACHE BOOL "Disable ZMQ tests" FORCE)
set(WITH_PERF_TOOL OFF CACHE BOOL "Disable perf tools" FORCE)
set(WITH_DOCS OFF CACHE BOOL "Disable docs" FORCE)

# Add ZMQ subdirectory to build static library
# ZMQ's CMakeLists.txt defines `option(BUILD_TESTS ...)` which creates a cache entry
# that shadows our project-level option. Remove it so our option() below takes effect.
add_subdirectory(external/zmq ${CMAKE_BINARY_DIR}/zmq_build)
unset(BUILD_TESTS CACHE)

# Set static ZMQ target
set(ZMQ_STATIC_TARGET libzmq-static)
set(ZMQ_INCLUDE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/external/zmq/include")

message(STATUS "ZeroMQ will be statically linked from: ${ZMQ_STATIC_TARGET}")
message(STATUS "ZeroMQ Include: ${ZMQ_INCLUDE_DIR}")

# ------------------------------
# OpenSSL Configuration (Portable)
# ------------------------------
# No project source currently uses OpenSSL: libzmq is built static with CURVE
# disabled and the bundled lightusd/civetweb do not enable SSL. Keep this behind
# an option so shipping builds neither link OpenSSL nor ship libcrypto/libssl
# DLLs next to the plugin (Unreal loads whichever OpenSSL DLL it finds first —
# exactly the confusion we want to avoid). Re-enable with -DJUSYNC_USE_OPENSSL=ON
# if zmq WSS/CURVE or app-level crypto ever needs it; static linking is then
# forced so the plugin stays self-contained either way.
option(JUSYNC_USE_OPENSSL "Link OpenSSL into the middleware" OFF)

if(JUSYNC_USE_OPENSSL)
    # Try environment variable first, then user-supplied path, then fallback (Windows only)
    if(NOT DEFINED OPENSSL_ROOT_DIR AND DEFINED ENV{OPENSSL_ROOT_DIR})
        set(OPENSSL_ROOT_DIR $ENV{OPENSSL_ROOT_DIR})
    endif()

    if(WIN32 AND NOT OPENSSL_ROOT_DIR)
        set(OPENSSL_ROOT_DIR "C:/Program Files/OpenSSL-Win64" CACHE PATH "OpenSSL root directory (fallback)")
    endif()

    set(OPENSSL_USE_STATIC_LIBS ON CACHE BOOL "Link OpenSSL statically" FORCE)
    find_package(OpenSSL REQUIRED)

    if(MSVC)
        # slproweb-style installs ship libssl_static.lib/libcrypto_static.lib but
        # FindOpenSSL can still resolve the dynamic import libs. Pin the static
        # ones plus the system libs static OpenSSL pulls in.
        find_library(OPENSSL_SSL_STATIC NAMES libssl_static
            HINTS "${OPENSSL_ROOT_DIR}/lib/VC/x64/MD" "${OPENSSL_ROOT_DIR}/lib" REQUIRED)
        find_library(OPENSSL_CRYPTO_STATIC NAMES libcrypto_static
            HINTS "${OPENSSL_ROOT_DIR}/lib/VC/x64/MD" "${OPENSSL_ROOT_DIR}/lib" REQUIRED)
        set(JUSYNC_OPENSSL_LIBS ${OPENSSL_SSL_STATIC} ${OPENSSL_CRYPTO_STATIC} crypt32 ws2_32 advapi32 bcrypt)
    else()
        set(JUSYNC_OPENSSL_LIBS OpenSSL::SSL OpenSSL::Crypto)
    endif()
    message(STATUS "OpenSSL: enabled, statically linked")
else()
    set(JUSYNC_OPENSSL_LIBS "")
    message(STATUS "OpenSSL: DISABLED (middleware ships without libcrypto/libssl)")
endif()

# ------------------------------
# zstd Configuration (Portable)
# ------------------------------
# The ANARI-USD broker zstd-compresses USD payloads before streaming. The client
# detects the zstd frame magic in the first 4 bytes and decompresses in the
# middleware (UsdProcessor::LoadUSDBufferFromRaw) — self-describing, no wire
# struct changes.
option(ENABLE_ZSTD "Enable zstd decompression of broker USD payloads" ON)
if(ENABLE_ZSTD)
    find_library(ZSTD_LIBRARY NAMES zstd libzstd
        HINTS /usr/lib /usr/lib64 /usr/local/lib $ENV{ZSTD_ROOT}/lib)
    find_path(ZSTD_INCLUDE_DIR NAMES zstd.h
        HINTS /usr/include /usr/local/include $ENV{ZSTD_ROOT}/include)
    if(ZSTD_LIBRARY AND ZSTD_INCLUDE_DIR)
        message(STATUS "zstd: Found at ${ZSTD_LIBRARY}")
        set(JUSYNC_HAS_ZSTD 1)
    elseif(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/external/tinyusdz/src/external/zstd.h)
        # No system zstd: reuse the amalgamation LightUSD already vendors and
        # compiles into lightusd_static (verified to define ZSTD_decompress,
        # ZSTD_getFrameContentSize, ZSTD_getErrorCode, ...). No separate zstd
        # library is linked; the symbols resolve via lightusd_static below.
        set(ZSTD_INCLUDE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/external/tinyusdz/src/external)
        set(ZSTD_LIBRARY "")
        # The vendored copy ships only zstd.h; generate the companion
        # zstd_errors.h (verbatim from zstd v1.5.6, the vendored version) into
        # the build tree so UsdProcessor's <zstd_errors.h> include resolves
        # without touching the submodule.
        set(ZSTD_COMPAT_INCLUDE_DIR ${CMAKE_BINARY_DIR}/zstd-compat-include)
        file(WRITE ${ZSTD_COMPAT_INCLUDE_DIR}/zstd_errors.h [[
/*
 * Generated by jusync CMakeLists.txt: copy of zstd v1.5.6 lib/zstd_errors.h
 * (Meta Platforms, BSD-style license) for LightUSD's vendored zstd amalgamation,
 * which ships zstd.h/zstd.c but not this header.
 */
#ifndef ZSTD_ERRORS_H_398273423
#define ZSTD_ERRORS_H_398273423

#if defined (__cplusplus)
extern "C" {
#endif

#include <stddef.h>   /* size_t */

/* Static linking only in this project: empty visibility/import export macro. */
#ifndef ZSTDERRORLIB_API
#define ZSTDERRORLIB_API
#endif

typedef enum {
  ZSTD_error_no_error = 0,
  ZSTD_error_GENERIC  = 1,
  ZSTD_error_prefix_unknown                = 10,
  ZSTD_error_version_unsupported           = 12,
  ZSTD_error_frameParameter_unsupported    = 14,
  ZSTD_error_frameParameter_windowTooLarge = 16,
  ZSTD_error_corruption_detected = 20,
  ZSTD_error_checksum_wrong      = 22,
  ZSTD_error_literals_headerWrong = 24,
  ZSTD_error_dictionary_corrupted      = 30,
  ZSTD_error_dictionary_wrong          = 32,
  ZSTD_error_dictionaryCreation_failed = 34,
  ZSTD_error_parameter_unsupported   = 40,
  ZSTD_error_parameter_combination_unsupported = 41,
  ZSTD_error_parameter_outOfBound    = 42,
  ZSTD_error_tableLog_tooLarge       = 44,
  ZSTD_error_maxSymbolValue_tooLarge = 46,
  ZSTD_error_maxSymbolValue_tooSmall = 48,
  ZSTD_error_stabilityCondition_notRespected = 50,
  ZSTD_error_stage_wrong       = 60,
  ZSTD_error_init_missing      = 62,
  ZSTD_error_memory_allocation = 64,
  ZSTD_error_workSpace_tooSmall= 66,
  ZSTD_error_dstSize_tooSmall = 70,
  ZSTD_error_srcSize_wrong    = 72,
  ZSTD_error_dstBuffer_null   = 74,
  ZSTD_error_noForwardProgress_destFull = 80,
  ZSTD_error_noForwardProgress_inputEmpty = 82,
  ZSTD_error_frameIndex_tooLarge = 100,
  ZSTD_error_seekableIO          = 102,
  ZSTD_error_dstBuffer_wrong     = 104,
  ZSTD_error_srcBuffer_wrong     = 105,
  ZSTD_error_sequenceProducer_failed = 106,
  ZSTD_error_externalSequences_invalid = 107,
  ZSTD_error_maxCode = 120
} ZSTD_ErrorCode;

ZSTDERRORLIB_API ZSTD_ErrorCode ZSTD_getErrorCode(size_t functionResult);
ZSTDERRORLIB_API const char* ZSTD_getErrorString(ZSTD_ErrorCode code);

#if defined (__cplusplus)
}
#endif

#endif /* ZSTD_ERRORS_H_398273423 */
]])
        set(JUSYNC_HAS_ZSTD 1)
        message(STATUS "zstd: no system library - using LightUSD bundled amalgamation (symbols provided by lightusd_static)")
    else()
        message(WARNING "zstd: not found (set ZSTD_ROOT or install libzstd-dev) - broker zstd-compressed payloads will not decode")
    endif()
else()
    message(STATUS "zstd: disabled via -DENABLE_ZSTD=OFF")
    set(JUSYNC_HAS_ZSTD 0)
endif()

# ------------------------------
# Platform-specific configurations
# ------------------------------
if(WIN32)
    # Define export macros for Windows
    add_definitions(-DANARI_USD_MIDDLEWARE_API=__declspec\(dllexport\))

    # Use dynamic runtime linking for MSVC
    if(MSVC)
        set(CMAKE_CXX_FLAGS_RELEASE "${CMAKE_CXX_FLAGS_RELEASE} /MD")
        set(CMAKE_CXX_FLAGS_DEBUG "${CMAKE_CXX_FLAGS_DEBUG} /MDd")
    endif()
else()
    # Define export macros for Linux
    add_definitions(-DANARI_USD_MIDDLEWARE_API=__attribute__\(\(visibility\(\"default\"\)\)\))
endif()

# ------------------------------
# Build Configuration
# ------------------------------
# Build as a shared library
add_library(${PROJECT_NAME} SHARED
    src/core/AnariUsdMiddleware.cpp
    src/network/ZmqConnector.cpp
    src/client/AnariUsdClient.cpp
    src/util/HashVerifier.cpp
    src/usd/UsdProcessor.cpp
    src/api/AnariUsdMiddleware_C.cpp
    src/collision/CollisionProcessor.cpp
    src/gpu/GpuContext.cpp
    src/gpu/GpuValidation.cpp
    external/xxhash/xxhash.c
)

# Add CUDA source files if CUDA is enabled
if(ENABLE_CUDA AND CUDA_FOUND)
    # Add CUDA kernel implementation
    target_sources(${PROJECT_NAME} PRIVATE
        src/gpu/GpuKernels.cu
    )
    
    # Add compile definition for CUDA support
    target_compile_definitions(${PROJECT_NAME} PRIVATE
        ENABLE_CUDA_ACCELERATION
    )

    # C++ sources (GpuContext.cpp) include <cuda_runtime.h>; the toolkit
    # include dir is only added automatically for CUDA (.cu) sources.
    target_include_directories(${PROJECT_NAME} PRIVATE
        ${CMAKE_CUDA_TOOLKIT_INCLUDE_DIRECTORIES}
    )

    # Statically link the CUDA runtime (cudart_static) so the plugin DLL does
    # not need cudart64_*.dll next to it. The GPU driver's nvcuda.dll is
    # loaded at runtime by the CUDA runtime itself — that is normal and
    # driver-provided, not something we ship.
    set_target_properties(${PROJECT_NAME} PROPERTIES
        CUDA_RUNTIME_LIBRARY Static
    )

    message(STATUS "CUDA GPU acceleration: ENABLED")
    message(STATUS "CUDA architectures: ${CUDA_ARCHITECTURES}")
else()
    message(STATUS "CUDA GPU acceleration: DISABLED (build with -DENABLE_CUDA=ON)")
endif()

# Disable debug/verbose logging in optimized (non-Debug) builds so the hot-path
# printf-style logging is zero-cost in the shipping .so.  INFO/WARNING/ERROR stay.
if(NOT CMAKE_BUILD_TYPE STREQUAL "Debug")
    target_compile_definitions(${PROJECT_NAME} PRIVATE DISABLE_DEBUG_LOGGING)
    message(STATUS "Debug logging: DISABLED (build type ${CMAKE_BUILD_TYPE})")
else()
    message(STATUS "Debug logging: ENABLED (Debug build)")
endif()

# zstd (detection done earlier; include dirs + define here, the library itself
# is linked further below AFTER lightusd — see comment there)
if(JUSYNC_HAS_ZSTD)
    target_include_directories(${PROJECT_NAME} PRIVATE ${ZSTD_INCLUDE_DIR} ${ZSTD_COMPAT_INCLUDE_DIR})
    target_compile_definitions(${PROJECT_NAME} PRIVATE JUSYNC_HAS_ZSTD=1)
endif()

# Add include directories
target_include_directories(${PROJECT_NAME}
    PUBLIC
        $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
        $<INSTALL_INTERFACE:include>
        ${CMAKE_CURRENT_SOURCE_DIR}/external/glm
        ${CMAKE_CURRENT_SOURCE_DIR}/external/xxhash
    PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/src
        ${CMAKE_CURRENT_SOURCE_DIR}/external/tinyusdz/src
        ${CMAKE_CURRENT_SOURCE_DIR}/external/stb
        ${ZMQ_INCLUDE_DIR}
        ${CMAKE_CURRENT_SOURCE_DIR}/external/cppzmq
)

# The bundled LightUSD/TinyUSDZ submodule is used from the upstream `dev` branch.
# It is compiled with per-file -Werror when pulled in via add_subdirectory()
# (LIGHTUSD_DEFAULT_NO_WERROR=OFF). On GCC that can turn the dependency's own
# warnings into hard errors. Keep building the upstream sources; just do not
# treat third-party warnings as errors.
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU")
    set(LIGHTUSD_NO_WERROR ON CACHE BOOL
        "Don't set -Werror for the bundled LightUSD on GCC" FORCE)
endif()

# Add external dependencies
add_subdirectory(external/tinyusdz external/tinyusdz_build)
add_subdirectory(external/glm external/glm_build)

# Workaround upstream LightUSD macro strictness on newer GCC if needed.
if(CMAKE_CXX_COMPILER_ID MATCHES "GNU" AND CMAKE_CXX_COMPILER_VERSION VERSION_GREATER_EQUAL 15)
    target_compile_options(lightusd_static PRIVATE -fpermissive)
endif()

# TBB - required for parallel processing (parallel_for, task_arena)
find_package(TBB QUIET)
if(TBB_FOUND)
    message(STATUS "TBB: Found ${TBB_VERSION}")
    set(TBB_LIB TBB::tbb)
else()
    message(STATUS "TBB: Not found - parallel processing will not use TBB")
    set(TBB_LIB "")
endif()

# Link dependencies - STATIC ZMQ INSTEAD OF DYNAMIC
target_link_libraries(${PROJECT_NAME}
    PRIVATE
        ${ZMQ_STATIC_TARGET}  # Static ZMQ library instead of ${ZMQ_LIBRARY}
        ${JUSYNC_OPENSSL_LIBS}
        lightusd::lightusd_static
        glm::glm
        ${TBB_LIB}
)

# Link the system zstd AFTER lightusd on purpose: LightUSD vendors a zstd
# amalgamation (zstd.c) that already defines the decompression API we use.
# If libzstd.a were scanned first (or as the only provider on a strict
# static link), its members would collide with the vendored object — two
# static definitions = "multiple definition of ZSTD_*" on MinGW. Placed
# last, the archive is only consulted for symbols still genuinely missing.
# (On Linux the system libzstd is a shared object, which is why the old
# order linked without complaint.)
if(JUSYNC_HAS_ZSTD AND ZSTD_LIBRARY)
    target_link_libraries(${PROJECT_NAME} PRIVATE ${ZSTD_LIBRARY})
endif()

# Link CUDA runtime if enabled
if(ENABLE_CUDA AND CUDA_FOUND)
    # Modern CMake: CUDA runtime is automatically linked when CUDA language is enabled
    # Just need to set the architecture flags
    set(CMAKE_CUDA_ARCHITECTURES ${CUDA_ARCHITECTURES})
    set(CMAKE_CUDA_FLAGS "${CMAKE_CUDA_FLAGS} -O3 -lineinfo")
    set(CMAKE_CUDA_FLAGS_RELEASE "-O3 -lineinfo")
    set(CMAKE_CUDA_FLAGS_DEBUG "-G -lineinfo")
endif()

# Add platform-specific libraries
if(WIN32)
    target_link_libraries(${PROJECT_NAME}
        PRIVATE
            ws2_32
            iphlpapi
    )

    target_compile_definitions(${PROJECT_NAME} PRIVATE
        ANARI_USD_MIDDLEWARE_EXPORTS
    )
endif()

# Linux-specific compatibility enhancements
if(UNIX AND NOT APPLE)
    # Static link C++ runtime to avoid version conflicts
    target_link_options(${PROJECT_NAME} PRIVATE
        -static-libstdc++
        -static-libgcc
    )

    # Set RPATH so Unreal Engine can find the library
    set_target_properties(${PROJECT_NAME} PROPERTIES
        INSTALL_RPATH "$ORIGIN"
        BUILD_RPATH "$ORIGIN"
    )

    # Add standard Linux system libraries (required for static ZMQ)
    target_link_libraries(${PROJECT_NAME} PRIVATE
        pthread
        dl
        rt
        m
    )
endif()

# Custom target for compatibility verification (Linux only) - ENHANCED FOR STATIC ZMQ
if(UNIX AND NOT APPLE)
    add_custom_target(verify_glibc_compatibility ALL
        DEPENDS ${PROJECT_NAME}
        COMMAND ${CMAKE_COMMAND} -E echo "=== Verifying GLIBC Compatibility ==="
        COMMAND objdump -T $<TARGET_FILE:${PROJECT_NAME}> | grep GLIBC_ | sort -u | tail -n1 || echo "No GLIBC symbols found"
        COMMAND ${CMAKE_COMMAND} -E echo "=== Checking Dependencies ==="
        COMMAND ldd $<TARGET_FILE:${PROJECT_NAME}> | grep "not found" || echo "All dependencies satisfied"
        COMMAND ${CMAKE_COMMAND} -E echo "=== Verifying Static ZMQ Linking ==="
        COMMAND ldd $<TARGET_FILE:${PROJECT_NAME}> | grep zmq || echo "ZMQ statically linked ✓"
        COMMAND ${CMAKE_COMMAND} -E echo "=== Verifying Static C++ Runtime ==="
        COMMAND readelf -d $<TARGET_FILE:${PROJECT_NAME}> | grep NEEDED | grep stdc++ || echo "libstdc++ statically linked ✓"
        COMMAND ${CMAKE_COMMAND} -E echo "=== Compatibility Check Complete ==="
        VERBATIM
    )
endif()

# ------------------------------
# Optional Components
# ------------------------------
# USD Validation Test Tool (Enhanced)
# ------------------------------
option(BUILD_TESTS "Build test and validation applications" ON)
if(BUILD_TESTS)
    # ANARI USD Client Test (only if source exists)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/src/test_anari_usd_client.cpp")
        add_executable(test_anari_usd_client
            src/test_anari_usd_client.cpp
        )
        
        target_link_libraries(test_anari_usd_client
            PRIVATE
                ${PROJECT_NAME}
        )
        
        target_include_directories(test_anari_usd_client PRIVATE
            ${CMAKE_CURRENT_SOURCE_DIR}/include
            ${CMAKE_CURRENT_SOURCE_DIR}/src
        )
    endif()
    
    # Enhanced USD Validation Tool with granular test modes
    add_executable(usd_validation_tool
        tests/src/usd_validation_tool.cpp
    )

    target_link_libraries(usd_validation_tool
        PRIVATE
            ${PROJECT_NAME}
    )

    target_include_directories(usd_validation_tool PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/include
        ${CMAKE_CURRENT_SOURCE_DIR}/src
    )

    # Set C++17 standard for the test tool
    target_compile_features(usd_validation_tool PRIVATE cxx_std_17)

    # stream_perf — middleware-level performance harness for P1/P2 streaming:
    # connect/list/download timing with crate sniff, abort-token responsiveness,
    # notification flow over an idle window. Drives the same C API as the UE
    # plugin. Run against a live broker:  stream_perf.exe tcp://localhost:5556 [idle-s]
    add_executable(stream_perf
        tests/stream_perf/stream_perf.cpp
    )

    target_link_libraries(stream_perf
        PRIVATE
            ${PROJECT_NAME}
    )

    target_include_directories(stream_perf PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/include
        ${CMAKE_CURRENT_SOURCE_DIR}/src
    )

    target_compile_features(stream_perf PRIVATE cxx_std_17)

    # Create test data and reports directory structure
    file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/test_data/usd_samples)
    file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/test_reports)

    # Copy USD test data files if they exist
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples")
        file(GLOB USD_TEST_FILES "${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples/*.usda"
                                 "${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples/*.usd"
                                 "${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples/*.usdc")
        foreach(USD_FILE ${USD_TEST_FILES})
            get_filename_component(USD_FILENAME ${USD_FILE} NAME)
            configure_file(${USD_FILE} ${CMAKE_BINARY_DIR}/test_data/usd_samples/${USD_FILENAME} COPYONLY)
        endforeach()
        list(LENGTH USD_TEST_FILES USD_TEST_FILE_COUNT)
        message(STATUS "Copied ${USD_TEST_FILE_COUNT} USD test files")
    endif()

    # Enable CTest integration with granular tests
    enable_testing()

    # RawGeo v3 wire-format test (header sizes, valid() rules, section math).
    add_executable(test_rawgeo_v3 tests/rawgeo_v3/test_rawgeo_v3.cpp)
    target_include_directories(test_rawgeo_v3 PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/include)
    target_compile_features(test_rawgeo_v3 PRIVATE cxx_std_17)
    add_test(NAME rawgeo_v3 COMMAND test_rawgeo_v3)
    set_tests_properties(rawgeo_v3 PROPERTIES TIMEOUT 60 LABELS "protocol")

    # In-repo ANARI-USD sender used by the opt-in live mode and by the
    # file_view_live_* CTest entries. It speaks the real wire protocol
    # (ROUTER replies to a DEALER client) and can launch the client itself, so
    # the tests need no shell backgrounding, no Python and no external broker.
    add_executable(jusync_test_broker tests/src/test_broker.cpp)
    target_include_directories(jusync_test_broker PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/include
        ${ZMQ_INCLUDE_DIR}
    )
    target_link_libraries(jusync_test_broker PRIVATE ${ZMQ_STATIC_TARGET})
    target_compile_features(jusync_test_broker PRIVATE cxx_std_17)

    # Test Categories - These are run as independent CI checks.
    add_test(NAME "build_verification"
              COMMAND ${CMAKE_COMMAND} -E echo "Build verification test"
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "binary_static_check"
              COMMAND usd_validation_tool --mode=static-check
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "usd_basic_processing"
              COMMAND usd_validation_tool --mode=usd-basic
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "geometry_hash"
              COMMAND usd_validation_tool --mode=geometry-hash
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "texture_hash"
              COMMAND usd_validation_tool --mode=texture-hash
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "file_view"
              COMMAND usd_validation_tool --mode=file-view
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "core_api_parity"
              COMMAND usd_validation_tool --mode=core-api
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    # End-to-end file-view downloads against the in-repo sender. One whole-file
    # chunk exercises the aliased (zero-copy) path; three chunks exercise the
    # assembled path. --require-broker makes a sender startup failure fail
    # instead of skip, and --port=0 lets parallel jobs pick free ports.
    add_test(NAME "file_view_live_alias"
              COMMAND jusync_test_broker
                  --dir=${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples
                  --chunks=1
                  --run=$<TARGET_FILE:usd_validation_tool>
                  --run-arg=--mode=file-view-live
                  --run-arg=--endpoint={endpoint}
                  --run-arg=--file=k_actor__triangles.usda
                  --run-arg=--require-broker
                  --run-arg=--timeout=60000
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "file_view_live_split"
              COMMAND jusync_test_broker
                  --dir=${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples
                  --chunks=3
                  --run=$<TARGET_FILE:usd_validation_tool>
                  --run-arg=--mode=file-view-live
                  --run-arg=--endpoint={endpoint}
                  --run-arg=--file=k_actor__triangles.usda
                  --run-arg=--require-broker
                  --run-arg=--timeout=60000
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    # Collision tests for different complexity levels
    add_test(NAME "collision_simple"
              COMMAND usd_validation_tool --mode=collision --type=simple
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "collision_complex"
              COMMAND usd_validation_tool --mode=collision --type=complex
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "collision_convex"
              COMMAND usd_validation_tool --mode=collision --type=convex
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "error_handling_tests"
              COMMAND usd_validation_tool --mode=error-handling
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "performance_benchmarks"
              COMMAND usd_validation_tool --mode=performance
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    add_test(NAME "integration_suite"
              COMMAND usd_validation_tool --mode=integration
              WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

    # Set test properties
    set_tests_properties(
        build_verification binary_static_check usd_basic_processing
        geometry_hash texture_hash file_view core_api_parity
        collision_simple collision_complex collision_convex
        error_handling_tests performance_benchmarks integration_suite
        PROPERTIES TIMEOUT 300
    )

    set_tests_properties(build_verification binary_static_check PROPERTIES LABELS "build")
    set_tests_properties(usd_basic_processing PROPERTIES LABELS "basic")
    set_tests_properties(geometry_hash texture_hash file_view core_api_parity PROPERTIES LABELS "parity")
    set_tests_properties(file_view_live_alias file_view_live_split
        PROPERTIES TIMEOUT 180 LABELS "parity;live"
                   ENVIRONMENT "JUSYNC_PASSWORD=jusync-test-password")
    set_tests_properties(collision_simple collision_complex collision_convex PROPERTIES LABELS "collision")
    set_tests_properties(error_handling_tests PROPERTIES LABELS "error")
    set_tests_properties(performance_benchmarks PROPERTIES LABELS "performance")
    set_tests_properties(integration_suite PROPERTIES LABELS "integration")

    # Individual file tests (if USD files exist)
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples")
        file(GLOB USD_TEST_FILES "${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples/*.usda")

        foreach(USD_FILE ${USD_TEST_FILES})
            get_filename_component(TEST_NAME ${USD_FILE} NAME_WE)

            add_test(NAME "usd_file_${TEST_NAME}"
                     COMMAND usd_validation_tool --mode=usd-basic ${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples/${TEST_NAME}.usda
                     WORKING_DIRECTORY ${CMAKE_BINARY_DIR})

            set_tests_properties("usd_file_${TEST_NAME}" PROPERTIES
                TIMEOUT 120
                LABELS "file")
        endforeach()
    endif()

    # Custom targets for local testing
    add_custom_target(test_quick
        COMMAND ctest -R "build_verification|binary_static_check|usd_basic_processing" --output-on-failure
        DEPENDS usd_validation_tool
        WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        COMMENT "Running quick validation tests"
    )

    add_custom_target(test_collision
        COMMAND ctest -R "collision_" --output-on-failure
        DEPENDS usd_validation_tool
        WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        COMMENT "Running collision-specific tests"
    )

    add_custom_target(test_full
        COMMAND ctest --output-on-failure --verbose
        DEPENDS usd_validation_tool
        WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        COMMENT "Running full test suite with detailed output"
    )

    add_custom_target(test_parallel
        COMMAND ctest -j${CMAKE_BUILD_PARALLEL_LEVEL} --output-on-failure
        DEPENDS usd_validation_tool
        WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        COMMENT "Running tests in parallel"
    )

    # Legacy compatibility target
    add_custom_target(run_validation_tool
        COMMAND usd_validation_tool ${CMAKE_CURRENT_SOURCE_DIR}/tests/data/usd_samples
        DEPENDS usd_validation_tool
        WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        COMMENT "Running comprehensive USD validation tests using usd_validation_tool"
    )

    # Windows DLL copying for validation tool (NOT NEEDED FOR STATIC ZMQ)
    # Only relevant when OpenSSL is opted-in AND dynamically linked.
    if(WIN32 AND JUSYNC_USE_OPENSSL AND NOT OPENSSL_USE_STATIC_LIBS)
        # Only copy OpenSSL DLLs, ZMQ is now static. Glob the actual soname so
        # OpenSSL 3.x (libcrypto-3-x64.dll) and 4.x (libcrypto-4-x64.dll) both work.
        file(GLOB OPENSSL_CRYPTO_DLL "${OPENSSL_ROOT_DIR}/bin/libcrypto-*-x64.dll")
        file(GLOB OPENSSL_SSL_DLL "${OPENSSL_ROOT_DIR}/bin/libssl-*-x64.dll")
        set(REQUIRED_DLLS
            "${OPENSSL_CRYPTO_DLL}"
            "${OPENSSL_SSL_DLL}"
        )

        foreach(DLL ${REQUIRED_DLLS})
            if(EXISTS "${DLL}")
                add_custom_command(TARGET usd_validation_tool POST_BUILD
                    COMMAND ${CMAKE_COMMAND} -E copy_if_different
                    "${DLL}"
                    $<TARGET_FILE_DIR:usd_validation_tool>
                )
            else()
                message(WARNING "Required DLL not found: ${DLL}")
            endif()
        endforeach()
    endif()
endif()

# ------------------------------
# Installation Rules
# ------------------------------
install(TARGETS ${PROJECT_NAME}
    EXPORT ${PROJECT_NAME}Targets
    LIBRARY DESTINATION lib
    ARCHIVE DESTINATION lib
    RUNTIME DESTINATION bin
    INCLUDES DESTINATION include
)

install(DIRECTORY include/ DESTINATION include)

# Install USD validation tool if built
if(BUILD_TESTS)
    install(TARGETS usd_validation_tool
        RUNTIME DESTINATION bin
    )
endif()

# Install required DLLs on Windows (ONLY OPENSSL NOW, ZMQ IS STATIC)
# Only relevant when OpenSSL is opted-in AND dynamically linked.
if(WIN32 AND JUSYNC_USE_OPENSSL AND NOT OPENSSL_USE_STATIC_LIBS)
    # Same soname glob as above: works with OpenSSL 3.x and 4.x installs.
    file(GLOB OPENSSL_CRYPTO_DLL "${OPENSSL_ROOT_DIR}/bin/libcrypto-*-x64.dll")
    file(GLOB OPENSSL_SSL_DLL "${OPENSSL_ROOT_DIR}/bin/libssl-*-x64.dll")
    set(INSTALL_DLLS
        "${OPENSSL_CRYPTO_DLL}"
        "${OPENSSL_SSL_DLL}"
    )

    foreach(DLL ${INSTALL_DLLS})
        if(EXISTS "${DLL}")
            install(FILES "${DLL}" DESTINATION bin)
        else()
            message(WARNING "Installation DLL not found: ${DLL}")
        endif()
    endforeach()
endif()

# ------------------------------
# Summary
# ------------------------------
message(STATUS "")
message(STATUS "=== ${PROJECT_NAME} Configuration Summary ===")
message(STATUS "Version: ${PROJECT_VERSION}")
message(STATUS "Build Type: ${CMAKE_BUILD_TYPE}")
message(STATUS "C++ Standard: ${CMAKE_CXX_STANDARD}")
message(STATUS "")
message(STATUS "Dependencies:")
message(STATUS "  ZeroMQ: STATIC BUILD from external/zmq (${ZMQ_STATIC_TARGET})")
message(STATUS "  ZeroMQ Include: ${ZMQ_INCLUDE_DIR}")
message(STATUS "  OpenSSL Include: ${OPENSSL_INCLUDE_DIR}")
message(STATUS "  OpenSSL Libraries: ${OPENSSL_LIBRARIES}")
message(STATUS "")
message(STATUS "Options:")
message(STATUS "  BUILD_TESTS: ${BUILD_TESTS}")
message(STATUS "  C-wrapper: ENABLED")
message(STATUS "  ENABLE_CUDA: ${ENABLE_CUDA}")
if(ENABLE_CUDA AND CUDA_FOUND)
message(STATUS "  CUDA Version: ${CUDA_VERSION}")
message(STATUS "  CUDA Architectures: ${CUDA_ARCHITECTURES}")
endif()
if(BUILD_TESTS)
message(STATUS "")
message(STATUS "Enhanced Test Tools:")
message(STATUS "  usd_validation_tool: Granular USD validation with modes")
message(STATUS "  CTest Integration: ENABLED with 9 test categories")
message(STATUS "  Local test targets: test_quick, test_collision, test_full, test_parallel")
message(STATUS "")
message(STATUS "Test Categories Available:")
message(STATUS "  • build_verification: Build and compilation checks")
message(STATUS "  • binary_static_check: Binary/linking validation")
message(STATUS "  • usd_basic_processing: Basic USD file loading")
message(STATUS "  • collision_simple: Simple collision generation")
message(STATUS "  • collision_complex: Complex collision generation")
message(STATUS "  • collision_convex: Convex hull collision generation")
message(STATUS "  • error_handling_tests: Error scenario validation")
message(STATUS "  • performance_benchmarks: Performance testing")
message(STATUS "  • integration_suite: Full integration testing")
endif()
if(UNIX AND NOT APPLE)
message(STATUS "")
message(STATUS "Linux Compatibility:")
message(STATUS "  GLIBC 2.35 compatibility: ENABLED")
message(STATUS "  Static C++ runtime linking: ENABLED")
message(STATUS "  Static ZMQ linking: ENABLED")
message(STATUS "  RPATH configuration: $ORIGIN")
endif()
message(STATUS "")
message(STATUS "Local Testing Commands:")
message(STATUS "  make test_quick      - Run basic validation tests")
message(STATUS "  make test_collision  - Run collision-specific tests")
message(STATUS "  make test_full       - Run full test suite")
message(STATUS "  make test_parallel   - Run tests in parallel")
message(STATUS "  ctest -V            - Run all tests with verbose output")
message(STATUS "")
message(STATUS "Static Linking Benefits:")
message(STATUS "  • No system ZMQ dependencies for end users")
message(STATUS "  • Self-contained middleware library")
message(STATUS "  • Consistent ZMQ version across deployments")
message(STATUS "  • Simplified distribution and installation")
message(STATUS "")
message(STATUS "To override OpenSSL path, use:")
message(STATUS "  cmake -DOPENSSL_ROOT_DIR=/path/to/openssl ..")
message(STATUS "Or set environment variable OPENSSL_ROOT_DIR")
message(STATUS "===========================================")
