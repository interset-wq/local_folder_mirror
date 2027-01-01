# Changelog

All notable changes to this package are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/).

## 1.0.0 (2027-01-01)

### Changed

- Promoted the package to 1.0.0 with no breaking changes since 0.3.0. The public
  API contract now follows Semantic Versioning, so breaking changes require a
  major version bump.
- Documented the verified Android SAF integration and the macOS CI iOS example
  build without codesigning; native iOS runtime behaviour remains covered by
  the Dart channel contract tests and must still be smoke-tested on Apple
  hardware.
- README installation and versioning sections updated for the 1.0.0 release.

## 0.3.0 (2026-12-28)

### Added

- `MirrorEngine.rename` / `LocalFolderMirror.rename` accept
  `rollbackOnSourceFailure: true` for strict in-place renames: preconditions
  are validated first, pending edits are written to the destination
  immediately, and any source failure rolls the mirror rename back without
  queueing a pending move. The default queue-pending behavior is unchanged.
- `MirrorEngine.sync` / `LocalFolderMirror.sync` accept `retryPending: false`
  to run a raw sync that leaves the pending write-back queue untouched while
  still protecting pending mirror files from stale source content.
- `LocalFolderMirror` accepts `mirrorDirectoryName` so hosts with an existing
  mirror directory layout can preserve it. The callback must return a single
  path segment; unsafe values fall back to the default sanitized name.
- Tests covering strict rename rollback paths, immediate pending-edit writes,
  destination-write rollback, source target collisions and raw sync.

### Changed

- Release metadata and documentation updated for the 0.3.0 published release,
  including a documented SemVer policy and a third-party notices inventory.
- The bundled example consumes the published `^0.3.0` release with no path or
  Git overrides, and CI runs its smoke test against pub.dev.

## 0.2.0 (2026-12-26)

### Added

- Opt-in content-based change detection via
  `MirrorConfig.changeDetection: ChangeDetectionMode.content`. Manifests can
  store optional SHA-256 fingerprints (`h`) so source edits that preserve both
  file size and mtime are detected and recopied. Metadata-only detection
  remains the default and manifests without fingerprints load and migrate
  safely.
- Content-aware conflict checks for pending write-backs and moves when the
  base snapshot carries a fingerprint.
- Optional sync progress callback on `MirrorEngine.sync` and
  `LocalFolderMirror.sync` (`onProgress`) with a public `SyncProgress`
  snapshot (`SyncPhase`, completed/total counts, relative path).
- Tests covering SHA-256 test vectors, same-size/same-mtime detection, legacy
  manifest migration, read failures, size-cap/pruning, corrupt state,
  pending edit safety in content mode, and sync progress reporting.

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
