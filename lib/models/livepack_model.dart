import 'dart:io';

class LivePackMeta {
  final int version;
  final String createdAt;
  final String coverFileName;
  final String videoFileName;
  final String? originalCoverName;
  final String? originalVideoName;
  final String? originalCoverPath;
  final String? originalVideoPath;
  final String? sourceModifiedAt;

  LivePackMeta({
    this.version = 2,
    required this.createdAt,
    this.coverFileName = 'cover.jpg',
    this.videoFileName = 'motion.mp4',
    this.originalCoverName,
    this.originalVideoName,
    this.originalCoverPath,
    this.originalVideoPath,
    this.sourceModifiedAt,
  });

  Map<String, dynamic> toJson() => {
        'version': version,
        'createdAt': createdAt,
        'coverFileName': coverFileName,
        'videoFileName': videoFileName,
        if (originalCoverName != null) 'originalCoverName': originalCoverName,
        if (originalVideoName != null) 'originalVideoName': originalVideoName,
        if (originalCoverPath != null) 'originalCoverPath': originalCoverPath,
        if (originalVideoPath != null) 'originalVideoPath': originalVideoPath,
        if (sourceModifiedAt != null) 'sourceModifiedAt': sourceModifiedAt,
      };

  factory LivePackMeta.fromJson(Map<String, dynamic> json) {
    return LivePackMeta(
      version: (json['version'] as num?)?.toInt() ?? 1,
      createdAt: json['createdAt']?.toString() ?? '',
      coverFileName: json['coverFileName']?.toString() ?? 'cover.jpg',
      videoFileName: json['videoFileName']?.toString() ?? 'motion.mp4',
      originalCoverName: json['originalCoverName']?.toString(),
      originalVideoName: json['originalVideoName']?.toString(),
      originalCoverPath: json['originalCoverPath']?.toString(),
      originalVideoPath: json['originalVideoPath']?.toString(),
      sourceModifiedAt: json['sourceModifiedAt']?.toString(),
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