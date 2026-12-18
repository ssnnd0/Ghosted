//! C ABI the Ghosted Updater app calls: sign an IPA with the user's free Apple ID and install it on
//! this same iPhone, talking to the phone's installation service through the loopback tunnel
//! (10.7.0.1) with the pairing file Ghosted already uses.
//!
//! One blocking call, `gu_install`, meant to be run on a background thread. Everything the user must
//! see or answer (log lines, progress, the Apple two-factor code) goes through `GuCallbacks`.
//!
//! NOT yet run against a phone. It is the Windows setup tool's sign-and-install path
//! (`Windows/ghosted-setup/src/sign.rs`) with the USB provider replaced by a TCP provider.

use anyhow::{Context, Result, anyhow, bail};
use idevice::{pairing_file::PairingFile, provider::TcpProvider};
use isideload::{
    auth::{apple_account::TwoFactorCallbackResponse, builder::AppleAccountBuilder},
    dev::developer_session::DeveloperSession,
    sideload::{
        SideloaderBuilder, TeamSelection,
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior},
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        fs_storage::FsStorage,
    },
};
use std::{
    ffi::{CStr, CString, c_char, c_void},
    net::IpAddr,
    path::PathBuf,
    sync::Arc,
};

/// Callbacks into Swift. `ctx` is passed back untouched. All of them may be called from any thread.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct GuCallbacks {
    pub ctx: *mut c_void,
    /// A line of progress text (UTF-8, NUL-terminated, valid only during the call).
    pub log: extern "C" fn(ctx: *mut c_void, message: *const c_char),
    /// Install progress 0.0...1.0.
    pub progress: extern "C" fn(ctx: *mut c_void, fraction: f32),
    /// Apple wants a verification code. Write it (UTF-8, NUL-terminated) into `out` (capacity `cap`)
    /// and return its length, or return 0 to cancel. `last_error` is NULL on the first try. Blocks.
    pub ask_code: extern "C" fn(ctx: *mut c_void, last_error: *const c_char, out: *mut c_char, cap: usize) -> usize,
}

// SAFETY: the Swift side promises its callbacks and `ctx` are usable from any thread.
unsafe impl Send for GuCallbacks {}
unsafe impl Sync for GuCallbacks {}

impl GuCallbacks {
    fn say(&self, message: &str) {
        let c = CString::new(message.replace('\0', " ")).unwrap_or_default();
        (self.log)(self.ctx, c.as_ptr());
    }
}

struct Args {
    ipa: PathBuf,
    apple_id: String,
    password: String,
    pairing: Vec<u8>,
    host: IpAddr,
    support_dir: PathBuf,
}

fn cstr(p: *const c_char, what: &str) -> Result<String> {
    if p.is_null() {
        bail!("{what} is missing");
    }
    // SAFETY: caller passes NUL-terminated strings.
    Ok(unsafe { CStr::from_ptr(p) }.to_str().with_context(|| format!("{what} is not UTF-8"))?.to_string())
}

async fn run(args: Args, cb: GuCallbacks) -> Result<String> {
    let cb = Arc::new(cb);

    let pairing = PairingFile::from_bytes(&args.pairing).map_err(|e| anyhow!("can't read the pairing file: {e}"))?;
    let provider = TcpProvider { addr: args.host, scope_id: None, pairing_file: pairing, label: "ghosted-updater".into() };

    cb.say("Signing in to Apple...");
    let mut account = AppleAccountBuilder::new(&args.apple_id)
        .login(&args.password, {
            let cb = cb.clone();
            move |params| {
                let cb = cb.clone();
                async move {
                    let last = params.last_error.as_ref().map(|e| CString::new(format!("{e:?}").replace('\0', " ")).unwrap_or_default());
                    let mut buf = vec![0 as c_char; 64];
                    let n = (cb.ask_code)(cb.ctx, last.as_ref().map_or(std::ptr::null(), |c| c.as_ptr()), buf.as_mut_ptr(), buf.len());
                    if n == 0 {
                        return Ok(TwoFactorCallbackResponse::Abort);
                    }
                    let bytes: Vec<u8> = buf[..n.min(buf.len())].iter().map(|c| *c as u8).collect();
                    let code = String::from_utf8_lossy(&bytes).trim().to_string();
                    if code.is_empty() { Ok(TwoFactorCallbackResponse::Abort) } else { Ok(TwoFactorCallbackResponse::SubmitCode(code)) }
                }
            }
        })
        .await
        .map_err(|e| anyhow!("Apple sign-in failed: {e:?}"))?;

    let session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(|e| anyhow!("could not open a developer session: {e:?}"))?;

    std::fs::create_dir_all(&args.support_dir)?;
    let mut sideloader = SideloaderBuilder::new(session, args.apple_id.clone())
        .team_selection(TeamSelection::First)
        .max_certs_behavior(MaxCertsBehavior::<MaxCertsCallbackBox>::Revoke)
        .extensions_behavior(ExtensionsBehaviorSelection::<ExtensionsBehaviorCallbackBox>::Fixed(ExtensionsBehavior::ReuseMain))
        .storage(Box::new(FsStorage::new(args.support_dir.join("apple-session"))))
        .machine_name("Ghosted Updater".to_string())
        .build();

    let team = sideloader.get_team().await.map_err(|e| anyhow!("no developer team: {e:?}"))?;
    cb.say("Signing and installing (this takes a minute)...");
    let progress_cb = cb.clone();
    sideloader
        .install_app(
            &provider,
            args.ipa,
            false,
            Some(move |f: f32| {
                let cb = progress_cb.clone();
                async move { (cb.progress)(cb.ctx, f) }
            }),
            None,
        )
        .await
        .map_err(|e| anyhow!("install failed: {e:?}"))?;
    Ok(team.team_id)
}

/// Signs `ipa_path` with the Apple ID and installs it on the phone reachable at `host` (the loopback
/// tunnel's 10.7.0.1). Returns 0 on success, 1 on failure; on failure `err_out` holds a message.
/// On success `err_out` holds the Apple team id (so the caller can name the installed bundle id).
///
/// # Safety
/// All pointers must be valid; strings NUL-terminated; `pairing` readable for `pairing_len` bytes;
/// `err_out` writable for `err_cap` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn gu_install(
    ipa_path: *const c_char,
    apple_id: *const c_char,
    password: *const c_char,
    pairing: *const u8,
    pairing_len: usize,
    host: *const c_char,
    support_dir: *const c_char,
    callbacks: GuCallbacks,
    err_out: *mut c_char,
    err_cap: usize,
) -> i32 {
    let parsed = (|| -> Result<Args> {
        if pairing.is_null() || pairing_len == 0 {
            bail!("the pairing file is missing");
        }
        Ok(Args {
            ipa: PathBuf::from(cstr(ipa_path, "IPA path")?),
            apple_id: cstr(apple_id, "Apple ID")?,
            password: cstr(password, "password")?,
            // SAFETY: documented above.
            pairing: unsafe { std::slice::from_raw_parts(pairing, pairing_len) }.to_vec(),
            host: cstr(host, "host")?.parse().context("host is not an IP address")?,
            support_dir: PathBuf::from(cstr(support_dir, "support dir")?),
        })
    })();

    let result = parsed.and_then(|args| {
        static TLS: std::sync::Once = std::sync::Once::new();
        TLS.call_once(|| {
            let _ = rustls::crypto::aws_lc_rs::default_provider().install_default();
        });
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()?
            .block_on(run(args, callbacks))
    });

    let (code, text) = match result {
        Ok(team) => (0, team),
        Err(e) => (1, format!("{e:#}")),
    };
    if !err_out.is_null() && err_cap > 0 {
        let bytes = text.as_bytes();
        let n = bytes.len().min(err_cap - 1);
        // SAFETY: err_out is writable for err_cap bytes.
        unsafe {
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), err_out as *mut u8, n);
            *err_out.add(n) = 0;
        }
    }
    code
}
