import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import FlutterMacOS
import QuartzCore

final class FlutterCockpitRecordingManager {
  init(windowProvider: @escaping () -> NSWindow?) {
    self.windowProvider = windowProvider
  }

  private let windowProvider: () -> NSWindow?
  private enum RecordingState {
    case idle
    case starting
    case recording
    case stopping
  }

  private var state: RecordingState = .idle
  private var sessionToken: UInt64 = 0
  private var activeRecorder: FlutterCockpitWindowRecorder?
  private var startedAt: Date?

  func queryCapabilities() -> [String: Any] {
    [
      "supportsNativeRecording": true,
      "preferredAcceptanceRecordingKind": "nativeScreen",
      "supportedLayers": ["app-window"],
      "preferredLayer": "app-window",
      "recordingLimitations": [
        "Native macOS recording captures the Flutter app window content only.",
        "Window chrome and other desktop surfaces are not included.",
      ],
    ]
  }

  func startRecording(arguments: [String: Any], result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      switch self.state {
      case .starting, .recording:
        result(
          FlutterError(
            code: "recordingAlreadyActive",
            message: "A recording session is already active.",
            details: nil
          )
        )
        return
      case .stopping:
        result(
          FlutterError(
            code: "recordingAlreadyStopping",
            message: "The previous recording session is still finalizing.",
            details: nil
          )
        )
        return
      case .idle:
        break
      }

      self.state = .starting
      self.sessionToken &+= 1
      let token = self.sessionToken

      guard let window = self.windowProvider() else {
        self.state = .idle
        result(
          FlutterError(
            code: "recordingNoWindow",
            message: "Native recording requires an active NSWindow.",
            details: nil
          )
        )
        return
      }

      let relativePath = arguments["relativePath"] as? String ?? "recordings/flutter_cockpit.mp4"
      let usesFlutterFramePush = (arguments["supportsFlutterFramePush"] as? Bool) == true
      let frameMode: FlutterCockpitWindowRecorder.FrameMode = usesFlutterFramePush
        ? .flutterPush
        : .windowSnapshot

      do {
        let outputURL = try self.temporaryRecordingURL(relativePath: relativePath)
        try FileManager.default.createDirectory(
          at: outputURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: outputURL.path) {
          try FileManager.default.removeItem(at: outputURL)
        }

        let recorder = try FlutterCockpitWindowRecorder(
          window: window,
          outputURL: outputURL,
          frameMode: frameMode
        )
        try recorder.start()
        guard token == self.sessionToken else {
          recorder.stop { _ in }
          self.state = .idle
          result(
            FlutterError(
              code: "recordingStartCancelled",
              message: "The recording session was superseded before it started.",
              details: nil
            )
          )
          return
        }
        self.activeRecorder = recorder
        self.startedAt = Date()
        self.state = .recording
        var response: [String: Any] = ["state": "recording"]
        if usesFlutterFramePush {
          response["frameMode"] = "flutterPush"
        }
        result(response)
      } catch {
        self.clearSession()
        let errorCode = (error as? FlutterCockpitRecordingError)?.message == "recordingInvalidPath"
          ? "recordingInvalidPath"
          : "recordingStartFailed"
        result(
          FlutterError(
            code: errorCode,
            message: error.localizedDescription,
            details: nil
          )
        )
      }
    }
  }

  func appendFrame(arguments: [String: Any], result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard self.state == .recording, let recorder = self.activeRecorder else {
        if self.state == .stopping {
          result(false)
          return
        }
        result(
          FlutterError(
            code: "recordingNotActive",
            message: "No recording session is currently active.",
            details: nil
          )
        )
        return
      }
      recorder.appendFrame(arguments: arguments, result: result)
    }
  }

  func stopRecording(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard self.state == .recording, let recorder = self.activeRecorder else {
        if self.state == .stopping {
          result(
            FlutterError(
              code: "recordingAlreadyStopping",
              message: "The previous recording session is still finalizing.",
              details: nil
            )
          )
          return
        }
        result([
          "state": "failed",
          "failureReason": "recordingNotActive",
        ])
        return
      }

      let durationMs = self.startedAt.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
      self.state = .stopping
      let token = self.sessionToken

      recorder.stop { stopResult in
        DispatchQueue.main.async {
          guard token == self.sessionToken else {
            return
          }
          self.clearSession()
          switch stopResult {
          case let .completed(outputURL):
            result([
              "state": "completed",
              "recordingKind": "nativeScreen",
              "effectiveLayer": "app-window",
              "durationMs": durationMs,
              "sourceFilePath": outputURL.path,
            ])
          case let .failed(reason):
            result([
              "state": "failed",
              "failureReason": reason,
            ])
          }
        }
      }
    }
  }

  private func temporaryRecordingURL(relativePath: String) throws -> URL {
    let relative = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
    let components = relative.split(separator: "/", omittingEmptySubsequences: true)
    guard !relative.isEmpty,
      !relative.contains("\0"),
      !relative.hasPrefix("/"),
      !relative.contains(":") && !relative.contains("\\"),
      !components.isEmpty,
      !components.contains(where: { $0 == ".." || $0 == "." })
    else {
      throw FlutterCockpitRecordingError("recordingInvalidPath")
    }

    let temporaryRootURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("flutter_cockpit_recordings", isDirectory: true)
    try FileManager.default.createDirectory(
      at: temporaryRootURL,
      withIntermediateDirectories: true
    )
    let temporaryRoot = temporaryRootURL
      .standardizedFileURL
      .resolvingSymlinksInPath()
    let outputURL = temporaryRoot
      .appendingPathComponent(relative)
      .standardizedFileURL
      .resolvingSymlinksInPath()
    let rootPath = temporaryRoot.path
    let outputPath = outputURL.path
    guard outputPath != rootPath,
      outputPath.hasPrefix(rootPath + "/")
    else {
      throw FlutterCockpitRecordingError("recordingInvalidPath")
    }
    return outputURL
  }

  private func clearSession() {
    activeRecorder = nil
    startedAt = nil
    state = .idle
  }
}

private final class FlutterCockpitWindowRecorder {
  enum FrameMode {
    case windowSnapshot
    case flutterPush
  }

  private struct WriterComponents {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
  }

  init(window: NSWindow, outputURL: URL, frameMode: FrameMode) throws {
    self.window = window
    self.outputURL = outputURL
    self.frameMode = frameMode

    if frameMode == .windowSnapshot {
      guard let contentView = window.contentView else {
        throw FlutterCockpitRecordingError("Native recording requires an active contentView.")
      }

      let bounds = contentView.bounds
      guard bounds.width > 0, bounds.height > 0 else {
        throw FlutterCockpitRecordingError("Native recording requires a visible contentView.")
      }

      let backingBounds = contentView.convertToBacking(bounds)
      let width = Self.evenDimension(Int(backingBounds.width.rounded(.up)))
      let height = Self.evenDimension(Int(backingBounds.height.rounded(.up)))
      let components = try Self.makeWriterComponents(
        outputURL: outputURL,
        width: width,
        height: height,
        presentationTimeScale: presentationTimeScale
      )
      renderWidth = width
      renderHeight = height
      writer = components.writer
      input = components.input
      adaptor = components.adaptor
    }
  }

  private weak var window: NSWindow?
  private let outputURL: URL
  private let frameMode: FrameMode
  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
  private var writerSetupError: String?
  private var timer: DispatchSourceTimer?
  private var startMediaTime: CFTimeInterval = 0
  private var firstFrameTimestampMs: Int64?
  private var lastPresentationTime: CMTime?
  private var isStopping = false
  private var capturedFrameCount = 0
  private let frameLock = NSLock()
  private var framePending = false
  private let colorSpace = CGColorSpaceCreateDeviceRGB()

  private let encodeQueue = DispatchQueue(
    label: "dev.cockpit.flutter_cockpit.macos-recording"
  )

  private var renderWidth = 0
  private var renderHeight = 0

  private let presentationTimeScale: CMTimeScale = 600
  private let frameInterval: DispatchTimeInterval = .milliseconds(67)

  func start() throws {
    startMediaTime = CACurrentMediaTime()
    firstFrameTimestampMs = nil
    lastPresentationTime = nil

    if frameMode == .flutterPush {
      return
    }

    guard let writer else {
      throw FlutterCockpitRecordingError("AVAssetWriter failed to initialize.")
    }
    if !writer.startWriting() {
      throw FlutterCockpitRecordingError(
        writer.error?.localizedDescription ?? "AVAssetWriter failed to start writing."
      )
    }
    writer.startSession(atSourceTime: .zero)

    captureAndEnqueueFrame()

    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
    timer.schedule(deadline: .now() + frameInterval, repeating: frameInterval)
    timer.setEventHandler { [weak self] in
      self?.captureAndEnqueueFrame()
    }
    self.timer = timer
    timer.resume()
  }

  func appendFrame(arguments: [String: Any], result: @escaping FlutterResult) {
    guard frameMode == .flutterPush, !isStopping else {
      result(false)
      return
    }
    guard
      let typedData = arguments["bytes"] as? FlutterStandardTypedData,
      let widthNumber = arguments["width"] as? NSNumber,
      let heightNumber = arguments["height"] as? NSNumber,
      let timestampNumber = arguments["timestampMs"] as? NSNumber,
      CFGetTypeID(widthNumber) != CFBooleanGetTypeID(),
      CFGetTypeID(heightNumber) != CFBooleanGetTypeID(),
      CFGetTypeID(timestampNumber) != CFBooleanGetTypeID()
    else {
      result(
        FlutterError(
          code: "invalidRecordingFrame",
          message: "appendRecordingFrame requires bytes, width, height, and timestampMs.",
          details: nil
        )
      )
      return
    }
    let width = widthNumber.intValue
    let height = heightNumber.intValue
    let timestampMs = timestampNumber.int64Value
    let data = typedData.data
    let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
    let (expectedBytes, totalOverflow) = rowBytes.multipliedReportingOverflow(by: height)
    guard
      width > 0,
      height > 0,
      timestampMs >= 0,
      !rowOverflow,
      !totalOverflow,
      data.count == expectedBytes
    else {
      result(
        FlutterError(
          code: "invalidRecordingFrame",
          message: "Recording frame dimensions do not match RGBA byte length.",
          details: nil
        )
      )
      return
    }

    guard reserveFrame() else {
      result(false)
      return
    }

    encodeQueue.async { [weak self] in
      guard let self else {
        DispatchQueue.main.async { result(false) }
        return
      }
      defer { self.releaseFrame() }
      let accepted = self.appendRGBAFrame(
        data: data,
        width: width,
        height: height,
        bytesPerRow: rowBytes,
        timestampMs: timestampMs
      )
      DispatchQueue.main.async {
        result(accepted)
      }
    }
  }

  func stop(completion: @escaping (FlutterCockpitRecordingStopResult) -> Void) {
    guard !isStopping else {
      return
    }

    isStopping = true
    timer?.cancel()
    timer = nil

    let finalFrame: CGImage?
    let finalPresentationTime: CMTime?
    if frameMode == .windowSnapshot {
      finalFrame = snapshotWindowImage()
      finalPresentationTime = nextPresentationTime(
        seconds: max(0, CACurrentMediaTime() - startMediaTime)
      )
    } else {
      finalFrame = nil
      finalPresentationTime = nil
    }

    encodeQueue.async { [self] in
      if let finalFrame, let finalPresentationTime {
        _ = append(cgImage: finalFrame, at: finalPresentationTime)
      }

      guard let writer = self.writer, let input = self.input else {
        completion(.failed(self.writerSetupError ?? "recordingCapturedNoFrames"))
        return
      }

      guard self.capturedFrameCount > 0 else {
        if writer.status == .writing {
          writer.cancelWriting()
        }
        try? FileManager.default.removeItem(at: self.outputURL)
        completion(
          .failed(
            self.writerSetupError
              ?? writer.error?.localizedDescription
              ?? "recordingCapturedNoFrames"
          )
        )
        return
      }

      input.markAsFinished()
      writer.finishWriting { [self] in
        guard writer.status == .completed else {
          completion(.failed(writer.error?.localizedDescription ?? "recordingFinalizeFailed"))
          return
        }

        self.waitForRecordingFile(
          at: self.outputURL,
          deadline: CACurrentMediaTime() + 10,
          lastKnownSize: 0,
          stableSince: nil
        ) { ready in
          if ready {
            completion(.completed(self.outputURL))
          } else {
            completion(.failed("recordingFinalizeFailed"))
          }
        }
      }
    }
  }

  private func captureAndEnqueueFrame() {
    guard !isStopping, reserveFrame() else {
      return
    }

    guard let cgImage = snapshotWindowImage() else {
      releaseFrame()
      return
    }

    let presentationTime = nextPresentationTime(
      seconds: max(0, CACurrentMediaTime() - startMediaTime)
    )
    encodeQueue.async { [weak self] in
      guard let self else {
        return
      }
      defer { self.releaseFrame() }
      _ = self.append(cgImage: cgImage, at: presentationTime)
    }
  }

  private func appendRGBAFrame(
    data: Data,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    timestampMs: Int64
  ) -> Bool {
    guard ensureWriterConfigured(width: width, height: height) else {
      return false
    }
    guard let provider = CGDataProvider(data: data as CFData) else {
      return false
    }
    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
      | CGImageAlphaInfo.premultipliedLast.rawValue
    guard let cgImage = CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: bytesPerRow,
      space: colorSpace,
      bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    ) else {
      return false
    }
    let relativeSeconds: Double
    if let firstFrameTimestampMs {
      relativeSeconds = Double(max(0, timestampMs - firstFrameTimestampMs)) / 1000.0
    } else {
      firstFrameTimestampMs = timestampMs
      relativeSeconds = 0
    }
    let presentationTime = nextPresentationTime(seconds: relativeSeconds)
    return append(cgImage: cgImage, at: presentationTime)
  }

  private func ensureWriterConfigured(width: Int, height: Int) -> Bool {
    if writer != nil {
      return writerSetupError == nil
    }
    if writerSetupError != nil {
      return false
    }
    let targetWidth = Self.evenDimension(width)
    let targetHeight = Self.evenDimension(height)
    do {
      let components = try Self.makeWriterComponents(
        outputURL: outputURL,
        width: targetWidth,
        height: targetHeight,
        presentationTimeScale: presentationTimeScale
      )
      if !components.writer.startWriting() {
        writerSetupError = components.writer.error?.localizedDescription
          ?? "AVAssetWriter failed to start writing."
        return false
      }
      components.writer.startSession(atSourceTime: .zero)
      renderWidth = targetWidth
      renderHeight = targetHeight
      writer = components.writer
      input = components.input
      adaptor = components.adaptor
      return true
    } catch {
      writerSetupError = error.localizedDescription
      return false
    }
  }

  private func reserveFrame() -> Bool {
    frameLock.lock()
    defer { frameLock.unlock() }
    guard !framePending else {
      return false
    }
    framePending = true
    return true
  }

  private func releaseFrame() {
    frameLock.lock()
    framePending = false
    frameLock.unlock()
  }

  private func snapshotWindowImage() -> CGImage? {
    guard let window, let contentView = window.contentView else {
      return nil
    }

    let bounds = contentView.bounds
    guard bounds.width > 0, bounds.height > 0 else {
      return nil
    }

    contentView.layoutSubtreeIfNeeded()
    guard let bitmap = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
      return nil
    }
    contentView.cacheDisplay(in: bounds, to: bitmap)
    return bitmap.cgImage
  }

  private func nextPresentationTime(seconds: Double) -> CMTime {
    var candidate = CMTime(
      seconds: max(0, seconds),
      preferredTimescale: presentationTimeScale
    )
    if let lastPresentationTime,
      CMTimeCompare(candidate, lastPresentationTime) <= 0
    {
      candidate = CMTimeAdd(
        lastPresentationTime,
        CMTime(value: 1, timescale: presentationTimeScale)
      )
    }
    lastPresentationTime = candidate
    return candidate
  }

  private func append(cgImage: CGImage, at presentationTime: CMTime) -> Bool {
    guard let writer, let input, let adaptor,
      writer.status == .writing,
      renderWidth > 0,
      renderHeight > 0
    else {
      return false
    }

    guard let pixelBufferPool = adaptor.pixelBufferPool else {
      return false
    }

    let readyDeadline = Date().addingTimeInterval(2)
    while !input.isReadyForMoreMediaData {
      if Date() >= readyDeadline {
        return false
      }
      Thread.sleep(forTimeInterval: 0.01)
    }

    var pixelBuffer: CVPixelBuffer?
    let createStatus = CVPixelBufferPoolCreatePixelBuffer(
      nil,
      pixelBufferPool,
      &pixelBuffer
    )
    guard createStatus == kCVReturnSuccess, let pixelBuffer else {
      return false
    }

    CVPixelBufferLockBaseAddress(pixelBuffer, [])
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

    guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
      return false
    }

    guard let context = CGContext(
      data: baseAddress,
      width: renderWidth,
      height: renderHeight,
      bitsPerComponent: 8,
      bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
      space: colorSpace,
      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
        | CGImageAlphaInfo.premultipliedFirst.rawValue
    ) else {
      return false
    }

    context.interpolationQuality = .high
    context.setFillColor(NSColor.black.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))
    let drawRect: CGRect
    if cgImage.width == renderWidth && cgImage.height == renderHeight {
      drawRect = CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight)
    } else if abs(cgImage.width - renderWidth) <= 1 && abs(cgImage.height - renderHeight) <= 1 {
      drawRect = CGRect(
        x: 0,
        y: renderHeight - cgImage.height,
        width: cgImage.width,
        height: cgImage.height
      )
    } else {
      let scale = min(
        Double(renderWidth) / Double(cgImage.width),
        Double(renderHeight) / Double(cgImage.height)
      )
      let drawWidth = Double(cgImage.width) * scale
      let drawHeight = Double(cgImage.height) * scale
      drawRect = CGRect(
        x: (Double(renderWidth) - drawWidth) / 2,
        y: (Double(renderHeight) - drawHeight) / 2,
        width: drawWidth,
        height: drawHeight
      )
    }
    context.draw(cgImage, in: drawRect)

    let appended = adaptor.append(pixelBuffer, withPresentationTime: presentationTime)
    if appended {
      capturedFrameCount += 1
    }
    return appended
  }

  private static func makeWriterComponents(
    outputURL: URL,
    width: Int,
    height: Int,
    presentationTimeScale: CMTimeScale
  ) throws -> WriterComponents {
    let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    let outputSettings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: max(width * height * 8, 2_000_000),
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
      ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
    input.expectsMediaDataInRealTime = true
    input.mediaTimeScale = presentationTimeScale
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
      ]
    )

    guard writer.canAdd(input) else {
      throw FlutterCockpitRecordingError("AVAssetWriter cannot add the macOS video input.")
    }
    writer.add(input)
    return WriterComponents(writer: writer, input: input, adaptor: adaptor)
  }

  private func waitForRecordingFile(
    at outputURL: URL,
    deadline: CFTimeInterval,
    lastKnownSize: Int,
    stableSince: CFTimeInterval?,
    completion: @escaping (Bool) -> Void
  ) {
    let now = CACurrentMediaTime()
    var currentSize = 0
    if let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
      let fileSize = attributes[.size] as? NSNumber
    {
      currentSize = fileSize.intValue
    }

    var nextLastKnownSize = 0
    var nextStableSince: CFTimeInterval?
    if currentSize > 0 {
      if currentSize == lastKnownSize {
        let stableStart = stableSince ?? now
        if now - stableStart >= 0.4 || now >= deadline {
          completion(true)
          return
        }
        nextLastKnownSize = currentSize
        nextStableSince = stableStart
      } else {
        if now >= deadline {
          completion(true)
          return
        }
        nextLastKnownSize = currentSize
        nextStableSince = now
      }
    } else if now >= deadline {
      completion(false)
      return
    }

    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) { [self] in
      self.waitForRecordingFile(
        at: outputURL,
        deadline: deadline,
        lastKnownSize: nextLastKnownSize,
        stableSince: nextStableSince,
        completion: completion
      )
    }
  }

  private static func evenDimension(_ value: Int) -> Int {
    let clamped = max(value, 2)
    return clamped.isMultiple(of: 2) ? clamped : clamped + 1
  }
}

private enum FlutterCockpitRecordingStopResult {
  case completed(URL)
  case failed(String)
}

private struct FlutterCockpitRecordingError: LocalizedError {
  init(_ message: String) {
    self.message = message
  }

  let message: String

  var errorDescription: String? {
    message
  }
}
