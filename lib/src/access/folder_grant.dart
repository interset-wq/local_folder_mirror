/// A user-authorized source folder.
///
/// - Android: [uri] is a persisted SAF tree URI (`content://...`).
/// - iOS: [uri] is the resolved filesystem path and [bookmark] is the
///   base64-encoded security-scoped bookmark that actually carries the grant.
/// - Desktop: [uri] is a real absolute directory path.
class LocalFolderGrant {
  const LocalFolderGrant(
      {required this.uri, required this.name, this.bookmark});

  final String uri;

  /// Unique display name; also used as the mirror directory name after
  /// sanitization.
  final String name;

  final String? bookmark;

  LocalFolderGrant copyWith({
    String? uri,
    String? name,
    String? bookmark,
    bool clearBookmark = false,
  }) {
    return LocalFolderGrant(
      uri: uri ?? this.uri,
      name: name ?? this.name,
      bookmark: clearBookmark ? null : (bookmark ?? this.bookmark),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'uri': uri,
        'name': name,
        if (bookmark != null && bookmark!.isNotEmpty) 'bookmark': bookmark,
      };

  static LocalFolderGrant? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final uri = raw['uri'];
    final name = raw['name'];
    if (uri is! String || uri.isEmpty) return null;
    if (name is! String || name.isEmpty) return null;
    final bookmark = raw['bookmark'];
    return LocalFolderGrant(
      uri: uri,
      name: name,
      bookmark: bookmark is String && bookmark.isNotEmpty ? bookmark : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is LocalFolderGrant &&
      other.uri == uri &&
      other.name == name &&
      other.bookmark == bookmark;

  @override
  int get hashCode => Object.hash(uri, name, bookmark);

  @override
  String toString() => 'LocalFolderGrant($name, $uri)';
}
