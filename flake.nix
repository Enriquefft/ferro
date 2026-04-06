{
  description = "Ferro — an email operating system";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, rust-overlay }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        overlays = [ (import rust-overlay) ];
        pkgs = import nixpkgs { inherit system overlays; };
        rust = pkgs.rust-bin.stable.latest.default.override {
          extensions = [ "rust-src" "rust-analyzer" "clippy" "rustfmt" ];
          targets = [ "x86_64-unknown-linux-gnu" ];
        };
      in {
        devShells.default = pkgs.mkShell {
          buildInputs = [
            # Rust toolchain
            rust
            pkgs.cargo-fuzz
            pkgs.cargo-watch
            pkgs.cargo-nextest

            # Zig (IMAP wire framing, Phase 4)
            pkgs.zig

            # Build tools
            pkgs.pkg-config
            pkgs.cmake

            # TLS (rustls + reqwest + SMTP)
            pkgs.openssl

            # SQLite (ferro-store, WAL mode, per-silo databases)
            pkgs.sqlite

            # Slint UI (GPU-rendered native chrome)
            pkgs.fontconfig
            pkgs.libxkbcommon
            pkgs.wayland
            pkgs.wayland-protocols
            pkgs.libx11
            pkgs.libxcursor
            pkgs.libxrandr
            pkgs.libxi
            pkgs.vulkan-loader
            pkgs.vulkan-headers

            # wry / WebKitGTK (embedded webview for HTML email rendering)
            pkgs.gtk3
            pkgs.webkitgtk_4_1
            pkgs.libsoup_3
            pkgs.glib-networking
            pkgs.gobject-introspection

            # Cap'n Proto (daemon ↔ UI IPC)
            pkgs.capnproto

            # Credentials (OS keyring integration)
            pkgs.libsecret

            # DKIM/SPF (DNS lookups for email authentication)
            pkgs.c-ares

            # Python (ferro-sdk Python bindings via pyo3)
            pkgs.python313
            pkgs.python313Packages.pip
            pkgs.maturin

            # Dev tools
            pkgs.just
            pkgs.taplo
          ];

          LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
            pkgs.vulkan-loader
            pkgs.libxkbcommon
            pkgs.wayland
            pkgs.gtk3
            pkgs.webkitgtk_4_1
            pkgs.libsecret
          ];

          RUST_LOG = "ferro=debug";
          RUST_BACKTRACE = "1";

          # Tell pkg-config where to find libraries
          PKG_CONFIG_PATH = pkgs.lib.makeSearchPath "lib/pkgconfig" [
            pkgs.openssl.dev
            pkgs.sqlite.dev
            pkgs.libsecret.dev
            pkgs.gtk3.dev
            pkgs.webkitgtk_4_1.dev
            pkgs.libsoup_3.dev
            pkgs.capnproto
          ];
        };
      });
}
