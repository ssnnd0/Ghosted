//! Remembers when Ghosted was last installed so the wizard can warn before the 7-day expiry.

use serde::{Deserialize, Serialize};
use std::{path::PathBuf, time::{SystemTime, UNIX_EPOCH}};

/// Free Apple IDs sign apps for 7 days.
pub const VALID_DAYS: u64 = 7;

#[derive(Serialize, Deserialize, Default)]
pub struct State {
    pub apple_id: Option<String>,
    pub udid: Option<String>,
    pub installed_at_unix: Option<u64>,
    pub installed_tag: Option<String>,
    pub bundle_id: Option<String>,
    /// Home Screen name to install with; `None` keeps Ghosted's own.
    pub app_name: Option<String>,
}

pub fn dir() -> PathBuf {
    dirs::data_local_dir().unwrap_or_else(std::env::temp_dir).join("GhostedSetup")
}

/// Where "Save a copy to this computer" puts the pairing files.
pub fn pairing_dir() -> PathBuf {
    dirs::download_dir().unwrap_or_else(std::env::temp_dir).join("Ghosted pairing")
}

fn file() -> PathBuf {
    dir().join("state.json")
}

pub fn load() -> State {
    std::fs::read(file()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

pub fn save(s: &State) {
    let _ = std::fs::create_dir_all(dir());
    if let Ok(b) = serde_json::to_vec_pretty(s) {
        let _ = std::fs::write(file(), b);
    }
}

pub fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Whole days left before the signature runs out, if known.
pub fn days_left(s: &State) -> Option<i64> {
    let at = s.installed_at_unix?;
    let used = (now().saturating_sub(at) / 86_400) as i64;
    Some(VALID_DAYS as i64 - used)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_left_counts_down_from_seven() {
        let fresh = State { installed_at_unix: Some(now()), ..Default::default() };
        assert_eq!(days_left(&fresh), Some(7));
        let old = State { installed_at_unix: Some(now() - 5 * 86_400 - 60), ..Default::default() };
        assert_eq!(days_left(&old), Some(2));
        let expired = State { installed_at_unix: Some(now() - 8 * 86_400), ..Default::default() };
        assert!(days_left(&expired).unwrap() < 0);
        assert_eq!(days_left(&State::default()), None);
    }
}
