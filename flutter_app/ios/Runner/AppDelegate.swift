import Darwin
import Flutter
import MediaPlayer
import Security
import UIKit

private final class SystemAppearanceObserverView: UIView {
  var onTraitChanged: (() -> Void)?

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
      onTraitChanged?()
    }
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var wakelockChannel: FlutterMethodChannel?
  private var qrScannerChannel: FlutterMethodChannel?
  private var secureStorageChannel: FlutterMethodChannel?
  private var activeScanner: PairingScanner?
  private var appearanceObserverView: SystemAppearanceObserverView?
  private var darkArtworkImage: UIImage?
  private var lightArtworkImage: UIImage?
  private var lastConfirmedIsDark: Bool = false
  private var backgroundSnapshotGuardUntil: TimeInterval = 0
  private var pendingAppearanceWorkItem: DispatchWorkItem?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    lastConfirmedIsDark = resolveSystemIsDark()
    setupLifecycleAndAppearanceObservers()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()

    let qrChannel = FlutterMethodChannel(
      name: "com.englishpod.trancy/qr_scanner",
      binaryMessenger: messenger
    )
    self.qrScannerChannel = qrChannel
    qrChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "scanQrCode" {
        DispatchQueue.main.async {
          self.handleScanQrCode(result: result)
        }
      } else if call.method == "supportsQrScan" {
        result(PairingScanner.hasCamera)
      } else if call.method == "deviceDisplayName" {
        result(SyncDeviceName.current(family: UIDevice.current.model))
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let secureChannel = FlutterMethodChannel(
      name: "com.englishpod.trancy/secure_storage",
      binaryMessenger: messenger
    )
    self.secureStorageChannel = secureChannel
    secureChannel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      guard let key = args?["key"] as? String, !key.isEmpty else {
        result(FlutterError(code: "INVALID_KEY", message: "Missing secure storage key", details: nil))
        return
      }
      switch call.method {
      case "read":
        result(SyncKeychainStore.read(account: key))
      case "write":
        guard let value = args?["value"] as? String else {
          result(FlutterError(code: "INVALID_VALUE", message: "Missing secure storage value", details: nil))
          return
        }
        result(SyncKeychainStore.write(account: key, value: value))
      case "delete":
        result(SyncKeychainStore.delete(account: key))
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let channel = FlutterMethodChannel(
      name: "com.englishpod.trancy/wakelock",
      binaryMessenger: messenger
    )
    self.wakelockChannel = channel

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "installedAppVersion":
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
          result(FlutterError(code: "VERSION_UNAVAILABLE", message: "Missing app version", details: nil))
          return
        }
        result("\(version) (\(build))")

      case "setKeepScreenOn":
        let args = call.arguments as? [String: Any]
        let enable = (args?["enable"] as? Bool) ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enable
        }
        result(nil)

      case "getSystemIsDark":
        DispatchQueue.main.async {
          if UIApplication.shared.applicationState == .active {
            self.lastConfirmedIsDark = self.resolveSystemIsDark()
          }
          result(self.lastConfirmedIsDark)
        }

      case "configureBrandArtwork":
        let args = call.arguments as? [String: Any]
        let darkPath = args?["darkPath"] as? String
        let lightPath = args?["lightPath"] as? String
        DispatchQueue.global(qos: .utility).async {
          let decodedDark = (darkPath?.isEmpty == false) ? UIImage(contentsOfFile: darkPath!) : nil
          let decodedLight = (lightPath?.isEmpty == false) ? UIImage(contentsOfFile: lightPath!) : nil
          DispatchQueue.main.async {
            if let decodedDark = decodedDark {
              self.darkArtworkImage = decodedDark
            }
            if let decodedLight = decodedLight {
              self.lightArtworkImage = decodedLight
            }
            if UIApplication.shared.applicationState == .active {
              self.lastConfirmedIsDark = self.resolveSystemIsDark()
            }
            self.attachObserverViewIfNeeded()
            self.applyNativeNowPlayingArtwork(isDark: self.lastConfirmedIsDark)
            result(self.lastConfirmedIsDark)
          }
        }

      case "syncThemeOverride":
        let args = call.arguments as? [String: Any]
        let pref = (args?["preference"] as? String) ?? "system"
        DispatchQueue.main.async {
          let style: UIUserInterfaceStyle
          switch pref {
          case "dark":
            style = .dark
          case "light":
            style = .light
          default:
            style = .unspecified
          }
          if let window = self.activeKeyWindow() {
            window.overrideUserInterfaceStyle = style
          }
          result(true)
        }

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handleScanQrCode(result: @escaping FlutterResult) {
    guard activeScanner == nil else {
      result(FlutterError(code: "SCAN_IN_PROGRESS", message: "Scan already active", details: nil))
      return
    }
    guard let presenter = topMostViewController() else {
      result(PairingScanner.Outcome.unavailable.flutterValue)
      return
    }
    let scanner = PairingScanner { [weak self] outcome in
      self?.activeScanner = nil
      result(outcome.flutterValue)
    }
    activeScanner = scanner
    scanner.start(from: presenter)
  }

  private func topMostViewController() -> UIViewController? {
    var current = activeKeyWindow()?.rootViewController
    while let presented = current?.presentedViewController {
      current = presented
    }
    return current
  }

  private func setupLifecycleAndAppearanceObservers() {
    let nc = NotificationCenter.default
    nc.addObserver(
      self,
      selector: #selector(handleDidEnterBackground),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    nc.addObserver(
      self,
      selector: #selector(handleDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
    nc.addObserver(
      self,
      selector: #selector(handleWindowDidBecomeKey),
      name: UIWindow.didBecomeKeyNotification,
      object: nil
    )
  }

  @objc private func handleWindowDidBecomeKey() {
    attachObserverViewIfNeeded()
  }

  @objc private func handleDidEnterBackground() {
    activeScanner?.cancel()
    backgroundSnapshotGuardUntil = ProcessInfo.processInfo.systemUptime + 0.75
    pendingAppearanceWorkItem?.cancel()
  }

  @objc private func handleDidBecomeActive() {
    backgroundSnapshotGuardUntil = 0
    attachObserverViewIfNeeded()
    evaluateSystemAppearanceChange(delay: 0.05, allowFromActive: true)
  }

  private func attachObserverViewIfNeeded() {
    guard let targetWindow = activeKeyWindow() else { return }
    if let existing = appearanceObserverView {
      if existing.window === targetWindow { return }
      existing.removeFromSuperview()
    }
    let obs = SystemAppearanceObserverView(frame: .zero)
    obs.isHidden = true
    obs.isUserInteractionEnabled = false
    obs.onTraitChanged = { [weak self] in
      self?.onNativeTraitCollectionChanged()
    }
    targetWindow.addSubview(obs)
    appearanceObserverView = obs
  }

  private func activeKeyWindow() -> UIWindow? {
    for scene in UIApplication.shared.connectedScenes {
      if let windowScene = scene as? UIWindowScene {
        if let keyWin = windowScene.windows.first(where: { $0.isKeyWindow }) {
          return keyWin
        }
        if let firstWin = windowScene.windows.first {
          return firstWin
        }
      }
    }
    return nil
  }

  private func onNativeTraitCollectionChanged() {
    let now = ProcessInfo.processInfo.systemUptime
    if now < backgroundSnapshotGuardUntil {
      return
    }
    evaluateSystemAppearanceChange(
      delay: 0.16,
      allowFromActive: UIApplication.shared.applicationState == .active
    )
  }

  private func resolveSystemIsDark() -> Bool {
    if let window = activeKeyWindow() {
      return window.traitCollection.userInterfaceStyle == .dark
    }
    for scene in UIApplication.shared.connectedScenes {
      if let windowScene = scene as? UIWindowScene {
        return windowScene.traitCollection.userInterfaceStyle == .dark
      }
    }
    return false
  }

  private func evaluateSystemAppearanceChange(delay: TimeInterval, allowFromActive: Bool) {
    pendingAppearanceWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      let now = ProcessInfo.processInfo.systemUptime
      if !allowFromActive && now < self.backgroundSnapshotGuardUntil {
        return
      }
      let isDarkNow = self.resolveSystemIsDark()
      if isDarkNow != self.lastConfirmedIsDark {
        self.lastConfirmedIsDark = isDarkNow
        self.applyNativeNowPlayingArtwork(isDark: isDarkNow)
        self.wakelockChannel?.invokeMethod(
          "onSystemAppearanceChanged",
          arguments: ["isDark": isDarkNow]
        )
      }
    }
    pendingAppearanceWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func applyNativeNowPlayingArtwork(isDark: Bool) {
    guard let img = isDark ? darkArtworkImage : lightArtworkImage else { return }
    let center = MPNowPlayingInfoCenter.default()
    guard var info = center.nowPlayingInfo, !info.isEmpty else { return }
    let art = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    info[MPMediaItemPropertyArtwork] = art
    center.nowPlayingInfo = info
  }
}

private enum SyncKeychainStore {
  private static let service = "com.englishpod.trancy.sync"

  private static func baseQuery(account: String) -> [String: Any] {
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  static func read(account: String) -> String? {
    var query = baseQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  static func write(account: String, value: String) -> Bool {
    guard let data = value.data(using: .utf8) else { return false }
    let query = baseQuery(account: account)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return true
    }
    if updateStatus != errSecItemNotFound {
      return false
    }
    var addQuery = query
    attributes.forEach { addQuery[$0.key] = $0.value }
    return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
  }

  static func delete(account: String) -> Bool {
    let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }
}

enum SyncDeviceName {
  static func current(family: String) -> String {
    #if targetEnvironment(simulator)
    let identifier = getenv("SIMULATOR_MODEL_IDENTIFIER").map { String(cString: $0) }
    #else
    var system = utsname()
    guard uname(&system) == 0 else { return family }
    let identifier = withUnsafeBytes(of: system.machine) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
    #endif
    return resolve(identifier, family: family)
  }

  // Keep model identifiers local. Only a known product name or UIKit's generic
  // model may cross the channel, never the device's user-assigned name.
  // Check new models against Xcode's device profiles and Apple Support 108044/108043.
  static func resolve(_ identifier: String?, family: String) -> String {
    switch identifier {
    case "iPhone8,1": return "iPhone 6s"
    case "iPhone8,2": return "iPhone 6s Plus"
    case "iPhone8,4": return "iPhone SE (1st generation)"
    case "iPhone9,1", "iPhone9,3": return "iPhone 7"
    case "iPhone9,2", "iPhone9,4": return "iPhone 7 Plus"
    case "iPhone10,1", "iPhone10,4": return "iPhone 8"
    case "iPhone10,2", "iPhone10,5": return "iPhone 8 Plus"
    case "iPhone10,3", "iPhone10,6": return "iPhone X"
    case "iPhone11,2": return "iPhone XS"
    case "iPhone11,4", "iPhone11,6": return "iPhone XS Max"
    case "iPhone11,8": return "iPhone XR"
    case "iPhone12,1": return "iPhone 11"
    case "iPhone12,3": return "iPhone 11 Pro"
    case "iPhone12,5": return "iPhone 11 Pro Max"
    case "iPhone12,8": return "iPhone SE (2nd generation)"
    case "iPhone13,1": return "iPhone 12 mini"
    case "iPhone13,2": return "iPhone 12"
    case "iPhone13,3": return "iPhone 12 Pro"
    case "iPhone13,4": return "iPhone 12 Pro Max"
    case "iPhone14,2": return "iPhone 13 Pro"
    case "iPhone14,3": return "iPhone 13 Pro Max"
    case "iPhone14,4": return "iPhone 13 mini"
    case "iPhone14,5": return "iPhone 13"
    case "iPhone14,6": return "iPhone SE (3rd generation)"
    case "iPhone14,7": return "iPhone 14"
    case "iPhone14,8": return "iPhone 14 Plus"
    case "iPhone15,2": return "iPhone 14 Pro"
    case "iPhone15,3": return "iPhone 14 Pro Max"
    case "iPhone15,4": return "iPhone 15"
    case "iPhone15,5": return "iPhone 15 Plus"
    case "iPhone16,1": return "iPhone 15 Pro"
    case "iPhone16,2": return "iPhone 15 Pro Max"
    case "iPhone17,1": return "iPhone 16 Pro"
    case "iPhone17,2": return "iPhone 16 Pro Max"
    case "iPhone17,3": return "iPhone 16"
    case "iPhone17,4": return "iPhone 16 Plus"
    case "iPhone17,5": return "iPhone 16e"
    case "iPhone18,1": return "iPhone 17 Pro"
    case "iPhone18,2": return "iPhone 17 Pro Max"
    case "iPhone18,3": return "iPhone 17"
    case "iPhone18,4": return "iPhone Air"
    case "iPhone18,5": return "iPhone 17e"
    case "iPhone19,2": return "iPhone 18 Pro"
    case "iPhone19,3", "iPhone19,7": return "iPhone 18 Pro Max"
    case "iPhone19,4": return "iPhone Duo"

    case "iPad6,11", "iPad6,12": return "iPad (5th generation)"
    case "iPad7,5", "iPad7,6": return "iPad (6th generation)"
    case "iPad7,11", "iPad7,12": return "iPad (7th generation)"
    case "iPad11,6", "iPad11,7": return "iPad (8th generation)"
    case "iPad12,1", "iPad12,2": return "iPad (9th generation)"
    case "iPad13,18", "iPad13,19": return "iPad (10th generation)"
    case "iPad15,7", "iPad15,8": return "iPad (A16)"

    case "iPad5,1", "iPad5,2": return "iPad mini 4"
    case "iPad11,1", "iPad11,2": return "iPad mini (5th generation)"
    case "iPad14,1", "iPad14,2": return "iPad mini (6th generation)"
    case "iPad16,1", "iPad16,2": return "iPad mini (A17 Pro)"

    case "iPad5,3", "iPad5,4": return "iPad Air 2"
    case "iPad11,3", "iPad11,4": return "iPad Air (3rd generation)"
    case "iPad13,1", "iPad13,2": return "iPad Air (4th generation)"
    case "iPad13,16", "iPad13,17": return "iPad Air (5th generation)"
    case "iPad14,8", "iPad14,9": return "iPad Air 11-inch (M2)"
    case "iPad14,10", "iPad14,11": return "iPad Air 13-inch (M2)"
    case "iPad15,3", "iPad15,4": return "iPad Air 11-inch (M3)"
    case "iPad15,5", "iPad15,6": return "iPad Air 13-inch (M3)"
    case "iPad16,8", "iPad16,9": return "iPad Air 11-inch (M4)"
    case "iPad16,10", "iPad16,11": return "iPad Air 13-inch (M4)"

    // Shorten long generation names to fit the sync service's 32-character limit.
    case "iPad6,3", "iPad6,4": return "iPad Pro 9.7-inch"
    case "iPad7,3", "iPad7,4": return "iPad Pro 10.5-inch"
    case "iPad8,1", "iPad8,2", "iPad8,3", "iPad8,4": return "iPad Pro 11-inch (1st gen)"
    case "iPad8,9", "iPad8,10": return "iPad Pro 11-inch (2nd gen)"
    case "iPad13,4", "iPad13,5", "iPad13,6", "iPad13,7": return "iPad Pro 11-inch (3rd gen)"
    case "iPad14,3", "iPad14,4": return "iPad Pro 11-inch (4th gen)"
    case "iPad6,7", "iPad6,8": return "iPad Pro 12.9-inch (1st gen)"
    case "iPad7,1", "iPad7,2": return "iPad Pro 12.9-inch (2nd gen)"
    case "iPad8,5", "iPad8,6", "iPad8,7", "iPad8,8": return "iPad Pro 12.9-inch (3rd gen)"
    case "iPad8,11", "iPad8,12": return "iPad Pro 12.9-inch (4th gen)"
    case "iPad13,8", "iPad13,9", "iPad13,10", "iPad13,11": return "iPad Pro 12.9-inch (5th gen)"
    case "iPad14,5", "iPad14,6": return "iPad Pro 12.9-inch (6th gen)"
    case "iPad16,3", "iPad16,4": return "iPad Pro 11-inch (M4)"
    case "iPad16,5", "iPad16,6": return "iPad Pro 13-inch (M4)"
    case "iPad17,1", "iPad17,2": return "iPad Pro 11-inch (M5)"
    case "iPad17,3", "iPad17,4": return "iPad Pro 13-inch (M5)"
    default: return family
    }
  }
}
