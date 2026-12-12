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

      if #available(iOS 14.0, *) {
        let helper = LivePhotoPickerHelper()
        self.livePhotoHelper = helper
        channel.setMethodCallHandler { call, result in
          switch call.method {
          case "pickAndConvertLivePhoto":
            helper.pickAndConvert(multiple: false, result: result)
          case "pickAndConvertLivePhotos":
            helper.pickAndConvert(multiple: true, result: result)
          default:
            result(FlutterMethodNotImplemented)
          }
        }
      } else {
        channel.setMethodCallHandler { _, result in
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