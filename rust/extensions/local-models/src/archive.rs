use std::fs::{self, File};
use std::io;
use std::path::{Component, Path, PathBuf};

use flate2::read::GzDecoder;
use zip::ZipArchive;

pub(crate) fn extract_zip(archive: &Path, dest: &Path) -> Result<(), String> {
    let file = File::open(archive)
        .map_err(|err| format!("Could not open {}: {err}", archive.display()))?;
    let mut zip =
        ZipArchive::new(file).map_err(|err| format!("Invalid zip {}: {err}", archive.display()))?;
    for idx in 0..zip.len() {
        let mut entry = zip
            .by_index(idx)
            .map_err(|err| format!("Could not read zip entry: {err}"))?;
        let Some(rel) = entry.enclosed_name() else {
            continue;
        };
        let target = dest.join(rel);
        if entry.is_dir() {
            fs::create_dir_all(&target).map_err(|err| format!("Could not create dir: {err}"))?;
        } else {
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)
                    .map_err(|err| format!("Could not create parent dir: {err}"))?;
            }
            let mut out = File::create(&target)
                .map_err(|err| format!("Could not create {}: {err}", target.display()))?;
            io::copy(&mut entry, &mut out)
                .map_err(|err| format!("Could not extract {}: {err}", target.display()))?;
        }
    }
    Ok(())
}

pub(crate) fn extract_tar_gz(archive: &Path, dest: &Path) -> Result<(), String> {
    let file = File::open(archive)
        .map_err(|err| format!("Could not open {}: {err}", archive.display()))?;
    let mut tar = tar::Archive::new(GzDecoder::new(file));
    let entries = tar
        .entries()
        .map_err(|err| format!("Invalid tar.gz {}: {err}", archive.display()))?;
    for entry_res in entries {
        let mut entry = entry_res.map_err(|err| format!("Invalid tar entry: {err}"))?;
        let rel = entry
            .path()
            .map_err(|err| format!("Invalid tar path: {err}"))?;
        let Some(clean) = sanitize_rel(&rel) else {
            continue;
        };
        let target = dest.join(clean);
        if entry.header().entry_type().is_dir() {
            fs::create_dir_all(&target).map_err(|err| format!("Could not create dir: {err}"))?;
        } else if entry.header().entry_type().is_file() {
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)
                    .map_err(|err| format!("Could not create parent dir: {err}"))?;
            }
            entry
                .unpack(&target)
                .map_err(|err| format!("Could not unpack {}: {err}", target.display()))?;
        }
    }
    Ok(())
}

pub(crate) fn find_file_recursive(dir: &Path, name: &str) -> Option<PathBuf> {
    for entry in fs::read_dir(dir).ok()?.flatten() {
        let path = entry.path();
        if path.is_dir() {
            if let Some(found) = find_file_recursive(&path, name) {
                return Some(found);
            }
        } else if path.file_name().and_then(|n| n.to_str()) == Some(name) {
            return Some(path);
        }
    }
    None
}

fn sanitize_rel(path: &Path) -> Option<PathBuf> {
    let mut out = PathBuf::new();
    for comp in path.components() {
        match comp {
            Component::CurDir => {}
            Component::Normal(p) => out.push(p),
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => return None,
        }
    }
    Some(out)
}
