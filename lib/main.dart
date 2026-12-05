import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'models/livepack_model.dart';
import 'services/html_export_service.dart';
import 'services/ios_live_photo_service.dart';
import 'services/lan_transfer_service.dart';
import 'services/livepack_service.dart';
import 'widgets/live_photo_viewer.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final String? initialPath = args.isNotEmpty ? args.first : null;
  runApp(AnyLiveApp(initialFilePath: initialPath));
}

class AnyLiveApp extends StatelessWidget {
  final String? initialFilePath;
  const AnyLiveApp({super.key, this.initialFilePath});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AnyLive',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121214),
        colorSchemeSeed: Colors.amber,
        useMaterial3: true,
      ),
      home: HomePage(initialFilePath: initialFilePath),
    );
  }
}

class HomePage extends StatefulWidget {
  final String? initialFilePath;
  const HomePage({super.key, this.initialFilePath});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  UnpackedLivePhoto? _currentPhoto;
  String _statusText = '准备就绪 · 支持实况播放与全设备互传';
  bool _isLoading = false;
  String? _receiverIp;
  String? _customOutputDir;

  @override
  void initState() {
    super.initState();
    final path = widget.initialFilePath;
    if (path != null && File(path).existsSync()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadLivePackFile(File(path));
      });
    }

    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      _startComputerReceiver();
    }
  }

  @override
  void dispose() {
    LanTransferService.stopReceiver();
    super.dispose();
  }

  Future<void> _startComputerReceiver() async {
    final ip = await LanTransferService.startReceiver(
      deviceName: Platform.isWindows ? 'Windows 电脑' : 'Mac 电脑',
      onFileReceived: (fileName, bytes) async {
        setState(() {
          _isLoading = true;
          _statusText = '收到来自手机的实况：$fileName';
        });
        try {
          final unpacked = await LivePackService.unpackBytes(bytes);
          setState(() {
            _currentPhoto = unpacked;
            _statusText = '已成功接收并显示：$fileName';
          });
        } catch (e) {
          setState(() => _statusText = '解析接收文件失败：$e');
        } finally {
          setState(() => _isLoading = false);
        }
      },
    );
    if (mounted) setState(() => _receiverIp = ip);
  }

  Future<void> _pickDefaultExportDirectory() async {
    final selectedDir = await FilePicker.getDirectoryPath(
      dialogTitle: '选择实况文件的默认导出文件夹',
    );
    if (selectedDir != null) {
      setState(() {
        _customOutputDir = selectedDir;
        _statusText = '默认导出目录已设置为：$selectedDir';
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已设置默认保存位置：$selectedDir'),
            backgroundColor: Colors.amber.shade800,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<String?> _resolveSavePath({
    required String defaultFileName,
    required String ext,
    required Uint8List bytes,
  }) async {
    if (_customOutputDir != null) {
      final safeName = defaultFileName.toLowerCase().endsWith(ext)
          ? defaultFileName
          : '$defaultFileName$ext';
      final file = File('${_customOutputDir!}${Platform.pathSeparator}$safeName');
      await file.writeAsBytes(bytes);
      return file.path;
    }

    final Uri? saveUri = await FilePicker.saveFile(
      dialogTitle: '选择保存位置',
      fileName: defaultFileName,
      bytes: bytes,
    );
    if (saveUri == null) return null;

    String displayPath =
        saveUri.isScheme('file') ? saveUri.toFilePath() : saveUri.toString();

    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      if (!displayPath.toLowerCase().endsWith(ext)) {
        displayPath = '$displayPath$ext';
      }
      final outFile = File(displayPath);
      if (!await outFile.exists() || await outFile.length() == 0) {
        await outFile.writeAsBytes(bytes);
      }
    }
    return displayPath;
  }

  Future<void> _loadLivePackFile(File file) async {
    setState(() {
      _isLoading = true;
      _statusText = '正在解包实况文件...';
    });
    try {
      final unpacked = await LivePackService.unpack(file);
      setState(() {
        _currentPhoto = unpacked;
        _statusText = '已加载：${file.uri.pathSegments.last}';
      });
    } catch (e) {
      setState(() => _statusText = '打开失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _openLivePack() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: '选择实况文件',
      type: FileType.any,
    );
    if (result.isEmpty || result.first.path == null) return;
    await _loadLivePackFile(File(result.first.path!));
  }

  Future<void> _createLivePack() async {
    File? coverFile;
    File? videoFile;

    try {
      if (Platform.isIOS) {
        setState(() {
          _isLoading = true;
          _statusText = '正在从相册提取并转码实况照片...';
        });
        final picked = await IosLivePhotoService.pickAndConvertLivePhoto();
        if (picked == null) {
          setState(() => _statusText = '已取消选择');
          return;
        }
        coverFile = picked.coverJpg;
        videoFile = picked.motionMp4;
      } else {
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
          _statusText = '正在打包实况...';
        });
      }

      final zipBytes = await LivePackService.packToBytes(
        coverImage: coverFile,
        motionVideo: videoFile,
      );

      final savePath = await _resolveSavePath(
        defaultFileName: 'anylive_${DateTime.now().millisecondsSinceEpoch}.livepack',
        ext: '.livepack',
        bytes: zipBytes,
      );

      if (savePath == null) {
        setState(() => _statusText = '已取消保存');
        return;
      }

      final unpacked = await LivePackService.unpackBytes(zipBytes);
      setState(() {
        _currentPhoto = unpacked;
        _statusText = '保存成功！位置：$savePath';
      });
    } catch (e) {
      setState(() => _statusText = '制作失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _sendToDevice() async {
    final photo = _currentPhoto;
    if (photo == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在雷达搜索同一 Wi-Fi 下的设备...';
    });

    final devices = await LanTransferService.discoverDevices();
    setState(() => _isLoading = false);

    if (!mounted) return;

    if (devices.isEmpty) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('未发现电脑设备'),
          content: const Text('请确认：\n1. 电脑与手机连接在同一个 Wi-Fi 网络下；\n2. 电脑端的 AnyLive 软件正处于打开状态。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('好的')),
          ],
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E24),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '选择投送的目标设备',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            ...devices.map(
              (device) => ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                tileColor: Colors.white.withValues(alpha: 0.05),
                leading: const Icon(Icons.laptop_chromebook, color: Colors.amber, size: 32),
                title: Text(device.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${device.ip}:${device.port}', style: const TextStyle(color: Colors.white54)),
                trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.white30),
                onTap: () async {
                  Navigator.pop(ctx);
                  setState(() {
                    _isLoading = true;
                    _statusText = '正在全速投送到 ${device.name}...';
                  });

                  final zipBytes = await LivePackService.packToBytes(
                    coverImage: photo.coverImage,
                    motionVideo: photo.motionVideo,
                  );
                  final success = await LanTransferService.sendToDevice(
                    target: device,
                    fileName: 'anylive_${DateTime.now().millisecondsSinceEpoch}.livepack',
                    fileBytes: zipBytes,
                  );

                  setState(() {
                    _isLoading = false;
                    _statusText = success
                        ? '✅ 投送成功！对方已接收并自动播放实况'
                        : '❌ 投送失败，请检查防火墙或网络设置';
                  });
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportHtml() async {
    final photo = _currentPhoto;
    if (photo == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在生成 AnyLive 网页实况 (.html)...';
    });

    try {
      final htmlBytes = await HtmlExportService.buildHtmlBytes(photo);
      final savedPath = await _resolveSavePath(
        defaultFileName: 'anylive_share_${DateTime.now().millisecondsSinceEpoch}.html',
        ext: '.html',
        bytes: htmlBytes,
      );
      setState(() {
        _statusText = savedPath == null ? '已取消导出网页' : '网页实况已导出：$savedPath';
      });
    } catch (e) {
      setState(() => _statusText = '导出失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _exportMp4() async {
    final photo = _currentPhoto;
    if (photo == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在导出实况短视频 (.mp4)...';
    });

    try {
      final mp4Bytes = await photo.motionVideo.readAsBytes();
      final savedPath = await _resolveSavePath(
        defaultFileName: 'anylive_video_${DateTime.now().millisecondsSinceEpoch}.mp4',
        ext: '.mp4',
        bytes: mp4Bytes,
      );
      setState(() {
        _statusText = savedPath == null ? '已取消导出视频' : '视频已导出：$savedPath';
      });
    } catch (e) {
      setState(() => _statusText = '导出失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasPhoto = _currentPhoto != null;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.black.withValues(alpha: 0.65),
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: Colors.amber.shade700,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.motion_photos_on, size: 20, color: Colors.black),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'AnyLive',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, letterSpacing: 0.5),
                ),
                if (_receiverIp != null)
                  Text(
                    '无线快传监听中 · $_receiverIp',
                    style: const TextStyle(fontSize: 10, color: Colors.greenAccent),
                  ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: _customOutputDir == null
                ? '设置默认导出目录'
                : '当前默认目录：$_customOutputDir',
            onPressed: _pickDefaultExportDirectory,
            icon: Icon(
              Icons.folder_special_outlined,
              color: _customOutputDir == null ? Colors.white70 : Colors.amber,
            ),
          ),
          const SizedBox(width: 4),
          FilledButton.tonalIcon(
            onPressed: _isLoading ? null : _createLivePack,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(Platform.isIOS ? '导入实况' : '制作实况'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _isLoading ? null : _openLivePack,
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: const Text('打开文件'),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.amber.shade700,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            ),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator(color: Colors.amber))
                : !hasPhoto
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(28),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.amber.withValues(alpha: 0.08),
                                border: Border.all(color: Colors.amber.withValues(alpha: 0.2)),
                              ),
                              child: const Icon(
                                Icons.motion_photos_on_outlined,
                                size: 84,
                                color: Colors.amber,
                              ),
                            ),
                            const SizedBox(height: 24),
                            const Text(
                              '把实况照片带到任何设备',
                              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _customOutputDir == null
                                  ? '点击右上角 📁 可设置默认导出目录'
                                  : '当前导出至：$_customOutputDir',
                              style: const TextStyle(fontSize: 13, color: Colors.white38),
                            ),
                          ],
                        ),
                      )
                    : LivePhotoViewer(photo: _currentPhoto!),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 20,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E24).withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.5),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, size: 16, color: Colors.white38),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _statusText,
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (hasPhoto) ...[
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: _isLoading ? null : _sendToDevice,
                      icon: const Icon(Icons.radar_outlined, size: 16),
                      label: const Text('雷达投送'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.amber.shade700,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _isLoading ? null : _exportMp4,
                      icon: const Icon(Icons.movie_outlined, size: 16),
                      label: const Text('导出视频'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: _isLoading ? null : _exportHtml,
                      icon: const Icon(Icons.language_outlined, size: 16),
                      label: const Text('导出网页'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}