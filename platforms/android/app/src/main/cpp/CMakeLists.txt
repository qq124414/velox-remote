cmake_minimum_required(VERSION 3.22.1)
project(velox_android LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Frozen C99 core ABI header: platforms/android/app/src/main/cpp -> ../../../../../../include/vx_core.h
get_filename_component(VELOX_ROOT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../.." ABSOLUTE)
set(VELOX_INCLUDE_DIR "${VELOX_ROOT_DIR}/include")
set(VELOX_JNILIBS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../jniLibs")

if(NOT EXISTS "${VELOX_INCLUDE_DIR}/vx_core.h")
    message(FATAL_ERROR "Missing frozen Velox C ABI header at ${VELOX_INCLUDE_DIR}/vx_core.h")
endif()

# Prebuilt Rust core shared library produced by platforms/android/scripts/build_rust_android.sh (cargo-ndk)
set(VX_FFI_SO "${VELOX_JNILIBS_DIR}/${ANDROID_ABI}/libvx_ffi.so")
if(NOT EXISTS "${VX_FFI_SO}")
    message(WARNING "Prebuilt ${VX_FFI_SO} not found yet. Run platforms/android/scripts/build_rust_android.sh before building the APK.")
endif()

add_library(vx_ffi SHARED IMPORTED)
set_target_properties(vx_ffi PROPERTIES
    IMPORTED_LOCATION "${VX_FFI_SO}"
    INTERFACE_INCLUDE_DIRECTORIES "${VELOX_INCLUDE_DIR}"
)

# Official Android NDK libraries
find_library(MEDIANDK_LIB mediandk REQUIRED)
find_library(ANDROID_LIB android REQUIRED)
find_library(AAUDIO_LIB aaudio REQUIRED)
find_library(LOG_LIB log REQUIRED)

add_library(velox_android SHARED
    vx_jni_bridge.cpp
    vx_android_decoder.cpp
    vx_android_audio.cpp
)

target_include_directories(velox_android PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}"
    "${VELOX_INCLUDE_DIR}"
)

target_compile_options(velox_android PRIVATE
    -Wall
    -Wextra
    -Wno-unused-parameter
    -fvisibility=hidden
)

# Android 15 (API 35) 16 KB ELF page alignment requirement
target_link_options(velox_android PRIVATE
    "-Wl,-z,max-page-size=16384"
)

target_link_libraries(velox_android PRIVATE
    vx_ffi
    ${MEDIANDK_LIB}
    ${ANDROID_LIB}
    ${AAUDIO_LIB}
    ${LOG_LIB}
)
