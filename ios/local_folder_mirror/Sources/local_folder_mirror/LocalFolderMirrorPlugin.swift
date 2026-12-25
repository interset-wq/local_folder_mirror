import Flutter
import UIKit
import UniformTypeIdentifiers

/// iOS folder authorization plugin for `local_folder_mirror`.
///
/// iOS sandboxes do not allow long-lived access to user-picked folders by
/// path alone. The folder must be chosen through `UIDocumentPickerViewController`
/// and a security-scoped bookmark must be created; every read/write then runs
/// between `startAccessingSecurityScopedResource()` and
/// `stopAccessingSecurityScopedResource()`.
///
/// Channel: `local_folder_mirror/folder`
/// Methods:
/// - `pickFolder` -> `{path, name, bookmark}` or `nil`
/// - `startAccess {name, bookmark?}` -> `{path, bookmark?}` or `nil`
/// - `stopAccess {path}` -> `nil`
/// - `release {name}` -> `nil`
public final class LocalFolderMirrorPlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private static let channelName = "local_folder_mirror/folder"
  private static let bookmarkKeyPrefix = "local_folder_mirror.folder.bookmark."

  /// Paths with an active security scope, so start/stop are paired and
  /// duplicate starts for the same path are not counted twice.
  private var activeScopes = Set<String>()

  /// The picker allows only one pending request; its result must fire once.
  private var pendingResult: FlutterResult?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = LocalFolderMirrorPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pickFolder":
      pickFolder(result: result)
    case "startAccess":
      startAccess(call, result: result)
    case "stopAccess":
      stopAccess(call, result: result)
    case "release":
      release(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Folder picker

  private func pickFolder(result: @escaping FlutterResult) {
    guard pendingResult == nil else {
      result(
        FlutterError(
          code: "busy",
          message: "A folder picker is already open.",
          details: nil
        )
      )
      return
    }
    guard let presenter = topViewController() else {
      result(
        FlutterError(
          code: "no_presenter",
          message: "No active view controller to present the picker.",
          details: nil
        )
      )
      return
    }
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: [UTType.folder],
      asCopy: false
    )
    picker.delegate = self
    picker.allowsMultipleSelection = false
    pendingResult = result
    presenter.present(picker, animated: true)
  }

  public func documentPicker(
    _ controller: UIDocumentPickerViewController,
    didPickDocumentsAt urls: [URL]
  ) {
    guard let result = pendingResult else { return }
    pendingResult = nil
    guard let url = urls.first else {
      result(nil)
      return
    }

    // Creating the bookmark needs temporary scoped access; the bookmark
    // itself carries the durable authorization for later launches.
    let started = url.startAccessingSecurityScopedResource()
    defer {
      if started { url.stopAccessingSecurityScopedResource() }
    }

    do {
      // iOS does not support macOS-only `.withSecurityScope`; bookmark data
      // created from a document picker URL is itself security-scoped.
      let bookmark = try url.bookmarkData(
        options: [],
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
      let name = url.lastPathComponent
      let key = Self.bookmarkKeyPrefix + name
      UserDefaults.standard.set(bookmark, forKey: key)
      result([
        "path": url.path,
        "name": name,
        "bookmark": bookmark.base64EncodedString(),
      ])
    } catch {
      result(
        FlutterError(
          code: "bookmark_failed",
          message: "Could not create a security-scoped bookmark: "
            + error.localizedDescription,
          details: nil
        )
      )
    }
  }

  public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let result = pendingResult
    pendingResult = nil
    result?(nil)
  }

  // MARK: - Security-scoped access

  private func startAccess(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let name = args["name"] as? String
    else {
      result(
        FlutterError(code: "bad_args", message: "Missing folder name.", details: nil)
      )
      return
    }

    let key = Self.bookmarkKeyPrefix + name
    var data: Data?
    if let raw = args["bookmark"] as? String, !raw.isEmpty {
      data = Data(base64Encoded: raw)
    }
    if data == nil {
      data = UserDefaults.standard.data(forKey: key)
    }
    guard let bookmark = data else {
      // No bookmark: treat as an invalid grant; Dart keeps the old mirror.
      result(nil)
      return
    }

    var stale = false
    do {
      let url = try URL(
        resolvingBookmarkData: bookmark,
        options: [],
        relativeTo: nil,
        bookmarkDataIsStale: &stale
      )

      if !activeScopes.contains(url.path) {
        // A `false` result means the URL is not security-scoped or no extra
        // scope was needed. Some providers/folders are still readable in that
        // case, so record the scope only when it starts and keep going.
        if url.startAccessingSecurityScopedResource() {
          activeScopes.insert(url.path)
        }
      }

      var payload: [String: Any] = ["path": url.path]
      if stale,
        let renewed = try? url.bookmarkData(
          options: [],
          includingResourceValuesForKeys: nil,
          relativeTo: nil
        )
      {
        UserDefaults.standard.set(renewed, forKey: key)
        payload["bookmark"] = renewed.base64EncodedString()
      }
      result(payload)
    } catch {
      // Corrupt bookmark or missing folder: treat as revoked grant.
      result(nil)
    }
  }

  private func stopAccess(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let path = args["path"] as? String
    else {
      result(nil)
      return
    }
    if activeScopes.remove(path) != nil {
      URL(fileURLWithPath: path).stopAccessingSecurityScopedResource()
    }
    result(nil)
  }

  private func release(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let args = call.arguments as? [String: Any],
      let name = args["name"] as? String
    else {
      result(nil)
      return
    }
    UserDefaults.standard.removeObject(forKey: Self.bookmarkKeyPrefix + name)
    result(nil)
  }

  // MARK: - Presenter lookup

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap {
      $0 as? UIWindowScene
    }
    let scene =
      scenes.first { $0.activationState == .foregroundActive }
      ?? scenes.first
    guard
      let window =
        scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
    else {
      return nil
    }
    var controller = window.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }
}
