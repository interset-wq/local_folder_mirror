import 'dart:convert';

import 'safe_path.dart';

/// Source-side snapshot of a file: byte size and modification time in
/// milliseconds since epoch.
///
/// Comparison is intentionally metadata-only. Reading source bytes just to
/// detect changes would turn an incremental sync into a full read on SAF and
/// slow storage. A change within the same millisecond that keeps the exact
/// same size can be missed; callers can force a full refresh by clearing the
/// manifest if they need stronger guarantees.
class MirrorStamp {
  const MirrorStamp(this.size, this.mtimeMs);

  final int size;
  final int mtimeMs;

  bool matches(int size, int mtimeMs) =>
      this.size == size && this.mtimeMs == mtimeMs;

  Map<String, Object> toJson() => <String, Object>{'s': size, 'm': mtimeMs};

  static MirrorStamp? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final size = raw['s'];
    final mtime = raw['m'];
    if (size is! num || mtime is! num) return null;
    final sizeInt = size.toInt();
    if (sizeInt < 0) return null;
    return MirrorStamp(sizeInt, mtime.toInt());
  }

  @override
  bool operator ==(Object other) =>
      other is MirrorStamp && other.size == size && other.mtimeMs == mtimeMs;

  @override
  int get hashCode => Object.hash(size, mtimeMs);

  @override
  String toString() => 'MirrorStamp($size, $mtimeMs)';
}

/// Manifest mapping normalized relative paths to their source snapshots.
class MirrorManifest {
  MirrorManifest._(this._files);

  factory MirrorManifest.empty() => MirrorManifest._(<String, MirrorStamp>{});

  /// Parses [text], returning an empty manifest when the data is corrupt.
  static MirrorManifest decode(String? text) =>
      tryDecode(text) ?? MirrorManifest.empty();

  /// Parses [text] and returns `null` when it is malformed.
  ///
  /// Empty or missing text is treated as an empty manifest. Individual
  /// entries with unsafe paths or invalid snapshots are dropped so a
  /// tampered manifest can never make pruning escape the mirror root.
  static MirrorManifest? tryDecode(String? text) {
    if (text == null || text.trim().isEmpty) return MirrorManifest.empty();
    try {
      final raw = jsonDecode(text);
      if (raw is! Map) return null;
      final files = raw['files'];
      if (files is! Map) return null;
      final out = <String, MirrorStamp>{};
      files.forEach((key, value) {
        if (key is! String) return;
        final normalized = SafePath.tryNormalizeRelative(key);
        if (normalized == null || normalized != key) return;
        final stamp = MirrorStamp.fromJson(value);
        if (stamp != null) out[key] = stamp;
      });
      return MirrorManifest._(out);
    } on Object {
      return null;
    }
  }

  final Map<String, MirrorStamp> _files;

  Map<String, MirrorStamp> get files => Map.unmodifiable(_files);

  bool get isEmpty => _files.isEmpty;

  int get length => _files.length;

  bool contains(String relativePath) => _files.containsKey(relativePath);

  MirrorStamp? stampOf(String relativePath) => _files[relativePath];

  /// Whether the source file must be (re)copied into the mirror.
  bool needsCopy(String relativePath, int size, int mtimeMs) {
    final stamp = _files[relativePath];
    return stamp == null || !stamp.matches(size, mtimeMs);
  }

  void record(String relativePath, int size, int mtimeMs) {
    _files[relativePath] = MirrorStamp(size, mtimeMs);
  }

  void recordStamp(String relativePath, MirrorStamp stamp) {
    _files[relativePath] = stamp;
  }

  void remove(String relativePath) => _files.remove(relativePath);

  /// Paths present in the manifest but not in [present]; their source files
  /// disappeared and the mirror copies should be removed unless pending.
  List<String> stalePaths(Set<String> present) =>
      _files.keys.where((key) => !present.contains(key)).toList();

  String encode() => jsonEncode(<String, Object>{
        'version': 1,
        'files': <String, Object>{
          for (final entry in _files.entries) entry.key: entry.value.toJson(),
        },
      });
}

/// One file waiting to be written back to the source folder.
class PendingEdit {
  const PendingEdit({
    required this.relativePath,
    this.base,
    this.conflict = false,
    this.moveFrom,
  });

  /// Current normalized path inside the mirror.
  final String relativePath;

  /// Source snapshot that the mirrored content is based on. `null` means the
  /// file did not exist in the source when the edit was first recorded.
  final MirrorStamp? base;

  /// True when the source changed (or collided on a move) since [base].
  final bool conflict;

  /// When non-null this pending entry is a move: the source still has (or had)
  /// content at this old path that should end up at [relativePath].
  final String? moveFrom;

  bool get isMove => moveFrom != null;

  PendingEdit copyWith({
    MirrorStamp? base,
    bool? conflict,
    String? moveFrom,
    bool clearMoveFrom = false,
  }) {
    return PendingEdit(
      relativePath: relativePath,
      base: base ?? this.base,
      conflict: conflict ?? this.conflict,
      moveFrom: clearMoveFrom ? null : (moveFrom ?? this.moveFrom),
    );
  }

  Map<String, Object> toJson() => <String, Object>{
        'p': relativePath,
        if (base != null) 'b': base!.toJson(),
        if (conflict) 'c': true,
        if (moveFrom != null) 'f': moveFrom!,
      };

  static PendingEdit? fromJson(Object? raw, {String? overridePath}) {
    if (raw is! Map) return null;
    final rawPath = overridePath ?? raw['p'];
    if (rawPath is! String) return null;
    final path = SafePath.tryNormalizeRelative(rawPath);
    if (path == null || path != rawPath) return null;
    String? moveFrom;
    final rawMoveFrom = raw['f'];
    if (rawMoveFrom is String) {
      final normalized = SafePath.tryNormalizeRelative(rawMoveFrom);
      if (normalized != null &&
          normalized == rawMoveFrom &&
          normalized != path) {
        moveFrom = normalized;
      }
    }
    return PendingEdit(
      relativePath: path,
      base: MirrorStamp.fromJson(raw['b']),
      conflict: raw['c'] == true,
      moveFrom: moveFrom,
    );
  }

  @override
  String toString() =>
      'PendingEdit($relativePath, base: $base, conflict: $conflict, '
      'moveFrom: $moveFrom)';
}

/// Pending write-back queue keyed by normalized relative path.
class PendingEdits {
  PendingEdits._(this._items);

  factory PendingEdits.empty() => PendingEdits._(<String, PendingEdit>{});

  /// Parses [text], returning an empty queue when the data is corrupt.
  static PendingEdits decode(String? text) =>
      tryDecode(text) ?? PendingEdits.empty();

  /// Parses [text] and returns `null` when the JSON is malformed.
  static PendingEdits? tryDecode(String? text) {
    if (text == null || text.trim().isEmpty) return PendingEdits.empty();
    try {
      final raw = jsonDecode(text);
      final list = raw is Map ? raw['files'] : raw;
      if (list is! List) return null;
      final out = <String, PendingEdit>{};
      for (final item in list) {
        final edit = PendingEdit.fromJson(item);
        if (edit != null) out[edit.relativePath] = edit;
      }
      return PendingEdits._(out);
    } on Object {
      return null;
    }
  }

  final Map<String, PendingEdit> _items;

  List<PendingEdit> get items => List.unmodifiable(_items.values);

  int get length => _items.length;

  bool get isEmpty => _items.isEmpty;

  bool contains(String relativePath) => _items.containsKey(relativePath);

  PendingEdit? operator [](String relativePath) => _items[relativePath];

  void put(PendingEdit edit) => _items[edit.relativePath] = edit;

  void remove(String relativePath) => _items.remove(relativePath);

  void markConflict(String relativePath) {
    final edit = _items[relativePath];
    if (edit != null) {
      _items[relativePath] = edit.copyWith(conflict: true);
    }
  }

  /// Whether some pending move still references [relativePath] as its source.
  bool hasMoveFrom(String relativePath) =>
      _items.values.any((edit) => edit.moveFrom == relativePath);

  int get conflictCount => _items.values.where((edit) => edit.conflict).length;

  String encode() => jsonEncode(<String, Object>{
        'version': 1,
        'files': <Object>[for (final edit in _items.values) edit.toJson()],
      });
}
