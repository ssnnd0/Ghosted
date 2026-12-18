//! Sets the Home Screen name. iOS fixes that label at install (CFBundleDisplayName in the app's
//! Info.plist), so the only way to change it is to edit the IPA before it is signed.

use anyhow::{Context, Result, anyhow};
use std::{
    fs::File,
    io::{Cursor, Read, Write},
    path::Path,
};
use zip::{ZipArchive, ZipWriter, write::SimpleFileOptions};

pub const MAX_LEN: usize = 24;

/// Cleans up what was typed; `None` means "keep the default name".
pub fn clean(name: &str) -> Option<String> {
    let t: String = name.trim().chars().take(MAX_LEN).collect();
    (!t.is_empty()).then_some(t)
}

/// Rewrites `ipa` in place so the app is labelled `name` on the Home Screen.
pub fn apply(ipa: &Path, name: &str) -> Result<()> {
    let src = File::open(ipa).context("open the downloaded IPA")?;
    let mut archive = ZipArchive::new(src).context("read the IPA as a zip")?;

    let target = (0..archive.len())
        .filter_map(|i| archive.name_for_index(i).map(|n| n.to_string()))
        .find(|n| is_main_info_plist(n))
        .ok_or_else(|| anyhow!("no Info.plist in the IPA"))?;

    let mut bytes = Vec::new();
    archive.by_name(&target)?.read_to_end(&mut bytes)?;
    let patched = patch_plist(&bytes, name)?;

    let tmp = ipa.with_extension("ipa.tmp");
    {
        let mut out = ZipWriter::new(File::create(&tmp)?);
        for i in 0..archive.len() {
            let file = archive.by_index_raw(i)?;
            if file.name() == target {
                continue;
            }
            out.raw_copy_file(file)?;
        }
        out.start_file(&target, SimpleFileOptions::default())?;
        out.write_all(&patched)?;
        out.finish()?;
    }
    std::fs::rename(&tmp, ipa)?;
    Ok(())
}

/// `Payload/<App>.app/Info.plist`, not the one inside a nested widget extension.
fn is_main_info_plist(name: &str) -> bool {
    let parts: Vec<&str> = name.split('/').collect();
    parts.len() == 3 && parts[0] == "Payload" && parts[1].ends_with(".app") && parts[2] == "Info.plist"
}

fn patch_plist(bytes: &[u8], name: &str) -> Result<Vec<u8>> {
    let mut value = plist::Value::from_reader(Cursor::new(bytes)).context("read Info.plist")?;
    let dict = value.as_dictionary_mut().ok_or_else(|| anyhow!("Info.plist isn't a dictionary"))?;
    dict.insert("CFBundleDisplayName".into(), plist::Value::String(name.to_string()));
    let mut out = Vec::new();
    value.to_writer_binary(&mut out)?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_trims_and_limits() {
        assert_eq!(clean("   "), None);
        assert_eq!(clean(" Maps "), Some("Maps".to_string()));
        assert_eq!(clean(&"x".repeat(40)).unwrap().chars().count(), MAX_LEN);
    }

    #[test]
    fn only_the_main_plist_matches() {
        assert!(is_main_info_plist("Payload/Ghosted.app/Info.plist"));
        assert!(!is_main_info_plist("Payload/Ghosted.app/PlugIns/W.appex/Info.plist"));
    }

    #[test]
    fn display_name_is_set() {
        let mut d = plist::Dictionary::new();
        d.insert("CFBundleDisplayName".into(), "Ghosted".into());
        let mut raw = Vec::new();
        plist::Value::Dictionary(d).to_writer_xml(&mut raw).unwrap();
        let out = patch_plist(&raw, "Notes").unwrap();
        let v = plist::Value::from_reader(Cursor::new(out)).unwrap();
        assert_eq!(v.as_dictionary().unwrap().get("CFBundleDisplayName").unwrap().as_string(), Some("Notes"));
    }

    #[test]
    fn rewrites_a_zip() {
        let dir = std::env::temp_dir().join(format!("rename-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let ipa = dir.join("t.ipa");
        let mut d = plist::Dictionary::new();
        d.insert("CFBundleDisplayName".into(), "Ghosted".into());
        let mut raw = Vec::new();
        plist::Value::Dictionary(d).to_writer_xml(&mut raw).unwrap();
        {
            let mut z = ZipWriter::new(File::create(&ipa).unwrap());
            z.start_file("Payload/G.app/Info.plist", SimpleFileOptions::default()).unwrap();
            z.write_all(&raw).unwrap();
            z.start_file("Payload/G.app/bin", SimpleFileOptions::default()).unwrap();
            z.write_all(b"binary").unwrap();
            z.finish().unwrap();
        }
        apply(&ipa, "Notes").unwrap();
        let mut a = ZipArchive::new(File::open(&ipa).unwrap()).unwrap();
        let mut b = Vec::new();
        a.by_name("Payload/G.app/Info.plist").unwrap().read_to_end(&mut b).unwrap();
        let v = plist::Value::from_reader(Cursor::new(b)).unwrap();
        assert_eq!(v.as_dictionary().unwrap().get("CFBundleDisplayName").unwrap().as_string(), Some("Notes"));
        let mut c = String::new();
        a.by_name("Payload/G.app/bin").unwrap().read_to_string(&mut c).unwrap();
        assert_eq!(c, "binary");
        std::fs::remove_dir_all(dir).ok();
    }
}
