import 'dart:io';

class LivePackMeta {
  final int version;
  final String createdAt;

  LivePackMeta({
    this.version = 1,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'version': version,
        'createdAt': createdAt,
      };

  factory LivePackMeta.fromJson(Map<String, dynamic> json) {
    return LivePackMeta(
      version: json['version'] ?? 1,
      createdAt: json['createdAt'] ?? '',
    );
  }
}

class UnpackedLivePhoto {
  final File coverImage;
  final File motionVideo;
  final LivePackMeta meta;

  UnpackedLivePhoto({
    required this.coverImage,
    required this.motionVideo,
    required this.meta,
  });
}