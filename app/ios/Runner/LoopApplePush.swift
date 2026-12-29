import Flutter
import UIKit
import UserNotifications
#if canImport(FirebaseCore) && canImport(FirebaseMessaging)
import FirebaseCore
import FirebaseMessaging
#endif

/// Optional Apple FCM bridge. Builds without Apple/Firebase credentials still
/// launch normally and explicitly report that closed-app push is unavailable.
final class LoopApplePush: NSObject {
  private var channel: FlutterMethodChannel?
  private var pending: [String: String]?
  private var account = ""
  private var enabled = false
  private var configured = false

  func launch(_ payload: [AnyHashable: Any]?) {
    if let payload = payload { pending = validated(payload) }
    #if canImport(FirebaseCore) && canImport(FirebaseMessaging)
    if FirebaseApp.app() == nil,
      let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
      let options = FirebaseOptions(contentsOfFile: path),
      options.bundleID == Bundle.main.bundleIdentifier {
      FirebaseApp.configure(options: options)
    }
    configured = FirebaseApp.app() != nil
    if configured { Messaging.messaging().delegate = self }
    #endif
  }

  func attach(messenger: FlutterBinaryMessenger) {
    let bridge = FlutterMethodChannel(name: "dev.loopchat/push", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "configure":
        let data = call.arguments as? [String: Any] ?? [:]
        let candidate = data["account"] as? String ?? ""
        self.enabled = data["enabled"] as? Bool == true && self.isIdentity(candidate)
        self.account = self.enabled ? candidate : ""
        #if canImport(FirebaseCore) && canImport(FirebaseMessaging)
        if self.configured { Messaging.messaging().isAutoInitEnabled = self.enabled }
        #endif
        if self.enabled && self.configured {
          UIApplication.shared.registerForRemoteNotifications()
        } else {
          UIApplication.shared.unregisterForRemoteNotifications()
        }
        result(nil)
      case "launch":
        let payload = self.pending
        self.pending = nil
        result(payload)
      case "status":
        result(["configured": self.configured])
      case "token":
        guard self.configured && self.enabled else {
          result(FlutterError(code: "apple_push_unconfigured",
            message: "Apple push requires the matching Firebase app, APNs key and signed entitlement.", details: nil))
          return
        }
        #if canImport(FirebaseCore) && canImport(FirebaseMessaging)
        guard Messaging.messaging().apnsToken != nil else {
          result(FlutterError(code: "apns_not_ready", message: "Waiting for Apple push registration.", details: nil))
          return
        }
        Messaging.messaging().token { token, _ in
          if let token = token { result(token) }
          else { result(FlutterError(code: "push_unavailable", message: "Push registration is unavailable. Try again when connected.", details: nil)) }
        }
        #else
        result(nil)
        #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func registered(_ token: Data) {
    #if canImport(FirebaseCore) && canImport(FirebaseMessaging)
    if configured {
      Messaging.messaging().apnsToken = token
      channel?.invokeMethod("pushTokenChanged", arguments: nil)
    }
    #endif
  }

  func receive(_ payload: [AnyHashable: Any], open: Bool) {
    guard let data = validated(payload) else { return }
    if channel == nil { if open { pending = data }; return }
    guard enabled, data["account"] == account else { return }
    if open {
      channel?.invokeMethod("open", arguments: data)
    } else {
      channel?.invokeMethod(data["kind"] == "call" ? "callWaiting" : "mailWaiting", arguments: nil)
    }
  }

  private func isIdentity(_ value: String) -> Bool {
    value.count == 64 && value.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
  }

  private func validated(_ payload: [AnyHashable: Any]) -> [String: String]? {
    guard let owner = payload["account"] as? String, isIdentity(owner),
      let chat = payload["chat"] as? String, !chat.isEmpty, chat.count <= 128,
      chat.range(of: "^[A-Za-z0-9:_-]+$", options: .regularExpression) != nil else { return nil }
    var data = ["account": owner, "chat": chat]
    if let kind = payload["kind"] as? String, ["call", "event"].contains(kind) { data["kind"] = kind }
    return data
  }
}

#if canImport(FirebaseCore) && canImport(FirebaseMessaging)
extension LoopApplePush: MessagingDelegate {
  func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
    if enabled { channel?.invokeMethod("pushTokenChanged", arguments: nil) }
  }
}
#endif
