#!/usr/bin/env bash
set -euo pipefail

# Cross-compiles the shared Rust core (vx-ffi -> libvx_ffi.so) for Android ABIs
# (arm64-v8a & x86_64) into platforms/android/app/src/main/jniLibs/ via cargo-ndk.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANDROID_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${ANDROID_DIR}/../.." && pwd)"
JNI_LIBS_DIR="${ANDROID_DIR}/app/src/main/jniLibs"
ANDROID_PLATFORM="${ANDROID_PLATFORM:-29}"

PROFILE="release"
if [[ "${1:-}" == "--debug" ]]; then
    PROFILE="debug"
elif [[ "${1:-}" == "--release" || -z "${1:-}" ]]; then
    PROFILE="release"
else
    echo "Usage: $0 [--release|--debug]" >&2
    exit 1
fi

if ! command -v cargo >/dev/null 2>&1; then
    echo "Error: cargo not found in PATH. Install Rust via https://rustup.rs" >&2
    exit 1
fi

if ! cargo ndk --version >/dev/null 2>&1; then
    echo "Error: cargo-ndk is not installed." >&2
    echo "Install it with: cargo install cargo-ndk" >&2
    echo "And ensure Android targets are installed:" >&2
    echo "  rustup target add aarch64-linux-android x86_64-linux-android" >&2
    exit 1
fi

if command -v rustup >/dev/null 2>&1; then
    INSTALLED_TARGETS="$(rustup target list --installed)"
    for target in aarch64-linux-android x86_64-linux-android; do
        if ! grep -qx "${target}" <<< "${INSTALLED_TARGETS}"; then
            echo "Installing missing Rust target: ${target}"
            rustup target add "${target}"
        fi
    done
fi

mkdir -p "${JNI_LIBS_DIR}/arm64-v8a" "${JNI_LIBS_DIR}/x86_64"

echo "==> Building libvx_ffi.so (${PROFILE}, API ${ANDROID_PLATFORM}) for arm64-v8a & x86_64..."
pushd "${REPO_ROOT}" >/dev/null

CARGO_ARGS=(build -p vx-ffi)
if [[ "${PROFILE}" == "release" ]]; then
    CARGO_ARGS=(build --release -p vx-ffi)
fi

cargo ndk \
    --platform "${ANDROID_PLATFORM}" \
    -t arm64-v8a \
    -t x86_64 \
    -o "${JNI_LIBS_DIR}" \
    "${CARGO_ARGS[@]}"

popd >/dev/null

for abi in arm64-v8a x86_64; do
    SO_PATH="${JNI_LIBS_DIR}/${abi}/libvx_ffi.so"
    if [[ ! -f "${SO_PATH}" ]]; then
        echo "Error: expected output ${SO_PATH} was not generated." >&2
        exit 1
    fi
done

echo "==> Successfully built Android Rust core libraries:"
ls -lh "${JNI_LIBS_DIR}/arm64-v8a/libvx_ffi.so" "${JNI_LIBS_DIR}/x86_64/libvx_ffi.so"
