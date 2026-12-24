//! The seam between the setup pipeline and whatever shows it. The pipeline reports steps, log lines
//! and progress, and asks for input, through `Io`; the window in `gui.rs` implements it.

use std::sync::Arc;

/// What a run does; each has its own list of steps.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Mode {
    Install,
    SendPairing,
    SavePairing,
}

impl Mode {
    pub fn steps(self) -> [&'static str; 3] {
        match self {
            Mode::Install => ["Find your iPhone", "Get Ghosted", "Sign and install"],
            Mode::SendPairing => ["Find your iPhone", "Make the pairing file", "Send to Ghosted"],
            Mode::SavePairing => ["Find your iPhone", "Make the pairing file", "Save to this computer"],
        }
    }
}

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
    /// The two-factor step. `error` is Apple's complaint about the previous try. `sms` says the code
    /// was texted (to `numbers` entry `sent_to`) rather than pushed to the person's Apple devices;
    /// `unknown` means Apple didn't say which, so only the send options make sense.
    Code { error: Option<String>, sms: bool, unknown: bool, numbers: Vec<(u32, String)> },
    /// "Do this on the phone, then continue."
    Ready { message: String },
}

pub enum Reply {
    Credentials { apple_id: String, password: String },
    Code(String),
    /// Push a fresh code to the person's Apple devices.
    Devices,
    /// Text a code to the numbered trusted phone.
    Sms(u32),
    /// Send the same kind of code again.
    Resend,
    Ready,
    Cancel,
}

pub trait Io: Send + Sync {
    /// One line for the details log.
    fn say(&self, msg: &str);
    /// Moves step `idx` (0-based, see `Mode::steps`) to a status, with a one-line detail.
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
