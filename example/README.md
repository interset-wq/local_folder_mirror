# local_folder_mirror example

Minimal Flutter app showing the full flow:

1. **Pick folder** — platform folder picker with persistent authorization
   (SAF on Android, security-scoped bookmark on iOS, real path on desktop).
2. **Sync** — incremental mirror into app documents storage.
3. Tap a mirrored file, edit the text and **Save** — writes to the mirror and
   attempts write-back to the source folder.
4. If write-back fails, the file stays in **Pending write-back**; use
   **Retry pending** after the source becomes available again.
5. When the source changed since the base snapshot, the pending entry is
   flagged as a conflict and can be resolved explicitly with **Keep mirror**
   (overwrite source from mirror) or **Keep source** (discard mirror edit).

## Run

The example depends on the published package (`local_folder_mirror: ^0.3.0`)
with no path or Git overrides, and uses the standalone `material_ui` package,
so it needs Flutter 3.47+. The library itself supports Flutter 3.22+.

This repository keeps the example source minimal and does not commit
generated platform runner folders. Generate them once, then run on a device
or desktop:

```bash
cd example
flutter pub get
flutter test
flutter create --platforms=android,ios,linux,macos,windows .
flutter run
```

For local development against an unreleased checkout, create a temporary
`example/pubspec_overrides.yaml` with a `dependency_overrides` path entry
(already ignored by git) and remove it before validating the published
package.

For iOS, `ios/Runner/Info.plist` needs no extra document-picker permission for
the system folder picker. For Android, the SAF picker requires no storage
permission. The plugin's own iOS implementation is under `../ios/`.
