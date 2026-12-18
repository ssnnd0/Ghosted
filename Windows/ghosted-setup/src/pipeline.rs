//! The setup runs, reported through `Io` so the window decides how they look.
//!
//! Install: find the iPhone, download the newest Ghosted IPA from GitHub Releases, sign it with the
//! Apple ID and install it. Re-running before the 7-day signature expires re-signs and reinstalls
//! (the app's data and pairing files stay on the phone).
//!
//! Pairing, separately: make the pairing file(s) and either copy them into Ghosted's Documents
//! folder over USB or save them to this computer.

use anyhow::{Result, bail};
use std::{future::Future, sync::Arc, time::Duration};

use crate::{
    device, github,
    io::{self, Ask, Io, Mode, Reply, StepStatus},
    rename, sign, state,
};

const BASE_BUNDLE_ID: &str = "com.ssnn.Ghosted";

/// Runs one step: marks it running, then done (with the detail it returns) or failed.
async fn stage<T>(io: &Arc<dyn Io>, idx: usize, fut: impl Future<Output = Result<(T, String)>>) -> Result<T> {
    io.step(idx, StepStatus::Running, "");
    match fut.await {
        Ok((value, detail)) => {
            io.step(idx, StepStatus::Done, &detail);
            Ok(value)
        }
        Err(e) => {
            io.step(idx, StepStatus::Failed, &format!("{e:#}"));
            Err(e)
        }
    }
}

pub async fn run(io: Arc<dyn Io>, mode: Mode) -> Result<()> {
    let phone = stage(&io, 0, async {
        let phone = device::find_phone().await?;
        io.say(&format!("Found {}", phone.device.udid));
        Ok((phone, "iPhone connected".to_string()))
    })
    .await?;

    match mode {
        Mode::Install => install(&io, &phone).await,
        Mode::SendPairing | Mode::SavePairing => pairing(&io, &phone, mode).await,
    }
}

async fn install(io: &Arc<dyn Io>, phone: &device::Phone) -> Result<()> {
    let mut st = state::load();
    if let Some(left) = state::days_left(&st) {
        if left <= 0 {
            io.say("Your last install has expired (free Apple IDs last 7 days). Re-signing now.");
        } else if left <= 2 {
            io.say(&format!("Heads up: the current install expires in {left} day(s). Re-signing now keeps it going."));
        } else {
            io.say(&format!("Last install is good for about {left} more day(s)."));
        }
    }

    let (ipa, tag) = stage(io, 1, async {
        let found = github::find_latest().await?;
        io.say(&format!("{} ({})", found.tag, found.published));
        let ipa = github::download(&**io, &found, &state::dir().join("download")).await?;
        if let Some(name) = st.app_name.as_deref().and_then(rename::clean) {
            rename::apply(&ipa, &name)?;
            io.say(&format!("Set the Home Screen name to \"{name}\"."));
        }
        let detail = format!("Latest build, {}", found.tag);
        Ok(((ipa, found.tag), detail))
    })
    .await?;

    let installed = stage(io, 2, async {
        let (apple_id, password) = match io::ask(io, Ask::Credentials { apple_id: st.apple_id.clone() }).await {
            Reply::Credentials { apple_id, password } => (apple_id, password),
            _ => bail!("Cancelled."),
        };
        let installed = sign::sign_and_install(io, phone, ipa, BASE_BUNDLE_ID, apple_id.trim(), &password).await?;
        st.apple_id = Some(apple_id.trim().to_string());
        Ok((installed, "Installed on your iPhone".to_string()))
    })
    .await?;
    io.progress(None);
    st.udid = Some(phone.device.udid.clone());
    st.installed_at_unix = Some(state::now());
    st.installed_tag = Some(tag);
    st.bundle_id = Some(installed.bundle_id);
    state::save(&st);
    io.say("Next: open the Pairing section to give Ghosted its pairing file.");
    Ok(())
}

async fn pairing(io: &Arc<dyn Io>, phone: &device::Phone, mode: Mode) -> Result<()> {
    let bundle_id = state::load().bundle_id;
    if mode == Mode::SendPairing && bundle_id.is_none() {
        let msg = "Ghosted hasn't been installed by this tool yet. Install it first, or save a copy of the pairing file instead.";
        io.step(1, StepStatus::Failed, msg);
        bail!(msg);
    }

    let (record, rp) = stage(io, 1, async {
        let record = device::pairing_record(&**io, phone).await?;
        io.say("Made the pairing file.");
        let wifi = tokio::time::timeout(Duration::from_secs(15), device::enable_wifi_connections(phone, &record))
            .await
            .unwrap_or_else(|_| Err(anyhow::anyhow!("the phone didn't answer in 15 seconds")));
        match wifi {
            Ok(()) => io.say("Turned on Wi-Fi connections to the phone (Ghosted needs them)."),
            Err(e) => io.say(&format!("Couldn't turn on Wi-Fi connections ({e}). Ghosted may fail to connect.")),
        }
        // iOS 27 refuses the old pairing kind on-device, so also make the newer one. Best effort and
        // experimental: the app only uses it when the old path is refused.
        let made = tokio::time::timeout(Duration::from_secs(30), device::make_rp_pairing(phone, "Ghosted Setup"))
            .await
            .unwrap_or_else(|_| Err(anyhow::anyhow!("timed out after 30 s")));
        let rp = match made {
            Ok(rp) => Some(rp),
            Err(e) => {
                io.say(&format!("Couldn't make the iOS 27 pairing file ({e}). Fine on iOS 26 and earlier."));
                None
            }
        };
        let detail = if rp.is_some() { "Made, plus the iOS 27 file" } else { "Made" };
        Ok(((record, rp), detail.to_string()))
    })
    .await?;

    if mode == Mode::SavePairing {
        return stage(io, 2, async {
            let dir = state::pairing_dir();
            std::fs::create_dir_all(&dir)?;
            std::fs::write(dir.join(device::PAIRING_FILE_NAME), &record)?;
            if let Some(rp) = &rp {
                std::fs::write(dir.join(device::RP_PAIRING_FILE_NAME), rp)?;
            }
            io.say(&format!("Saved to {}", dir.display()));
            Ok(((), format!("Saved to {}", dir.display())))
        })
        .await;
    }

    let bundle_id = bundle_id.unwrap_or_default();
    io.say("On the iPhone, if asked: Settings > General > VPN & Device Management > trust your Apple ID.");
    io.say("Also turn on Developer Mode: Settings > Privacy & Security > Developer Mode.");
    stage(io, 2, async {
        for attempt in 1..=3 {
            match device::push_pairing(phone, &bundle_id, &record).await {
                Ok(()) => break,
                Err(e) if attempt < 3 => {
                    io.say(&format!("{e}"));
                    let message = format!("{e}\n\nFix that on the iPhone, then continue.");
                    if let Reply::Cancel = io::ask(io, Ask::Ready { message }).await {
                        bail!("Cancelled.");
                    }
                }
                Err(e) => return Err(e),
            }
        }
        match device::pairing_pushed(phone, &bundle_id).await {
            Ok(true) => io.say("Copied into Ghosted. Open the app; it picks the file up by itself."),
            Ok(false) => io.say("Wrote the file but couldn't see it afterwards; open Ghosted and check Setup."),
            Err(e) => io.say(&format!("Wrote the file; couldn't verify it ({e}).")),
        }
        if let Some(rp) = &rp {
            match device::push_document(phone, &bundle_id, device::RP_PAIRING_FILE_NAME, rp).await {
                Ok(()) => io.say("Also copied the iOS 27 pairing file (experimental)."),
                Err(e) => io.say(&format!("Made the iOS 27 pairing file but couldn't copy it ({e}).")),
            }
        }
        Ok(((), "Copied into Ghosted".to_string()))
    })
    .await
}
