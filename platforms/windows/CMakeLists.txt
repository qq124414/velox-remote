cmake_minimum_required(VERSION 3.26)
project(VeloxRemoteWindows VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(NOT WIN32)
    message(STATUS "Configuring VeloxRemoteWindows on non-Windows host for inspection only.")
endif()

option(VELOX_BUILD_SHARED_CORE "Build VeloxMediaCore as a shared DLL instead of static lib" OFF)
option(VELOX_USE_VCPKG_DEPS "Find wil, cppwinrt, vigemclient, nlohmann-json via vcpkg" ON)

set(VELOX_ROOT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../..")
set(VELOX_INCLUDE_DIR "${VELOX_ROOT_DIR}/include")
set(VELOX_RUST_RELEASE_LIB_DIR "${VELOX_ROOT_DIR}/target/release")

if(WIN32)
    add_compile_definitions(
        UNICODE
        _UNICODE
        WIN32_LEAN_AND_MEAN
        NOMINMAX
        WINVER=0x0A00
        _WIN32_WINNT=0x0A00
    )
endif()

# Locate Rust FFI import library (`vx_ffi.dll.lib` or `vx_ffi.lib`)
find_library(VX_FFI_LIBRARY
    NAMES vx_ffi.dll vx_ffi
    HINTS
        "${VELOX_RUST_RELEASE_LIB_DIR}"
        "${VELOX_ROOT_DIR}/target/x86_64-pc-windows-msvc/release"
        "${VELOX_ROOT_DIR}/target/aarch64-pc-windows-msvc/release"
)

if(VELOX_USE_VCPKG_DEPS AND WIN32)
    find_package(wil CONFIG REQUIRED)
    find_package(nlohmann_json CONFIG REQUIRED)
    find_package(cppwinrt CONFIG QUIET)
    find_package(vigemclient CONFIG QUIET)
endif()

set(VELOX_MEDIA_CORE_SOURCES
    src/bridge/VxCoreBridge.cpp
    src/media/DxgiCapture.cpp
    src/media/VideoEncoder.cpp
    src/media/VideoDecoder.cpp
    src/media/D3D11SwapChainRenderer.cpp
    src/media/WasapiAudioEngine.cpp
    src/media/HostInputInjector.cpp
    src/media/VirtualDisplayManager.cpp
    src/service/VeloxService.cpp
)

set(VELOX_MEDIA_CORE_HEADERS
    src/bridge/VxCoreBridge.h
    src/media/DxgiCapture.h
    src/media/VideoEncoder.h
    src/media/VideoDecoder.h
    src/media/D3D11SwapChainRenderer.h
    src/media/WasapiAudioEngine.h
    src/media/HostInputInjector.h
    src/media/VirtualDisplayManager.h
    src/service/VeloxService.h
)

if(VELOX_BUILD_SHARED_CORE)
    add_library(VeloxMediaCore SHARED ${VELOX_MEDIA_CORE_SOURCES} ${VELOX_MEDIA_CORE_HEADERS})
else()
    add_library(VeloxMediaCore STATIC ${VELOX_MEDIA_CORE_SOURCES} ${VELOX_MEDIA_CORE_HEADERS})
endif()

target_include_directories(VeloxMediaCore
    PUBLIC
        "${CMAKE_CURRENT_SOURCE_DIR}/src"
        "${VELOX_INCLUDE_DIR}"
)

target_compile_features(VeloxMediaCore PUBLIC cxx_std_20)

if(MSVC)
    target_compile_options(VeloxMediaCore PRIVATE
        /W4
        /permissive-
        /Zc:__cplusplus
        /EHsc
        /utf-8
    )
endif()

if(WIN32)
    target_link_libraries(VeloxMediaCore
        PUBLIC
            d3d11
            d3dcompiler
            dxgi
            dxguid
            mfplat
            mfuuid
            mf
            mfreadwrite
            strmiids
            uuid
            avrt
            mmdevapi
            ole32
            oleaut32
            setupapi
            wtsapi32
            advapi32
            userenv
            user32
            gdi32
            dwmapi
            shell32
            powrprof
            windowscodecs
            ws2_32
            bcrypt
            ntdll
    )

    if(TARGET WIL::WIL)
        target_link_libraries(VeloxMediaCore PUBLIC WIL::WIL)
    endif()

    if(TARGET nlohmann_json::nlohmann_json)
        target_link_libraries(VeloxMediaCore PUBLIC nlohmann_json::nlohmann_json)
    endif()

    if(TARGET Microsoft::CppWinRT)
        target_link_libraries(VeloxMediaCore PUBLIC Microsoft::CppWinRT)
    endif()

    if(TARGET vigemclient::vigemclient)
        target_link_libraries(VeloxMediaCore PUBLIC vigemclient::vigemclient)
        target_compile_definitions(VeloxMediaCore PUBLIC VELOX_HAS_VIGEMCLIENT=1)
    endif()

    if(VX_FFI_LIBRARY)
        target_link_libraries(VeloxMediaCore PUBLIC "${VX_FFI_LIBRARY}")
    else()
        message(WARNING "vx_ffi.dll.lib not found yet — build Rust core with `cargo build -p vx-ffi --release` before linking.")
    endif()
endif()

# Production Session 0 LocalSystem SCM Service executable (`--install`, `--uninstall`, `--service`, `--worker`)
add_executable(VeloxRemoteSvc
    src/service/VeloxServiceMain.cpp
)

target_link_libraries(VeloxRemoteSvc
    PRIVATE
        VeloxMediaCore
)

if(MSVC)
    target_compile_options(VeloxRemoteSvc PRIVATE
        /W4
        /permissive-
        /Zc:__cplusplus
        /EHsc
        /utf-8
    )
endif()

if(WIN32)
    set_target_properties(VeloxMediaCore VeloxRemoteSvc PROPERTIES
        VS_WINDOWS_TARGET_PLATFORM_MIN_VERSION "10.0.19041.0"
    )
endif()
