import Cocoa
import FlutterMacOS

public final class FlutterCockpitPlugin: NSObject, FlutterPlugin {
  private static let captureChannelName = "dev.cockpit.flutter_cockpit/capture"
  private static let recordingChannelName = "dev.cockpit.flutter_cockpit/recording"
  private static let viewportChannelName = "dev.cockpit.flutter_cockpit/viewport"
  private static let accessibilityChannelName = "dev.cockpit.flutter_cockpit/accessibility"
  private weak var engine: FlutterEngine?
  private weak var registrarView: NSView?
  private lazy var recordingManager = FlutterCockpitRecordingManager(
    windowProvider: { [weak self] in self?.activeWindow() }
  )

  private init(engine: FlutterEngine?, view: NSView?) {
    self.engine = engine
    self.registrarView = view
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let captureChannel = FlutterMethodChannel(
      name: captureChannelName,
      binaryMessenger: registrar.messenger
    )
    let recordingChannel = FlutterMethodChannel(
      name: recordingChannelName,
      binaryMessenger: registrar.messenger
    )
    let viewportChannel = FlutterMethodChannel(
      name: viewportChannelName,
      binaryMessenger: registrar.messenger
    )
    let accessibilityChannel = FlutterMethodChannel(
      name: accessibilityChannelName,
      binaryMessenger: registrar.messenger
    )
    let view = registrar.view
    let engine = flutterViewController(for: view)?.engine
    if let engine {
      _ = enableEngineSemantics(engine)
    }
    let instance = FlutterCockpitPlugin(engine: engine, view: view)
    registrar.addMethodCallDelegate(instance, channel: captureChannel)
    registrar.addMethodCallDelegate(instance, channel: recordingChannel)
    registrar.addMethodCallDelegate(instance, channel: viewportChannel)
    registrar.addMethodCallDelegate(instance, channel: accessibilityChannel)
  }

  private static func flutterViewController(for view: NSView?) -> FlutterViewController? {
    var responder: NSResponder? = view
    while let current = responder {
      if let controller = current as? FlutterViewController {
        return controller
      }
      responder = current.nextResponder
    }
    return view?.window?.contentViewController as? FlutterViewController
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "queryNativeCaptureAvailability":
      result(activeWindow() != nil)
    case "captureAcceptanceScreenshot":
      captureAcceptanceScreenshot(result: result)
    case "queryRecordingCapabilities":
      result(recordingManager.queryCapabilities())
    case "startRecording":
      let arguments = call.arguments as? [String: Any] ?? [:]
      recordingManager.startRecording(arguments: arguments, result: result)
    case "appendRecordingFrame":
      let arguments = call.arguments as? [String: Any] ?? [:]
      recordingManager.appendFrame(arguments: arguments, result: result)
    case "cancelRecordingStart":
      result(false)
    case "stopRecording":
      recordingManager.stopRecording(result: result)
    case "queryViewportAvailability":
      result([
        "available": activeWindow() != nil,
        "alternatives": [],
      ])
    case "resizeViewport":
      resizeViewport(arguments: call.arguments, result: result)
    case "enableSemantics":
      enableSemantics(result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func enableSemantics(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      let resolvedEngine =
        self.engine ?? Self.flutterViewController(for: self.registrarView)?.engine
      self.engine = resolvedEngine
      guard let engine = resolvedEngine else {
        result(
          FlutterError(
            code: "engineUnavailable",
            message: "Flutter engine is unavailable for native semantics.",
            details: nil
          )
        )
        return
      }
      guard Self.enableEngineSemantics(engine) else {
        result(
          FlutterError(
            code: "semanticsUnavailable",
            message: "Flutter engine rejected native semantics activation.",
            details: nil
          )
        )
        return
      }
      result(["enabled": true])
    }
  }

  private static func enableEngineSemantics(_ engine: FlutterEngine) -> Bool {
    let setter = NSSelectorFromString("setSemanticsEnabled:")
    guard engine.responds(to: setter) else {
      return false
    }
    engine.setValue(true, forKey: "semanticsEnabled")
    return engine.value(forKey: "semanticsEnabled") as? Bool == true
  }

  private func resizeViewport(arguments: Any?, result: @escaping FlutterResult) {
    guard
      let values = arguments as? [String: Any],
      let width = values["width"] as? NSNumber,
      let height = values["height"] as? NSNumber,
      CFGetTypeID(width) != CFBooleanGetTypeID(),
      CFGetTypeID(height) != CFBooleanGetTypeID(),
      width.doubleValue.isFinite,
      height.doubleValue.isFinite,
      width.intValue > 0,
      height.intValue > 0
    else {
      result(
        FlutterError(
          code: "invalidViewport",
          message: "Viewport width and height must be positive integers.",
          details: nil
        )
      )
      return
    }

    DispatchQueue.main.async {
      guard let window = self.activeWindow() else {
        result(
          FlutterError(
            code: "noWindow",
            message: "Viewport resize requires an active NSWindow.",
            details: nil
          )
        )
        return
      }
      if window.styleMask.contains(.fullScreen) {
        result([
          "accepted": false,
          "reason": "viewportFullscreen",
          "alternatives": ["exitFullScreen"],
        ])
        return
      }
      let requestedContentSize = NSSize(
        width: width.doubleValue,
        height: height.doubleValue
      )
      if let visibleFrame = window.screen?.visibleFrame {
        let maximumContentSize = window.contentRect(forFrameRect: visibleFrame).size
        if requestedContentSize.width > maximumContentSize.width + 0.5 ||
          requestedContentSize.height > maximumContentSize.height + 0.5
        {
          result([
            "accepted": false,
            "reason": "viewportExceedsScreen",
            "alternatives": [
              "useViewportAtMost:\(Int(maximumContentSize.width))x\(Int(maximumContentSize.height))",
              "moveWindowToLargerDisplay",
            ],
          ])
          return
        }
      }
      window.setContentSize(requestedContentSize)
      window.displayIfNeeded()
      let actualSize = window.contentRect(forFrameRect: window.frame).size
      if abs(actualSize.width - requestedContentSize.width) > 1.0 ||
        abs(actualSize.height - requestedContentSize.height) > 1.0
      {
        result([
          "accepted": false,
          "reason": "viewportClamped",
          "alternatives": [
            "actualViewport:\(Int(actualSize.width.rounded()))x\(Int(actualSize.height.rounded()))",
          ],
        ])
        return
      }
      result(["accepted": true])
    }
  }

  private func captureAcceptanceScreenshot(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard let window = self.activeWindow() else {
        result(
          FlutterError(
            code: "noWindow",
            message: "Native capture requires an active NSWindow.",
            details: nil
          )
        )
        return
      }

      switch self.captureWindowPNG(window: window) {
      case let .success(pngData):
        result([
          "bytes": FlutterStandardTypedData(bytes: pngData),
        ])
      case .blankMetalSurface:
        result(
          FlutterError(
            code: "metalSurfaceUnavailable",
            message:
              "macOS native window cacheDisplay returned a blank Metal surface; fall back to FlutterViewCapture.",
            details: nil
          )
        )
      case .encodeFailed:
        result(
          FlutterError(
            code: "encodeFailed",
            message: "Failed to encode native screenshot as PNG.",
            details: nil
          )
        )
      }
    }
  }

  private func activeWindow() -> NSWindow? {
    if let registeredWindow = registrarView?.window,
      registeredWindow.isVisible || registeredWindow.isMiniaturized
    {
      return registeredWindow
    }
    if let flutterWindow = NSApp.windows.first(where: {
      $0.isVisible && $0.contentViewController is FlutterViewController
    }) {
      return flutterWindow
    }
    if let keyWindow = NSApp.keyWindow,
      keyWindow.isVisible,
      !(keyWindow is NSPanel),
      keyWindow.level == .normal
    {
      return keyWindow
    }
    return NSApp.windows.first(where: {
      $0.isVisible && !($0 is NSPanel) && $0.level == .normal
    })
  }

  private enum WindowCaptureResult {
    case success(Data)
    case blankMetalSurface
    case encodeFailed
  }

  private func captureWindowPNG(window: NSWindow) -> WindowCaptureResult {
    guard let contentView = window.contentView else {
      return .encodeFailed
    }

    let bounds = contentView.bounds
    guard bounds.width > 0, bounds.height > 0 else {
      return .encodeFailed
    }

    contentView.layoutSubtreeIfNeeded()
    guard let bitmap = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
      return .encodeFailed
    }

    contentView.cacheDisplay(in: bounds, to: bitmap)
    guard Self.hasNonZeroPixelData(bitmap) else {
      return .blankMetalSurface
    }
    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
      return .encodeFailed
    }
    return .success(pngData)
  }

  private static func hasNonZeroPixelData(_ bitmap: NSBitmapImageRep) -> Bool {
    if bitmap.isPlanar {
      return true
    }
    guard let bitmapData = bitmap.bitmapData,
      bitmap.pixelsWide > 0,
      bitmap.pixelsHigh > 0,
      bitmap.bytesPerRow > 0
    else {
      return false
    }
    let rowBytes: Int
    if bitmap.bitsPerPixel > 0 && bitmap.bitsPerPixel.isMultiple(of: 8) {
      rowBytes = min(bitmap.pixelsWide * (bitmap.bitsPerPixel / 8), bitmap.bytesPerRow)
    } else {
      rowBytes = bitmap.bytesPerRow
    }
    guard rowBytes > 0 else {
      return false
    }
    let zeroRow = Data(count: rowBytes)
    return zeroRow.withUnsafeBytes { zeroBuffer in
      guard let zeroPointer = zeroBuffer.baseAddress else {
        return false
      }
      for row in 0..<bitmap.pixelsHigh {
        if memcmp(bitmapData.advanced(by: row * bitmap.bytesPerRow), zeroPointer, rowBytes) != 0 {
          return true
        }
      }
      return false
    }
  }
}
