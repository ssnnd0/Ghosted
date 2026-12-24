//! Apple ID sign-in, signing and installing, via the isideload library.

use anyhow::{Result, anyhow};
use isideload::{
    anisette::remote_v3::RemoteV3AnisetteProvider,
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
    // isideload keeps its anisette state in the current directory by default. A Mac app launched
    // from Finder runs with "/" as its working directory, which is read-only, so sign-in failed with
    // "Read-only file system". Keep it in the app's own data folder instead.
    let anisette = RemoteV3AnisetteProvider::default_provider()
        .map_err(|e| anyhow!("could not set up Apple sign-in: {e:?}"))?
        .set_storage(Box::new(FsStorage::new(crate::state::dir().join("anisette"))));
    let account = AppleAccountBuilder::new(apple_id)
        .anisette_provider(anisette)
        .login(password, {
            let io = io.clone();
            move |params| {
                let io = io.clone();
                async move {
                    io.say(&format!(
                        "Apple wants a code (texted: {}, method unknown: {}, error: {:?})",
                        params.sms, params.unknown, params.last_error
                    ));
                    let numbers = params.numbers.iter().map(|n| (n.id, n.number_with_dial_code.clone())).collect();
                    let ask = Ask::Code {
                        error: params.last_error.clone(),
                        sms: params.sms,
                        unknown: params.unknown,
                        numbers,
                    };
                    match io::ask(&io, ask).await {
                        Reply::Code(code) if !code.trim().is_empty() => Ok(TwoFactorCallbackResponse::SubmitCode(code.trim().to_string())),
                        Reply::Devices => Ok(TwoFactorCallbackResponse::SendToDevices),
                        Reply::Sms(id) => Ok(TwoFactorCallbackResponse::SendSms(id)),
                        Reply::Resend => Ok(TwoFactorCallbackResponse::ResendCode),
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
