//! Finds and downloads the newest Ghosted IPA from GitHub Releases.
//!
//! The repository is public, so no token is needed. Only the `native-latest` (rolling pre-release)
//! IPA is used: it has the on-device backend linked in, so it is the only one that can start a
//! session. The plain IPA is never offered.

use anyhow::{Context, Result, bail};
use serde::Deserialize;
use crate::io::Io;
use std::path::{Path, PathBuf};

const REPO: &str = "ssnnd0/Ghosted";
const NATIVE_TAG: &str = "native-latest";
const NATIVE_ASSET: &str = "Ghosted-native-unsigned.ipa";

#[derive(Deserialize, Debug)]
struct Release {
    tag_name: String,
    published_at: Option<String>,
    assets: Vec<Asset>,
}

#[derive(Deserialize, Debug)]
struct Asset {
    name: String,
    browser_download_url: String,
    size: u64,
}

pub struct Found {
    pub tag: String,
    pub published: String,
    url: String,
    size: u64,
}

fn client() -> Result<reqwest::Client> {
    Ok(reqwest::Client::builder()
        .user_agent("ghosted-setup")
        .build()?)
}

async fn release(c: &reqwest::Client, path: &str) -> Result<Option<Release>> {
    let r = c
        .get(format!("https://api.github.com/repos/{REPO}/{path}"))
        .header("Accept", "application/vnd.github+json")
        .send()
        .await
        .context("could not reach GitHub")?;
    if r.status() == reqwest::StatusCode::NOT_FOUND {
        return Ok(None);
    }
    Ok(Some(r.error_for_status()?.json().await?))
}

/// Picks the best IPA available right now.
pub async fn find_latest() -> Result<Found> {
    let c = client()?;
    // Only the native build can connect to the phone's developer services. The plain build is never
    // offered, so nobody installs one by mistake.
    if let Some(rel) = release(&c, &format!("releases/tags/{NATIVE_TAG}")).await? {
        if let Some(a) = rel.assets.into_iter().find(|a| a.name == NATIVE_ASSET) {
            return Ok(Found {
                tag: rel.tag_name,
                published: rel.published_at.unwrap_or_default(),
                url: a.browser_download_url,
                size: a.size,
            });
        }
    }
    bail!("the native Ghosted build is not published yet in the GitHub releases of {REPO}; try again in a few minutes")
}

/// Downloads the IPA into `dir`, returns its path.
pub async fn download(io: &dyn Io, found: &Found, dir: &Path) -> Result<PathBuf> {
    use std::io::Write;
    tokio::fs::create_dir_all(dir).await?;
    let path = dir.join("Ghosted.ipa");
    let mut resp = client()?.get(&found.url).send().await?.error_for_status()?;
    let mut file = std::fs::File::create(&path)?;
    let mut got = 0u64;
    while let Some(chunk) = resp.chunk().await? {
        file.write_all(&chunk)?;
        got += chunk.len() as u64;
        if found.size > 0 {
            io.progress(Some(got as f32 / found.size as f32));
        }
    }
    io.progress(None);
    if found.size > 0 && got != found.size {
        bail!("download was cut short ({got} of {} bytes)", found.size);
    }
    Ok(path)
}
