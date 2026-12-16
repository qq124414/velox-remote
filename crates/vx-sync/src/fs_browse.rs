use std::fs;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use vx_protocol::{FsEntry, FsListing};

/// List remote host directory contents safely for the bidirectional remote file explorer.
/// When `path` is empty, returns OS root drives / home directory shortcuts.
pub fn list_directory(path: &str, req_id: u64) -> FsListing {
    let trimmed = path.trim();
    if trimmed.is_empty() {
        return list_roots(req_id);
    }

    let dir_path = PathBuf::from(trimmed);
    let parent = dir_path
        .parent()
        .map(|p| p.to_string_lossy().into_owned())
        .filter(|s| !s.is_empty());

    let read_dir = match fs::read_dir(&dir_path) {
        Ok(rd) => rd,
        Err(e) => {
            return FsListing {
                req_id,
                path: trimmed.to_string(),
                parent,
                entries: Vec::new(),
                error: Some(e.to_string()),
            };
        }
    };

    let mut entries = Vec::new();
    for entry_res in read_dir.flatten() {
        let entry_path = entry_res.path();
        let name = entry_res.file_name().to_string_lossy().into_owned();
        let meta = entry_res.metadata().ok();
        let is_dir = meta.as_ref().is_some_and(|m| m.is_dir());
        let size_bytes = if is_dir {
            0
        } else {
            meta.as_ref().map_or(0, |m| m.len())
        };
        let modified_unix_ms = meta
            .as_ref()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map_or(0, |d| d.as_millis() as u64);

        entries.push(FsEntry {
            name,
            path: entry_path.to_string_lossy().into_owned(),
            is_dir,
            size_bytes,
            modified_unix_ms,
        });
    }

    // Directories first, then case-insensitive alphabetical.
    entries.sort_by(|a, b| {
        b.is_dir.cmp(&a.is_dir).then_with(|| {
            a.name
                .to_ascii_lowercase()
                .cmp(&b.name.to_ascii_lowercase())
        })
    });

    FsListing {
        req_id,
        path: dir_path.to_string_lossy().into_owned(),
        parent,
        entries,
        error: None,
    }
}

fn list_roots(req_id: u64) -> FsListing {
    let mut entries = Vec::new();

    #[cfg(target_os = "windows")]
    {
        for letter in b'A'..=b'Z' {
            let root = format!("{}:\\", letter as char);
            if Path::new(&root).exists() {
                entries.push(FsEntry {
                    name: format!("{}:", letter as char),
                    path: root,
                    is_dir: true,
                    size_bytes: 0,
                    modified_unix_ms: 0,
                });
            }
        }
        if let Ok(profile) = std::env::var("USERPROFILE") {
            if Path::new(&profile).is_dir() {
                entries.push(FsEntry {
                    name: "Home".into(),
                    path: profile,
                    is_dir: true,
                    size_bytes: 0,
                    modified_unix_ms: 0,
                });
            }
        }
    }

    #[cfg(not(target_os = "windows"))]
    {
        if let Ok(home) = std::env::var("HOME") {
            if Path::new(&home).is_dir() {
                entries.push(FsEntry {
                    name: "Home".into(),
                    path: home.clone(),
                    is_dir: true,
                    size_bytes: 0,
                    modified_unix_ms: 0,
                });
                for sub in ["Desktop", "Documents", "Downloads"] {
                    let sub_path = Path::new(&home).join(sub);
                    if sub_path.is_dir() {
                        entries.push(FsEntry {
                            name: sub.into(),
                            path: sub_path.to_string_lossy().into_owned(),
                            is_dir: true,
                            size_bytes: 0,
                            modified_unix_ms: 0,
                        });
                    }
                }
            }
        }
        entries.push(FsEntry {
            name: "/".into(),
            path: "/".into(),
            is_dir: true,
            size_bytes: 0,
            modified_unix_ms: 0,
        });
    }

    FsListing {
        req_id,
        path: String::new(),
        parent: None,
        entries,
        error: None,
    }
}
