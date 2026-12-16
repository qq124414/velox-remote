fn main() {
    #[cfg(target_os = "macos")]
    {
        // Set @rpath install name on macOS cdylib so SwiftPM / Xcode app bundles resolve cleanly.
        println!("cargo:rustc-cdylib-link-arg=-Wl,-install_name,@rpath/libvx_ffi.dylib");
    }
}
