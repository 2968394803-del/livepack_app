import Flutter
import UIKit
import Photos
import PhotosUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var livePhotoHelper: AnyObject?
  private var qrScannerHelper: AnyObject?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LivePhotoChannel") {
      let channel = FlutterMethodChannel(
        name: "com.livepack.app/live_photo",
        binaryMessenger: registrar.messenger()
      )

      let qrHelper = QrScannerHelper()
      self.qrScannerHelper = qrHelper

      if #available(iOS 14.0, *) {
        let helper = LivePhotoPickerHelper()
        self.livePhotoHelper = helper
        channel.setMethodCallHandler { call, result in
          switch call.method {
          case "pickAndConvertLivePhoto":
            helper.pickAndConvert(multiple: false, result: result)
          case "pickAndConvertLivePhotos":
            helper.pickAndConvert(multiple: true, result: result)
          case "scanQrCode":
            qrHelper.scanQrCode(result: result)
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      } else {
        channel.setMethodCallHandler { call, result in
          if call.method == "scanQrCode" {
            qrHelper.scanQrCode(result: result)
          } else {
            result(FlutterError(
              code: "UNSUPPORTED_IOS",
              message: "需要 iOS 14.0 及以上系统",
              details: nil
            ))
          }
        }
      }
    }
  }
}

private class QrScannerHelper: NSObject {
  private var pendingResult: FlutterResult?

  func scanQrCode(result: @escaping FlutterResult) {
    if pendingResult != nil {
      result(FlutterError(code: "BUSY", message: "扫码界面已打开", details: nil))
      return
    }
    guard AVCaptureDevice.default(for: .video) != nil else {
      result(FlutterError(code: "NO_CAMERA", message: "当前设备没有可用摄像头", details: nil))
      return
    }

    pendingResult = result
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    switch status {
    case .authorized:
      presentScanner()
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self = self else { return }
          if granted {
            self.presentScanner()
          } else {
            self.finishWithError(code: "CAMERA_DENIED", message: "请在系统设置中允许 AnyLive 访问相机")
          }
        }
      }
    default:
      finishWithError(code: "CAMERA_DENIED", message: "请在系统设置中允许 AnyLive 访问相机")
    }
  }

  private func presentScanner() {
    DispatchQueue.main.async {
      guard let topVC = self.topViewController() else {
        self.finishWithError(code: "NO_VC", message: "无法打开扫码界面")
        return
      }
      let scannerVC = QrScannerViewController()
      scannerVC.modalPresentationStyle = .fullScreen
      scannerVC.onResult = { [weak self] code in
        self?.finishSuccess(code)
      }
      topVC.present(scannerVC, animated: true)
    }
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let keyWindow = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
    var top = keyWindow?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func finishSuccess(_ value: String?) {
    DispatchQueue.main.async {
      self.pendingResult?(value)
      self.pendingResult = nil
    }
  }

  private func finishWithError(code: String, message: String) {
    DispatchQueue.main.async {
      self.pendingResult?(FlutterError(code: code, message: message, details: nil))
      self.pendingResult = nil
    }
  }
}

private class QrScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  var onResult: ((String?) -> Void)?

  private let captureSession = AVCaptureSession()
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private let sessionQueue = DispatchQueue(label: "com.livepack.qr.session")
  private var hasDelivered = false
  private let torchButton = UIButton(type: .system)
  private var isTorchOn = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    setupCamera()
    setupOverlay()
  }

  private func setupCamera() {
    guard let videoDevice = AVCaptureDevice.default(for: .video),
          let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
          captureSession.canAddInput(videoInput) else {
      deliverAndDismiss(nil)
      return
    }
    captureSession.addInput(videoInput)

    let metadataOutput = AVCaptureMetadataOutput()
    guard captureSession.canAddOutput(metadataOutput) else {
      deliverAndDismiss(nil)
      return
    }
    captureSession.addOutput(metadataOutput)
    metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
    metadataOutput.metadataObjectTypes = [.qr]

    let layer = AVCaptureVideoPreviewLayer(session: captureSession)
    layer.videoGravity = .resizeAspectFill
    layer.frame = view.bounds
    view.layer.addSublayer(layer)
    previewLayer = layer

    sessionQueue.async { [weak self] in
      self?.captureSession.startRunning()
    }
  }

  private func setupOverlay() {
    let boxSize: CGFloat = 240
    let overlay = UIView(frame: view.bounds)
    overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    overlay.backgroundColor = .clear
    view.addSubview(overlay)

    let path = UIBezierPath(rect: view.bounds)
    let cutoutRect = CGRect(
      x: (view.bounds.width - boxSize) / 2,
      y: (view.bounds.height - boxSize) / 2 - 20,
      width: boxSize,
      height: boxSize
    )
    path.append(UIBezierPath(roundedRect: cutoutRect, cornerRadius: 20))
    path.usesEvenOddFillRule = true

    let maskLayer = CAShapeLayer()
    maskLayer.path = path.cgPath
    maskLayer.fillRule = .evenOdd
    maskLayer.fillColor = UIColor.black.withAlphaComponent(0.58).cgColor
    overlay.layer.addSublayer(maskLayer)

    let borderView = UIView(frame: cutoutRect)
    borderView.layer.cornerRadius = 20
    borderView.layer.borderWidth = 2.5
    borderView.layer.borderColor = UIColor(red: 0.96, green: 0.72, blue: 0.18, alpha: 1.0).cgColor
    borderView.isUserInteractionEnabled = false
    overlay.addSubview(borderView)

    let tipLabel = UILabel()
    tipLabel.text = "对准 AnyLive 收件码或分享二维码"
    tipLabel.textColor = .white
    tipLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    tipLabel.textAlignment = .center
    tipLabel.frame = CGRect(x: 24, y: cutoutRect.maxY + 22, width: view.bounds.width - 48, height: 24)
    overlay.addSubview(tipLabel)

    let closeBtn = UIButton(type: .system)
    closeBtn.setTitle("关闭", for: .normal)
    closeBtn.setTitleColor(.white, for: .normal)
    closeBtn.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
    closeBtn.backgroundColor = UIColor.black.withAlphaComponent(0.5)
    closeBtn.layer.cornerRadius = 18
    closeBtn.frame = CGRect(x: 20, y: 56, width: 72, height: 36)
    closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
    overlay.addSubview(closeBtn)

    if let dev = AVCaptureDevice.default(for: .video), dev.hasTorch {
      torchButton.setTitle("手电筒", for: .normal)
      torchButton.setTitleColor(.white, for: .normal)
      torchButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
      torchButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
      torchButton.layer.cornerRadius = 18
      torchButton.frame = CGRect(x: view.bounds.width - 98, y: 56, width: 78, height: 36)
      torchButton.addTarget(self, action: #selector(toggleTorch), for: .touchUpInside)
      overlay.addSubview(torchButton)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer?.frame = view.bounds
  }

  @objc private func closeTapped() {
    deliverAndDismiss(nil)
  }

  @objc private func toggleTorch() {
    guard let dev = AVCaptureDevice.default(for: .video), dev.hasTorch else { return }
    try? dev.lockForConfiguration()
    isTorchOn.toggle()
    dev.torchMode = isTorchOn ? .on : .off
    dev.unlockForConfiguration()
    torchButton.setTitle(isTorchOn ? "关灯" : "手电筒", for: .normal)
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard !hasDelivered,
          let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
          let code = obj.stringValue,
          !code.isEmpty else {
      return
    }
    let generator = UIImpactFeedbackGenerator(style: .medium)
    generator.impactOccurred()
    deliverAndDismiss(code)
  }

  private func deliverAndDismiss(_ value: String?) {
    guard !hasDelivered else { return }
    hasDelivered = true
    sessionQueue.async { [weak self] in
      if self?.captureSession.isRunning == true {
        self?.captureSession.stopRunning()
      }
    }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.dismiss(animated: true) {
        self.onResult?(value)
      }
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    if isBeingDismissed && !hasDelivered {
      hasDelivered = true
      sessionQueue.async { [weak self] in
        if self?.captureSession.isRunning == true {
          self?.captureSession.stopRunning()
        }
      }
      onResult?(nil)
    }
  }
}

@available(iOS 14.0, *)
private class LivePhotoPickerHelper: NSObject, PHPickerViewControllerDelegate {
  private var pendingResult: FlutterResult?
  private var isMultipleMode = false

  private enum LivePhotoError: LocalizedError {
    case message(String)
    var errorDescription: String? {
      switch self {
      case .message(let text): return text
      }
    }
  }

  func pickAndConvert(multiple: Bool, result: @escaping FlutterResult) {
    if pendingResult != nil {
      result(FlutterError(code: "BUSY", message: "正在处理上一批实况照片", details: nil))
      return
    }
    pendingResult = result
    isMultipleMode = multiple

    DispatchQueue.main.async {
      guard let topVC = self.topViewController() else {
        self.finishWithError(code: "NO_VC", message: "无法获取当前界面")
        return
      }

      var config = PHPickerConfiguration()
      config.filter = .livePhotos
      config.selectionLimit = multiple ? 0 : 1

      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      topVC.present(picker, animated: true)
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)

    if results.isEmpty {
      finishSuccess(isMultipleMode ? [] : nil)
      return
    }

    processResultsSequentially(
      results: results,
      index: 0,
      collected: [],
      lastError: nil
    )
  }

  private func processResultsSequentially(
    results: [PHPickerResult],
    index: Int,
    collected: [[String: String]],
    lastError: Error?
  ) {
    if index >= results.count {
      if isMultipleMode {
        if collected.isEmpty, let err = lastError {
          finishWithError(code: "LOAD_FAILED", message: err.localizedDescription)
        } else {
          finishSuccess(collected)
        }
      } else {
        if let first = collected.first {
          finishSuccess(first)
        } else {
          finishWithError(
            code: "LOAD_FAILED",
            message: lastError?.localizedDescription ?? "无法解析实况照片"
          )
        }
      }
      return
    }

    let itemProvider = results[index].itemProvider
    guard itemProvider.canLoadObject(ofClass: PHLivePhoto.self) else {
      let err = LivePhotoError.message("所选项目不是有效的实况照片")
      processResultsSequentially(
        results: results,
        index: index + 1,
        collected: collected,
        lastError: err
      )
      return
    }

    itemProvider.loadObject(ofClass: PHLivePhoto.self) { [weak self] object, error in
      guard let self = self else { return }
      if let error = error {
        self.processResultsSequentially(
          results: results,
          index: index + 1,
          collected: collected,
          lastError: error
        )
        return
      }
      guard let livePhoto = object as? PHLivePhoto else {
        let err = LivePhotoError.message("无法解析实况照片对象")
        self.processResultsSequentially(
          results: results,
          index: index + 1,
          collected: collected,
          lastError: err
        )
        return
      }

      let tag = "\(Int(Date().timeIntervalSince1970 * 1000))_\(index)"
      self.extractLosslessPreservingMetadata(livePhoto: livePhoto, tag: tag) { outcome in
        var nextCollected = collected
        var nextErr = lastError
        switch outcome {
        case .success(let dict):
          nextCollected.append(dict)
        case .failure(let err):
          nextErr = err
        }
        self.processResultsSequentially(
          results: results,
          index: index + 1,
          collected: nextCollected,
          lastError: nextErr
        )
      }
    }
  }

  private func extractLosslessPreservingMetadata(
    livePhoto: PHLivePhoto,
    tag: String,
    completion: @escaping (Result<[String: String], Error>) -> Void
  ) {
    let resources = PHAssetResource.assetResources(for: livePhoto)
    let photoRes = resources.first(where: { $0.type == .fullSizePhoto })
      ?? resources.first(where: { $0.type == .photo })
    let videoRes = resources.first(where: { $0.type == .fullSizePairedVideo })
      ?? resources.first(where: { $0.type == .pairedVideo })

    guard let photoResource = photoRes, let videoResource = videoRes else {
      completion(.failure(LivePhotoError.message("实况照片缺少图片或伴生视频")))
      return
    }

    let originalStem = URL(fileURLWithPath: photoResource.originalFilename)
      .deletingPathExtension()
      .lastPathComponent

    let tempDir = FileManager.default.temporaryDirectory
    let rawPhotoUrl = tempDir.appendingPathComponent("raw_\(tag).dat")
    let rawVideoUrl = tempDir.appendingPathComponent("raw_\(tag).mov")
    let outJpgUrl = tempDir.appendingPathComponent("cover_\(tag).jpg")
    let outMp4Url = tempDir.appendingPathComponent("motion_\(tag).mp4")

    [rawPhotoUrl, rawVideoUrl, outJpgUrl, outMp4Url].forEach {
      try? FileManager.default.removeItem(at: $0)
    }

    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true

    PHAssetResourceManager.default().writeData(
      for: photoResource,
      toFile: rawPhotoUrl,
      options: options
    ) { [weak self] photoError in
      guard let self = self else { return }
      if let photoError = photoError {
        completion(.failure(photoError))
        return
      }

      guard self.saveJpegPreservingMetadata(from: rawPhotoUrl, to: outJpgUrl) else {
        try? FileManager.default.removeItem(at: rawPhotoUrl)
        completion(.failure(LivePhotoError.message("提取无损封面图片失败")))
        return
      }
      try? FileManager.default.removeItem(at: rawPhotoUrl)

      PHAssetResourceManager.default().writeData(
        for: videoResource,
        toFile: rawVideoUrl,
        options: options
      ) { videoError in
        if let videoError = videoError {
          completion(.failure(videoError))
          return
        }

        let asset = AVURLAsset(url: rawVideoUrl)
        let isH264 = asset.tracks(withMediaType: .video).contains { track in
          track.formatDescriptions.contains { desc in
            let formatDesc = desc as! CMFormatDescription
            return CMFormatDescriptionGetMediaSubType(formatDesc) == kCMVideoCodecType_H264
          }
        }

        let preferredPreset = isH264
          ? AVAssetExportPresetPassthrough
          : AVAssetExportPresetHighestQuality

        let exporter = AVAssetExportSession(
          asset: asset,
          presetName: preferredPreset
        ) ?? AVAssetExportSession(
          asset: asset,
          presetName: AVAssetExportPresetHighestQuality
        )

        guard let exportSession = exporter else {
          try? FileManager.default.removeItem(at: rawVideoUrl)
          completion(.failure(LivePhotoError.message("无法创建视频导出器")))
          return
        }

        exportSession.outputURL = outMp4Url
        exportSession.outputFileType = .mp4
        exportSession.shouldOptimizeForNetworkUse = true
        exportSession.metadata = asset.metadata

        exportSession.exportAsynchronously {
          try? FileManager.default.removeItem(at: rawVideoUrl)

          switch exportSession.status {
          case .completed:
            completion(.success([
              "jpgPath": outJpgUrl.path,
              "mp4Path": outMp4Url.path,
              "originalName": originalStem,
            ]))
          case .failed:
            completion(.failure(
              exportSession.error ?? LivePhotoError.message("视频导出失败")
            ))
          case .cancelled:
            completion(.failure(LivePhotoError.message("视频导出被取消")))
          default:
            completion(.failure(LivePhotoError.message("视频导出未知错误")))
          }
        }
      }
    }
  }

  private func saveJpegPreservingMetadata(from rawUrl: URL, to outUrl: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(rawUrl as CFURL, nil) else {
      return false
    }

    if let sourceType = CGImageSourceGetType(source) as String?,
       sourceType == UTType.jpeg.identifier {
      do {
        try FileManager.default.copyItem(at: rawUrl, to: outUrl)
        return true
      } catch {
        return false
      }
    }

    guard let destination = CGImageDestinationCreateWithURL(
      outUrl as CFURL,
      UTType.jpeg.identifier as CFString,
      1,
      nil
    ) else {
      return false
    }

    let options: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: 1.0,
    ]
    CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
    return CGImageDestinationFinalize(destination)
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let keyWindow = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
    var top = keyWindow?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func finishSuccess(_ value: Any?) {
    DispatchQueue.main.async {
      self.pendingResult?(value)
      self.pendingResult = nil
    }
  }

  private func finishWithError(code: String, message: String) {
    DispatchQueue.main.async {
      self.pendingResult?(FlutterError(code: code, message: message, details: nil))
      self.pendingResult = nil
    }
  }
}