import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'models/livepack_model.dart';
import 'services/ios_live_photo_service.dart';
import 'services/livepack_service.dart';
import 'widgets/live_photo_viewer.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LivePackApp());
}

class LivePackApp extends StatelessWidget {
  const LivePackApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LivePack 跨设备实况相册',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.amber,
        useMaterial3: true,
        brightness: Brightness.dark,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  UnpackedLivePhoto? _currentPhoto;
  String _statusText = '请选择或制作一个 .livepack 实况文件';
  bool _isLoading = false;

  Future<void> _openLivePack() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: '选择 .livepack 实况文件',
      type: FileType.any,
    );
    if (result.isEmpty || result.first.path == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在解包实况文件...';
    });

    try {
      final unpacked = await LivePackService.unpack(File(result.first.path!));
      setState(() {
        _currentPhoto = unpacked;
        _statusText = '已加载：${result.first.name}';
      });
    } catch (e) {
      setState(() => _statusText = '打开失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _createDemoLivePack() async {
    File? coverFile;
    File? videoFile;

    try {
      if (Platform.isIOS) {
        // 【iPhone 端】：唤起原生系统相册提取实况照片并自动转码
        setState(() {
          _isLoading = true;
          _statusText = '正在从相册提取并转码实况照片...';
        });
        final picked = await IosLivePhotoService.pickAndConvertLivePhoto();
        if (picked == null) {
          setState(() => _statusText = '已取消选择实况照片');
          return;
        }
        coverFile = picked.coverJpg;
        videoFile = picked.motionMp4;
      } else {
        // 【Windows / 安卓端】：手动选图 + 选视频打包测试
        final imgResult = await FilePicker.pickFiles(
          dialogTitle: '第 1 步：选择一张静态封面图（JPG/PNG）',
          type: FileType.image,
        );
        if (imgResult.isEmpty || imgResult.first.path == null) return;

        final vidResult = await FilePicker.pickFiles(
          dialogTitle: '第 2 步：选择一段短视频（MP4/MOV）',
          type: FileType.video,
        );
        if (vidResult.isEmpty || vidResult.first.path == null) return;

        coverFile = File(imgResult.first.path!);
        videoFile = File(vidResult.first.path!);

        setState(() {
          _isLoading = true;
          _statusText = '正在打包，请在弹窗中选择保存位置...';
        });
      }

      // 1. 打包成字节数据
      final zipBytes = await LivePackService.packToBytes(
        coverImage: coverFile,
        motionVideo: videoFile,
      );

      // 2. 弹出系统保存/存储框
      final Uri? saveUri = await FilePicker.saveFile(
        dialogTitle: '选择保存位置与文件名',
        fileName: 'live_${DateTime.now().millisecondsSinceEpoch}.livepack',
        bytes: zipBytes,
      );

      if (saveUri == null) {
        setState(() => _statusText = '已取消保存');
        return;
      }

      String displayPath =
          saveUri.isScheme('file') ? saveUri.toFilePath() : saveUri.toString();

      if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
        if (!displayPath.endsWith('.livepack')) {
          displayPath = '$displayPath.livepack';
        }
        final outFile = File(displayPath);
        if (!await outFile.exists() || await outFile.length() == 0) {
          await outFile.writeAsBytes(zipBytes);
        }
      }

      final unpacked = await LivePackService.unpackBytes(zipBytes);
      setState(() {
        _currentPhoto = unpacked;
        _statusText = '保存成功！位置：$displayPath';
      });
    } catch (e) {
      setState(() => _statusText = '处理失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('LivePack 跨设备实况查看器'),
        actions: [
          TextButton.icon(
            onPressed: _isLoading ? null : _createDemoLivePack,
            icon: const Icon(Icons.add_photo_alternate),
            label: Text(Platform.isIOS ? '导入实况照片' : '制作 .livepack'),
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _isLoading ? null : _openLivePack,
            icon: const Icon(Icons.folder_open),
            label: const Text('打开实况文件'),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _currentPhoto == null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.motion_photos_on, size: 72, color: Colors.amber),
                            const SizedBox(height: 16),
                            Text(_statusText, style: const TextStyle(color: Colors.white70)),
                          ],
                        ),
                      )
                    : LivePhotoViewer(photo: _currentPhoto!),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: Colors.black45,
            child: Text(
              _statusText,
              style: const TextStyle(fontSize: 12, color: Colors.white60),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}