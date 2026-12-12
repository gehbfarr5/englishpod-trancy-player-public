import Flutter
import UIKit
import VisionKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  @MainActor
  func testChooseScannerByHardwareAndAvailability() {
    typealias Backend = PairingScanner.Backend
    XCTAssertEqual(Backend.select(supported: true, available: true), .visionKit)
    XCTAssertEqual(Backend.select(supported: true, available: false), .unavailable)
    XCTAssertEqual(Backend.select(supported: false, available: false), .captureSession)
  }

  @MainActor
  func testPermissionFailureIsNotCancellation() {
    let denied = PairingScanner.Outcome.denied.flutterValue as? FlutterError
    let unavailable = PairingScanner.Outcome.unavailable.flutterValue as? FlutterError
    XCTAssertEqual(denied?.code, "CAMERA_PERMISSION_DENIED")
    XCTAssertEqual(unavailable?.code, "CAMERA_UNAVAILABLE")
    XCTAssertNil(PairingScanner.Outcome.cancelled.flutterValue)
    if #available(iOS 16.0, *) {
      XCTAssertEqual(PairingScanner.failure(DataScannerViewController.ScanningUnavailable.cameraRestricted), .denied)
      XCTAssertEqual(PairingScanner.failure(DataScannerViewController.ScanningUnavailable.unsupported), .unavailable)
    }
  }

  @MainActor
  func testSystemCancelReturnsOnlyOnceEvenWithALateResult() {
    var outcomes: [PairingScanner.Outcome] = []
    let scanner = PairingScanner { outcomes.append($0) }
    let camera = UIViewController()
    let navigation = scanner.navigationController(for: camera)
    XCTAssertTrue(navigation.topViewController === camera)
    let cancel = camera.navigationItem.leftBarButtonItem
    XCTAssertTrue(cancel?.target === scanner)
    XCTAssertEqual(cancel?.action, #selector(PairingScanner.cancel))
    scanner.cancel()
    scanner.finish(.scanned("late"))
    XCTAssertEqual(outcomes, [.cancelled])
  }

  @MainActor
  func testOnlyFirstPayloadIsDeliveredToFlutter() {
    let payload = "epsync://v1/pair?c=K7M9P2XR"
    var outcomes: [PairingScanner.Outcome] = []
    let scanner = PairingScanner { outcomes.append($0) }
    scanner.finish(.scanned(payload))
    scanner.finish(.scanned("duplicate"))
    scanner.cancel()
    XCTAssertEqual(outcomes, [.scanned(payload)])
    XCTAssertEqual(outcomes.first?.flutterValue as? String, payload)
  }

  @MainActor
  func testNoCameraReturnsUnavailableWithoutPresenting() throws {
    try XCTSkipIf(PairingScanner.hasCamera, "Only for a device without a camera")
    let presenter = UIViewController()
    var outcomes: [PairingScanner.Outcome] = []
    let scanner = PairingScanner { outcomes.append($0) }
    scanner.start(from: presenter)
    XCTAssertEqual(outcomes, [.unavailable])
    XCTAssertNil(presenter.presentedViewController)
  }
}
