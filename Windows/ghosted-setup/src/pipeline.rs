//! The four setup steps, in order. Reports through `Io`, so the window decides how it looks.
//!
//!   1. finds the iPhone over USB (Apple Mobile Device Service from iTunes / Apple Devices)
//!   2. downloads the newest Ghosted IPA from GitHub Releases
//!   3. signs it with the Apple ID and installs it
//!   4. makes the pairing file and copies it into Ghosted's Documents folder
//!
//! Run it again any time: before the 7-day signature expires it re-signs and reinstalls
//! (the app's data and the pairing file stay on the phone).

use anyhow::{Result, bail};
use std::{future::Future, sync::Arc, time::Duration};

use crate::{
    device, github,
    io::{self, Ask, Io, Reply, StepStatus},
    sign, state,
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

pub async fn run(io: Arc<dyn Io>, only_pairing: bool) -> Result<()> {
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

    let phone = stage(&io, 0, async {
        let phone = device::find_phone().await?;
        let udid = phone.device.udid.clone();
        io.say(&format!("Found {udid}"));
        Ok((phone, "iPhone connected".to_string()))
    })
    .await?;

    if only_pairing {
        io.step(1, StepStatus::Done, "Skipped");
        io.step(2, StepStatus::Done, "Skipped");
    } else {
        let ipa = stage(&io, 1, async {
            let found = github::find_latest().await?;
            io.say(&format!("{} ({})", found.tag, found.published));
            let ipa = github::download(&*io, &found, &state::dir().join("download")).await?;
            Ok(((ipa, found.tag.clone()), format!("Latest build, {}", found.tag)))
        })
        .await?;
        let (ipa, tag) = ipa;

        let installed = stage(&io, 2, async {
            let (apple_id, password) = match io::ask(&io, Ask::Credentials { apple_id: st.apple_id.clone() }).await {
                Reply::Credentials { apple_id, password } => (apple_id, password),
                _ => bail!("Cancelled."),
            };
            let installed = sign::sign_and_install(&io, &phone, ipa, BASE_BUNDLE_ID, apple_id.trim(), &password).await?;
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
    }

    let Some(bundle_id) = st.bundle_id.clone() else {
        let msg = "Ghosted hasn't been installed by this tool yet. Use Install Ghosted first.";
        io.step(3, StepStatus::Failed, msg);
        bail!(msg);
    };

    stage(&io, 3, pairing(&io, &phone, &bundle_id)).await
}

async fn pairing(io: &Arc<dyn Io>, phone: &device::Phone, bundle_id: &str) -> Result<((), String)> {
    let record = device::pairing_record(&**io, phone).await?;
    io.say("Made the pairing file.");
    let wifi = tokio::time::timeout(Duration::from_secs(15), device::enable_wifi_connections(phone, &record))
        .await
        .unwrap_or_else(|_| Err(anyhow::anyhow!("the phone didn't answer in 15 seconds")));
    match wifi {
        Ok(()) => io.say("Turned on Wi-Fi connections to the phone (Ghosted needs them)."),
        Err(e) => io.say(&format!("Couldn't turn on Wi-Fi connections ({e}). Ghosted may fail to connect.")),
    }
    io.say("On the iPhone, if asked: Settings > General > VPN & Device Management > trust your Apple ID.");
    io.say("Also turn on Developer Mode: Settings > Privacy & Security > Developer Mode.");

    for attempt in 1..=3 {
        match device::push_pairing(phone, bundle_id, &record).await {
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
    match device::pairing_pushed(phone, bundle_id).await {
        Ok(true) => io.say("Copied into Ghosted. Open the app; it picks the file up by itself."),
        Ok(false) => io.say("Wrote the file but couldn't see it afterwards; open Ghosted and check Setup."),
        Err(e) => io.say(&format!("Wrote the file; couldn't verify it ({e}).")),
    }

    // iOS 27 refuses the old pairing kind on-device, so also make the newer one. Best effort and
    // experimental: the app only uses it when the old path is refused.
    let made = tokio::time::timeout(Duration::from_secs(30), device::make_rp_pairing(phone, "Ghosted Setup"))
        .await
        .unwrap_or_else(|_| Err(anyhow::anyhow!("timed out after 30 s")));
    match made {
        Ok(rp) => match device::push_document(phone, bundle_id, device::RP_PAIRING_FILE_NAME, &rp).await {
            Ok(()) => io.say("Also copied the iOS 27 pairing file (experimental)."),
            Err(e) => io.say(&format!("Made the iOS 27 pairing file but couldn't copy it ({e}).")),
        },
        Err(e) => io.say(&format!("Couldn't make the iOS 27 pairing file ({e}). Fine on iOS 26 and earlier.")),
    }
    Ok(((), "Copied into Ghosted".to_string()))
}
