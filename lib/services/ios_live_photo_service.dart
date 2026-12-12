import 'dart:io';
import 'package:flutter/services.dart';

class PickedIosLivePhoto {
  final File coverJpg;
  final File motionMp4;
  final String? originalName;

  PickedIosLivePhoto({
    required this.coverJpg,
    required this.motionMp4,
    this.originalName,
  });
}

class IosLivePhotoService {
  static const MethodChannel _channel =
      MethodChannel('com.livepack.app/live_photo');

  /// 单选提取（保持兼容）
  static Future<PickedIosLivePhoto?> pickAndConvertLivePhoto() async {
    if (!Platform.isIOS) {
      throw UnsupportedError('当前仅支持在 iPhone 上从系统相册提取实况照片');
    }

    final result = await _channel.invokeMapMethod<String, dynamic>(
      'pickAndConvertLivePhoto',
    );

    if (result == null) return null;

    final jpgPath = result['jpgPath'] as String?;
    final mp4Path = result['mp4Path'] as String?;
    if (jpgPath == null || mp4Path == null) {
      throw Exception('iOS 原生返回的文件路径不完整');
    }

    return PickedIosLivePhoto(
      coverJpg: File(jpgPath),
      motionMp4: File(mp4Path),
      originalName: result['originalName'] as String?,
    );
  }

  /// 多选批量提取实况照片
  static Future<List<PickedIosLivePhoto>> pickAndConvertLivePhotos() async {
    if (!Platform.isIOS) {
      throw UnsupportedError('当前仅支持在 iPhone 上从系统相册提取实况照片');
    }

    final rawList = await _channel.invokeListMethod<dynamic>(
      'pickAndConvertLivePhotos',
    );
    if (rawList == null || rawList.isEmpty) return [];

    final picked = <PickedIosLivePhoto>[];
    for (final item in rawList) {
      if (item is Map) {
        final jpgPath = item['jpgPath']?.toString();
        final mp4Path = item['mp4Path']?.toString();
        if (jpgPath != null && mp4Path != null) {
          picked.add(
            PickedIosLivePhoto(
              coverJpg: File(jpgPath),
              motionMp4: File(mp4Path),
              originalName: item['originalName']?.toString(),
            ),
          );
        }
      }
    }
    return picked;
  }

  /// 调用 iOS 原生相机扫描二维码
  static Future<String?> scanQrCode() async {
    if (!Platform.isIOS) {
      throw UnsupportedError('原生扫码仅支持在 iPhone 端使用');
    }
    return _channel.invokeMethod<String>('scanQrCode');
  }
}