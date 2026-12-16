#!/usr/bin/env bash
set -euo pipefail

# Host-aware local installer packager for Velox Remote (macOS, Android, Windows).
# Builds every installer supported by the current host OS and installed toolchains,
# clearly reports missing prerequisites for optional targets, and writes dist/SHA256SUMS.txt.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${REPO_ROOT}/dist"

RUN_MACOS=1
RUN_ANDROID=1
RUN_WINDOWS=1
EXPLICIT_ONLY=""
RUN_TESTS=0

usage() {
  cat <<'EOF'
Velox Remote Local Installer Packager (macOS, Windows, Android)

Usage:
  scripts/package_all.sh [OPTIONS]

Options:
  --only <macos|android|windows>  Package only the specified platform (fails if unsupported)
  --skip-macos                    Skip macOS (.dmg + .pkg) packaging
  --skip-android                  Skip Android (.apk) packaging
  --skip-windows                  Skip Windows (.exe + .zip) packaging
  --test                          Run `cargo test --workspace --release` before packaging
  -h, --help                      Show this help message

Outputs (written to dist/):
  macOS:   dist/VeloxRemote-0.1.0-arm64.dmg, dist/VeloxRemote-0.1.0-arm64.pkg
  Windows: dist/VeloxRemote-Setup-0.1.0-x64.exe, dist/VeloxRemote-0.1.0-win64-portable.zip
  Android: dist/VeloxRemote-0.1.0-arm64.apk
  Unified: dist/SHA256SUMS.txt
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --only)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --only requires a platform name (macos|android|windows)." >&2
        exit 1
      fi
      EXPLICIT_ONLY="$2"
      RUN_MACOS=0
      RUN_ANDROID=0
      RUN_WINDOWS=0
      case "${EXPLICIT_ONLY}" in
        macos) RUN_MACOS=1 ;;
        android) RUN_ANDROID=1 ;;
        windows) RUN_WINDOWS=1 ;;
        *)
          echo "ERROR: Unsupported --only target '${EXPLICIT_ONLY}'. Use macos, android, or windows." >&2
          exit 1
          ;;
      esac
      shift 2
      ;;
    --skip-macos) RUN_MACOS=0; shift ;;
    --skip-android) RUN_ANDROID=0; shift ;;
    --skip-windows) RUN_WINDOWS=0; shift ;;
    --test) RUN_TESTS=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "ERROR: Unknown option '$1'. Run with --help for usage." >&2
      exit 1
      ;;
  esac
done

HOST_UNAME="$(uname -s)"
case "${HOST_UNAME}" in
  Darwin*) HOST_OS="macos" ;;
  Linux*) HOST_OS="linux" ;;
  MINGW*|MSYS*|CYGWIN*) HOST_OS="windows" ;;
  *) HOST_OS="unknown" ;;
esac

echo "============================================================"
echo " Velox Remote Installer Packager"
echo " Host OS:   ${HOST_OS} (${HOST_UNAME} / $(uname -m))"
echo " Repo root: ${REPO_ROOT}"
echo " Output:    ${DIST_DIR}"
echo "============================================================"

mkdir -p "${DIST_DIR}"

if [[ "${RUN_TESTS}" -eq 1 ]]; then
  echo ""
  echo "==> Running Rust core workspace release tests..."
  cargo test --manifest-path "${REPO_ROOT}/Cargo.toml" --workspace --release
fi

BUILT_ARTIFACTS=()
SKIPPED_NOTES=()

# ---------------------------------------------------------------------------
# 1. macOS (.dmg + .pkg)
# ---------------------------------------------------------------------------
if [[ "${RUN_MACOS}" -eq 1 ]]; then
  echo ""
  echo "==> [macOS] Checking macOS packaging environment..."
  if [[ "${HOST_OS}" != "macos" ]]; then
    msg="macOS (.dmg/.pkg): requires an Apple Silicon macOS host (or GitHub Actions macos-14)."
    echo "    SKIP: ${msg}"
    SKIPPED_NOTES+=("${msg}")
    if [[ "${EXPLICIT_ONLY}" == "macos" ]]; then
      exit 1
    fi
  else
    bash "${REPO_ROOT}/platforms/macos/Scripts/package_app.sh"
    for f in "VeloxRemote-0.1.0-arm64.dmg" "VeloxRemote-0.1.0-arm64.pkg"; do
      if [[ -f "${DIST_DIR}/${f}" ]]; then
        BUILT_ARTIFACTS+=("${f}")
      fi
    done
  fi
fi

# ---------------------------------------------------------------------------
# 2. Android (.apk)
# ---------------------------------------------------------------------------
check_android_prereqs() {
  local missing=()

  # Resolve Android SDK directory (also check default macOS/Linux locations)
  local sdk_dir="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [[ -z "${sdk_dir}" ]]; then
    if [[ -d "${HOME}/Library/Android/sdk" ]]; then
      sdk_dir="${HOME}/Library/Android/sdk"
      export ANDROID_HOME="${sdk_dir}"
      export ANDROID_SDK_ROOT="${sdk_dir}"
    elif [[ -d "${HOME}/Android/Sdk" ]]; then
      sdk_dir="${HOME}/Android/Sdk"
      export ANDROID_HOME="${sdk_dir}"
      export ANDROID_SDK_ROOT="${sdk_dir}"
    fi
  fi

  if [[ -z "${sdk_dir}" || ! -d "${sdk_dir}" ]]; then
    missing+=("Android SDK (set ANDROID_HOME / ANDROID_SDK_ROOT with platforms;android-35 and cmake;3.22.1)")
  fi

  local ndk_dir="${ANDROID_NDK_HOME:-}"
  if [[ -z "${ndk_dir}" && -n "${sdk_dir}" && -d "${sdk_dir}/ndk" ]]; then
    ndk_dir="$(find "${sdk_dir}/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1 || true)"
    if [[ -n "${ndk_dir}" ]]; then
      export ANDROID_NDK_HOME="${ndk_dir}"
    fi
  fi
  if [[ -z "${ndk_dir}" || ! -d "${ndk_dir}" ]]; then
    missing+=("Android NDK 27+ (set ANDROID_NDK_HOME or install ndk;27.2.12479018 via sdkmanager)")
  fi

  if ! command -v java >/dev/null 2>&1; then
    missing+=("JDK 17+ (install Temurin JDK 17 and set JAVA_HOME)")
  fi

  if ! cargo ndk --version >/dev/null 2>&1; then
    missing+=("cargo-ndk (install via: cargo install cargo-ndk)")
  fi

  if ! command -v rustup >/dev/null 2>&1; then
    missing+=("rustup with Android targets (rustup target add aarch64-linux-android x86_64-linux-android)")
  else
    local installed_targets
    installed_targets="$(rustup target list --installed 2>/dev/null || true)"
    for t in aarch64-linux-android x86_64-linux-android; do
      if ! grep -qx "${t}" <<< "${installed_targets}"; then
        missing+=("Rust target '${t}' (install via: rustup target add ${t})")
      fi
    done
  fi

  if ! command -v gradle >/dev/null 2>&1 && [[ ! -f "${REPO_ROOT}/platforms/android/gradle/wrapper/gradle-wrapper.jar" ]]; then
    missing+=("Gradle 8.11.1 (install via: brew install gradle, or bootstrap platforms/android/gradle/wrapper/gradle-wrapper.jar)")
  fi

  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "    Android APK prerequisites missing on this host:"
    for item in "${missing[@]}"; do
      echo "      - ${item}"
    done
    return 1
  fi
  return 0
}

if [[ "${RUN_ANDROID}" -eq 1 ]]; then
  echo ""
  echo "==> [Android] Checking Android APK packaging environment..."
  APK_SCRIPT="${REPO_ROOT}/platforms/android/scripts/package_apk.sh"
  if [[ ! -f "${APK_SCRIPT}" ]]; then
    msg="Android (.apk): missing ${APK_SCRIPT}."
    echo "    SKIP: ${msg}"
    SKIPPED_NOTES+=("${msg}")
    if [[ "${EXPLICIT_ONLY}" == "android" ]]; then
      exit 1
    fi
  elif check_android_prereqs; then
    bash "${APK_SCRIPT}"
    if [[ -f "${DIST_DIR}/VeloxRemote-0.1.0-arm64.apk" ]]; then
      BUILT_ARTIFACTS+=("VeloxRemote-0.1.0-arm64.apk")
    fi
  else
    msg="Android (.apk): skipped due to missing local Android SDK/NDK/rustup/cargo-ndk/Gradle prerequisites (or build via GitHub Actions .github/workflows/build-installers.yml)."
    echo "    SKIP: ${msg}"
    SKIPPED_NOTES+=("${msg}")
    if [[ "${EXPLICIT_ONLY}" == "android" ]]; then
      exit 1
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 3. Windows (.exe + portable .zip)
# ---------------------------------------------------------------------------
if [[ "${RUN_WINDOWS}" -eq 1 ]]; then
  echo ""
  echo "==> [Windows] Checking Windows packaging environment..."
  if [[ "${HOST_OS}" != "windows" ]]; then
    msg="Windows (.exe/.zip): requires a Windows 10/11 x64 host with Visual Studio 2022 + Windows App SDK + vcpkg + Inno Setup 6 (run: platforms\\windows\\scripts\\build_windows.ps1 -Package), or trigger .github/workflows/build-installers.yml on GitHub Actions."
    echo "    SKIP: ${msg}"
    SKIPPED_NOTES+=("${msg}")
    if [[ "${EXPLICIT_ONLY}" == "windows" ]]; then
      exit 1
    fi
  else
    PS_BIN="powershell.exe"
    if command -v pwsh >/dev/null 2>&1; then
      PS_BIN="pwsh"
    fi
    "${PS_BIN}" -NoProfile -ExecutionPolicy Bypass \
      -File "${REPO_ROOT}/platforms/windows/scripts/build_windows.ps1" \
      -Configuration Release -Arch x64 -Package
    for f in "VeloxRemote-Setup-0.1.0-x64.exe" "VeloxRemote-0.1.0-win64-portable.zip"; do
      if [[ -f "${DIST_DIR}/${f}" ]]; then
        BUILT_ARTIFACTS+=("${f}")
      fi
    done
  fi
fi

# ---------------------------------------------------------------------------
# 4. Unified SHA-256 Checksums
# ---------------------------------------------------------------------------
echo ""
echo "==> Generating unified SHA-256 checksums for available installers in ${DIST_DIR}..."
KNOWN_INSTALLERS=(
  "VeloxRemote-0.1.0-arm64.dmg"
  "VeloxRemote-0.1.0-arm64.pkg"
  "VeloxRemote-Setup-0.1.0-x64.exe"
  "VeloxRemote-0.1.0-win64-portable.zip"
  "VeloxRemote-0.1.0-arm64.apk"
)

PRESENT_INSTALLERS=()
for f in "${KNOWN_INSTALLERS[@]}"; do
  if [[ -f "${DIST_DIR}/${f}" ]]; then
    PRESENT_INSTALLERS+=("${f}")
  fi
done

if [[ ${#PRESENT_INSTALLERS[@]} -gt 0 ]]; then
  pushd "${DIST_DIR}" >/dev/null
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${PRESENT_INSTALLERS[@]}" > SHA256SUMS.txt
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${PRESENT_INSTALLERS[@]}" > SHA256SUMS.txt
  else
    echo "WARN: Neither shasum nor sha256sum found; skipping SHA256SUMS.txt generation." >&2
  fi
  popd >/dev/null
fi

echo ""
echo "============================================================"
echo " Packaging Summary"
echo "============================================================"
if [[ ${#BUILT_ARTIFACTS[@]} -gt 0 ]]; then
  echo "Built in this run:"
  for f in "${BUILT_ARTIFACTS[@]}"; do
    ls -lh "${DIST_DIR}/${f}"
  done
else
  echo "Built in this run: (none)"
fi

if [[ -f "${DIST_DIR}/SHA256SUMS.txt" ]]; then
  echo ""
  echo "Unified checksums (${DIST_DIR}/SHA256SUMS.txt):"
  cat "${DIST_DIR}/SHA256SUMS.txt"
fi

if [[ ${#SKIPPED_NOTES[@]} -gt 0 ]]; then
  echo ""
  echo "Skipped / cross-OS notes:"
  for note in "${SKIPPED_NOTES[@]}"; do
    echo "  * ${note}"
  done
fi
