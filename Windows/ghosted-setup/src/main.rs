//! Ghosted Setup: one run takes a Windows PC + USB cable + free Apple ID to a working install.
//!
//!   1. finds the iPhone over USB (Apple Mobile Device Service from iTunes / Apple Devices)
//!   2. downloads the newest Ghosted IPA from GitHub Releases
//!   3. signs it with the Apple ID and installs it
//!   4. makes the pairing file and copies it into Ghosted's Documents folder
//!
//! Run it again any time: before the 7-day signature expires it re-signs and reinstalls
//! (the app's data and the pairing file stay on the phone).

mod device;
mod github;
mod prompt;
mod sign;
mod state;

use anyhow::Result;

const BASE_BUNDLE_ID: &str = "com.ssnn.Ghosted";

#[tokio::main]
async fn main() {
    let _ = isideload::init();
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "warn".into()))
        .init();

    println!("Ghosted Setup\n=============");
    let code = match run().await {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("\nSomething went wrong:\n  {e:#}");
            1
        }
    };
    prompt::pause("\nPress Enter to close.");
    std::process::exit(code);
}

async fn run() -> Result<()> {
    let only_pairing = std::env::args().any(|a| a == "--pairing-only");
    let mut st = state::load();

    if let Some(left) = state::days_left(&st) {
        if left <= 0 {
            println!("Your last install has expired (free Apple IDs last 7 days). Re-signing now.\n");
        } else if left <= 2 {
            println!("Heads up: the current install expires in {left} day(s). Re-signing now keeps it going.\n");
        } else {
            println!("Last install is good for about {left} more day(s).\n");
        }
    }

    println!("[1/4] Looking for your iPhone...");
    let phone = device::find_phone().await?;
    println!("  Found {}", phone.device.udid);

    if !only_pairing {
        println!("[2/4] Checking GitHub for the latest Ghosted...");
        let found = github::find_latest().await?;
        println!(
            "  {} ({}){}",
            found.tag,
            found.published,
            if found.native { "" } else { " - plain build, session start will be refused until a native build is published" }
        );
        let ipa = github::download(&found, &state::dir().join("download")).await?;

        println!("[3/4] Signing and installing...");
        let apple_id = match &st.apple_id {
            Some(a) => {
                let keep = prompt::line(&format!("  Apple ID {a} - press Enter to use it, or type another: "))?;
                if keep.is_empty() { a.clone() } else { keep }
            }
            None => prompt::line("  Apple ID (email): ")?,
        };
        println!("  (Only Apple sees this password; it is not saved.)");
        let password = prompt::secret("  Apple ID password: ")?;
        let installed = sign::sign_and_install(&phone, ipa, BASE_BUNDLE_ID, &apple_id, &password).await?;
        st.apple_id = Some(apple_id);
        st.udid = Some(phone.device.udid.clone());
        st.installed_at_unix = Some(state::now());
        st.installed_tag = Some(found.tag);
        st.bundle_id = Some(installed.bundle_id);
        state::save(&st);
        println!("  Installed.");
    }

    let Some(bundle_id) = st.bundle_id.clone() else {
        anyhow::bail!("Ghosted hasn't been installed by this tool yet; run it without --pairing-only.");
    };

    println!("[4/4] Pairing file...");
    let record = device::pairing_record(&phone).await?;
    println!("  Made the pairing file.");
    let wifi = tokio::time::timeout(
        std::time::Duration::from_secs(15),
        device::enable_wifi_connections(&phone, &record),
    )
    .await
    .unwrap_or_else(|_| Err(anyhow::anyhow!("the phone didn't answer in 15 seconds")));
    match wifi {
        Ok(()) => println!("  Turned on Wi-Fi connections to the phone (Ghosted needs them)."),
        Err(e) => println!("  Couldn't turn on Wi-Fi connections ({e}). Ghosted may fail to connect."),
    }
    println!("  On the iPhone, if asked: Settings > General > VPN & Device Management > trust your Apple ID.");
    println!("  Also turn on Developer Mode: Settings > Privacy & Security > Developer Mode.");

    let mut pushed = false;
    for attempt in 1..=3 {
        match device::push_pairing(&phone, &bundle_id, &record).await {
            Ok(()) => {
                pushed = true;
                break;
            }
            Err(e) if attempt < 3 => {
                println!("  {e}\n  Trying again after you've done that...");
                prompt::pause("  Press Enter when ready. ");
            }
            Err(e) => return Err(e),
        }
    }
    if pushed {
        match device::pairing_pushed(&phone, &bundle_id).await {
            Ok(true) => println!("  Copied into Ghosted. Open the app; it picks the file up by itself."),
            Ok(false) => println!("  Wrote the file but couldn't see it afterwards; open Ghosted and check Setup."),
            Err(e) => println!("  Wrote the file; couldn't verify it ({e})."),
        }
    }

    // iOS 27 refuses the old pairing kind on-device, so also make the newer one. Best effort and
    // experimental: the app only uses it when the old path is refused.
    if pushed {
        let made = tokio::time::timeout(
            std::time::Duration::from_secs(30),
            device::make_rp_pairing(&phone, "Ghosted Setup"),
        )
        .await
        .unwrap_or_else(|_| Err(anyhow::anyhow!("timed out after 30 s")));
        match made {
            Ok(rp) => match device::push_document(&phone, &bundle_id, device::RP_PAIRING_FILE_NAME, &rp).await {
                Ok(()) => println!("  Also copied the iOS 27 pairing file (experimental)."),
                Err(e) => println!("  Made the iOS 27 pairing file but couldn't copy it ({e})."),
            },
            Err(e) => println!("  Couldn't make the iOS 27 pairing file ({e}). Fine on iOS 26 and earlier."),
        }
    }

    println!("\nDone. Open Ghosted on the iPhone.");
    Ok(())
}
