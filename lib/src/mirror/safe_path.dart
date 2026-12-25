import 'dart:io';

/// Thrown when a relative path is syntactically invalid or attempts to
/// escape the folder root (for example via `..` or an absolute path).
class InvalidPathException implements Exception {
  const InvalidPathException(this.message);

  final String message;

  @override
  String toString() => 'InvalidPathException: $message';
}

/// Thrown when a path looks valid but traverses a symbolic link.
class UnsafePathException implements Exception {
  const UnsafePathException(this.message);

  final String message;

  @override
  String toString() => 'UnsafePathException: $message';
}

/// Normalization and containment helpers for mirror-relative paths.
///
/// All paths stored in the manifest, pending queue and public API use
/// forward-slash separated relative paths. The helpers in this class never
/// touch the network and are pure Dart so they can be reused and tested
/// without a device.
class SafePath {
  SafePath._();

  static final RegExp _invalidSegment = RegExp(r'[\x00-\x1F:*?"<>|]');

  /// Returns the normalized `/`-separated relative path, or `null` if the
  /// input is unsafe or unsupported.
  ///
  /// Rejected inputs:
  /// - empty strings or leading/trailing separators;
  /// - absolute paths (POSIX or Windows drive/UNC);
  /// - `.` and `..` segments, and therefore any traversal outside the root;
  /// - empty segments (`a//b`);
  /// - control characters and characters forbidden on Windows
  ///   (`: * ? " < > |`), keeping mirrors portable across platforms;
  /// - segments ending in a dot or space (also problematic on Windows);
  /// - segments longer than 255 characters.
  ///
  /// Backslashes are accepted as separators and normalized to `/`.
  static String? tryNormalizeRelative(String input) {
    if (input.isEmpty) return null;
    final raw = input.replaceAll('\\', '/');
    if (raw.startsWith('/')) return null;
    final parts = raw.split('/');
    final out = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.' || part == '..') return null;
      if (_invalidSegment.hasMatch(part)) return null;
      if (part.endsWith('.') || part.endsWith(' ')) return null;
      if (part.length > 255) return null;
      out.add(part);
    }
    if (out.isEmpty) return null;
    return out.join('/');
  }

  /// Like [tryNormalizeRelative], but throws [InvalidPathException].
  static String normalizeRelative(String input) {
    final normalized = tryNormalizeRelative(input);
    if (normalized == null) {
      throw InvalidPathException('Invalid relative path: "$input"');
    }
    return normalized;
  }

  /// Whether any segment starts with a dot.
  static bool isHidden(String normalizedRelativePath) => normalizedRelativePath
      .split('/')
      .any((segment) => segment.startsWith('.'));

  /// Joins [root] and a normalized relative path using the platform separator.
  static String join(String root, String normalizedRelativePath) {
    final sep = Platform.pathSeparator;
    final base = root.endsWith(sep) ? root.substring(0, root.length - 1) : root;
    final relative = normalizedRelativePath.replaceAll('/', sep);
    return base.isEmpty ? '$root$relative' : '$base$sep$relative';
  }

  /// Resolves [relativePath] under [root] and verifies that no existing
  /// component is a symbolic link and that no intermediate component is a
  /// non-directory.
  ///
  /// The check walks each component with `followLinks: false`, so a symlink
  /// that points outside [root] can never be dereferenced.
  static String resolveWithin(String root, String relativePath) {
    final normalized = normalizeRelative(relativePath);
    final parts = normalized.split('/');
    var current = root;
    for (var i = 0; i < parts.length; i++) {
      current = join(current, parts[i]);
      final type = FileSystemEntity.typeSync(current, followLinks: false);
      if (type == FileSystemEntityType.notFound) break;
      if (type == FileSystemEntityType.link) {
        throw UnsafePathException(
          'Path traverses a symbolic link: "$relativePath"',
        );
      }
      if (i < parts.length - 1 && type != FileSystemEntityType.directory) {
        throw InvalidPathException(
          'Intermediate component is not a directory: "$relativePath"',
        );
      }
    }
    return join(root, normalized);
  }

  /// Ensures all parent directories of [normalizedRelativePath] exist below
  /// [root], creating missing directories one level at a time and refusing
  /// to traverse or create through symbolic links.
  static void ensureParentWithin(String root, String normalizedRelativePath) {
    final parts = normalizedRelativePath.split('/');
    final parent =
        parts.length == 1 ? '' : parts.sublist(0, parts.length - 1).join('/');
    ensureDirectoryWithin(root, parent);
  }

  /// Ensures [normalizedRelativeDir] (may be empty for the root itself)
  /// exists as a real directory below [root].
  static void ensureDirectoryWithin(String root, String normalizedRelativeDir) {
    final rootType = FileSystemEntity.typeSync(root, followLinks: false);
    if (rootType == FileSystemEntityType.link) {
      // The root itself is caller-provided (for example a user-selected
      // folder reached through a symlink). Only components below it are
      // untrusted, so allow it when it resolves to a directory.
      if (!FileSystemEntity.isDirectorySync(root)) {
        throw UnsafePathException('Root is not a directory: "$root"');
      }
    } else if (rootType != FileSystemEntityType.directory) {
      throw InvalidPathException('Root is not a directory: "$root"');
    }
    if (normalizedRelativeDir.isEmpty) return;
    final parts = normalizedRelativeDir.split('/');
    var current = root;
    for (final part in parts) {
      current = join(current, part);
      final type = FileSystemEntity.typeSync(current, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        Directory(current).createSync();
        continue;
      }
      if (type == FileSystemEntityType.link) {
        throw UnsafePathException(
          'Directory traversal through symbolic link: "$normalizedRelativeDir"',
        );
      }
      if (type != FileSystemEntityType.directory) {
        throw InvalidPathException(
          'Component is not a directory: "$normalizedRelativeDir"',
        );
      }
    }
  }
}
