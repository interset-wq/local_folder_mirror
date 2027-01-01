# local_folder_mirror

> Status: **1.0.0 stable**. The public API contract follows Semantic
> Versioning. The Android SAF integration is device-verified, the iOS plugin is
> built in macOS CI and its Dart channel contract is unit-tested.

Platform folder authorization and a crash-safe incremental mirror engine for
Flutter apps that read and edit user-selected folders on Android, iOS and
desktop.

This package packages a common Flutter pain point into a small, reusable
library: Android Storage Access Framework (SAF) tree URIs cannot be read with
`dart:io`, iOS requires security-scoped bookmarks with paired start/stop
access, and desktop uses real paths. Once an app mirrors such a folder into
private storage for offline reading/editing, data safety becomes subtle:

- sync must be incremental and must propagate source deletions;
- corrupt state files must not lose user files;
- edits that failed to write back to the source must **never** be overwritten
  by a stale source copy;
- external source changes must surface as conflicts instead of being silently
  overwritten;
- pending edits must be able to move with a rename.

`local_folder_mirror` provides the platform authorization layer, a pure-Dart
mirror engine, a pending write-back queue with conflict detection and retry,
and an injectable folder-list store. The design is informed by common
local-folder sync and offline-edit failure modes in Flutter apps.

## Features

- Persistent folder grants: Android SAF persisted URI permissions, iOS
  security-scoped bookmarks, desktop real paths.
- `FolderAccess` API: `pickFolder`, `open` (start access), `close`/stop,
  `release`.
- Incremental `MirrorEngine` driven by a `(size, mtimeMs)` manifest.
- Opt-in content-based change detection (`ChangeDetectionMode.content`) that
  stores SHA-256 fingerprints in the manifest to catch same-size, same-mtime
  edits. The default `ChangeDetectionMode.metadata` preserves metadata-only
  performance.
- Max file size cap, hidden-file/path filters, safe path normalization,
  traversal rejection and symlink refusal on every component.
- Stale mirror pruning when files disappear from the source, while pending
  edits are protected.
- Pending write-back queue with base snapshots, retry, conflict detection and
  explicit conflict resolution (`keepMirror` / `keepSource`).
- Rename/move support with pending move entries (`moveFrom`) that retry as
  destination-write-then-source-delete.
- Atomic manifest, pending and folder-store writes; corrupt JSON is
  quarantined and handled without throwing.
- Optional sync progress callback (`SyncProgress` / `SyncPhase`) for generic
  UI reporting.
- Pure-Dart core fully testable with temp directories and fake sources; no
  device needed for tests.

## Installation

```bash
flutter pub add local_folder_mirror
```

Or in `pubspec.yaml`:

```yaml
dependencies:
  local_folder_mirror: ^1.0.0
```

Alternatives for development:

```yaml
dependencies:
  local_folder_mirror:
    git:
      url: https://github.com/interset-wq/local_folder_mirror.git
      ref: main
```

```yaml
dependencies:
  local_folder_mirror:
    path: ../local_folder_mirror
```

The package depends on `saf` (Android SAF) and `file_selector` (desktop folder
picker). The iOS implementation is bundled in this plugin.

## Quick start

```dart
import 'dart:convert';
import 'dart:io';

import 'package:local_folder_mirror/local_folder_mirror.dart';
import 'package:path_provider/path_provider.dart';

final docs = await getApplicationDocumentsDirectory();
final mirror = LocalFolderMirror(
  mirrorRoot: '${docs.path}/local_mirrors',
  // Optional but recommended for persistence across launches:
  folderStore: JsonFileFolderStore(File('${docs.path}/local_folders.json')),
);

// 1. Pick a folder, persist the grant and run the first sync.
final folder = await mirror.pickAndAddFolder();
if (folder == null) return; // user cancelled

// 2. Later: incremental sync (retries pending write-backs first).
final syncReport = await mirror.sync(folder);

// 3. Read mirrored content from mirror.mirrorDirectoryFor(folder).
final mirrorDir = mirror.mirrorDirectoryFor(folder);

// 4. Save an edit: mirror first, then write back to the source.
final saved = await mirror.saveEdit(
  folder,
  'notes/todo.md',
  utf8.encode('# Updated'),
);
if (saved.pending) {
  // Mirror has the edit; source write-back failed and is queued.
}

// 5. Retry queued write-backs (also done automatically at the start of sync).
final retry = await mirror.retryPending(folder);
if (retry.conflicts > 0) {
  final conflicts = await mirror.conflicts(folder);
  // Ask the user explicitly:
  await mirror.resolveConflict(
    folder,
    conflicts.first.relativePath,
    ConflictResolution.keepMirror, // or keepSource
  );
}

// 6. Rename/move a mirrored file; queues a pending move if source fails.
final moved = await mirror.rename(folder, 'notes/todo.md', 'archive/todo.md');

// 7. Remove the mirror and release the platform grant (source is untouched).
await mirror.removeFolder(folder);
```

## Platform setup

| Platform | Picker / authorization | Source implementation |
| --- | --- | --- |
| Android | `saf` package: `ACTION_OPEN_DOCUMENT_TREE`, write permission, persistable URI permission | `SafFolderSource` |
| iOS | Bundled Swift plugin (`ios/local_folder_mirror/Sources/local_folder_mirror/LocalFolderMirrorPlugin.swift`): `UIDocumentPickerViewController`, security-scoped bookmark, start/stop scoped access | `PathFolderSource` while scoped access is active |
| Linux / macOS / Windows | `file_selector` directory picker; real path | `PathFolderSource` |
| Web | Not supported | — |

### Android

- Uses the maintained [`saf`](https://pub.dev/packages/saf) plugin, requesting
  read+write access with a persistable URI permission.
- No broad storage permission is required in `AndroidManifest.xml` for SAF.
- The granted tree URI is stored in the Dart folder grant and released with
  `releasePersistedPermission` when the folder is removed.
- If the user revokes the permission or the provider disappears, `open`
  returns `null`; sync preserves the existing mirror and reports
  `sourceAvailable: false`, while `saveEdit` keeps edits in the pending queue.

### iOS

- Deployment target: iOS 14.0+ (`UTType.folder`). Both CocoaPods
  (`ios/local_folder_mirror.podspec`) and Swift Package Manager
  (`ios/local_folder_mirror/Package.swift`) metadata are included, along with
  an `NSPrivacyAccessedAPICategoryUserDefaults` privacy manifest for the
  native bookmark fallback (`CA92.1`). The channel is
  `local_folder_mirror/folder`.
- `pickFolder` presents `UIDocumentPickerViewController`, creates a
  security-scoped bookmark and returns `{path, name, bookmark}` (bookmark is
  base64). The native side also stores a copy in `UserDefaults` keyed by the
  unique folder name as a fallback.
- `startAccess` resolves the bookmark (preferring the bookmark passed from
  Dart), calls `startAccessingSecurityScopedResource()`, renews stale
  bookmarks and returns `{path, bookmark?}`. A `false` return from
  `startAccessingSecurityScopedResource()` does not fail the open (the folder
  may still be readable and needs no extra scope); the scope is only recorded
  for `stopAccess` when it returned `true`. `stopAccess` ends the scope.
  `release` removes the fallback bookmark.
- `LocalFolderMirror` updates the persisted grant when iOS resolves a moved
  folder path or renews a bookmark.
- No extra `Info.plist` key is required for the system folder picker.

### Desktop

- `DesktopFolderAccess` calls `file_selector`'s `getDirectoryPath()` and opens
  a `PathFolderSource` on the chosen directory.
- Real paths do not need persistent grants; `open` returns `null` if the
  directory no longer exists.

> **Native verification status:** the Dart core and facade are covered by the
> test suite, and the iOS channel contract is unit-tested on the Dart side.
> The Android SAF integration was verified on 2027-01-01 on a physical
> Android 12 (API 31, arm64) device with the example release APK built against
> this checkout: folder picking, persisted access permission across
> force-stop/relaunch, initial and incremental sync (copy and prune), edit
> write-back to the SAF source, conflict detection with **Keep mirror**, and
> source-unavailable pending queue with **Retry pending** after restoring the
> source all passed. The example iOS app and Swift plugin are compiled without
> codesigning in the macOS GitHub Actions CI `ios` job, while the native iOS
> runtime flow on a device/simulator (picker UI, persisted bookmark across
> relaunch, write-back and revoke/move) is still pending; see
> [Known limitations](#known-limitations).

## API overview

### `LocalFolderMirror`

| Method | Purpose |
| --- | --- |
| `pickAndAddFolder({syncOnAdd = true})` | Pick a folder, assign a unique name, persist grant, optionally sync. |
| `listFolders()` | Load persisted grants from `FolderStore`. |
| `sync(folder, {retryPending = true, onProgress})` | Retry pending (unless disabled), then incremental source → mirror sync. Optional `onProgress` receives `SyncProgress` snapshots. |
| `saveEdit(folder, relativePath, bytes)` | Write mirror, try source write-back, queue pending on failure. |
| `retryPending(folder, {force = false})` | Retry queued writes/moves; `force` overwrites conflicts. |
| `resolveConflict(folder, path, resolution)` | Explicit `keepMirror` or `keepSource`. |
| `rename(folder, from, to, {rollbackOnSourceFailure = false})` | Move mirror file and source, or queue a pending move; strict mode rolls the mirror back on source failure. |
| `mirrorDirectoryFor(folder)` | Directory for a folder's mirror. By default folder names are sanitized; pass `mirrorDirectoryName` to `LocalFolderMirror` to preserve an existing host layout. |
| `pendingEdits(folder)` / `conflicts(folder)` / `pendingCount(folder)` / `allPending()` | Inspect pending state. |
| `manifest(folder)` | Read the mirror manifest. |
| `removeFolder(folder)` | Release grant, delete mirror directory, remove store entry; source untouched. |

Constructor parameters:

```dart
LocalFolderMirror({
  required String mirrorRoot,
  FolderStore? folderStore,   // default: MemoryFolderStore()
  FolderAccess? access,       // default: PlatformFolderAccess()
  MirrorConfig config = const MirrorConfig(),
  String Function(String folderName)? mirrorDirectoryName,
})
```

Mirrors are created at `<mirrorRoot>/<sanitized unique folder name>` by
default. Hosts with an existing flat or custom mirror layout can pass
`mirrorDirectoryName` to preserve single-segment directory names; unsafe or
empty values fall back to sanitization.

### `MirrorEngine` (pure Dart)

Use `MirrorEngine` directly with any `FolderSource` (including fakes) when
you do not need the platform picker/facade:

```dart
final engine = MirrorEngine(
  mirrorDirectory: Directory('/path/to/mirror'),
  config: const MirrorConfig(
    maxFileSizeBytes: 32 * 1024 * 1024,
    includeHidden: false,
    pathFilter: null,
    changeDetection: ChangeDetectionMode.content, // optional, default metadata
  ),
);
final report = await engine.sync(PathFolderSource('/path/to/source'));
```

Methods: `sync`, `saveEdit`, `retryPending`, `resolveConflict`, `rename`,
`pendingEdits`, `conflicts`, `pendingCount`, `readManifest`, `readState`.
All operations on one engine are serialized.

`MirrorConfig`:

- `maxFileSizeBytes` (default 32 MiB): oversized source files are skipped; a
  previously mirrored file that grows past the cap is pruned unless pending.
- `includeHidden` (default `false`): skip files/directories whose segment
  starts with `.`.
- `pathFilter`: optional predicate on normalized relative paths.
- `manifestFileName` / `pendingFileName`: state file names inside the mirror
  root (reserved, can never be used as mirrored paths).
- `changeDetection` (default `ChangeDetectionMode.metadata`): set to
  `ChangeDetectionMode.content` to store and compare SHA-256 fingerprints. In
  content mode, files whose size and mtime match the manifest are read from
  the source and hashed, so edits that preserve both metadata fields are still
  detected. This sacrifices the "unchanged files are not read" optimization;
  files skipped by `maxFileSizeBytes` are never read or fingerprinted.

### `FolderSource`

```dart
abstract class FolderSource {
  Future<List<SourceFile>> list();
  Future<MirrorStamp?> stamp(String relativePath);
  Future<Uint8List> readBytes(String relativePath);
  Future<bool> writeBytes(String relativePath, List<int> bytes, {bool overwrite = true});
  Future<bool> rename(String fromRelativePath, String toRelativePath);
  Future<bool> delete(String relativePath);
}
```

`list()` must throw `SourceUnavailableException` when the whole root is
unreadable so the engine keeps the old mirror instead of pruning it.

### Folder store

`FolderStore` is injectable:

```dart
abstract class FolderStore {
  Future<List<LocalFolderGrant>> load();
  Future<void> save(List<LocalFolderGrant> folders);
}
```

This package ships `MemoryFolderStore` and `JsonFileFolderStore` (atomic JSON
with `.corrupt` quarantine fallback). To use another backend such as
`shared_preferences`, implement `FolderStore` in a few lines and pass it to
`LocalFolderMirror`; no adapter package is needed.

## Data-safety model

### Mirror state

Inside each mirror directory:

- mirrored files at their normalized relative paths;
- `.lfm_manifest.json`: `{version, files: {path: {s: size, m: mtimeMs, h?: sha256}}}`;
- `.lfm_pending.json`: `{version, files: [{p, b?, c?, f?}]}` where `p` is the
  current relative path, `b` the base source snapshot (`{s, m, h?}`), `c` the
  conflict flag and `f` the old path for a pending move.

`h` is an optional lowercase hex SHA-256 of the source bytes, recorded only in
content mode. Manifests and pending queues written by metadata-only versions
(without `h`) load normally; malformed hashes cause that entry to be dropped
safely and recopied on the next sync rather than corrupting state.

Writes to manifests, pending queues, folder lists and mirrored files go
through a sibling temporary file plus atomic rename (`AtomicFile`).

### Incremental sync and pruning

1. Retry pending write-backs first.
2. List source files; skip reserved names, filtered/hidden files and files
   over the size cap.
3. Skip copying a file whose source `(size, mtimeMs)` matches the manifest
   while the mirror file exists. In `ChangeDetectionMode.content`, read and
   hash the source instead: unchanged hashes are skipped, while different
   hashes are recopied and refresh the manifest. On the first content sync
   with a legacy manifest that lacks hashes, the engine compares the existing
   mirror bytes before rewriting, then records the fingerprint.
4. Copy changed/new files atomically and update the manifest (including the
   SHA-256 fingerprint in content mode).
5. Remove mirror files that were in the manifest but are absent from the
   source scan, unless they are pending (or are the old path of a pending
   move).
6. Remove empty mirror directories.

If the source folder itself is unreadable (`SourceUnavailableException` or
`open` returning `null`), the mirror and manifest are left untouched. If an
individual source read or mirror write fails, that file's mirror and manifest
entry are left unchanged, the error is reported in `SyncReport.errors`, and
other files continue syncing.

### Pending edits and conflicts

`saveEdit`:

1. Writes the mirror file atomically.
2. Inserts a pending entry with the source snapshot the edit is based on
   (`base`; `null` for a new file) and persists it.
3. Attempts write-back through the same conflict-checking retry path used by
   `retryPending`.

Conflict rules on retry:

- `base != null` and current source stamp equals `base`: write back. In
  content mode, if `base` carries a fingerprint, the source bytes are also
  hashed; a same-size/same-mtime external edit is then handled like any other
  conflict instead of being overwritten.
- `base != null` and source file was deleted: restore it from the mirror
  (never discard a user's pending edit).
- Source stamp differs from `base` (or `base == null` and a source file now
  exists): if source bytes are already identical to the mirror, treat as
  idempotent success; otherwise mark the entry `conflict` and do not
  overwrite. Pending entries marked `conflict` are skipped until the user
  calls `resolveConflict` or `retryPending(force: true)`.
- During every sync, pending paths are skipped before copying source bytes,
  so stale source content can never overwrite an un-written edit, even while
  a conflict is unresolved.

Resolution:

- `ConflictResolution.keepMirror`: force the pending write/move to the source
  and clear pending on success.
- `ConflictResolution.keepSource`: discard the pending entry and refresh the
  mirror file from the current source (or delete the mirror file if the
  source file is gone).

### Rename / move

- `rename` validates both paths, refuses existing mirror targets, moves the
  mirror file, then tries `source.rename`.
- If the source move succeeds and there was no pending edit, the manifest is
  updated at the new path.
- If the source move fails, the source is offline, or the file already had a
  pending edit, the mirror rename is kept and a pending entry at the new path
  records `moveFrom`.
- Retrying a pending move writes the mirror bytes to the destination first,
  then deletes the old source path (copy-then-delete, matching SAF provider
  compatibility), checking the old path against `base` and the destination
  for collisions first.
- Optional strict mode (`rollbackOnSourceFailure: true`) validates mirror and
  source preconditions before touching the mirror, writes pending edits to
  the destination immediately, and rolls the mirror rename back on any source
  failure without queueing a pending move. This matches in-place rename UI
  where a failed source rename should leave both sides at the old path.

### Sync retry option

`sync(..., retryPending: false)` skips the automatic pending write-back retry
before the source scan. Pending mirror files are still protected from stale
source content, migrated moves and pruning; the queue is simply left for an
explicit `retryPending` call.

### Path and symlink safety

- Relative paths are normalized to `/`; absolute paths, `..`, `.`, empty
  segments, control characters, Windows-invalid characters (`:*?"<>|`),
  trailing dots/spaces and overly long segments are rejected.
- Persisted manifest/pending entries with unsafe paths are dropped on load.
- Source scans skip symlinks (`followLinks: false`) and non-regular files.
- Every read/write/rename checks existing path components with
  `followLinks: false`; any symlink component is refused, and missing parent
  directories are created one level at a time.
- Mirror writes and deletes stay within the mirror root; prune only deletes
  regular files recorded in the manifest.
- `PathFolderSource` never creates a missing source root during write-back;
  it returns `false` instead.

### Corrupt state handling

- Manifest JSON is parsed defensively; malformed JSON triggers a `.corrupt`
  copy for inspection, falls back to an empty manifest and the next sync
  rebuilds it by recopying source files. Existing mirror files not in the
  manifest are not pruned because an empty manifest has no stale entries.
- If the pending queue JSON is corrupt, it is quarantined to `.corrupt` and
  the next sync runs in conservative safe mode: existing mirror files are
  **not** overwritten or pruned during that sync, new files are copied, and
  the pending file is rewritten as a valid empty queue. This protects likely
  pending edits for the immediate recovery pass. Because the corrupt queue
  cannot be reconstructed, audit or restore from the `.corrupt` backup before
  relying on later syncs if you suspect a pending edit existed.
- `JsonFileFolderStore` behaves similarly for the folder list (`.corrupt`
  backup, empty list fallback).

## Example

See [`example/`](example/) for a minimal Flutter app demonstrating pick,
sync, edit, pending retry, conflict resolution and folder removal. Its
`pubspec.yaml` depends only on the published `local_folder_mirror: ^0.3.0`
release (no path/Git overrides), so the example doubles as an external
consumer check. For local development against an unreleased checkout, use a
temporary ignored `example/pubspec_overrides.yaml`.

## Testing

Tests use real temporary directories and fake source/access implementations;
no device is required.

```bash
flutter pub get
flutter analyze
flutter test
(cd example && flutter pub get && flutter test && flutter analyze)
```

The suite covers incremental sync, size cap, hidden/filter rules, path
traversal and symlink refusal, source deletion pruning, source unavailability,
corrupt manifest/pending recovery, pending edits never overwritten by stale
source, conflict detection and both resolution modes, write-back failure and
retry, pending new files, pending moves/renames, session lifecycle, bookmark
renewal persistence, folder removal/release and folder-store corruption. The
iOS method-channel contract is also tested from Dart with a mock channel.

## Known limitations

- **iOS native runtime verification is still pending.** The Dart side, Android
  SAF integration (physical Android 12 arm64 device smoke), example, and iOS
  channel contract are tested, and the Swift plugin compiles in the macOS CI
  release build of the example app; an on-device/simulator smoke test (picker,
  persisted bookmark across launch, write-back, revoke/move behavior) still
  needs Apple hardware.
- **Change detection trade-off.** The default
  `ChangeDetectionMode.metadata` does not read unchanged files, so same-size
  edits within the same millisecond (or timestamp granularity of the source
  provider) can be missed. `ChangeDetectionMode.content` catches these by
  verifying SHA-256 fingerprints, but reads every mirrored source file whose
  metadata matches on each sync, which is slower on SAF or large folders.
  Files skipped by `maxFileSizeBytes` are not fingerprinted. Legacy manifests
  without hashes are migrated safely on the first content sync.
- **Coarse conflict resolution.** Conflicts are whole-file
  `keepMirror`/`keepSource`; there is no three-way merge or diff UI.
- **Corrupt pending recovery is best-effort** as described above; the queue
  contents are not reconstructable.
- **No background sync/watching.** Sync, retry and write-back are explicit
  calls. Pending write-back retry happens at the start of `sync`,
  `saveEdit` (for that file) and `retryPending`.
- **Folder name uniqueness.** Folder grants use a unique display name and the
  iOS native bookmark fallback is keyed by that name. The facade deduplicates
  names on add; do not rename stored grants manually.
- **SAF provider variance.** `lastModified` precision, `overwrite` behavior
  and cross-directory `moveTo` differ across Android providers; the engine
  degrades to pending/conflict on failures, but provider-specific behavior
  needs device verification.
- **Pending move is copy-then-delete**, not a single atomic source operation;
  if destination write succeeds and deleting the old source path keeps
  failing, both files can exist in the source until a later retry succeeds.
- **Desktop and web.** Desktop uses real paths and `file_selector`; web is not
  supported. iOS requires iOS 14+.
- **Hidden files** are skipped by default (`includeHidden: false`); there is
  no default extension allow-list (use `pathFilter`).
- **Folder store adapter.** Only in-memory and JSON file stores are bundled;
  other backends can implement `FolderStore`.

## Versioning

The package follows strict [Semantic Versioning](https://semver.org/):

- Starting with `1.0.0`, the public API contract is stable; breaking changes
  require a major version bump.
- Minor releases add backwards-compatible APIs; patch releases are limited to
  backwards-compatible bug and documentation fixes.
- Earlier `0.x` releases were experimental/API-freeze candidates; no breaking
  changes were introduced when promoting `0.3.0` to `1.0.0`.

## Third-party notices

See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for the runtime
dependency inventory and license texts.

## License

MIT — see [LICENSE](LICENSE).
