cmake_minimum_required(VERSION 3.16)
project(vx_ohos_bridge LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Resolve workspace root cleanly (7 levels up from commons/vx_core_napi/src/main/cpp)
get_filename_component(VELOX_REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../../.." ABSOLUTE)
set(VELOX_INCLUDE_DIR "${VELOX_REPO_ROOT}/include")

if(NOT EXISTS "${VELOX_INCLUDE_DIR}/vx_core.h")
    message(FATAL_ERROR "Frozen Velox FFI header not found at: ${VELOX_INCLUDE_DIR}/vx_core.h")
endif()

# Target ABI folder matching HarmonyOS NDK OHOS_ARCH (arm64-v8a / x86_64)
if(NOT DEFINED OHOS_ARCH OR OHOS_ARCH STREQUAL "")
    set(OHOS_ARCH "arm64-v8a")
endif()

set(VX_FFI_LIB_PATH "${CMAKE_CURRENT_SOURCE_DIR}/../libs/${OHOS_ARCH}/libvx_ffi.so")

add_library(vx_ffi SHARED IMPORTED)
set_target_properties(vx_ffi PROPERTIES
    IMPORTED_LOCATION "${VX_FFI_LIB_PATH}"
    IMPORTED_SONAME "libvx_ffi.so"
    INTERFACE_INCLUDE_DIRECTORIES "${VELOX_INCLUDE_DIR}"
)

add_library(vx_ohos_bridge SHARED
    vx_napi_module.cpp
    vx_xcomponent_surface.cpp
    vx_avcodec_decoder.cpp
    vx_ohaudio_engine.cpp
)

target_include_directories(vx_ohos_bridge PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${VELOX_INCLUDE_DIR}
)

target_compile_options(vx_ohos_bridge PRIVATE
    -Wall
    -Wextra
    -Wno-unused-parameter
    $<$<CONFIG:Release>:-O3>
)

target_link_libraries(vx_ohos_bridge PUBLIC
    vx_ffi
    libace_ndk.z.so
    libace_napi.z.so
    libnative_window.so
    libnative_media_vdec.so
    libnative_media_acodec.so
    libnative_media_codecbase.so
    libnative_media_core.so
    libohaudio.so
    libhilog_ndk.z.so
)
