{
  description = "Ferro — a self-hosted email client. Web UI for humans, CLI and MCP for agents.";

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

            # Zig (IMAP wire framing optimization, Phase 5)
            pkgs.zig

            # Build tools
            pkgs.pkg-config
            pkgs.cmake

            # TLS (rustls + reqwest + SMTP)
            pkgs.openssl

            # SQLite (ferro-store, WAL mode, per-silo databases)
            pkgs.sqlite

            # JS toolchain for the Svelte frontend (Phase 2 onward)
            pkgs.bun
            pkgs.nodejs_22  # fallback for any tauri tooling that still needs node

            # GTK / WebKitGTK — Tauri's platform webview on Linux (Phase 4 onward)
            pkgs.gtk3
            pkgs.webkitgtk_4_1
            pkgs.libsoup_3
            pkgs.glib-networking
            pkgs.gobject-introspection

            # Tauri 2.x extras on Linux: tray icon + AppImage tooling (Phase 4 onward)
            pkgs.libayatana-appindicator
            pkgs.librsvg
            pkgs.patchelf

            # Windowing for the Tauri shell
            pkgs.fontconfig
            pkgs.libxkbcommon
            pkgs.wayland
            pkgs.wayland-protocols
            pkgs.libx11
            pkgs.libxcursor
            pkgs.libxrandr
            pkgs.libxi

            # Credentials (OS keyring integration — DKIM keys, SMTP creds)
            pkgs.libsecret

            # DKIM/SPF (DNS lookups for email authentication, Phase 5)
            pkgs.c-ares

            # Python (ferro-sdk Python bindings via pyo3, Phase 6)
            pkgs.python313
            pkgs.python313Packages.pip
            pkgs.maturin

            # Dev tools
            pkgs.just
            pkgs.taplo
          ];

          LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
            pkgs.libxkbcommon
            pkgs.wayland
            pkgs.gtk3
            pkgs.webkitgtk_4_1
            pkgs.libsecret
            pkgs.libayatana-appindicator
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
            pkgs.libayatana-appindicator.dev
          ];
        };
      });
}
