//! Host-side Remote File Manager service.
//!
//! All filesystem operations are executed inside `openuu-core` so macOS, Windows, and Linux
//! Hosts share identical path-containment rules, sorting, previewing, and error handling.

use std::fs;
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::protocol::pb;

/// Hard server-side cap for inline Quick Look previews (512 KiB).
pub const MAX_PREVIEW_BYTES: usize = 512 * 1024;
/// Maximum entries returned in a single directory listing to prevent OOM on huge directories.
const MAX_LIST_ENTRIES: usize = 10_000;

#[derive(Debug, Clone)]
pub struct FsPolicy {
    pub enabled: bool,
    pub root_override: Option<PathBuf>,
}

impl Default for FsPolicy {
    fn default() -> Self {
        Self {
            enabled: true,
            root_override: None,
        }
    }
}

impl FsPolicy {
    pub fn from_identity_fields(enabled: bool, root_str: &str) -> Self {
        let trimmed = root_str.trim();
        let root_override = if trimmed.is_empty() {
            None
        } else {
            let p = PathBuf::from(trimmed);
            fs::canonicalize(&p).ok().or(Some(p))
        };
        Self {
            enabled,
            root_override,
        }
    }

    pub fn default_home(&self) -> PathBuf {
        if let Some(root) = &self.root_override {
            return root.clone();
        }
        dirs::home_dir()
            .or_else(|| std::env::current_dir().ok())
            .unwrap_or_else(|| PathBuf::from(default_root_str()))
    }
}

pub fn supports_remote_files() -> bool {
    !cfg!(target_os = "ios")
}

fn default_root_str() -> &'static str {
    if cfg!(windows) {
        "C:\\"
    } else {
        "/"
    }
}

fn path_separator() -> &'static str {
    if cfg!(windows) {
        "\\"
    } else {
        "/"
    }
}

/// Resolves and validates a client-supplied path against `FsPolicy`.
///
/// When `policy.root_override` is set, the resolved path is strictly confined within that root
/// (even for non-existent target paths such as `mkdir`, `rename` destination, or file uploads).
pub fn resolve_safe_path(
    policy: &FsPolicy,
    raw_path: &str,
    must_exist: bool,
) -> std::result::Result<PathBuf, String> {
    if !policy.enabled {
        return Err("Remote file management is disabled on this Host".into());
    }
    let trimmed = raw_path.trim();
    let candidate = if trimmed.is_empty() {
        policy.default_home()
    } else if trimmed == "~" {
        policy.default_home()
    } else if let Some(rest) = trimmed.strip_prefix("~/").or_else(|| trimmed.strip_prefix("~\\")) {
        policy.default_home().join(rest)
    } else {
        let p = PathBuf::from(trimmed);
        if p.is_absolute() {
            p
        } else {
            policy.default_home().join(p)
        }
    };

    // Normalize lexical components and check containment when root_override is active.
    let resolved = if must_exist {
        fs::canonicalize(&candidate).map_err(|e| format!("Path not accessible: {e}"))?
    } else {
        resolve_nonexistent_path(&candidate)?
    };

    if let Some(root) = &policy.root_override {
        let canonical_root = fs::canonicalize(root).unwrap_or_else(|_| root.clone());
        if !resolved.starts_with(&canonical_root) {
            return Err("Access denied: path is outside the allowed Host root directory".into());
        }
    }

    Ok(resolved)
}

fn resolve_nonexistent_path(path: &Path) -> std::result::Result<PathBuf, String> {
    if path.exists() {
        return fs::canonicalize(path).map_err(|e| format!("Path not accessible: {e}"));
    }
    let mut existing = path.to_path_buf();
    let mut tail: Vec<std::ffi::OsString> = Vec::new();
    while !existing.exists() {
        let Some(name) = existing.file_name() else {
            return Err("Invalid target path".into());
        };
        if name == ".." {
            return Err("Invalid path traversal component".into());
        }
        tail.push(name.to_os_string());
        if !existing.pop() {
            return Err("Invalid target path".into());
        }
    }
    let mut base = fs::canonicalize(&existing).map_err(|e| format!("Parent path not accessible: {e}"))?;
    for part in tail.into_iter().rev() {
        // Reject any sneaky traversal component
        for comp in Path::new(&part).components() {
            if matches!(comp, Component::ParentDir) {
                return Err("Invalid path traversal component".into());
            }
        }
        base.push(part);
    }
    Ok(base)
}

fn is_filesystem_root(path: &Path) -> bool {
    path.parent().is_none()
}

fn metadata_to_entry(name: String, path: &Path, meta: &fs::Metadata, is_symlink: bool) -> pb::FsEntry {
    let modified_ms = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    pb::FsEntry {
        name,
        path: path.to_string_lossy().to_string(),
        is_dir: meta.is_dir(),
        is_symlink,
        size: if meta.is_dir() { 0 } else { meta.len() },
        modified_ms,
        readonly: meta.permissions().readonly(),
    }
}

fn detect_mime_type(path: &Path, sample: &[u8]) -> String {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    match ext.as_str() {
        "png" => return "image/png".into(),
        "jpg" | "jpeg" => return "image/jpeg".into(),
        "gif" => return "image/gif".into(),
        "webp" => return "image/webp".into(),
        "svg" => return "image/svg+xml".into(),
        "json" => return "application/json".into(),
        "md" | "markdown" => return "text/markdown".into(),
        "txt" | "log" | "rs" | "swift" | "js" | "ts" | "jsx" | "tsx" | "py" | "go" | "c" | "h"
        | "cpp" | "hpp" | "java" | "kt" | "cs" | "toml" | "yaml" | "yml" | "xml" | "html"
        | "css" | "sh" | "zsh" | "bash" | "ini" | "conf" | "cfg" | "env" | "csv" | "proto"
        | "sql" | "dockerfile" => return "text/plain".into(),
        "pdf" => return "application/pdf".into(),
        _ => {}
    }
    // Heuristic: if sample is valid UTF-8 and contains no NUL bytes, treat as plain text.
    if !sample.contains(&0) && std::str::from_utf8(sample).is_ok() {
        "text/plain".into()
    } else {
        "application/octet-stream".into()
    }
}

fn build_roots(policy: &FsPolicy) -> pb::FsRootsResp {
    let mut roots = Vec::new();
    let home = policy.default_home();
    if let Some(root) = &policy.root_override {
        let canonical = fs::canonicalize(root).unwrap_or_else(|_| root.clone());
        roots.push(pb::FsRootEntry {
            label: canonical
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("Shared Root")
                .to_string(),
            path: canonical.to_string_lossy().to_string(),
            kind: "custom".into(),
        });
        return pb::FsRootsResp {
            home_path: canonical.to_string_lossy().to_string(),
            path_separator: path_separator().into(),
            host_os: std::env::consts::OS.into(),
            restricted_root: true,
            roots,
        };
    }

    if let Some(h) = dirs::home_dir() {
        roots.push(pb::FsRootEntry {
            label: "Home".into(),
            path: h.to_string_lossy().to_string(),
            kind: "home".into(),
        });
    }
    if let Some(d) = dirs::desktop_dir() {
        if d.exists() {
            roots.push(pb::FsRootEntry {
                label: "Desktop".into(),
                path: d.to_string_lossy().to_string(),
                kind: "desktop".into(),
            });
        }
    }
    if let Some(d) = dirs::download_dir() {
        if d.exists() {
            roots.push(pb::FsRootEntry {
                label: "Downloads".into(),
                path: d.to_string_lossy().to_string(),
                kind: "downloads".into(),
            });
        }
    }
    if let Some(d) = dirs::document_dir() {
        if d.exists() {
            roots.push(pb::FsRootEntry {
                label: "Documents".into(),
                path: d.to_string_lossy().to_string(),
                kind: "documents".into(),
            });
        }
    }

    #[cfg(windows)]
    {
        for letter in b'A'..=b'Z' {
            let drive = format!("{}:\\", letter as char);
            if Path::new(&drive).exists() {
                roots.push(pb::FsRootEntry {
                    label: drive.clone(),
                    path: drive,
                    kind: "drive".into(),
                });
            }
        }
    }

    #[cfg(not(windows))]
    {
        roots.push(pb::FsRootEntry {
            label: "/".into(),
            path: "/".into(),
            kind: "root".into(),
        });
        #[cfg(target_os = "macos")]
        {
            let volumes = Path::new("/Volumes");
            if let Ok(rd) = fs::read_dir(volumes) {
                for entry in rd.flatten() {
                    let p = entry.path();
                    if p.is_dir() {
                        let name = entry.file_name().to_string_lossy().to_string();
                        roots.push(pb::FsRootEntry {
                            label: name,
                            path: p.to_string_lossy().to_string(),
                            kind: "drive".into(),
                        });
                    }
                }
            }
        }
    }

    pb::FsRootsResp {
        home_path: home.to_string_lossy().to_string(),
        path_separator: path_separator().into(),
        host_os: std::env::consts::OS.into(),
        restricted_root: false,
        roots,
    }
}

fn err_resp(req_id: u64, msg: impl Into<String>) -> pb::FsResponse {
    pb::FsResponse {
        req_id,
        ok: false,
        error: msg.into(),
        result: None,
    }
}

/// Executes a synchronous Host-side filesystem RPC (non-streaming operations).
/// Streaming `Download` and `CancelTransfer` are handled by `PeerSession` in `transport.rs`.
pub fn handle_fs_request(policy: &FsPolicy, req: &pb::FsRequest) -> pb::FsResponse {
    if !policy.enabled {
        return err_resp(
            req.req_id,
            "Remote file management is disabled on this Host (enable it in Security & Permissions)",
        );
    }

    let Some(op) = &req.op else {
        return err_resp(req.req_id, "Empty filesystem request");
    };

    match op {
        pb::fs_request::Op::GetRoots(_) => pb::FsResponse {
            req_id: req.req_id,
            ok: true,
            error: String::new(),
            result: Some(pb::fs_response::Result::Roots(build_roots(policy))),
        },

        pb::fs_request::Op::ListDir(list) => {
            let dir = match resolve_safe_path(policy, &list.path, true) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            if !dir.is_dir() {
                return err_resp(req.req_id, "Target path is not a directory");
            }
            let read_dir = match fs::read_dir(&dir) {
                Ok(r) => r,
                Err(e) => return err_resp(req.req_id, format!("Failed to read directory: {e}")),
            };

            let mut entries = Vec::new();
            for item in read_dir.flatten() {
                if entries.len() >= MAX_LIST_ENTRIES {
                    break;
                }
                let name = item.file_name().to_string_lossy().to_string();
                if !list.show_hidden && name.starts_with('.') {
                    continue;
                }
                let path = item.path();
                let symlink_meta = fs::symlink_metadata(&path).ok();
                let is_symlink = symlink_meta
                    .as_ref()
                    .map(|m| m.file_type().is_symlink())
                    .unwrap_or(false);
                let meta = fs::metadata(&path).ok().or(symlink_meta);
                if let Some(m) = meta {
                    entries.push(metadata_to_entry(name, &path, &m, is_symlink));
                }
            }

            // Sort directories first, then case-insensitive name.
            entries.sort_by(|a, b| {
                b.is_dir
                    .cmp(&a.is_dir)
                    .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
            });

            let parent_path = if let Some(root) = &policy.root_override {
                let canonical_root = fs::canonicalize(root).unwrap_or_else(|_| root.clone());
                if dir == canonical_root {
                    String::new()
                } else {
                    dir.parent()
                        .filter(|p| p.starts_with(&canonical_root))
                        .map(|p| p.to_string_lossy().to_string())
                        .unwrap_or_default()
                }
            } else {
                dir.parent()
                    .map(|p| p.to_string_lossy().to_string())
                    .unwrap_or_default()
            };

            pb::FsResponse {
                req_id: req.req_id,
                ok: true,
                error: String::new(),
                result: Some(pb::fs_response::Result::ListDir(pb::FsListDirResp {
                    path: dir.to_string_lossy().to_string(),
                    parent_path,
                    entries,
                })),
            }
        }

        pb::fs_request::Op::Stat(st) => {
            let path = match resolve_safe_path(policy, &st.path, true) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            let is_symlink = fs::symlink_metadata(&path)
                .map(|m| m.file_type().is_symlink())
                .unwrap_or(false);
            let meta = match fs::metadata(&path) {
                Ok(m) => m,
                Err(e) => return err_resp(req.req_id, format!("stat failed: {e}")),
            };
            let name = path
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| path.to_string_lossy().to_string());
            pb::FsResponse {
                req_id: req.req_id,
                ok: true,
                error: String::new(),
                result: Some(pb::fs_response::Result::Stat(pb::FsStatResp {
                    entry: Some(metadata_to_entry(name, &path, &meta, is_symlink)),
                })),
            }
        }

        pb::fs_request::Op::Mkdir(mk) => {
            let path = match resolve_safe_path(policy, &mk.path, false) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            match fs::create_dir_all(&path) {
                Ok(()) => pb::FsResponse {
                    req_id: req.req_id,
                    ok: true,
                    error: String::new(),
                    result: None,
                },
                Err(e) => err_resp(req.req_id, format!("mkdir failed: {e}")),
            }
        }

        pb::fs_request::Op::Rename(rn) => {
            let from = match resolve_safe_path(policy, &rn.from_path, true) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            let to = match resolve_safe_path(policy, &rn.to_path, false) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            if is_filesystem_root(&from) {
                return err_resp(req.req_id, "Cannot rename filesystem root");
            }
            match fs::rename(&from, &to) {
                Ok(()) => pb::FsResponse {
                    req_id: req.req_id,
                    ok: true,
                    error: String::new(),
                    result: None,
                },
                Err(e) => err_resp(req.req_id, format!("rename failed: {e}")),
            }
        }

        pb::fs_request::Op::Delete(del) => {
            let target = match resolve_safe_path(policy, &del.path, true) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            if is_filesystem_root(&target) {
                return err_resp(req.req_id, "Refusing to delete filesystem root");
            }
            if let Some(root) = &policy.root_override {
                let canonical_root = fs::canonicalize(root).unwrap_or_else(|_| root.clone());
                if target == canonical_root {
                    return err_resp(req.req_id, "Refusing to delete restricted root directory");
                }
            }
            let res = if target.is_dir() {
                if del.recursive {
                    fs::remove_dir_all(&target)
                } else {
                    fs::remove_dir(&target)
                }
            } else {
                fs::remove_file(&target)
            };
            match res {
                Ok(()) => pb::FsResponse {
                    req_id: req.req_id,
                    ok: true,
                    error: String::new(),
                    result: None,
                },
                Err(e) => err_resp(req.req_id, format!("delete failed: {e}")),
            }
        }

        pb::fs_request::Op::Preview(prev) => {
            let path = match resolve_safe_path(policy, &prev.path, true) {
                Ok(p) => p,
                Err(e) => return err_resp(req.req_id, e),
            };
            if path.is_dir() {
                return err_resp(req.req_id, "Cannot preview a directory");
            }
            let meta = match fs::metadata(&path) {
                Ok(m) => m,
                Err(e) => return err_resp(req.req_id, format!("stat failed: {e}")),
            };
            let total_size = meta.len();
            let limit = if prev.max_bytes == 0 {
                MAX_PREVIEW_BYTES
            } else {
                (prev.max_bytes as usize).min(MAX_PREVIEW_BYTES)
            };
            let mut file = match fs::File::open(&path) {
                Ok(f) => f,
                Err(e) => return err_resp(req.req_id, format!("open failed: {e}")),
            };
            let to_read = (total_size as usize).min(limit);
            let mut data = vec![0u8; to_read];
            let mut read_total = 0;
            while read_total < to_read {
                match file.read(&mut data[read_total..]) {
                    Ok(0) => break,
                    Ok(n) => read_total += n,
                    Err(e) => return err_resp(req.req_id, format!("read failed: {e}")),
                }
            }
            data.truncate(read_total);
            let truncated = (read_total as u64) < total_size;
            let mime_type = detect_mime_type(&path, &data);
            pb::FsResponse {
                req_id: req.req_id,
                ok: true,
                error: String::new(),
                result: Some(pb::fs_response::Result::Preview(pb::FsPreviewResp {
                    path: path.to_string_lossy().to_string(),
                    mime_type,
                    data,
                    truncated,
                    total_size,
                })),
            }
        }

        pb::fs_request::Op::Download(_) | pb::fs_request::Op::CancelTransfer(_) => {
            err_resp(req.req_id, "Streaming operation must be dispatched by transport")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_test_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "openuu_fs_test_{}_{}",
            tag,
            uuid::Uuid::new_v4()
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn fs_crud_and_sorting_work() {
        let root = temp_test_dir("crud");
        let policy = FsPolicy {
            enabled: true,
            root_override: Some(root.clone()),
        };

        // GetRoots
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 1,
                op: Some(pb::fs_request::Op::GetRoots(pb::FsGetRootsReq {})),
            },
        );
        assert!(resp.ok, "{}", resp.error);
        let Some(pb::fs_response::Result::Roots(roots)) = resp.result else {
            panic!("expected roots");
        };
        assert!(roots.restricted_root);
        assert_eq!(roots.roots.len(), 1);

        // Mkdir
        let sub = root.join("sub_folder");
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 2,
                op: Some(pb::fs_request::Op::Mkdir(pb::FsMkdirReq {
                    path: sub.to_string_lossy().to_string(),
                })),
            },
        );
        assert!(resp.ok, "{}", resp.error);
        assert!(sub.is_dir());

        // Write files (including hidden)
        fs::write(root.join("b.txt"), "hello world").unwrap();
        fs::write(root.join(".secret"), "hidden").unwrap();

        // ListDir without hidden
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 3,
                op: Some(pb::fs_request::Op::ListDir(pb::FsListDirReq {
                    path: String::new(),
                    show_hidden: false,
                })),
            },
        );
        assert!(resp.ok);
        let Some(pb::fs_response::Result::ListDir(list)) = resp.result else {
            panic!("expected list");
        };
        assert_eq!(list.entries.len(), 2);
        assert!(list.entries[0].is_dir);
        assert_eq!(list.entries[0].name, "sub_folder");
        assert_eq!(list.entries[1].name, "b.txt");
        assert!(list.parent_path.is_empty());

        // Preview with truncation
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 4,
                op: Some(pb::fs_request::Op::Preview(pb::FsPreviewReq {
                    path: root.join("b.txt").to_string_lossy().to_string(),
                    max_bytes: 5,
                })),
            },
        );
        assert!(resp.ok);
        let Some(pb::fs_response::Result::Preview(prev)) = resp.result else {
            panic!("expected preview");
        };
        assert_eq!(prev.data, b"hello");
        assert!(prev.truncated);
        assert_eq!(prev.total_size, 11);
        assert_eq!(prev.mime_type, "text/plain");

        // Rename
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 5,
                op: Some(pb::fs_request::Op::Rename(pb::FsRenameReq {
                    from_path: root.join("b.txt").to_string_lossy().to_string(),
                    to_path: root.join("renamed.txt").to_string_lossy().to_string(),
                })),
            },
        );
        assert!(resp.ok, "{}", resp.error);
        assert!(root.join("renamed.txt").exists());

        // Delete file
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 6,
                op: Some(pb::fs_request::Op::Delete(pb::FsDeleteReq {
                    path: root.join("renamed.txt").to_string_lossy().to_string(),
                    recursive: false,
                })),
            },
        );
        assert!(resp.ok, "{}", resp.error);
        assert!(!root.join("renamed.txt").exists());

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn restricted_root_blocks_path_traversal_and_root_delete() {
        let root = temp_test_dir("jail");
        let policy = FsPolicy {
            enabled: true,
            root_override: Some(root.clone()),
        };

        // Attempt to escape via ..
        let escaped = root.join("..").to_string_lossy().to_string();
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 1,
                op: Some(pb::fs_request::Op::ListDir(pb::FsListDirReq {
                    path: escaped,
                    show_hidden: true,
                })),
            },
        );
        assert!(!resp.ok);

        // Attempt to delete the root itself
        let resp = handle_fs_request(
            &policy,
            &pb::FsRequest {
                req_id: 2,
                op: Some(pb::fs_request::Op::Delete(pb::FsDeleteReq {
                    path: root.to_string_lossy().to_string(),
                    recursive: true,
                })),
            },
        );
        assert!(!resp.ok);

        // Disabled policy rejects everything
        let disabled = FsPolicy {
            enabled: false,
            root_override: None,
        };
        let resp = handle_fs_request(
            &disabled,
            &pb::FsRequest {
                req_id: 3,
                op: Some(pb::fs_request::Op::GetRoots(pb::FsGetRootsReq {})),
            },
        );
        assert!(!resp.ok);

        let _ = fs::remove_dir_all(&root);
    }
}
