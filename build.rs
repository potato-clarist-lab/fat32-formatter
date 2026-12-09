fn main() {
    println!("cargo:rerun-if-changed=app.manifest");

    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        let config = slint_build::CompilerConfiguration::new().with_style("fluent".into());
        slint_build::compile_with_config("ui/app.slint", config).expect("the UI compiles");
    }

    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows")
        && std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc")
    {
        let manifest = std::path::PathBuf::from(
            std::env::var_os("CARGO_MANIFEST_DIR").expect("Cargo provides the package directory"),
        )
        .join("app.manifest");
        println!("cargo:rustc-link-arg-bin=usb-formatter=/MANIFEST:EMBED");
        println!(
            "cargo:rustc-link-arg-bin=usb-formatter=/MANIFESTINPUT:{}",
            manifest.display()
        );
    }
}
