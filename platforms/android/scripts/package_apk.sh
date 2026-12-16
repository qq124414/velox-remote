#!/usr/bin/env bash
set -euo pipefail

# Production Android APK packager for Velox Remote.
# 1. Cross-compiles Rust core (libvx_ffi.so) for arm64-v8a & x86_64 via build_rust_android.sh
# 2. Ensures release signing keystore (env vars or deterministic local dev release keystore)
# 3. Invokes Gradle :app:assembleRelease (bootstrapping wrapper if needed)
# 4. Verifies APK signature via apksigner (if available)
# 5. Stages final installable APK to dist/VeloxRemote-<version>-arm64.apk + SHA256SUMS-android.txt

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANDROID_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${ANDROID_DIR}/../.." && pwd)"
DIST_DIR="${REPO_ROOT}/dist"

VELOX_VERSION="${VELOX_VERSION:-0.1.0}"
export VELOX_VERSION
OUTPUT_APK_NAME="VeloxRemote-${VELOX_VERSION}-arm64.apk"
OUTPUT_APK="${DIST_DIR}/${OUTPUT_APK_NAME}"
CHECKSUM_FILE="${DIST_DIR}/SHA256SUMS-android.txt"

SKIP_RUST=0
GRADLE_EXTRA_ARGS=()

for arg in "$@"; do
    case "${arg}" in
        --skip-rust)
            SKIP_RUST=1
            ;;
        --arm64-only)
            GRADLE_EXTRA_ARGS+=("-PveloxAbiFilters=arm64-v8a")
            ;;
        -h|--help)
            echo "Usage: $0 [--skip-rust] [--arm64-only]"
            echo "Env overrides: VELOX_VERSION (default 0.1.0), VELOX_KEYSTORE_PATH,"
            echo "               VELOX_KEYSTORE_PASSWORD, VELOX_KEY_ALIAS, VELOX_KEY_PASSWORD"
            exit 0
            ;;
        *)
            echo "Error: unknown argument '${arg}'" >&2
            exit 1
            ;;
    esac
done

# Normalize Android SDK / NDK environment variables for Gradle and cargo-ndk.
if [[ -z "${ANDROID_HOME:-}" && -n "${ANDROID_SDK_ROOT:-}" ]]; then
    export ANDROID_HOME="${ANDROID_SDK_ROOT}"
elif [[ -n "${ANDROID_HOME:-}" && -z "${ANDROID_SDK_ROOT:-}" ]]; then
    export ANDROID_SDK_ROOT="${ANDROID_HOME}"
fi

if [[ -z "${ANDROID_HOME:-}" ]]; then
    for candidate in "${HOME}/Library/Android/sdk" "${HOME}/Android/Sdk" "/usr/local/lib/android/sdk"; do
        if [[ -d "${candidate}" ]]; then
            export ANDROID_HOME="${candidate}"
            export ANDROID_SDK_ROOT="${candidate}"
            break
        fi
    done
fi

if [[ -z "${ANDROID_HOME:-}" || ! -d "${ANDROID_HOME}" ]]; then
    echo "Error: Android SDK not found. Set ANDROID_HOME or ANDROID_SDK_ROOT (API 35 + NDK + CMake 3.22.1)." >&2
    exit 1
fi

if [[ -z "${ANDROID_NDK_HOME:-}" && -d "${ANDROID_HOME}/ndk" ]]; then
    LATEST_NDK="$(ls -1 "${ANDROID_HOME}/ndk" 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "${LATEST_NDK}" && -d "${ANDROID_HOME}/ndk/${LATEST_NDK}" ]]; then
        export ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/${LATEST_NDK}"
    fi
fi

if ! command -v java >/dev/null 2>&1 && [[ -z "${JAVA_HOME:-}" ]]; then
    echo "Error: JDK 17+ not found. Set JAVA_HOME or add java to PATH." >&2
    exit 1
fi

echo "==> Velox Remote Android APK Packaging (v${VELOX_VERSION})"
echo "    ANDROID_HOME     = ${ANDROID_HOME}"
echo "    ANDROID_NDK_HOME = ${ANDROID_NDK_HOME:-<auto>}"

# 1. Cross-compile Rust core shared libraries (arm64-v8a & x86_64)
if [[ "${SKIP_RUST}" -eq 0 ]]; then
    bash "${SCRIPT_DIR}/build_rust_android.sh" --release
else
    echo "==> Skipping Rust cross-build (--skip-rust)"
fi

# 2. Ensure signing keystore (production env vars, or deterministic local dev release keystore)
if [[ -n "${VELOX_KEYSTORE_PATH:-}" && -f "${VELOX_KEYSTORE_PATH}" && \
      -n "${VELOX_KEYSTORE_PASSWORD:-}" && -n "${VELOX_KEY_ALIAS:-}" && \
      -n "${VELOX_KEY_PASSWORD:-}" ]]; then
    echo "==> Using release signing keystore from environment: ${VELOX_KEYSTORE_PATH}"
else
    DEV_KEYSTORE_DIR="${ANDROID_DIR}/app/build/keystore"
    DEV_KEYSTORE_PATH="${DEV_KEYSTORE_DIR}/velox-dev-release.jks"
    DEV_STORE_PASS="velox-dev-release-store"
    DEV_KEY_ALIAS="velox-release"
    DEV_KEY_PASS="velox-dev-release-key"

    KEYTOOL_BIN=""
    if [[ -n "${JAVA_HOME:-}" && -x "${JAVA_HOME}/bin/keytool" ]]; then
        KEYTOOL_BIN="${JAVA_HOME}/bin/keytool"
    elif command -v keytool >/dev/null 2>&1; then
        KEYTOOL_BIN="$(command -v keytool)"
    fi

    if [[ -n "${KEYTOOL_BIN}" ]]; then
        mkdir -p "${DEV_KEYSTORE_DIR}"
        if [[ ! -f "${DEV_KEYSTORE_PATH}" ]]; then
            echo "==> Generating deterministic local dev release keystore: ${DEV_KEYSTORE_PATH}"
            "${KEYTOOL_BIN}" -genkeypair -v \
                -keystore "${DEV_KEYSTORE_PATH}" \
                -storetype PKCS12 \
                -storepass "${DEV_STORE_PASS}" \
                -alias "${DEV_KEY_ALIAS}" \
                -keypass "${DEV_KEY_PASS}" \
                -keyalg RSA \
                -keysize 2048 \
                -validity 10000 \
                -dname "CN=Velox Remote Local Release, OU=Android, O=Velox Remote, L=Local, ST=Local, C=US" \
                >/dev/null 2>&1
        else
            echo "==> Reusing existing local dev release keystore: ${DEV_KEYSTORE_PATH}"
        fi
        export VELOX_KEYSTORE_PATH="${DEV_KEYSTORE_PATH}"
        export VELOX_KEYSTORE_PASSWORD="${DEV_STORE_PASS}"
        export VELOX_KEY_ALIAS="${DEV_KEY_ALIAS}"
        export VELOX_KEY_PASSWORD="${DEV_KEY_PASS}"
    else
        echo "==> keytool not found; relying on build.gradle.kts debug keystore fallback."
    fi
fi

# 3. Invoke Gradle :app:assembleRelease (using wrapper if present/bootstrappable, else system gradle)
pushd "${ANDROID_DIR}" >/dev/null

WRAPPER_JAR="${ANDROID_DIR}/gradle/wrapper/gradle-wrapper.jar"
if [[ -f "${WRAPPER_JAR}" ]]; then
    GRADLE_CMD=("${ANDROID_DIR}/gradlew")
elif command -v gradle >/dev/null 2>&1; then
    GRADLE_CMD=("gradle")
else
    popd >/dev/null
    echo "Error: Neither gradle/wrapper/gradle-wrapper.jar nor system 'gradle' is available." >&2
    echo "Install Gradle 8.11.1 or run 'gradle wrapper --gradle-version 8.11.1' in platforms/android." >&2
    exit 1
fi

echo "==> Running ${GRADLE_CMD[*]} --no-daemon :app:assembleRelease ${GRADLE_EXTRA_ARGS[*]:-}"
if [[ "${#GRADLE_EXTRA_ARGS[@]}" -gt 0 ]]; then
    "${GRADLE_CMD[@]}" --no-daemon :app:assembleRelease "${GRADLE_EXTRA_ARGS[@]}"
else
    "${GRADLE_CMD[@]}" --no-daemon :app:assembleRelease
fi

popd >/dev/null

# 4. Locate signed release APK & verify signature with apksigner when available
APK_SOURCE="${ANDROID_DIR}/app/build/outputs/apk/release/app-release.apk"
if [[ ! -f "${APK_SOURCE}" ]]; then
    echo "Error: Expected signed release APK not found at ${APK_SOURCE}" >&2
    exit 1
fi

APKSIGNER_BIN=""
if command -v apksigner >/dev/null 2>&1; then
    APKSIGNER_BIN="$(command -v apksigner)"
elif [[ -d "${ANDROID_HOME}/build-tools" ]]; then
    LATEST_BT="$(ls -1 "${ANDROID_HOME}/build-tools" 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "${LATEST_BT}" && -x "${ANDROID_HOME}/build-tools/${LATEST_BT}/apksigner" ]]; then
        APKSIGNER_BIN="${ANDROID_HOME}/build-tools/${LATEST_BT}/apksigner"
    fi
fi

if [[ -n "${APKSIGNER_BIN}" ]]; then
    echo "==> Verifying APK signature via ${APKSIGNER_BIN}..."
    "${APKSIGNER_BIN}" verify --verbose --print-certs "${APK_SOURCE}"
else
    echo "==> Notice: apksigner not found in PATH or ANDROID_HOME/build-tools; skipping apksigner verify."
fi

# 5. Stage final APK into dist/ and generate SHA-256 checksum
mkdir -p "${DIST_DIR}"
cp -f "${APK_SOURCE}" "${OUTPUT_APK}"

pushd "${DIST_DIR}" >/dev/null
if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${OUTPUT_APK_NAME}" > "${CHECKSUM_FILE}"
elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${OUTPUT_APK_NAME}" > "${CHECKSUM_FILE}"
else
    echo "Warning: neither shasum nor sha256sum found; skipping SHA-256 checksum generation." >&2
fi
popd >/dev/null

echo "==> Successfully packaged Android APK:"
ls -lh "${OUTPUT_APK}"
if [[ -f "${CHECKSUM_FILE}" ]]; then
    echo "==> SHA-256 (${CHECKSUM_FILE}):"
    cat "${CHECKSUM_FILE}"
fi
