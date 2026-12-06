import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import '../models/livepack_model.dart';

class LivePackService {
  static Future<Uint8List> packToBytes({
    required File coverImage,
    required File motionVideo,
  }) async {
    final archive = Archive();
    final metaBytes = utf8.encode(
      jsonEncode({'version': 1, 'createdAt': DateTime.now().toIso8601String()}),
    );
    archive.addFile(ArchiveFile('meta.json', metaBytes.length, metaBytes));

    final jpgBytes = await coverImage.readAsBytes();
    archive.addFile(ArchiveFile('cover.jpg', jpgBytes.length, jpgBytes));

    final mp4Bytes = await motionVideo.readAsBytes();
    archive.addFile(ArchiveFile('motion.mp4', mp4Bytes.length, mp4Bytes));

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
      '${tempDir.path}${Platform.pathSeparator}live_${DateTime.now().millisecondsSinceEpoch}',
    );
    await extractDir.create(recursive: true);

    File? coverFile;
    File? videoFile;

    for (final file in archive) {
      if (!file.isFile) continue;
      final content = file.content as List<int>;
      if (file.name == 'cover.jpg') {
        coverFile = File(
          '${extractDir.path}${Platform.pathSeparator}cover.jpg',
        );
        await coverFile.writeAsBytes(content);
      } else if (file.name == 'motion.mp4') {
        videoFile = File(
          '${extractDir.path}${Platform.pathSeparator}motion.mp4',
        );
        await videoFile.writeAsBytes(content);
      }
    }

    if (coverFile == null || videoFile == null) {
      throw Exception('无效的实况文件：缺少封面图或视频');
    }

    return UnpackedLivePhoto(
      coverImage: coverFile,
      motionVideo: videoFile,
      meta: LivePackMeta(createdAt: ''),
    );
  }
}
