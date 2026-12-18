//! Ghosted Setup: one window takes a Windows, Mac or Linux computer + USB cable + free Apple ID to a working install.
//! The steps live in `pipeline.rs`; `gui.rs` is the window.

#![cfg_attr(windows, windows_subsystem = "windows")]

mod device;
mod github;
mod gui;
mod io;
mod pipeline;
mod rename;
mod sign;
mod state;

fn main() -> eframe::Result {
    // Both aws-lc-rs and ring end up enabled in the dependency tree, so rustls can't pick a default.
    let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
    let _ = isideload::init();
    // The exe has no console, so everything that would go to one goes to the log file instead.
    let _ = std::fs::create_dir_all(state::dir());
    let log_path = state::dir().join("setup.log");
    if std::fs::metadata(&log_path).map(|m| m.len() > 1_000_000).unwrap_or(false) {
        let _ = std::fs::remove_file(&log_path);
    }
    if let Ok(file) = std::fs::OpenOptions::new().create(true).append(true).open(&log_path) {
        let filter = tracing_subscriber::EnvFilter::try_from_default_env()
            .unwrap_or_else(|_| "warn,isideload=debug,isideload::anisette=info,isideload::auth::two_factor=info".into());
        tracing_subscriber::fmt()
            // Debug for sign-in progress, but not for anisette provisioning messages (they carry the
            // device key) or the trusted phone numbers.
            .with_env_filter(filter)
            .with_ansi(false)
            .with_writer(std::sync::Mutex::new(file))
            .init();
    }
    std::panic::set_hook(Box::new(move |info| {
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&log_path) {
            use std::io::Write;
            let _ = writeln!(f, "PANIC: {info}");
        }
    }));

    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_title("Ghosted Setup")
            .with_inner_size([460.0, 700.0])
            .with_min_inner_size([420.0, 560.0]),
        ..Default::default()
    };
    let result = eframe::run_native("Ghosted Setup", options, Box::new(|cc| Ok(Box::new(gui::App::new(cc)))));
    // The device poller and any running install are plain threads; don't wait for them.
    std::process::exit(if result.is_ok() { 0 } else { 1 });
}
