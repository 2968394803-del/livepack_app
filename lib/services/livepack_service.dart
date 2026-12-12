import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import '../models/livepack_model.dart';

class LivePackService {
  static String _extOf(File file, String fallback) {
    final name = file.uri.pathSegments.last;
    final dot = name.lastIndexOf('.');
    if (dot != -1 && dot < name.length - 1) {
      return name.substring(dot).toLowerCase();
    }
    return fallback;
  }

  static Future<Uint8List> packToBytes({
    required File coverImage,
    required File motionVideo,
    String? originalCoverName,
    String? originalVideoName,
    String? originalCoverPath,
    String? originalVideoPath,
    String? sourceModifiedAt,
  }) async {
    final archive = Archive();

    final coverExt = _extOf(coverImage, '.jpg');
    final videoExt = _extOf(motionVideo, '.mp4');
    final coverFileName = 'cover$coverExt';
    final videoFileName = 'motion$videoExt';

    String? resolvedModified = sourceModifiedAt;
    if (resolvedModified == null) {
      try {
        resolvedModified = coverImage.lastModifiedSync().toIso8601String();
      } catch (_) {}
    }

    final meta = LivePackMeta(
      version: 2,
      createdAt: DateTime.now().toIso8601String(),
      coverFileName: coverFileName,
      videoFileName: videoFileName,
      originalCoverName:
          originalCoverName ?? coverImage.uri.pathSegments.last,
      originalVideoName:
          originalVideoName ?? motionVideo.uri.pathSegments.last,
      originalCoverPath: originalCoverPath,
      originalVideoPath: originalVideoPath,
      sourceModifiedAt: resolvedModified,
    );

    final metaBytes = utf8.encode(jsonEncode(meta.toJson()));
    archive.addFile(ArchiveFile('meta.json', metaBytes.length, metaBytes));

    final jpgBytes = await coverImage.readAsBytes();
    archive.addFile(ArchiveFile(coverFileName, jpgBytes.length, jpgBytes));

    final mp4Bytes = await motionVideo.readAsBytes();
    archive.addFile(ArchiveFile(videoFileName, mp4Bytes.length, mp4Bytes));

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  static Future<UnpackedLivePhoto> unpack(File livePackFile) async {
    return unpackBytes(await livePackFile.readAsBytes());
  }

  static Future<UnpackedLivePhoto> unpackBytes(Uint8List bytes) async {
    final archive = ZipDecoder().decodeBytes(bytes);
    final tempDir = await getTemporaryDirectory();
    final extractDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}live_${DateTime.now().microsecondsSinceEpoch}',
    );
    await extractDir.create(recursive: true);

    LivePackMeta meta = LivePackMeta(createdAt: '');
    for (final file in archive) {
      if (file.isFile && file.name == 'meta.json') {
        try {
          final content = file.content as List<int>;
          final jsonMap =
              jsonDecode(utf8.decode(content)) as Map<String, dynamic>;
          meta = LivePackMeta.fromJson(jsonMap);
        } catch (_) {}
        break;
      }
    }

    File? coverFile;
    File? videoFile;

    for (final file in archive) {
      if (!file.isFile) continue;
      final content = file.content as List<int>;

      if (file.name == meta.coverFileName || file.name.startsWith('cover.')) {
        final safeName = file.name.split(RegExp(r'[/\\]')).last;
        coverFile = File('${extractDir.path}${Platform.pathSeparator}$safeName');
        await coverFile.writeAsBytes(content);
      } else if (file.name == meta.videoFileName ||
          file.name.startsWith('motion.')) {
        final safeName = file.name.split(RegExp(r'[/\\]')).last;
        videoFile = File('${extractDir.path}${Platform.pathSeparator}$safeName');
        await videoFile.writeAsBytes(content);
      }
    }

    if (coverFile == null || videoFile == null) {
      throw Exception('无效的实况文件：缺少封面图或视频');
    }

    final srcMod = meta.sourceModifiedAt != null
        ? DateTime.tryParse(meta.sourceModifiedAt!)
        : null;
    if (srcMod != null) {
      try {
        await coverFile.setLastModified(srcMod);
        await videoFile.setLastModified(srcMod);
      } catch (_) {}
    }

    return UnpackedLivePhoto(
      coverImage: coverFile,
      motionVideo: videoFile,
      meta: meta,
    );
  }
}