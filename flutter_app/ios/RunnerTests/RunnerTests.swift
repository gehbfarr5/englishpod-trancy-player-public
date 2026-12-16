import Flutter
import UIKit
import VisionKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  func testSyncNamesDistinguishPhoneModelsAndGroupRegionalVariants() {
    let phones = [
      "iPhone8,1": "iPhone 6s",
      "iPhone11,6": "iPhone XS Max",
      "iPhone14,6": "iPhone SE (3rd generation)",
      "iPhone15,2": "iPhone 14 Pro",
      "iPhone16,2": "iPhone 15 Pro Max",
      "iPhone17,4": "iPhone 16 Plus",
      "iPhone18,1": "iPhone 17 Pro",
      "iPhone18,4": "iPhone Air",
      "iPhone18,5": "iPhone 17e",
      "iPhone19,2": "iPhone 18 Pro",
      "iPhone19,3": "iPhone 18 Pro Max",
      "iPhone19,7": "iPhone 18 Pro Max",
      "iPhone19,4": "iPhone Duo",
    ]
    for (identifier, expected) in phones {
      XCTAssertEqual(SyncDeviceName.resolve(identifier, family: "iPhone"), expected, identifier)
    }
  }

  func testSyncNamesDistinguishPadSizesGenerationsAndVariants() {
    let pads = [
      "iPad5,3": "iPad Air 2",
      "iPad13,19": "iPad (10th generation)",
      "iPad15,7": "iPad (A16)",
      "iPad16,2": "iPad mini (A17 Pro)",
      "iPad16,8": "iPad Air 11-inch (M4)",
      "iPad16,11": "iPad Air 13-inch (M4)",
      "iPad13,11": "iPad Pro 12.9-inch (5th gen)",
      "iPad16,6": "iPad Pro 13-inch (M4)",
      "iPad17,1": "iPad Pro 11-inch (M5)",
      "iPad17,2": "iPad Pro 11-inch (M5)",
      "iPad17,3": "iPad Pro 13-inch (M5)",
      "iPad17,4": "iPad Pro 13-inch (M5)",
    ]
    for (identifier, expected) in pads {
      XCTAssertEqual(SyncDeviceName.resolve(identifier, family: "iPad"), expected, identifier)
    }
  }

  func testSyncNamesNeverExposeUnknownIdentifiers() {
    for family in ["iPhone", "iPad"] {
      for identifier in [nil, "", "arm64", "x86_64", "iPhone99,1", "iPad99,1", "iPhone18,1-extra"] {
        XCTAssertEqual(SyncDeviceName.resolve(identifier, family: family), family)
      }
    }
  }

  #if targetEnvironment(simulator)
  func testSimulatorUsesModelIdentifierInsteadOfHostArchitecture() {
    let identifier = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]
    XCTAssertEqual(
      SyncDeviceName.current(family: "iPad"),
      SyncDeviceName.resolve(identifier, family: "iPad")
    )
  }
  #endif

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
