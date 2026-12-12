@preconcurrency import AVFoundation
import Flutter
import UIKit
import VisionKit

/// One user-initiated request, retained by AppDelegate until dismissal finishes.
@MainActor
final class PairingScanner: NSObject, UIAdaptivePresentationControllerDelegate {
  enum Outcome: Equatable {
    case scanned(String), cancelled, denied, unavailable

    var flutterValue: Any? {
      switch self {
      case .scanned(let payload): return payload
      case .cancelled: return nil
      case .denied:
        return FlutterError(code: "CAMERA_PERMISSION_DENIED", message: "Camera access denied", details: nil)
      case .unavailable:
        return FlutterError(code: "CAMERA_UNAVAILABLE", message: "Camera unavailable", details: nil)
      }
    }
  }

  enum Backend {
    case visionKit, captureSession, unavailable

    // Only older devices need AVFoundation. A restriction or a temporary
    // failure on a supported device must not launch a second camera.
    static func select(supported: Bool, available: Bool) -> Backend {
      if !supported { return .captureSession }
      return available ? .visionKit : .unavailable
    }

    @MainActor static var current: Backend {
      if #available(iOS 16.0, *) {
        return select(supported: DataScannerViewController.isSupported,
                      available: DataScannerViewController.isAvailable)
      }
      return .captureSession
    }
  }

  static var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }

  private var completion: ((Outcome) -> Void)?
  private weak var navigation: UINavigationController?
  private weak var presenter: UIViewController?

  init(completion: @escaping (Outcome) -> Void) {
    self.completion = completion
  }

  func start(from presenter: UIViewController) {
    self.presenter = presenter
    guard Self.hasCamera else { finish(.unavailable); return }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      presentWhenActive()
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
        DispatchQueue.main.async {
          if allowed { self?.presentWhenActive() } else { self?.finish(.denied) }
        }
      }
    case .denied, .restricted:
      finish(.denied)
    @unknown default:
      finish(.unavailable)
    }
  }

  @objc private func presentWhenActive() {
    guard completion != nil, navigation == nil else { return }
    // The permission sheet can return before the app becomes active.
    if UIApplication.shared.applicationState == .inactive {
      NotificationCenter.default.addObserver(self, selector: #selector(presentWhenActive),
        name: UIApplication.didBecomeActiveNotification, object: nil)
      return
    }
    NotificationCenter.default.removeObserver(self)
    guard UIApplication.shared.applicationState == .active,
          let presenter, presenter.viewIfLoaded?.window != nil,
          !presenter.isBeingDismissed, presenter.presentedViewController == nil else {
      finish(.unavailable)
      return
    }

    let camera: UIViewController
    switch Backend.current {
    case .visionKit:
      guard #available(iOS 16.0, *) else { finish(.unavailable); return }
      let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.qr])],
        recognizesMultipleItems: false,
        isPinchToZoomEnabled: true,
        isGuidanceEnabled: true,
        isHighlightingEnabled: true
      )
      scanner.delegate = self
      camera = scanner
    case .captureSession:
      camera = CaptureQRController { [weak self] outcome in self?.finish(outcome) }
    case .unavailable:
      finish(.unavailable)
      return
    }

    let sheet = navigationController(for: camera)
    navigation = sheet
    sheet.presentationController?.delegate = self
    presenter.present(sheet, animated: true) { [weak self] in
      guard let self, self.completion != nil else { return }
      if #available(iOS 16.0, *), let scanner = camera as? DataScannerViewController {
        do {
          try scanner.startScanning()
        } catch {
          self.finish(Self.failure(error))
        }
      } else if let legacy = camera as? CaptureQRController {
        legacy.start()
      }
    }
  }

  func navigationController(for camera: UIViewController) -> UINavigationController {
    camera.navigationItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
    return UINavigationController(rootViewController: camera)
  }

  @objc func cancel() { finish(.cancelled) }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finish(.cancelled, alreadyDismissed: true)
  }

  func finish(_ outcome: Outcome, alreadyDismissed: Bool = false) {
    guard let callback = completion else { return }
    completion = nil
    NotificationCenter.default.removeObserver(self)
    let camera = navigation?.viewControllers.first
    if #available(iOS 16.0, *), let scanner = camera as? DataScannerViewController {
      scanner.delegate = nil
      scanner.stopScanning()
    } else if let legacy = camera as? CaptureQRController {
      legacy.stop()
    }
    if !alreadyDismissed, let navigation, navigation.presentingViewController != nil {
      navigation.dismiss(animated: UIApplication.shared.applicationState == .active) {
        callback(outcome)
      }
    } else {
      callback(outcome)
    }
  }
}

@available(iOS 16.0, *)
extension PairingScanner: DataScannerViewControllerDelegate {
  static func failure(_ error: Error) -> Outcome {
    if let reason = error as? DataScannerViewController.ScanningUnavailable,
       reason == .cameraRestricted { return .denied }
    return .unavailable
  }

  func dataScanner(_ dataScanner: DataScannerViewController,
                   didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
    guard navigation?.isBeingDismissed == false else { return }
    for case .barcode(let barcode) in addedItems {
      if let payload = barcode.payloadStringValue, !payload.isEmpty {
        finish(.scanned(payload))
        return
      }
    }
  }

  func dataScanner(_ dataScanner: DataScannerViewController,
                   becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
    finish(Self.failure(error))
  }
}

/// iOS 15 and hardware without VisionKit scanning use the same system navigation.
/// Capture session configuration, start and stop are serialized off the UI thread.
private final class CaptureQRController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  private let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "com.englishpod.pairing.camera")
  private let preview = AVCaptureVideoPreviewLayer()
  private let complete: (PairingScanner.Outcome) -> Void
  private var rotationCoordinator: NSObject?
  private var rotationObservation: NSKeyValueObservation?

  init(complete: @escaping (PairingScanner.Outcome) -> Void) {
    self.complete = complete
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    preview.videoGravity = .resizeAspectFill
    preview.session = session
    view.layer.addSublayer(preview)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    preview.frame = view.bounds
    if #unavailable(iOS 17.0) { alignLegacyPreview() }
  }

  @available(iOS, introduced: 15.0, obsoleted: 17.0)
  private func alignLegacyPreview() {
    guard let scene = view.window?.windowScene, let connection = preview.connection,
          connection.isVideoOrientationSupported,
          let orientation = AVCaptureVideoOrientation(rawValue: scene.interfaceOrientation.rawValue)
    else { return }
    connection.videoOrientation = orientation
  }

  private func followRotation(of device: AVCaptureDevice) {
    if #available(iOS 17.0, *) {
      let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
      rotationCoordinator = coordinator
      rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                                options: [.initial, .new]) { [weak self] source, _ in
        let angle = source.videoRotationAngleForHorizonLevelPreview
        guard let connection = self?.preview.connection,
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
      }
    } else {
      alignLegacyPreview()
    }
  }

  func start() {
    NotificationCenter.default.addObserver(self, selector: #selector(runtimeError),
      name: AVCaptureSession.runtimeErrorNotification, object: session)
    queue.async { [weak self, session] in
      guard let self else { return }
      do {
        guard let device = AVCaptureDevice.default(for: .video) else { throw CaptureError.unavailable }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureMetadataOutput()
        guard session.canAddInput(input) else { throw CaptureError.unavailable }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw CaptureError.unavailable }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { throw CaptureError.unavailable }
        output.metadataObjectTypes = [.qr]
        output.setMetadataObjectsDelegate(self, queue: .main)
        session.startRunning()
        DispatchQueue.main.async { self.followRotation(of: device) }
      } catch {
        DispatchQueue.main.async { self.complete(.unavailable) }
      }
    }
  }

  private enum CaptureError: Error { case unavailable }

  @objc private func runtimeError() {
    DispatchQueue.main.async { [weak self] in self?.complete(.unavailable) }
  }

  func stop() {
    rotationObservation?.invalidate()
    rotationCoordinator = nil
    NotificationCenter.default.removeObserver(self)
    queue.async { [session] in
      if session.isRunning { session.stopRunning() }
    }
  }

  func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                      from connection: AVCaptureConnection) {
    guard navigationController?.isBeingDismissed == false else { return }
    for case let code as AVMetadataMachineReadableCodeObject in objects where code.type == .qr {
      if let payload = code.stringValue, !payload.isEmpty {
        complete(.scanned(payload))
        return
      }
    }
  }
}
