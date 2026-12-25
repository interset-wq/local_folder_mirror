import 'dart:io';

import 'atomic_file.dart';
import 'mirror_config.dart';
import 'mirror_state.dart';

/// Snapshot loaded from the mirror state files.
class MirrorStateLoad {
  const MirrorStateLoad({
    required this.manifest,
    required this.pending,
    this.manifestCorrupt = false,
    this.pendingCorrupt = false,
  });

  final MirrorManifest manifest;
  final PendingEdits pending;
  final bool manifestCorrupt;
  final bool pendingCorrupt;
}

/// Loads and atomically persists the manifest and pending queue stored inside
/// a mirror directory.
///
/// Corrupt JSON never throws: the broken file is copied to `<name>.corrupt`
/// for later inspection, the in-memory value falls back to empty, and the
/// corresponding `*Corrupt` flag is reported to the caller. Sync uses those
/// flags to avoid overwriting existing mirror files while the pending queue
/// is unreadable.
class MirrorStateStore {
  MirrorStateStore(this.mirrorRoot,
      {MirrorConfig config = const MirrorConfig()})
      : _config = config;

  final Directory mirrorRoot;
  final MirrorConfig _config;

  File get manifestFile => File(
        '${mirrorRoot.path}${Platform.pathSeparator}${_config.manifestFileName}',
      );

  File get pendingFile => File(
        '${mirrorRoot.path}${Platform.pathSeparator}${_config.pendingFileName}',
      );

  Future<MirrorStateLoad> load() async {
    final manifestResult = await _read(manifestFile, MirrorManifest.tryDecode);
    final pendingResult = await _read(pendingFile, PendingEdits.tryDecode);
    return MirrorStateLoad(
      manifest: manifestResult.value ?? MirrorManifest.empty(),
      pending: pendingResult.value ?? PendingEdits.empty(),
      manifestCorrupt: manifestResult.corrupt,
      pendingCorrupt: pendingResult.corrupt,
    );
  }

  Future<void> save(MirrorManifest manifest, PendingEdits pending) async {
    await savePending(pending);
    await saveManifest(manifest);
  }

  Future<void> saveManifest(MirrorManifest manifest) async {
    await AtomicFile.writeString(manifestFile.path, manifest.encode());
  }

  Future<void> savePending(PendingEdits pending) async {
    await AtomicFile.writeString(pendingFile.path, pending.encode());
  }

  Future<({T? value, bool corrupt})> _read<T>(
    File file,
    T? Function(String?) tryDecode,
  ) async {
    String? text;
    try {
      if (await file.exists()) text = await file.readAsString();
    } on Object {
      text = null;
    }
    if (text == null || text.trim().isEmpty) {
      return (value: tryDecode(text), corrupt: false);
    }
    final decoded = tryDecode(text);
    if (decoded != null) return (value: decoded, corrupt: false);
    await _quarantine(file, text);
    return (value: null, corrupt: true);
  }

  Future<void> _quarantine(File file, String rawText) async {
    try {
      final backup = File('${file.path}.corrupt');
      await backup.writeAsString(rawText, flush: true);
    } on Object {
      // Quarantine is diagnostic only; recovering and moving on matters more.
    }
  }
}
