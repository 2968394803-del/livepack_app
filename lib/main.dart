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
    final selectedDir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择默认导出文件夹',
    );
    if (selectedDir != null) {
      setState(() {
        _customOutputDir = selectedDir;
        _statusText = '默认目录已设为：$selectedDir';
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
        _currentP