//! Ghosted Setup: one window takes a Windows PC + USB cable + free Apple ID to a working install.
//! The steps live in `pipeline.rs`; `gui.rs` is the window.

#![cfg_attr(windows, windows_subsystem = "windows")]

mod device;
mod github;
mod gui;
mod io;
mod pipeline;
mod sign;
mod state;

fn main() -> eframe::Result {
    let _ = isideload::init();
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "warn".into()))
        .init();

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
