//! Helium's name made Polycarp's in the interface's text, the same way on every system. Shared by the Mac and Windows;
//! nothing here runs a program.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

use super::pak::Pak;
use super::{refuse, Refused};

const CHECK: &str = "change";

/// `[from] name`, `[to] name` and `[strings] keep` from `changes.toml`.
pub struct Rename<'a> {
    pub from: &'a str,
    pub to: &'a str,
    pub keep: &'a [String],
}

impl Rename<'_> {
    /// Text with Helium's name made Polycarp's, except where it is part of a phrase that stays.
    pub fn renamed(&self, text: &str) -> String {
        let mut out = String::with_capacity(text.len());
        let mut rest = text;
        while let Some(at) = rest.find(self.from) {
            let (before, here) = rest.split_at(at);
            let stays = self.keep.iter().any(|k| here.starts_with(k));
            out.push_str(before);
            out.push_str(if stays { self.from } else { self.to });
            rest = &here[self.from.len()..];
        }
        out + rest
    }

    fn keeps(&self, text: &[u8]) -> bool {
        let has = |k: &String| text.windows(k.len()).any(|w| w == k.as_bytes());
        self.keep.iter().any(has)
    }
}

/// The interface's text, in every language. What stays is chosen by the English text and kept in each language.
pub fn rename_paks(
    packs: &[&PathBuf],
    english: &dyn Fn(&Path) -> bool,
    rename: &Rename,
) -> Result<(), Refused> {
    let mut read = Vec::new();
    for file in packs {
        let bytes = fs::read(file).map_err(refuse(CHECK, "reading its text"))?;
        let pak = Pak::parse(&bytes)
            .ok_or_else(|| Refused::new(CHECK, "its text is in a form this version can't read"))?;
        read.push((file, pak));
    }
    let Some((_, first)) = read.iter().find(|(f, _)| english(f)) else {
        return Err(Refused::new(CHECK, "it has no English text"));
    };
    let kept = first.entries.iter().filter(|(_, t)| rename.keeps(t));
    let stays: HashSet<u16> = kept.map(|(id, _)| *id).collect();
    for (file, mut pak) in read {
        let mut changed = false;
        for (id, text) in &mut pak.entries {
            if let (false, Ok(old)) = (stays.contains(id), std::str::from_utf8(text)) {
                if old.contains(rename.from) {
                    let next = rename.renamed(old);
                    if next.as_bytes() != text.as_slice() {
                        *text = next.into_bytes();
                        changed = true;
                    }
                }
            }
        }
        if !changed {
            continue;
        }
        let bytes = pak.bytes();
        let bytes = bytes.ok_or_else(|| Refused::new(CHECK, "its text grew too large"))?;
        fs::write(file, bytes).map_err(refuse(CHECK, "writing its text"))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, SystemTime};

    fn write_pak(path: &Path, entries: &[(u16, &str)]) {
        fs::write(path, super::super::pak::made_up(entries)).unwrap();
    }

    #[test]
    fn unchanged_paks_are_not_rewritten() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!(
            "polycarp-rename-{}-{n}-{}",
            std::process::id(),
            module_path!().replace("::", "_")
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let en = dir.join("en.pak");
        let fr = dir.join("fr.pak");
        write_pak(&en, &[(1, "About Helium"), (2, "Hello")]);
        write_pak(&fr, &[(1, "Bonjour"), (2, "Monde")]);
        let old_time = SystemTime::now() - Duration::from_secs(3600);
        let ft = fs::FileTimes::new().set_modified(old_time);
        fs::File::options()
            .write(true)
            .open(&fr)
            .unwrap()
            .set_times(ft)
            .unwrap();
        let before = fs::metadata(&fr).unwrap().modified().unwrap();
        let rename = Rename {
            from: "Helium",
            to: "Polycarp Browser",
            keep: &[],
        };
        rename_paks(&[&en, &fr], &|p| p.ends_with("en.pak"), &rename).unwrap();
        let after_en = Pak::parse(&fs::read(&en).unwrap()).unwrap();
        assert_eq!(after_en.entries[0].1, b"About Polycarp Browser");
        assert_eq!(
            fs::metadata(&fr).unwrap().modified().unwrap(),
            before,
            "pak with no matches must not be rewritten"
        );
        let _ = fs::remove_dir_all(&dir);
    }
}
