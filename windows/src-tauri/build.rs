fn main() {
    // On Windows, tauri-build embeds the application manifest into the app only. The
    // `cargo test --lib` program needs it too (the dialog plugin uses Common Controls v6),
    // otherwise it cannot start. CI sets this variable for the test step only: in an app
    // build it would add a second manifest.
    println!("cargo:rerun-if-env-changed=TAGCRAFT_TEST_MANIFEST");
    let is_msvc = std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc");
    if is_msvc && std::env::var_os("TAGCRAFT_TEST_MANIFEST").is_some() {
        println!("cargo:rustc-link-arg=/MANIFEST:EMBED");
        println!(
            "cargo:rustc-link-arg=/MANIFESTDEPENDENCY:type='win32' \
             name='Microsoft.Windows.Common-Controls' version='6.0.0.0' \
             processorArchitecture='*' publicKeyToken='6595b64144ccf1df' language='*'"
        );
    }

    tauri_build::build()
}
