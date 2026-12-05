import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';
import '../models/livepack_model.dart';

class LivePackService {
  /// 将静态图 + 视频打包成 .livepack 二进制字节（方便直接喂给系统“另存为”弹窗）
  static Future<Uint8List> packToBytes({
    required File coverImage,
    required File motionVideo,
  }) async {
    final archive = Archive();

    final meta = LivePackMeta(
      version: 1,
      createdAt: DateTime.now().toIso8601String(),
    );
    final metaBytes = utf8.encode(jsonEncode(meta.toJson()));
    archive.addFile(ArchiveFile('meta.json', metaBytes.length, metaBytes));

    final jpgBytes = await coverImage.readAsBytes();
    archive.addFile(ArchiveFile('cover.jpg', jpgBytes.length, jpgBytes));

    final mp4Bytes = await motionVideo.readAsBytes();
    archive.addFile(ArchiveFile('motion.mp4', mp4Bytes.length, mp4Bytes));

    final zipData = ZipEncoder().encode(archive);
    return Uint8List.fromList(zipData);
  }

  /// 从本地文件解包
  static Future<UnpackedLivePhoto> unpack(File livePackFile) async {
    final bytes = await livePackFile.readAsBytes();
    return unpackBytes(bytes);
  }

  /// 从二进制字节解包到临时目录，供播放器直接渲染
  static Future<UnpackedLivePhoto> unpackBytes(Uint8List bytes) async {
    final archive = ZipDecoder().decodeBytes(bytes);

    final tempDir = await getTemporaryDirectory();
    final extractDir = Directory(
      '${tempDir.path}${Platform.pathSeparator}livepack_${DateTime.now().millisecondsSinceEpoch}',
    );
    await extractDir.create(recursive: true);

    File? coverFile;
    File? videoFile;
    LivePackMeta? meta;

    for (final file in archive) {
      if (!file.isFile) continue;
      final content = file.content as List<int>;

      if (file.name == 'cover.jpg') {
        coverFile = File('${extractDir.path}${Platform.pathSeparator}cover.jpg');
        await coverFile.writeAsBytes(content);
      } else if (file.name == 'motion.mp4') {
        videoFile = File('${extractDir.path}${Platform.pathSeparator}motion.mp4');
        await videoFile.writeAsBytes(content);
      } else if (file.name == 'meta.json') {
        meta = LivePackMeta.fromJson(jsonDecode(utf8.decode(content)));
      }
    }

    if (coverFile == null || videoFile == null) {
      throw Exception('文件格式无效：缺少封面图或实况视频');
    }

    return UnpackedLivePhoto(
      coverImage: coverFile,
      motionVideo: videoFile,
      meta: meta ?? LivePackMeta(createdAt: ''),
    );
  }
}