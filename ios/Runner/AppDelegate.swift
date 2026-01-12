import Flutter
import UIKit
import GoogleMaps
import MessageUI

@UIApplicationMain
@objc class AppDelegate: FlutterAppDelegate, MFMessageComposeViewControllerDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Initialize Google Maps with API key from Info.plist
    if let apiKey = Bundle.main.object(forInfoDictionaryKey: "GOOGLE_MAPS_API_KEY") as? String, !apiKey.isEmpty {
      GMSServices.provideAPIKey(apiKey)
    }

    GeneratedPluginRegistrant.register(with: self)
    if let messenger = registrar(forPlugin: "GuardianEmergencySms")?.messenger() {
      let signIn = FlutterMethodChannel(name: "com.guardian/sign_in", binaryMessenger: messenger)
      signIn.setMethodCallHandler { call, result in
        guard call.method == "isGoogleSignInConfigured" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let info = Bundle.main
        let clientID = info.object(forInfoDictionaryKey: "GIDClientID") as? String ?? ""
        let urlTypes = info.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let reversedID = clientID.split(separator: ".").reversed().joined(separator: ".")
        result(clientID.hasSuffix(".apps.googleusercontent.com") && schemes.contains(reversedID))
      }
      let sms = FlutterMethodChannel(name: "com.guardian/sms", binaryMessenger: messenger)
      sms.setMethodCallHandler { [weak self] call, result in
        guard call.method == "composeEmergencySms" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let app = self,
              let arguments = call.arguments as? [String: String],
              let phone = arguments["phone"],
              let message = arguments["message"],
              phone.range(of: #"^\+?[0-9]{3,15}$"#, options: .regularExpression) != nil,
              !message.isEmpty,
              MFMessageComposeViewController.canSendText(),
              let presenter = app.window?.rootViewController,
              presenter.presentedViewController == nil else {
          result(false)
          return
        }
        let composer = MFMessageComposeViewController()
        composer.recipients = [phone]
        composer.body = message
        composer.messageComposeDelegate = app
        presenter.present(composer, animated: true) { result(true) }
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func messageComposeViewController(
    _ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult
  ) {
    controller.dismiss(animated: true)
  }
}
