/// Platform-authorized local folder mirroring for Flutter.
///
/// Pick a folder with persistent authorization on Android (SAF) and iOS
/// (security-scoped bookmarks) or a real path on desktop, then keep an
/// incremental private mirror with a crash-safe pending write-back queue.
library;

export 'src/access/folder_access.dart';
export 'src/access/folder_grant.dart';
export 'src/access/folder_source.dart';
export 'src/access/path_folder_source.dart';
export 'src/access/platform_folder_access.dart';
export 'src/access/saf_folder_source.dart';
export 'src/local_folder_mirror.dart';
export 'src/mirror/async_lock.dart';
export 'src/mirror/mirror_config.dart';
export 'src/mirror/mirror_engine.dart';
export 'src/mirror/mirror_reports.dart';
export 'src/mirror/mirror_state.dart';
export 'src/mirror/mirror_state_store.dart';
export 'src/mirror/safe_path.dart';
export 'src/store/folder_store.dart';
