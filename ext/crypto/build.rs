//! Build script for lunet-crypto: discover the system libsodium exactly
//! like the C driver extensions discover their OS libraries. pkg-config
//! on Unix (including Homebrew keg prefixes via PKG_CONFIG_PATH), the
//! vcpkg tree on Windows. No version floor, no static-archive requirement,
//! no source build: the link flags come from whatever the platform
//! provides, so the toolchain defaults apply (shared linkage where both
//! forms exist). Zero crate dependencies; the probes run by hand.

use std::env;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-env-changed=PKG_CONFIG_PATH");
    println!("cargo:rerun-if-env-changed=VCPKG_ROOT");
    println!("cargo:rerun-if-env-changed=VCPKG_DEFAULT_TRIPLET");

    if env::var("CARGO_CFG_WINDOWS").is_ok() {
        link_vcpkg();
    } else {
        link_pkg_config();
    }
}

/// Unix: ask pkg-config for the platform's libsodium link flags and hand
/// them to rustc verbatim. This honors a PKG_CONFIG_PATH that points at
/// keg/system .pc files, exactly like the driver targets' configdirs
/// wiring in xmake.lua.
fn link_pkg_config() {
    let output = Command::new("pkg-config")
        .args(["--libs", "libsodium"])
        .output()
        .unwrap_or_else(|e| panic!("lunet-crypto build.rs: failed to run pkg-config: {e}"));
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        panic!(
            "lunet-crypto build.rs: pkg-config could not find libsodium \
             (install libsodium-dev on Debian/Ubuntu or `brew install libsodium` \
             on macOS; a Homebrew keg's pkgconfig dir belongs on PKG_CONFIG_PATH): \
             {stderr}"
        );
    }
    // Argon2id floor: the pwhash_str surface depends on crypto_pwhash_str
    // emitting $argon2id$ strings, which requires libsodium >= 1.0.15. A
    // plain version check against the platform's own metadata - not a pin,
    // not a rebuild.
    let version = Command::new("pkg-config")
        .args(["--atleast-version=1.0.15", "libsodium"])
        .output()
        .unwrap_or_else(|e| panic!("lunet-crypto build.rs: failed to run pkg-config: {e}"));
    if !version.status.success() {
        let stderr = String::from_utf8_lossy(&version.stderr);
        panic!(
            "lunet-crypto build.rs: the system libsodium is older than 1.0.15 \
             (the Argon2id floor for crypto_pwhash_str): {stderr}"
        );
    }
    let flags = String::from_utf8_lossy(&output.stdout);
    let mut words = flags.split_whitespace();
    while let Some(word) = words.next() {
        if word == "-L" || word == "-l" {
            if let Some(value) = words.next() {
                emit_link_flag(word, value);
            }
        } else if let Some(dir) = word.strip_prefix("-L") {
            println!("cargo:rustc-link-search=native={dir}");
        } else if let Some(lib) = word.strip_prefix("-l") {
            println!("cargo:rustc-link-lib={lib}");
        }
        // Anything else (e.g. -framework) is left to the platform default.
    }
}

fn emit_link_flag(kind: &str, value: &str) {
    if kind == "-L" {
        println!("cargo:rustc-link-search=native={value}");
    } else {
        println!("cargo:rustc-link-lib={value}");
    }
}

/// Windows: link from the vcpkg tree (libsodium:x64-windows), mirroring
/// how the driver targets consume vcpkg:: packages. The dynamic triplet
/// ships an import library for sodium.dll; the static port ships
/// libsodium.lib — link whichever the tree provides, no static-only
/// demand.
fn link_vcpkg() {
    let root = env::var("VCPKG_ROOT").expect(
        "lunet-crypto build.rs: VCPKG_ROOT is not set (run `vcpkg install \
         libsodium:x64-windows` and export VCPKG_ROOT)",
    );
    let triplet = env::var("VCPKG_DEFAULT_TRIPLET").unwrap_or_else(|_| "x64-windows".to_string());
    let lib_dir = PathBuf::from(&root)
        .join("installed")
        .join(&triplet)
        .join("lib");
    if !lib_dir.is_dir() {
        panic!(
            "lunet-crypto build.rs: no vcpkg lib directory at {} (run `vcpkg install \
             libsodium:{triplet}`)",
            lib_dir.display()
        );
    }
    println!("cargo:rustc-link-search=native={}", lib_dir.display());
    if lib_dir.join("sodium.lib").is_file() {
        println!("cargo:rustc-link-lib=dylib=sodium");
    } else if lib_dir.join("libsodium.lib").is_file() {
        println!("cargo:rustc-link-lib=libsodium");
    } else {
        panic!(
            "lunet-crypto build.rs: neither sodium.lib nor libsodium.lib in {} (run \
             `vcpkg install libsodium:{triplet}`)",
            lib_dir.display()
        );
    }
}
