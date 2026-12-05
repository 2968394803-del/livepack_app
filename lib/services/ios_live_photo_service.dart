import 'dart:io';
import 'package:flutter/services.dart';

class PickedIosLivePhoto {
  final File coverJpg;
  final File motionMp4;

  PickedIosLivePhoto({
    required this.coverJpg,
    required this.motionMp4,
  });
}

class IosLivePhotoService {
  // 必须与 iOS Swift 端约定完全一致的管道名称
  static const MethodChannel _channel =
      MethodChannel('com.livepack.app/live_photo');

  /// 唤起 iPhone 原生实况照片选择器，并返回已转码好的 JPG + MP4 文件
  static Future<PickedIosLivePhoto?> pickAndConvertLivePhoto() async {
    if (!Platform.isIOS) {
      throw UnsupportedError('当前仅支持在 iPhone 上从系统相册提取实况照片');
    }

    final result = await _channel.invokeMapMethod<String, dynamic>(
      'pickAndConvertLivePhoto',
    );

    if (result == null) return null; // 用户取消选择

    final jpgPath = result['jpgPath'] as String?;
    final mp4Path = result['mp4Path'] as String?;
    if (jpgPath == null || mp4Path == null) {
      throw Exception('iOS 原生返回的文件路径不完整');
    }

    return PickedIosLivePhoto(
      coverJpg: File(jpgPath),
      motionMp4: File(mp4Path),
    );
  }
}