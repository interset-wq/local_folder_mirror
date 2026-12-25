# Changelog

All notable changes to this package are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/).

## 0.1.0 (2026-12-25)

### Added

- Persistent folder authorization API for Android SAF, iOS security-scoped
  bookmarks and desktop real paths.
- `FolderSource` abstraction with real-path, Android SAF and injectable fake
  implementations.
- Incremental `MirrorEngine` with manifest snapshots, max file size cap, safe
  path normalization, traversal and symlink protection.
- Pending write-back queue with retry, conflict detection, explicit conflict
  resolution and pending rename/move support.
- Atomic JSON state writes with quarantine and graceful fallback for corrupt
  manifest/pending files.
- Injectable folder list stores (`MemoryFolderStore`,
  `JsonFileFolderStore`) and a `LocalFolderMirror` facade.
- Example Flutter app and test suite covering sync, security and write-back
  recovery behaviour.
