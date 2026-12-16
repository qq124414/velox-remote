#!/usr/bin/env bash
# Cross-compile Velox Remote headless Rust core (libvx_ffi.so) for HarmonyOS NEXT (API 12+).
#
# Targets:
#   - aarch64-unknown-linux-ohos -> commons/vx_core_napi/src/main/libs/arm64-v8a/libvx_ffi.so
#   - x86_64-unknown-linux-ohos  -> commons/vx_core_napi/src/main/libs/x86_64/libvx_ffi.so (optional)
#
# Prerequisites:
#   1. DevEco Studio 5.0+ with HarmonyOS NEXT API 12+ Native SDK (NDK) installed.
#   2. Export OHOS_NDK_HOME pointing to the native SDK directory, e.g.:
#        macOS: export OHOS_NDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
#        Linux: export OHOS_NDK_HOME="$HOME/ohos-sdk/linux/native"
#   3. Rust toolchain with OHOS target installed:
#        rustup target add aarch64-unknown-linux-ohos
#        (optional emulator): rustup target add x86_64-unknown-linux-ohos

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OHOS_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${OHOS_ROOT}/../.." && pwd)"
LIBS_ROOT="${OHOS_ROOT}/commons/vx_core_napi/src/main/libs"

# Default to arm64-v8a; pass "all" or "x86_64" to include emulator ABI.
TARGET_MODE="${1:-arm64}"

# Prefer rustup toolchain shims over keg-only/Homebrew system rustc when present.
if [[ -d "/opt/homebrew/opt/rustup/bin" ]]; then
    export PATH="/opt/homebrew/opt/rustup/bin:${HOME}/.cargo/bin:${PATH}"
elif [[ -d "${HOME}/.cargo/bin" ]]; then
    export PATH="${HOME}/.cargo/bin:${PATH}"
fi

# Auto-detect DevEco Studio Native SDK on macOS if OHOS_NDK_HOME is unset.
if [[ -z "${OHOS_NDK_HOME:-}" ]]; then
    for candidate in \
        "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native" \
        "/Applications/DevEco-Studio.app/Contents/sdk/HarmonyOS-NEXT-DB1/openharmony/native" \
        "${HOME}/Library/Huawei/Sdk/openharmony/12/native" \
        "${HOME}/ohos-sdk/native"; do
        if [[ -d "${candidate}/llvm/bin" ]]; then
            export OHOS_NDK_HOME="${candidate}"
            break
        fi
    done
fi

if [[ -z "${OHOS_NDK_HOME:-}" || ! -d "${OHOS_NDK_HOME}/llvm/bin" ]]; then
    echo "ERROR: OHOS_NDK_HOME is not set or missing llvm/bin." >&2
    echo "Export OHOS_NDK_HOME to your HarmonyOS NEXT Native SDK (API 12+) directory." >&2
    exit 1
fi

LLVM_BIN="${OHOS_NDK_HOME}/llvm/bin"
SYSROOT="${OHOS_NDK_HOME}/sysroot"

if [[ ! -d "${SYSROOT}" ]]; then
    echo "ERROR: HarmonyOS NDK sysroot not found at ${SYSROOT}" >&2
    exit 1
fi

WRAPPER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/velox-ohos-cc.XXXXXX")"
trap 'rm -rf "${WRAPPER_DIR}"' EXIT

create_clang_wrapper() {
    local triple="$1"
    local wrapper_path="$2"
    cat > "${wrapper_path}" <<EOF
#!/usr/bin/env bash
exec "${LLVM_BIN}/clang" \\
    --target=${triple} \\
    --sysroot="${SYSROOT}" \\
    -D__MUSL__ \\
    "\$@"
EOF
    chmod +x "${wrapper_path}"
}

build_abi() {
    local rust_target="$1"
    local ohos_abi="$2"
    local clang_triple="$3"
    local env_suffix="$4"

    echo "==> Checking Rust target: ${rust_target}"
    if ! rustup target list --installed | grep -qx "${rust_target}"; then
        echo "Installing missing Rust target ${rust_target}..."
        rustup target add "${rust_target}"
    fi

    local cc_wrapper="${WRAPPER_DIR}/cc-${ohos_abi}.sh"
    create_clang_wrapper "${clang_triple}" "${cc_wrapper}"

    echo "==> Building vx-ffi (${rust_target} -> ${ohos_abi}, release, zero-CMake ring-only)"
    (
        cd "${REPO_ROOT}"
        export "CC_${env_suffix}=${cc_wrapper}"
        export "AR_${env_suffix}=${LLVM_BIN}/llvm-ar"
        export "RANLIB_${env_suffix}=${LLVM_BIN}/llvm-ranlib"
        export "CARGO_TARGET_$(echo "${env_suffix}" | tr '[:lower:]' '[:upper:]')_LINKER=${cc_wrapper}"
        export "CARGO_TARGET_$(echo "${env_suffix}" | tr '[:lower:]' '[:upper:]')_AR=${LLVM_BIN}/llvm-ar"
        export "CFLAGS_${env_suffix}=--target=${clang_triple} --sysroot=${SYSROOT} -D__MUSL__"

        cargo build --release -p vx-ffi --target "${rust_target}"
    )

    local built_so="${REPO_ROOT}/target/${rust_target}/release/libvx_ffi.so"
    local dest_dir="${LIBS_ROOT}/${ohos_abi}"
    mkdir -p "${dest_dir}"

    if [[ ! -f "${built_so}" ]]; then
        echo "ERROR: Expected shared library not produced at ${built_so}" >&2
        exit 1
    fi

    cp -f "${built_so}" "${dest_dir}/libvx_ffi.so"
    "${LLVM_BIN}/llvm-strip" --strip-unneeded "${dest_dir}/libvx_ffi.so" || true

    echo "==> Installed: ${dest_dir}/libvx_ffi.so ($(du -h "${dest_dir}/libvx_ffi.so" | awk '{print $1}'))"
}

case "${TARGET_MODE}" in
    arm64|arm64-v8a)
        build_abi "aarch64-unknown-linux-ohos" "arm64-v8a" "aarch64-linux-ohos" "aarch64_unknown_linux_ohos"
        ;;
    x86_64)
        build_abi "x86_64-unknown-linux-ohos" "x86_64" "x86_64-linux-ohos" "x86_64_unknown_linux_ohos"
        ;;
    all)
        build_abi "aarch64-unknown-linux-ohos" "arm64-v8a" "aarch64-linux-ohos" "aarch64_unknown_linux_ohos"
        build_abi "x86_64-unknown-linux-ohos" "x86_64" "x86_64-linux-ohos" "x86_64_unknown_linux_ohos"
        ;;
    *)
        echo "Usage: $0 [arm64|x86_64|all]" >&2
        exit 1
        ;;
esac

echo "==> Done! Open ${OHOS_ROOT} in DevEco Studio 5.0+ and run Build > Build Hap(s)/APP(s)."
