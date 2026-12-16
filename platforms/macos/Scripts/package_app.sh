#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${MACOS_DIR}/../.." && pwd)"

APP_NAME="VeloxRemote"
APP_DISPLAY_NAME="Velox Remote"
EXECUTABLE_NAME="VeloxRemoteApp"
BUNDLE_ID="com.veloxremote.macos"
APP_VERSION="${VELOX_VERSION:-0.1.0}"
ARCH="${VELOX_ARCH:-$(uname -m)}"

DIST_DIR="${REPO_ROOT}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_BUNDLE_DIR="${CONTENTS_DIR}/MacOS"
FRAMEWORKS_DIR="${CONTENTS_DIR}/Frameworks"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

DMG_VOLUME_NAME="${APP_DISPLAY_NAME} ${APP_VERSION}"
DMG_FILENAME="${APP_NAME}-${APP_VERSION}-${ARCH}.dmg"
PKG_FILENAME="${APP_NAME}-${APP_VERSION}-${ARCH}.pkg"
DMG_PATH="${DIST_DIR}/${DMG_FILENAME}"
PKG_PATH="${DIST_DIR}/${PKG_FILENAME}"
CHECKSUM_FILE="${DIST_DIR}/SHA256SUMS-macos.txt"

INFO_PLIST="${MACOS_DIR}/Resources/Info.plist"
ENTITLEMENTS="${MACOS_DIR}/Resources/VeloxRemote.entitlements"
MASTER_LOGO_SVG="${REPO_ROOT}/assets/logo/velox-logo.svg"
APP_ICON_ICNS="${MACOS_DIR}/Resources/AppIcon.icns"
RUST_DYLIB="${REPO_ROOT}/target/release/libvx_ffi.dylib"
RUST_RELAY="${REPO_ROOT}/target/release/vx-relay"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
PKG_SIGN_IDENTITY="${PKG_CODESIGN_IDENTITY:-}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/velox_macos_pkg.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "==> [1/9] Checking Rust release artifacts..."
if [[ ! -f "${RUST_DYLIB}" || ! -f "${RUST_RELAY}" ]]; then
  echo "    Building Rust workspace (libvx_ffi + vx-relay) in release mode..."
  cargo build --manifest-path "${REPO_ROOT}/Cargo.toml" --workspace --release
fi

if [[ ! -f "${RUST_DYLIB}" ]]; then
  echo "ERROR: Expected ${RUST_DYLIB} after Rust build." >&2
  exit 1
fi

echo "==> [2/9] Building SwiftPM release binary (${EXECUTABLE_NAME})..."
swift build --package-path "${MACOS_DIR}" -c release

BIN_DIR="$(swift build --package-path "${MACOS_DIR}" -c release --show-bin-path)"
BUILT_BINARY="${BIN_DIR}/${EXECUTABLE_NAME}"
if [[ ! -x "${BUILT_BINARY}" ]]; then
  echo "ERROR: Built executable not found at ${BUILT_BINARY}." >&2
  exit 1
fi

echo "==> [3/9] Generating AppIcon.icns and assembling ${APP_BUNDLE}..."
if [[ -f "${MASTER_LOGO_SVG}" ]]; then
  ICONSET_DIR="${WORK_DIR}/AppIcon.iconset"
  mkdir -p "${ICONSET_DIR}"
  swift - "${MASTER_LOGO_SVG}" "${ICONSET_DIR}" <<'SWIFT'
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: rasterize <svg> <iconset_dir>\n", stderr)
    exit(1)
}
let svgPath = args[1]
let outDir = args[2]

guard let svgImage = NSImage(contentsOfFile: svgPath) else {
    fputs("ERROR: Failed to load SVG via NSImage at \(svgPath)\n", stderr)
    exit(1)
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in specs {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("ERROR: Failed to allocate bitmap rep for \(px)px\n", stderr)
        exit(1)
    }
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        fputs("ERROR: Failed to create NSGraphicsContext\n", stderr)
        exit(1)
    }
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: px, height: px).fill()
    svgImage.draw(
        in: NSRect(x: 0, y: 0, width: px, height: px),
        from: .zero,
        operation: .sourceOver,
        fraction: 1.0
    )
    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fputs("ERROR: Failed to encode PNG for \(filename)\n", stderr)
        exit(1)
    }
    try pngData.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(filename))
}
SWIFT
  /usr/bin/iconutil -c icns "${ICONSET_DIR}" -o "${APP_ICON_ICNS}"
fi

if [[ ! -s "${APP_ICON_ICNS}" ]]; then
  echo "ERROR: Expected non-empty ${APP_ICON_ICNS}." >&2
  exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_BUNDLE_DIR}" "${FRAMEWORKS_DIR}" "${RESOURCES_DIR}"

cp "${BUILT_BINARY}" "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}"
chmod 755 "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}"

cp "${INFO_PLIST}" "${CONTENTS_DIR}/Info.plist"
plutil -lint "${CONTENTS_DIR}/Info.plist"

cp "${APP_ICON_ICNS}" "${RESOURCES_DIR}/AppIcon.icns"
chmod 644 "${RESOURCES_DIR}/AppIcon.icns"

cp "${RUST_DYLIB}" "${FRAMEWORKS_DIR}/libvx_ffi.dylib"
chmod 755 "${FRAMEWORKS_DIR}/libvx_ffi.dylib"

echo "==> [4/9] Fixing @rpath and dylib install names..."
install_name_tool -id "@rpath/libvx_ffi.dylib" "${FRAMEWORKS_DIR}/libvx_ffi.dylib"

EXISTING_DYLIB_REF="$(otool -L "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}" | awk '/libvx_ffi\.dylib/ {print $1; exit}')"
if [[ -n "${EXISTING_DYLIB_REF}" && "${EXISTING_DYLIB_REF}" != "@rpath/libvx_ffi.dylib" ]]; then
  install_name_tool -change "${EXISTING_DYLIB_REF}" "@rpath/libvx_ffi.dylib" "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}"
fi

if ! otool -l "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}"
fi

# Strip any absolute build-time rpaths pointing outside the bundle if present.
while IFS= read -r rpath_entry; do
  if [[ -n "${rpath_entry}" && "${rpath_entry}" != "@executable_path/../Frameworks" && "${rpath_entry}" != "@loader_path"* ]]; then
    install_name_tool -delete_rpath "${rpath_entry}" "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}" 2>/dev/null || true
  fi
done < <(otool -l "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}" | awk '/cmd LC_RPATH/{flag=1; next} flag && /path /{print $2; flag=0}')

echo "==> [5/9] Signing ${APP_BUNDLE} (identity: ${SIGN_IDENTITY})..."
# Strip transient macOS provenance/quarantine xattrs before signing so .dmg/.pkg stay free of AppleDouble ._* files.
xattr -cr "${APP_BUNDLE}" 2>/dev/null || true
# Ad-hoc signatures have no Team ID; enabling Hardened Runtime (--options runtime) on ad-hoc
# causes AMFI Library Validation to reject loading embedded ad-hoc Frameworks/libvx_ffi.dylib.
# Enable Hardened Runtime automatically when signing with a real Developer ID certificate.
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
  codesign --force --sign "${SIGN_IDENTITY}" "${FRAMEWORKS_DIR}/libvx_ffi.dylib"
  codesign --force --deep --sign "${SIGN_IDENTITY}" --entitlements "${ENTITLEMENTS}" "${APP_BUNDLE}"
else
  codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${FRAMEWORKS_DIR}/libvx_ffi.dylib"
  codesign --force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" --entitlements "${ENTITLEMENTS}" "${APP_BUNDLE}"
fi

echo "==> [6/9] Verifying .app signature and dynamic library linkage..."
codesign -dv --verbose=4 "${APP_BUNDLE}" 2>&1
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}" 2>&1
echo "--- otool -L ${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME} ---"
otool -L "${MACOS_BUNDLE_DIR}/${EXECUTABLE_NAME}"
echo "--- otool -L ${FRAMEWORKS_DIR}/libvx_ffi.dylib ---"
otool -L "${FRAMEWORKS_DIR}/libvx_ffi.dylib"

echo "==> [7/9] Building UDZO compressed disk image (${DMG_PATH})..."
DMG_STAGE="${WORK_DIR}/dmg_stage"
mkdir -p "${DMG_STAGE}"
ditto "${APP_BUNDLE}" "${DMG_STAGE}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGE}/Applications"

if [[ -x "${RUST_RELAY}" ]]; then
  mkdir -p "${DMG_STAGE}/Tools"
  cp "${RUST_RELAY}" "${DMG_STAGE}/Tools/vx-relay"
  chmod 755 "${DMG_STAGE}/Tools/vx-relay"
  xattr -cr "${DMG_STAGE}/Tools/vx-relay" 2>/dev/null || true
  if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    codesign --force --sign "${SIGN_IDENTITY}" "${DMG_STAGE}/Tools/vx-relay"
  else
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${DMG_STAGE}/Tools/vx-relay"
  fi
fi

rm -f "${DMG_PATH}"
hdiutil create \
  -volname "${DMG_VOLUME_NAME}" \
  -srcfolder "${DMG_STAGE}" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "${DMG_PATH}"

echo "--- Verifying DMG (${DMG_PATH}) ---"
hdiutil verify "${DMG_PATH}"

echo "==> [8/9] Building macOS Installer package (${PKG_PATH})..."
PKG_ROOT="${WORK_DIR}/pkg_root"
COMPONENT_PLIST="${WORK_DIR}/components.plist"
COMPONENT_PKG_NAME="${APP_NAME}-component.pkg"
COMPONENT_PKG="${WORK_DIR}/${COMPONENT_PKG_NAME}"
DIST_XML="${WORK_DIR}/distribution.xml"

mkdir -p "${PKG_ROOT}"
COPYFILE_DISABLE=1 ditto --norsrc "${APP_BUNDLE}" "${PKG_ROOT}/${APP_NAME}.app"
xattr -cr "${PKG_ROOT}/${APP_NAME}.app" 2>/dev/null || true

pkgbuild --analyze --root "${PKG_ROOT}" "${COMPONENT_PLIST}"
python3 - "${COMPONENT_PLIST}" <<'PY'
import plistlib
import sys

plist_path = sys.argv[1]
with open(plist_path, "rb") as f:
    components = plistlib.load(f)

if not components:
    components = [{"RootRelativeBundlePath": "VeloxRemote.app"}]

for comp in components:
    comp["BundleIsRelocatable"] = False
    comp["BundleHasStrictIdentifier"] = True
    comp["BundleIsVersionChecked"] = True
    comp["BundleOverwriteAction"] = "upgrade"

with open(plist_path, "wb") as f:
    plistlib.dump(components, f)
PY
plutil -lint "${COMPONENT_PLIST}"

pkgbuild \
  --root "${PKG_ROOT}" \
  --component-plist "${COMPONENT_PLIST}" \
  --identifier "${BUNDLE_ID}" \
  --version "${APP_VERSION}" \
  --install-location "/Applications" \
  "${COMPONENT_PKG}"

productbuild --synthesize --package "${COMPONENT_PKG}" "${DIST_XML}"

# Inject clean installer title and system-domain target into synthesized Distribution XML
python3 - "${DIST_XML}" "${APP_DISPLAY_NAME} ${APP_VERSION}" "${ARCH}" <<'PY'
import sys
import xml.etree.ElementTree as ET

xml_path, title_text, arch = sys.argv[1], sys.argv[2], sys.argv[3]
tree = ET.parse(xml_path)
root = tree.getroot()

if root.find("title") is None:
    title_el = ET.Element("title")
    title_el.text = title_text
    root.insert(0, title_el)

options_el = root.find("options")
if options_el is None:
    options_el = ET.Element("options")
    root.insert(1, options_el)
options_el.set("customize", "never")
options_el.set("require-scripts", "false")
options_el.set("hostArchitectures", arch)

if root.find("domains") is None:
    domains_el = ET.Element("domains")
    domains_el.set("enable_localSystem", "true")
    domains_el.set("enable_anywhere", "false")
    domains_el.set("enable_currentUserHome", "false")
    root.insert(2, domains_el)

ET.indent(tree, space="  ")
tree.write(xml_path, encoding="utf-8", xml_declaration=True)
PY

rm -f "${PKG_PATH}"
PRODUCTBUILD_ARGS=(
  --distribution "${DIST_XML}"
  --package-path "${WORK_DIR}"
)
if [[ -n "${PKG_SIGN_IDENTITY}" ]]; then
  PRODUCTBUILD_ARGS+=(--sign "${PKG_SIGN_IDENTITY}" --timestamp)
fi
PRODUCTBUILD_ARGS+=("${PKG_PATH}")

productbuild "${PRODUCTBUILD_ARGS[@]}"

echo "--- Verifying PKG structure (${PKG_PATH}) ---"
PKG_EXPAND_DIR="${WORK_DIR}/pkg_verify"
pkgutil --expand "${PKG_PATH}" "${PKG_EXPAND_DIR}"
test -f "${PKG_EXPAND_DIR}/Distribution"
test -f "${PKG_EXPAND_DIR}/${COMPONENT_PKG_NAME}/PackageInfo"
test -f "${PKG_EXPAND_DIR}/${COMPONENT_PKG_NAME}/Payload"
grep -q 'install-location="/Applications"' "${PKG_EXPAND_DIR}/${COMPONENT_PKG_NAME}/PackageInfo"
echo "PKG expand & install-location=/Applications verification: OK"

echo "==> [9/9] Generating SHA-256 checksums (${CHECKSUM_FILE})..."
(
  cd "${DIST_DIR}"
  shasum -a 256 "${DMG_FILENAME}" "${PKG_FILENAME}" > "${CHECKSUM_FILE}"
  shasum -a 256 -c "$(basename "${CHECKSUM_FILE}")"
)

echo ""
echo "SUCCESS: Packaged macOS release artifacts:"
ls -lh "${APP_BUNDLE}" "${DMG_PATH}" "${PKG_PATH}" "${CHECKSUM_FILE}"
cat "${CHECKSUM_FILE}"
