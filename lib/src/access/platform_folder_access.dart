import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:saf/saf.dart';

import 'folder_access.dart';
import 'folder_grant.dart';
import 'path_folder_source.dart';
import 'saf_folder_source.dart';

/// Android SAF implementation backed by the maintained `saf` plugin.
///
/// Requests read+write access with a persistable URI permission so the grant
/// survives app restarts. No broad storage permission is needed.
class AndroidSafFolderAccess implements FolderAccess {
  AndroidSafFolderAccess({Saf? saf}) : _saf = saf ?? Saf();

  final Saf _saf;

  @override
  Future<LocalFolderGrant?> pickFolder() async {
    final picked = await _saf.pickDirectory(
      writePermission: true,
      persistablePermission: true,
    );
    if (picked == null) return null;
    final name = picked.name.trim().isEmpty ? 'folder' : picked.name;
    return LocalFolderGrant(uri: picked.uri, name: name);
  }

  @override
  Future<FolderSession?> open(LocalFolderGrant folder) async {
    try {
      final exists = await _saf.exists(folder.uri);
      if (!exists) return null;
    } on Object {
      return null;
    }
    return FolderSession(
      grant: folder,
      source: SafFolderSource(folder.uri, saf: _saf),
    );
  }

  @override
  Future<void> release(LocalFolderGrant folder) async {
    try {
      await _saf.releasePersistedPermission(folder.uri);
    } on Object {
      // Already released or provider gone.
    }
  }
}

/// Desktop implementation using real filesystem paths and `file_selector`.
class DesktopFolderAccess implements FolderAccess {
  const DesktopFolderAccess();

  @override
  Future<LocalFolderGrant?> pickFolder() async {
    final path = await getDirectoryPath();
    if (path == null || path.isEmpty) return null;
    var normalized = path;
    final sep = Platform.pathSeparator;
    if (normalized.length > 1 && normalized.endsWith(sep)) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    final parts =
        normalized.split(sep).where((part) => part.isNotEmpty).toList();
    final name = parts.isEmpty ? 'folder' : parts.last;
    return LocalFolderGrant(uri: normalized, name: name);
  }

  @override
  Future<FolderSession?> open(LocalFolderGrant folder) async {
    if (!Directory(folder.uri).existsSync()) return null;
    return FolderSession(grant: folder, source: PathFolderSource(folder.uri));
  }

  @override
  Future<void> release(LocalFolderGrant folder) async {
    // Real paths need no platform release.
  }
}

/// iOS implementation using the plugin's Swift method channel.
///
/// iOS folders require a security-scoped bookmark created inside
/// `UIDocumentPickerViewController`; see
/// `ios/local_folder_mirror/Sources/local_folder_mirror/LocalFolderMirrorPlugin.swift`.
class IosFolderAccess implements FolderAccess {
  const IosFolderAccess({MethodChannel channel = channelDefault})
      : _channel = channel;

  static const String channelName = 'local_folder_mirror/folder';
  static const MethodChannel channelDefault = MethodChannel(channelName);

  final MethodChannel _channel;

  @override
  Future<LocalFolderGrant?> pickFolder() async {
    final raw = await _channel.invokeMapMethod<String, Object?>('pickFolder');
    if (raw == null) return null;
    final path = raw['path'] as String?;
    if (path == null || path.isEmpty) return null;
    final rawName = raw['name'] as String?;
    final fallback = path.split('/').last;
    final name = (rawName == null || rawName.isEmpty)
        ? (fallback.isEmpty ? 'folder' : fallback)
        : rawName;
    final bookmark = raw['bookmark'] as String?;
    return LocalFolderGrant(
      uri: path,
      name: name,
      bookmark: (bookmark == null || bookmark.isEmpty) ? null : bookmark,
    );
  }

  @override
  Future<FolderSession?> open(LocalFolderGrant folder) async {
    Map<String, Object?>? raw;
    try {
      raw = await _channel
          .invokeMapMethod<String, Object?>('startAccess', <String, Object?>{
        'name': folder.name,
        'bookmark': folder.bookmark,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
    final path = raw?['path'] as String?;
    if (path == null || path.isEmpty) return null;
    final renewed = raw?['bookmark'] as String?;
    final updated = folder.copyWith(
      uri: path,
      bookmark:
          (renewed != null && renewed.isNotEmpty) ? renewed : folder.bookmark,
    );
    return FolderSession(
      grant: updated,
      source: PathFolderSource(path),
      onClose: () async {
        try {
          await _channel.invokeMethod<void>(
              'stopAccess', <String, Object?>{'path': path});
        } on Object {
          // Stopping access is best-effort and must not mask caller errors.
        }
      },
    );
  }

  @override
  Future<void> release(LocalFolderGrant folder) async {
    try {
      await _channel.invokeMethod<void>(
          'release', <String, Object?>{'name': folder.name});
    } on Object {
      // Grant may already be gone; deleting the mirror still proceeds.
    }
  }
}

/// Selects the platform-specific [FolderAccess] implementation.
class PlatformFolderAccess implements FolderAccess {
  PlatformFolderAccess(
      {FolderAccess? android, FolderAccess? ios, FolderAccess? desktop})
      : _android = android ?? AndroidSafFolderAccess(),
        _ios = ios ?? const IosFolderAccess(),
        _desktop = desktop ?? const DesktopFolderAccess();

  final FolderAccess _android;
  final FolderAccess _ios;
  final FolderAccess _desktop;

  FolderAccess get _delegate {
    if (Platform.isAndroid) return _android;
    if (Platform.isIOS) return _ios;
    if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
      return _desktop;
    }
    throw UnsupportedError(
        'local_folder_mirror does not support this platform.');
  }

  @override
  Future<LocalFolderGrant?> pickFolder() => _delegate.pickFolder();

  @override
  Future<FolderSession?> open(LocalFolderGrant folder) =>
      _delegate.open(folder);

  @override
  Future<void> release(LocalFolderGrant folder) => _delegate.release(folder);
}

/// Convenience alias used by callers that only need the default implementation.
FolderAccess createPlatformFolderAccess() => PlatformFolderAccess();
