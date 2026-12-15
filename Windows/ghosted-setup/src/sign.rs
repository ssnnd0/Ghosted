//! Apple ID sign-in, signing and installing, via the isideload library.

use anyhow::{Result, anyhow};
use isideload::{
    auth::{
        apple_account::TwoFactorCallbackResponse,
        builder::AppleAccountBuilder,
    },
    dev::developer_session::DeveloperSession,
    sideload::{
        SideloaderBuilder, TeamSelection,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
    },
    util::{fs_storage::FsStorage, callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox}},
};
use std::path::PathBuf;

use crate::{device::Phone, prompt};

pub struct Installed {
    /// Bundle id after Apple's per-team suffix, e.g. com.ssnn.Ghosted.ABCDE12345
    pub bundle_id: String,
}

/// Signs `ipa` with the user's free Apple ID and installs it on the phone.
pub async fn sign_and_install(
    phone: &Phone,
    ipa: PathBuf,
    base_bundle_id: &str,
    apple_id: &str,
    password: &str,
) -> Result<Installed> {
    println!("  Signing in to Apple...");
    let account = AppleAccountBuilder::new(apple_id)
        .login(password, |params| async move {
            if let Some(e) = &params.last_error {
                println!("  Apple said: {e}");
            }
            let code = prompt::line_async("  Enter the 6-digit code Apple sent to your devices (or type 'abort'): ")
                .await
                .map_err(|e| rootcause::report!("{e}"))?;
            if code.eq_ignore_ascii_case("abort") || code.is_empty() {
                Ok(TwoFactorCallbackResponse::Abort)
            } else {
                Ok(TwoFactorCallbackResponse::SubmitCode(code))
            }
        })
        .await
        .map_err(|e| anyhow!("Apple sign-in failed: {e:?}"))?;
    let mut account = account;

    let session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|e| anyhow!("could not open a developer session: {e:?}"))?;

    let mut sideloader = SideloaderBuilder::new(session, apple_id.to_string())
        .team_selection(TeamSelection::First)
        .max_certs_behavior(MaxCertsBehavior::<MaxCertsCallbackBox>::Revoke)
        .extensions_behavior(ExtensionsBehaviorSelection::<ExtensionsBehaviorCallbackBox>::Fixed(ExtensionsBehavior::ReuseMain))
        .storage(Box::new(FsStorage::new(crate::state::dir().join("apple-session"))))
        .machine_name("Ghosted Setup".to_string())
        .build();

    let team = sideloader.get_team().await.map_err(|e| anyhow!("no developer team: {e:?}"))?;
    println!("  Signing and installing (this takes a minute)...");
    let provider = phone.provider();
    sideloader
        .install_app(&provider, ipa, false, None::<fn(f32) -> std::future::Ready<()>>, None)
        .await
        .map_err(|e| anyhow!("install failed: {e:?}"))?;

    Ok(Installed { bundle_id: format!("{base_bundle_id}.{}", team.team_id) })
}
