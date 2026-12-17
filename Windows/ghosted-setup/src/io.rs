//! The seam between the setup pipeline and whatever shows it. The pipeline reports steps, log lines
//! and progress, and asks for input, through `Io`; the window in `gui.rs` implements it.

use std::sync::Arc;

pub const STEP_TITLES: [&str; 4] = ["Find your iPhone", "Get Ghosted", "Sign and install", "Pairing file"];

#[derive(Clone, Debug, PartialEq)]
pub enum StepStatus {
    Pending,
    Running,
    Done,
    Failed,
}

pub enum Ask {
    /// Apple ID and password, shown together on one card.
    Credentials { apple_id: Option<String> },
    /// The 6-digit two-factor code. `error` is Apple's complaint about the previous try.
    Code { error: Option<String> },
    /// "Do this on the phone, then continue."
    Ready { message: String },
}

pub enum Reply {
    Credentials { apple_id: String, password: String },
    Code(String),
    Ready,
    Cancel,
}

pub trait Io: Send + Sync {
    /// One line for the details log.
    fn say(&self, msg: &str);
    /// Moves step `idx` (0-based, see `STEP_TITLES`) to a status, with a one-line detail.
    fn step(&self, idx: usize, status: StepStatus, detail: &str);
    /// Download or install progress, 0..=1; `None` while the length is unknown.
    fn progress(&self, frac: Option<f32>);
    /// Blocks until the person answers.
    fn ask(&self, ask: Ask) -> Reply;
}

/// `Io::ask` from async code without stalling the runtime.
pub async fn ask(io: &Arc<dyn Io>, ask: Ask) -> Reply {
    let io = io.clone();
    tokio::task::spawn_blocking(move || io.ask(ask)).await.unwrap_or(Reply::Cancel)
}
