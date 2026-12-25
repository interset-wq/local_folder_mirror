import 'folder_grant.dart';
import 'folder_source.dart';

/// An open authorization scope for one folder.
///
/// On iOS, [close] stops security-scoped access and must always be called.
/// On Android and desktop it is a no-op. The [grant] may carry a renewed
/// bookmark or a moved path after opening.
class FolderSession {
  FolderSession(
      {required this.grant,
      required this.source,
      Future<void> Function()? onClose})
      : _onClose = onClose;

  final LocalFolderGrant grant;
  final FolderSource source;
  final Future<void> Function()? _onClose;

  Future<void> close() async {
    final callback = _onClose;
    if (callback != null) await callback();
  }
}

/// Platform folder picker and persisted authorization API.
abstract class FolderAccess {
  /// Shows the platform folder picker and returns a grant (not yet persisted
  /// in any folder store). Returns `null` when the user cancels.
  Future<LocalFolderGrant?> pickFolder();

  /// Starts access using a previously persisted grant and returns a session
  /// whose source is ready for reads/writes. Returns `null` if the grant is
  /// no longer valid (revoked permission, deleted folder, stale bookmark).
  Future<FolderSession?> open(LocalFolderGrant folder);

  /// Releases the platform authorization for [folder]. Must not throw when
  /// the grant is already gone.
  Future<void> release(LocalFolderGrant folder);
}
