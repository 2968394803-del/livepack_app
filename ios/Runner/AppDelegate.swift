import Flutter
import UIKit
import Photos
import PhotosUI
import AVFoundation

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

    // 注册与 Flutter 对接的 MethodChannel 管道
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LivePhotoChannel") {
      let channel = FlutterMethodChannel(
        name: "com.livepack.app/live_photo",
        binaryMessenger: registrar.messenger()
      )

      if #available(iOS 14.0, *) {
        let helper = LivePhotoPickerHelper()
        self.livePhotoHelper = helper
        channel.setMethodCallHandler { call, result in
          if call.method == "pickAndConvertLivePhoto" {
            helper.pickAndConvert(result: result)
          } else {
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

  func pickAndConvert(result: @escaping FlutterResult) {
    if pendingResult != nil {
      result(FlutterError(code: "BUSY", message: "正在处理上一张实况照片", details: nil))
      return
    }
    pendingResult = result

    DispatchQueue.main.async {
      guard let topVC = self.topViewController() else {
        self.finishWithError(code: "NO_VC", message: "无法获取当前界面")
        return
      }

      var config = PHPickerConfiguration()
      config.filter = .livePhotos // 只显示系统相册里的“实况照片”
      config.selectionLimit = 1

      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      topVC.present(picker, animated: true)
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)

    guard let itemProvider = results.first?.itemProvider else {
      finishSuccess(nil) // 用户取消选择
      return
    }

    guard itemProvider.canLoadObject(ofClass: PHLivePhoto.self) else {
      finishWithError(code: "NOT_LIVE_PHOTO", message: "所选项目不是有效的实况照片")
      return
    }

    itemProvider.loadObject(ofClass: PHLivePhoto.self) { [weak self] object, error in
      guard let self = self else { return }
      if let error = error {
        self.finishWithError(code: "LOAD_FAILED", message: error.localizedDescription)
        return
      }
      guard let livePhoto = object as? PHLivePhoto else {
        self.finishWithError(code: "LOAD_FAILED", message: "无法解析实况照片对象")
        return
      }
      self.extractAndTranscode(livePhoto: livePhoto)
    }
  }

  private func extractAndTranscode(livePhoto: PHLivePhoto) {
    let resources = PHAssetResource.assetResources(for: livePhoto)
    let photoRes = resources.first(where: { $0.type == .fullSizePhoto })
      ?? resources.first(where: { $0.type == .photo })
    let videoRes = resources.first(where: { $0.type == .fullSizePairedVideo })
      ?? resources.first(where: { $0.type == .pairedVideo })

    guard let photoResource = photoRes, let videoResource = videoRes else {
      finishWithError(code: "MISSING_RESOURCE", message: "实况照片缺少图片或伴生视频")
      return
    }

    let tempDir = FileManager.default.temporaryDirectory
    let tag = "\(Int(Date().timeIntervalSince1970 * 1000))"
    let rawPhotoUrl = tempDir.appendingPathComponent("raw_\(tag).dat")
    let rawVideoUrl = tempDir.appendingPathComponent("raw_\(tag).mov")
    let outJpgUrl = tempDir.appendingPathComponent("cover_\(tag).jpg")
    let outMp4Url = tempDir.appendingPathComponent("motion_\(tag).mp4")

    [rawPhotoUrl, rawVideoUrl, outJpgUrl, outMp4Url].forEach {
      try? FileManager.default.removeItem(at: $0)
    }

    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true // 若原片在 iCloud 中则自动下载

    // 1. 提取图片并矫正方向后保存为标准 JPG
    PHAssetResourceManager.default().writeData(
      for: photoResource,
      toFile: rawPhotoUrl,
      options: options
    ) { [weak self] photoError in
      guard let self = self else { return }
      if let photoError = photoError {
        self.finishWithError(code: "PHOTO_EXTRACT_ERR", message: photoError.localizedDescription)
        return
      }

      guard self.normalizeAndSaveJpeg(from: rawPhotoUrl, to: outJpgUrl) else {
        try? FileManager.default.removeItem(at: rawPhotoUrl)
        self.finishWithError(code: "JPG_CONVERT_ERR", message: "图片转换为 JPG 失败")
        return
      }
      try? FileManager.default.removeItem(at: rawPhotoUrl)

      // 2. 提取伴生 .mov 视频
      PHAssetResourceManager.default().writeData(
        for: videoResource,
        toFile: rawVideoUrl,
        options: options
      ) { [weak self] videoError in
        guard let self = self else { return }
        if let videoError = videoError {
          self.finishWithError(code: "VIDEO_EXTRACT_ERR", message: videoError.localizedDescription)
          return
        }

        // 3. 使用硬件编码器将 HEVC .mov 转为全平台通用的 H.264 .mp4
        let asset = AVURLAsset(url: rawVideoUrl)
        let exporter = AVAssetExportSession(
          asset: asset,
          presetName: AVAssetExportPreset1920x1080
        ) ?? AVAssetExportSession(
          asset: asset,
          presetName: AVAssetExportPresetMediumQuality
        )

        guard let exportSession = exporter else {
          try? FileManager.default.removeItem(at: rawVideoUrl)
          self.finishWithError(code: "EXPORT_INIT_ERR", message: "无法创建视频转码器")
          return
        }

        exportSession.outputURL = outMp4Url
        exportSession.outputFileType = .mp4
        exportSession.shouldOptimizeForNetworkUse = true

        exportSession.exportAsynchronously { [weak self] in
          try? FileManager.default.removeItem(at: rawVideoUrl)
          guard let self = self else { return }

          switch exportSession.status {
          case .completed:
            self.finishSuccess([
              "jpgPath": outJpgUrl.path,
              "mp4Path": outMp4Url.path,
            ])
          case .failed:
            self.finishWithError(
              code: "EXPORT_FAILED",
              message: exportSession.error?.localizedDescription ?? "视频转码失败"
            )
          case .cancelled:
            self.finishWithError(code: "EXPORT_CANCELLED", message: "视频转码被取消")
          default:
            self.finishWithError(code: "EXPORT_UNKNOWN", message: "视频转码未知错误")
          }
        }
      }
    }
  }

  /// 将图片方向摆正并输出标准 JPG（防止竖屏实况在 Windows 上横过来）
  private func normalizeAndSaveJpeg(from rawUrl: URL, to outUrl: URL) -> Bool {
    guard let image = UIImage(contentsOfFile: rawUrl.path) else { return false }
    let normalized: UIImage
    if image.imageOrientation == .up {
      normalized = image
    } else {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1.0
      let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
      normalized = renderer.image { _ in
        image.draw(in: CGRect(origin: .zero, size: image.size))
      }
    }
    guard let jpegData = normalized.jpegData(compressionQuality: 0.92) else { return false }
    do {
      try jpegData.write(to: outUrl)
      return true
    } catch {
      return false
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