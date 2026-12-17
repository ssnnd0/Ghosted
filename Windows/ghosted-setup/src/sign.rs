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

use crate::{
    device::Phone,
    io::{self, Ask, Io, Reply},
};
use std::sync::Arc;

pub struct Installed {
    /// Bundle id after Apple's per-team suffix, e.g. com.ssnn.Ghosted.ABCDE12345
    pub bundle_id: String,
}

/// Signs `ipa` with the user's free Apple ID and installs it on the phone.
pub async fn sign_and_install(
    io: &Arc<dyn Io>,
    phone: &Phone,
    ipa: PathBuf,
    base_bundle_id: &str,
    apple_id: &str,
    password: &str,
) -> Result<Installed> {
    io.say("Signing in to Apple...");
    let account = AppleAccountBuilder::new(apple_id)
        .login(password, {
            let io = io.clone();
            move |params| {
                let io = io.clone();
                async move {
                    if let Some(e) = &params.last_error {
                        io.say(&format!("Apple said: {e}"));
                    }
                    match io::ask(&io, Ask::Code { error: params.last_error.as_ref().map(|e| e.to_string()) }).await {
                        Reply::Code(code) if !code.trim().is_empty() => Ok(TwoFactorCallbackResponse::SubmitCode(code.trim().to_string())),
                        _ => Ok(TwoFactorCallbackResponse::Abort),
                    }
                }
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
    io.say("Signing and installing (this takes a minute)...");
    io.progress(None);
    let provider = phone.provider();
    sideloader
        .install_app(&provider, ipa, false, None::<fn(f32) -> std::future::Ready<()>>, None)
        .await
        .map_err(|e| anyhow!("install failed: {e:?}"))?;

    Ok(Installed { bundle_id: format!("{base_bundle_id}.{}", team.team_id) })
}
