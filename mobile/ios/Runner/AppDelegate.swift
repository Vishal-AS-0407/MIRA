import AVFAudio
import CallKit
import Flutter
import PushKit
import UIKit
import flutter_callkit_incoming

// Incoming calls while the app is closed: the server sends a VoIP push (server/src/push/senders.ts ApnsSender),
// iOS wakes the app here, and the call must be reported to CallKit right away (iOS stops delivering VoIP pushes to
// apps that don't). On Accept, Flutter's CallPushes (lib/call/call_push.dart) answers the waiting call in
// the web call layer. Needs the Push Notifications capability and a VoIP-enabled APNs key (see mobile/README.md).
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, PKPushRegistryDelegate, CallkitIncomingAppDelegate {
  private var voipRegistry: PKPushRegistry?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    // After super: the Flutter engine and its plugins (CallKit included) are registered by now.
    let registry = PKPushRegistry(queue: DispatchQueue.main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    voipRegistry = registry
    return launched
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }

  // MARK: PushKit

  func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
    let token = credentials.token.map { String(format: "%02x", $0) }.joined()
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(token)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP("")
  }

  /// The push body is the server's CallPush: type, callId, uuid, conversationId, media, fromName, fromUserId.
  func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
    guard type == .voIP else { return completion() }
    let p = payload.dictionaryPayload
    let uuid = (p["uuid"] as? String).flatMap { UUID(uuidString: $0)?.uuidString } ?? UUID().uuidString
    let media = p["media"] as? String ?? "audio"
    let data = flutter_callkit_incoming.Data(id: uuid, nameCaller: p["fromName"] as? String ?? "MIRA", handle: "", type: media == "video" ? 1 : 0)
    data.appName = "MIRA"
    data.duration = 45000
    data.supportsVideo = true
    data.supportsHolding = false
    data.supportsDTMF = false
    data.maximumCallGroups = 1
    data.maximumCallsPerCallGroup = 1
    // The call's audio runs in the web call layer (WebKit WebRTC), which sets up its own audio session.
    data.configureAudioSession = false
    data.extra = [
      "conversationId": p["conversationId"] as? String ?? "",
      "callId": p["callId"] as? String ?? "",
      "fromUserId": p["fromUserId"] as? String ?? "",
      "media": media,
    ]
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.showCallkitIncoming(data, fromPushKit: true) { completion() }
  }

  // MARK: CallKit actions (the Flutter side reacts to the same events; CallKit only needs them fulfilled)

  func onAccept(_ call: Call, _ action: CXAnswerCallAction) { action.fulfill() }
  func onDecline(_ call: Call, _ action: CXEndCallAction) { action.fulfill() }
  func onEnd(_ call: Call, _ action: CXEndCallAction) { action.fulfill() }
  func onTimeOut(_ call: Call) {}
  func didActivateAudioSession(_ audioSession: AVAudioSession) {}
  func didDeactivateAudioSession(_ audioSession: AVAudioSession) {}
  func providerDidReset() {}
}
