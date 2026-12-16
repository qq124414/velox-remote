fn main() {
    let target_os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os == "macos" {
        // Set @rpath install name on macOS cdylib so SwiftPM / Xcode app bundles resolve cleanly.
        println!("cargo:rustc-cdylib-link-arg=-Wl,-install_name,@rpath/libvx_ffi.dylib");
    } else if target_os != "windows" {
        // Emit ELF DT_SONAME so HarmonyOS / Android / Linux linkers record "libvx_ffi.so" in DT_NEEDED
        // rather than embedding an absolute host filesystem path.
        println!("cargo:rustc-cdylib-link-arg=-Wl,-soname,libvx_ffi.so");
    }
}
