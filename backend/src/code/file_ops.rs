//! File operations module
//!
//! Provides async file system operations for reading, writing, and listing files

use crate::error::{AppError, Result};
use crate::models::FileInfo;
use std::path::{Component, Path, PathBuf};
use tokio::fs;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use walkdir::WalkDir;

/// Resolves the deepest existing ancestor via `canonicalize()` and re-appends any non-existent
/// suffix components, rejecting dangling symlinks so symlink tricks cannot bypass path checks.
fn resolve_canonical_path_for_check(path: &Path) -> Result<PathBuf> {
    let mut suffix: Vec<std::ffi::OsString> = Vec::new();
    let mut current = path.to_path_buf();

    loop {
        match std::fs::symlink_metadata(&current) {
            Ok(meta) => {
                if meta.file_type().is_symlink() && !current.exists() {
                    return Err(AppError::BadRequest(format!(
                        "Dangling symlink is not allowed: {}",
                        path.display()
                    )));
                }
                if current.exists() {
                    let mut resolved = current
                        .canonicalize()
                        .map_err(|e| AppError::IOError(e.to_string()))?;
                    for comp in suffix.into_iter().rev() {
                        resolved.push(comp);
                    }
                    return Ok(resolved);
                }
            }
            Err(_) => {}
        }

        match current.file_name() {
            Some(name) => {
                suffix.push(name.to_os_string());
                if !current.pop() {
                    return Ok(path.to_path_buf());
                }
            }
            None => return Ok(path.to_path_buf()),
        }
    }
}

/// Rejects path traversal (`..`), null bytes, symlink escapes, and sensitive OS/credential locations.
fn validate_safe_file_path(path: &str, is_mutation: bool) -> Result<()> {
    if path.trim().is_empty() || path.contains('\0') {
        return Err(AppError::BadRequest("Invalid file path".to_string()));
    }
    let path_obj = Path::new(path);
    for comp in path_obj.components() {
        if matches!(comp, Component::ParentDir) {
            return Err(AppError::BadRequest(
                "Path traversal ('..') is not allowed".to_string(),
            ));
        }
    }

    let raw_lower = path.replace('\\', "/").to_lowercase();
    let canonical = resolve_canonical_path_for_check(path_obj)?;
    let canonical_lower = canonical
        .to_string_lossy()
        .replace('\\', "/")
        .to_lowercase();

    let blocked_segments = [
        "/.ssh/",
        "/.aws/",
        "/.gnupg/",
        "/.kube/",
        "/library/keychains/",
        "/etc/shadow",
        "/etc/sudoers",
        "/etc/master.passwd",
        "/private/etc/shadow",
        "/private/etc/sudoers",
        "/private/etc/master.passwd",
    ];
    for candidate in [&raw_lower, &canonical_lower] {
        for seg in blocked_segments {
            if candidate.contains(seg) || candidate.ends_with(seg.trim_end_matches('/')) {
                return Err(AppError::BadRequest(format!(
                    "Access to sensitive path is restricted: {}",
                    path
                )));
            }
        }
    }

    if is_mutation {
        let system_roots = [
            "/system/",
            "/bin/",
            "/sbin/",
            "/usr/bin/",
            "/usr/sbin/",
            "/etc/",
            "/private/etc/",
        ];
        for candidate in [&raw_lower, &canonical_lower] {
            for root in system_roots {
                if candidate.starts_with(root) || candidate == root.trim_end_matches('/') {
                    return Err(AppError::BadRequest(format!(
                        "Modifying system directory is restricted: {}",
                        path
                    )));
                }
            }
        }
    }

    Ok(())
}

/// List files and directories in a given path
pub async fn list_directory(path: &str) -> Result<Vec<FileInfo>> {
    validate_safe_file_path(path, false)?;
    let path_buf = Path::new(path);

    if !path_buf.exists() {
        return Err(AppError::FileNotFound(path.to_string()));
    }

    if !path_buf.is_dir() {
        return Err(AppError::BadRequest(format!(
            "Path is not a directory: {}",
            path
        )));
    }

    let mut files = Vec::new();

    let entries = fs::read_dir(path).await?;
    let mut entries = entries;

    while let Some(entry) = entries.next_entry().await? {
        let path = entry.path();
        let metadata = entry.metadata().await?;

        let file_info = FileInfo {
            name: entry.file_name().to_string_lossy().to_string(),
            path: path.to_string_lossy().to_string(),
            is_directory: metadata.is_dir(),
            size: metadata.len(),
            modified: metadata.modified().ok().and_then(|time| {
                time.duration_since(std::time::UNIX_EPOCH).ok().map(|d| {
                    chrono::DateTime::from_timestamp(d.as_secs() as i64, 0)
                        .map(|dt| dt.to_rfc3339())
                        .unwrap_or_default()
                })
            }),
            extension: path
                .extension()
                .and_then(|ext| ext.to_str())
                .map(|s| s.to_string()),
        };

        files.push(file_info);
    }

    // Sort: directories first, then by name
    files.sort_by(|a, b| match (a.is_directory, b.is_directory) {
        (true, false) => std::cmp::Ordering::Less,
        (false, true) => std::cmp::Ordering::Greater,
        _ => a.name.to_lowercase().cmp(&b.name.to_lowercase()),
    });

    Ok(files)
}

/// List files recursively
pub async fn list_directory_recursive(path: &str) -> Result<Vec<FileInfo>> {
    validate_safe_file_path(path, false)?;
    let path_buf = Path::new(path);

    if !path_buf.exists() {
        return Err(AppError::FileNotFound(path.to_string()));
    }

    if !path_buf.is_dir() {
        return Err(AppError::BadRequest(format!(
            "Path is not a directory: {}",
            path
        )));
    }

    let mut files = Vec::new();

    for entry in WalkDir::new(path).follow_links(false) {
        let entry = entry.map_err(|e| {
            AppError::IoError(std::io::Error::new(
                std::io::ErrorKind::Other,
                e.to_string(),
            ))
        })?;

        let path = entry.path();
        let metadata = entry.metadata().map_err(|e| {
            AppError::IoError(std::io::Error::new(
                std::io::ErrorKind::Other,
                e.to_string(),
            ))
        })?;

        let file_info = FileInfo {
            name: entry.file_name().to_string_lossy().to_string(),
            path: path.to_string_lossy().to_string(),
            is_directory: metadata.is_dir(),
            size: metadata.len(),
            modified: metadata.modified().ok().and_then(|time| {
                time.duration_since(std::time::UNIX_EPOCH).ok().map(|d| {
                    chrono::DateTime::from_timestamp(d.as_secs() as i64, 0)
                        .map(|dt| dt.to_rfc3339())
                        .unwrap_or_default()
                })
            }),
            extension: path
                .extension()
                .and_then(|ext| ext.to_str())
                .map(|s| s.to_string()),
        };

        files.push(file_info);
    }

    Ok(files)
}

/// Read file contents
pub async fn read_file(path: &str) -> Result<String> {
    validate_safe_file_path(path, false)?;
    let path_buf = Path::new(path);

    if !path_buf.exists() {
        return Err(AppError::FileNotFound(path.to_string()));
    }

    if !path_buf.is_file() {
        return Err(AppError::BadRequest(format!(
            "Path is not a file: {}",
            path
        )));
    }

    let mut file = fs::File::open(path)
        .await
        .map_err(|e| AppError::FileReadError(format!("Failed to open file {}: {}", path, e)))?;

    let mut contents = String::new();
    file.read_to_string(&mut contents)
        .await
        .map_err(|e| AppError::FileReadError(format!("Failed to read file {}: {}", path, e)))?;

    Ok(contents)
}

/// Write file contents
pub async fn write_file(path: &str, content: &str) -> Result<()> {
    validate_safe_file_path(path, true)?;
    let path_buf = Path::new(path);

    // Create parent directories if they don't exist
    if let Some(parent) = path_buf.parent() {
        if !parent.exists() {
            fs::create_dir_all(parent).await.map_err(|e| {
                AppError::FileWriteError(format!(
                    "Failed to create parent directories for {}: {}",
                    path, e
                ))
            })?;
        }
    }

    let mut file = fs::File::create(path)
        .await
        .map_err(|e| AppError::FileWriteError(format!("Failed to create file {}: {}", path, e)))?;

    file.write_all(content.as_bytes()).await.map_err(|e| {
        AppError::FileWriteError(format!("Failed to write to file {}: {}", path, e))
    })?;

    file.sync_all()
        .await
        .map_err(|e| AppError::FileWriteError(format!("Failed to sync file {}: {}", path, e)))?;

    Ok(())
}

/// Delete a file or directory
pub async fn delete_file(path: &str) -> Result<()> {
    validate_safe_file_path(path, true)?;
    let path_buf = Path::new(path);

    if !path_buf.exists() {
        return Err(AppError::FileNotFound(path.to_string()));
    }

    if path_buf.is_dir() {
        fs::remove_dir_all(path)
            .await
            .map_err(|e| AppError::IoError(e))?;
    } else {
        fs::remove_file(path)
            .await
            .map_err(|e| AppError::IoError(e))?;
    }

    Ok(())
}

/// Create a new directory
pub async fn create_directory(path: &str) -> Result<()> {
    validate_safe_file_path(path, true)?;
    fs::create_dir_all(path)
        .await
        .map_err(|e| AppError::IoError(e))?;

    Ok(())
}

/// Check if a path exists
pub async fn exists(path: &str) -> bool {
    Path::new(path).exists()
}

/// Check if a path is a directory
pub async fn is_directory(path: &str) -> bool {
    Path::new(path).is_dir()
}

/// Check if a path is a file
pub async fn is_file(path: &str) -> bool {
    Path::new(path).is_file()
}

/// Get file metadata
pub async fn get_metadata(path: &str) -> Result<FileInfo> {
    let path_buf = Path::new(path);

    if !path_buf.exists() {
        return Err(AppError::FileNotFound(path.to_string()));
    }

    let metadata = fs::metadata(path).await?;

    Ok(FileInfo {
        name: path_buf
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default(),
        path: path.to_string(),
        is_directory: metadata.is_dir(),
        size: metadata.len(),
        modified: metadata.modified().ok().and_then(|time| {
            time.duration_since(std::time::UNIX_EPOCH).ok().map(|d| {
                chrono::DateTime::from_timestamp(d.as_secs() as i64, 0)
                    .map(|dt| dt.to_rfc3339())
                    .unwrap_or_default()
            })
        }),
        extension: path_buf
            .extension()
            .and_then(|ext| ext.to_str())
            .map(|s| s.to_string()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_file_operations() {
        let temp_dir = std::env::temp_dir();
        let test_file = temp_dir.join("microcode_test.txt");
        let test_path = test_file.to_str().unwrap();

        // Write file
        write_file(test_path, "Hello, World!").await.unwrap();

        // Read file
        let content = read_file(test_path).await.unwrap();
        assert_eq!(content, "Hello, World!");

        // Check existence
        assert!(exists(test_path).await);
        assert!(is_file(test_path).await);
        assert!(!is_directory(test_path).await);

        // Get metadata
        let metadata = get_metadata(test_path).await.unwrap();
        assert_eq!(metadata.name, "microcode_test.txt");
        assert!(!metadata.is_directory);

        // Delete file
        delete_file(test_path).await.unwrap();
        assert!(!exists(test_path).await);
    }

    #[test]
    fn test_validate_safe_file_path_case_insensitive_and_symlinks() {
        // Case-insensitive macOS APFS bypass attempts must be blocked
        assert!(validate_safe_file_path("/Users/test/.SSH/id_rsa", false).is_err());
        assert!(validate_safe_file_path("/Users/test/library/KEYCHAINS/login.keychain-db", false).is_err());
        assert!(validate_safe_file_path("/ETC/sudoers", false).is_err());
        assert!(validate_safe_file_path("/system/Library/CoreServices/foo", true).is_err());
        assert!(validate_safe_file_path("/etc/hosts", true).is_err());

        // Symlink pointing to sensitive path or dangling symlink must be blocked
        #[cfg(unix)]
        {
            let base = std::env::temp_dir().join(format!("microcode_fileops_sec_{}", uuid::Uuid::new_v4()));
            std::fs::create_dir_all(&base).unwrap();

            let link_to_etc = base.join("etc_link");
            let _ = std::os::unix::fs::symlink("/etc", &link_to_etc);
            let target_via_link = link_to_etc.join("hosts");
            assert!(
                validate_safe_file_path(target_via_link.to_str().unwrap(), true).is_err(),
                "Symlink to /etc must be rejected for mutation"
            );

            let dangling = base.join("dangling_link");
            let _ = std::os::unix::fs::symlink("/nonexistent_secret_path_xyz", &dangling);
            assert!(
                validate_safe_file_path(dangling.to_str().unwrap(), true).is_err(),
                "Dangling symlink must be rejected"
            );

            let _ = std::fs::remove_dir_all(&base);
        }
    }
}
