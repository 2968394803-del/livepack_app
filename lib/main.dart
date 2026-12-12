import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'models/livepack_model.dart';
import 'services/history_service.dart';
import 'services/html_export_service.dart';
import 'services/ios_live_photo_service.dart';
import 'services/lan_transfer_service.dart';
import 'services/livepack_service.dart';
import 'widgets/floating_pill_nav_bar.dart';
import 'widgets/liquid_glass.dart';
import 'widgets/live_photo_viewer.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final String? initialPath = args.isNotEmpty ? args.first : null;
  final settings = await HistoryService.loadSettings();
  final historyDir = await HistoryService.resolveActiveHistoryDir(settings);
  final historyItems = await HistoryService.loadHistory(historyDir);

  runApp(
    AnyLiveApp(
      initialFilePath: initialPath,
      initialSettings: settings,
      initialHistoryDir: historyDir,
      initialHistoryItems: historyItems,
    ),
  );
}

class AnyLiveApp extends StatefulWidget {
  final String? initialFilePath;
  final AppSettingsData initialSettings;
  final String initialHistoryDir;
  final List<HistoryEntry> initialHistoryItems;

  const AnyLiveApp({
    super.key,
    this.initialFilePath,
    required this.initialSettings,
    required this.initialHistoryDir,
    required this.initialHistoryItems,
  });

  @override
  State<AnyLiveApp> createState() => _AnyLiveAppState();
}

class _AnyLiveAppState extends State<AnyLiveApp> {
  late bool _isDarkMode;

  @override
  void initState() {
    super.initState();
    _isDarkMode = widget.initialSettings.isDarkMode;
  }

  void _toggleTheme() {
    setState(() => _isDarkMode = !_isDarkMode);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AnyLive',
      debugShowCheckedModeBanner: false,
      themeMode: _isDarkMode ? ThemeMode.dark : ThemeMode.light,
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: const Color(0xFFEFF3F2),
        colorSchemeSeed: const Color(0xFF235347),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0E1014),
        colorSchemeSeed: const Color(0xFFF5B82E),
        useMaterial3: true,
      ),
      home: HomePage(
        initialFilePath: widget.initialFilePath,
        initialSettings: widget.initialSettings,
        initialHistoryDir: widget.initialHistoryDir,
        initialHistoryItems: widget.initialHistoryItems,
        isDarkMode: _isDarkMode,
        onToggleTheme: _toggleTheme,
      ),
    );
  }
}

class _MediaPair {
  final File coverFile;
  final File videoFile;
  final String suggestedName;
  final bool fromIosPhotos;

  const _MediaPair({
    required this.coverFile,
    required this.videoFile,
    required this.suggestedName,
    this.fromIosPhotos = false,
  });
}

class _BatchPreviewItem {
  final String name;
  final String displayPath;
  final String openPath;
  final UnpackedLivePhoto photo;

  const _BatchPreviewItem({
    required this.name,
    required this.displayPath,
    required this.openPath,
    required this.photo,
  });
}

class HomePage extends StatefulWidget {
  final String? initialFilePath;
  final AppSettingsData initialSettings;
  final String initialHistoryDir;
  final List<HistoryEntry> initialHistoryItems;
  final bool isDarkMode;
  final VoidCallback onToggleTheme;

  const HomePage({
    super.key,
    this.initialFilePath,
    required this.initialSettings,
    required this.initialHistoryDir,
    required this.initialHistoryItems,
    required this.isDarkMode,
    required this.onToggleTheme,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final List<_BatchPreviewItem> _previewQueue = [];
  int _selectedPreviewIndex = 0;
  bool _isLivePlaying = false;

  UnpackedLivePhoto? get _currentPhoto =>
      _previewQueue.isNotEmpty &&
          _selectedPreviewIndex >= 0 &&
          _selectedPreviewIndex < _previewQueue.length
      ? _previewQueue[_selectedPreviewIndex].photo
      : null;

  String _statusText = '准备就绪 · 随时互传';
  bool _isLoading = false;
  String? _receiverIp;
  String _lastManualIp = '';

  late AppSettingsData _settings;
  late String _historyDirPath;
  late List<HistoryEntry> _historyList;

  int _currentNavIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _settings = widget.initialSettings;
    _historyDirPath = widget.initialHistoryDir;
    _historyList = List.of(widget.initialHistoryItems);

    final path = widget.initialFilePath;
    if (path != null && File(path).existsSync()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadLivePackFile(File(path));
      });
    }

    _startLanReceiver();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Platform.isIOS || Platform.isAndroid) {
      if (state == AppLifecycleState.resumed) {
        _startLanReceiver();
      } else if (state == AppLifecycleState.paused) {
        LanTransferService.stopReceiver();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    LanTransferService.stopReceiver();
    super.dispose();
  }

  Future<void> _updateSettings(AppSettingsData next) async {
    _settings = next;
    await HistoryService.saveSettings(next);
  }

  Future<void> _handleToggleTheme() async {
    widget.onToggleTheme();
    await _updateSettings(_settings.copyWith(isDarkMode: !widget.isDarkMode));
  }

  void _setSinglePreview(_BatchPreviewItem item) {
    final existingIdx = _previewQueue.indexWhere(
      (e) => e.openPath == item.openPath,
    );
    if (existingIdx != -1) {
      _previewQueue[existingIdx] = item;
      _selectedPreviewIndex = existingIdx;
    } else {
      _previewQueue.insert(0, item);
      _selectedPreviewIndex = 0;
    }
  }

  Future<void> _addOrUpdateHistory({
    required String name,
    required String displayPath,
    required String openPath,
  }) async {
    final now = DateTime.now().toIso8601String();
    final existingIdx = _historyList.indexWhere((e) => e.openPath == openPath);
    if (existingIdx != -1) {
      final existing = _historyList.removeAt(existingIdx);
      _historyList.insert(
        0,
        existing.copyWith(name: name, displayPath: displayPath, createdAt: now),
      );
    } else {
      _historyList.insert(
        0,
        HistoryEntry(
          id: '${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          displayPath: displayPath,
          openPath: openPath,
          createdAt: now,
        ),
      );
    }
    if (mounted) setState(() {});
    await HistoryService.saveHistory(_historyDirPath, _historyList);
  }

  Future<void> _deleteHistoryItem(int index) async {
    final item = _historyList[index];
    setState(() => _historyList.removeAt(index));
    await HistoryService.deleteManagedFileIfInside(item, _historyDirPath);
    await HistoryService.saveHistory(_historyDirPath, _historyList);
  }

  Future<void> _clearAllHistory() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空历史记录'),
        content: const Text('确定清空所有历史记录吗？（由应用缓存的实况副本会一并清理，你自行导出的外部文件不受影响）'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    final copy = List.of(_historyList);
    setState(() => _historyList.clear());
    for (final item in copy) {
      await HistoryService.deleteManagedFileIfInside(item, _historyDirPath);
    }
    await HistoryService.saveHistory(_historyDirPath, _historyList);
  }

  Future<void> _pickHistoryDirectory() async {
    final Uri? selectedUri = await FilePicker.pickDirectory(
      dialogTitle: '选择历史记录存放位置',
    );
    if (selectedUri == null || !mounted) return;

    if (!selectedUri.isScheme('file')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该系统目录不支持直接写入，请选择本地文件夹')),
      );
      return;
    }

    final newDirPath = selectedUri.toFilePath();
    if (newDirPath == _historyDirPath) return;

    setState(() => _isLoading = true);
    try {
      final result = await HistoryService.changeHistoryDirectory(
        oldDirPath: _historyDirPath,
        newDirPath: newDirPath,
        currentItems: _historyList,
      );
      if (!mounted) return;
      _historyDirPath = newDirPath;
      _historyList = result.updatedItems;
      await _updateSettings(_settings.copyWith(historyDir: newDirPath));
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('历史存放位置已更新，已迁移 ${result.migratedCount} 份实况文件'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('设置失败，该文件夹可能没有写入权限：$e')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _resetHistoryDirectoryToDefault() async {
    final defaultDir = await HistoryService.getDefaultHistoryDir();
    if (defaultDir.path == _historyDirPath || !mounted) return;

    setState(() => _isLoading = true);
    try {
      final result = await HistoryService.changeHistoryDirectory(
        oldDirPath: _historyDirPath,
        newDirPath: defaultDir.path,
        currentItems: _historyList,
      );
      if (!mounted) return;
      _historyDirPath = defaultDir.path;
      _historyList = result.updatedItems;
      await _updateSettings(_settings.copyWith(clearHistoryDir: true));
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已恢复默认历史记录存放位置'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('恢复失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _startLanReceiver() async {
    final ip = await LanTransferService.startReceiver(
      deviceName: _settings.deviceName,
      onFileReceived: (fileName, bytes) async {
        if (!mounted) return;
        setState(() {
          _isLoading = true;
          _statusText = '收到实况：$fileName';
        });
        try {
          final unpacked = await LivePackService.unpackBytes(bytes);
          final cachedPath = await HistoryService.saveLivePackCopy(
            historyDirPath: _historyDirPath,
            fileName: fileName,
            bytes: bytes,
          );
          if (!mounted) return;
          await _addOrUpdateHistory(
            name: fileName,
            displayPath: cachedPath,
            openPath: cachedPath,
          );
          if (!mounted) return;
          setState(() {
            _setSinglePreview(
              _BatchPreviewItem(
                name: fileName,
                displayPath: cachedPath,
                openPath: cachedPath,
                photo: unpacked,
              ),
            );
            _currentNavIndex = 0;
            _statusText = '已接收：$fileName';
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('收到来自局域网的实况：$fileName'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        } catch (e) {
          if (!mounted) return;
          setState(() => _statusText = '解析失败：$e');
        } finally {
          if (mounted) {
            setState(() => _isLoading = false);
          }
        }
      },
    );
    if (mounted) setState(() => _receiverIp = ip);
  }

  Future<void> _pickDefaultExportDirectory() async {
    final Uri? selectedUri = await FilePicker.pickDirectory(
      dialogTitle: '选择默认导出文件夹',
    );
    if (selectedUri == null || !mounted) return;

    if (!selectedUri.isScheme('file')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前系统目录为虚拟 URI，保存时将使用系统保存弹窗')),
      );
      return;
    }

    final selectedDir = selectedUri.toFilePath();
    await _updateSettings(_settings.copyWith(customOutputDir: selectedDir));
    if (!mounted) return;
    setState(() {
      _statusText = '默认导出目录：$selectedDir';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已设置默认保存位置：$selectedDir'),
        backgroundColor: widget.isDarkMode
            ? Colors.amber.shade800
            : const Color(0xFF235347),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _editDeviceName() async {
    final controller = TextEditingController(text: _settings.deviceName);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义设备名称'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: '请输入新的设备名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isNotEmpty) {
                await _updateSettings(_settings.copyWith(deviceName: newName));
                if (mounted) setState(() {});
                _startLanReceiver();
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  Future<String?> _resolveSavePath({
    required String defaultFileName,
    required String ext,
    required Uint8List bytes,
    String? overrideOutputDir,
  }) async {
    final targetDir = overrideOutputDir ?? _settings.customOutputDir;
    if (targetDir != null) {
      final dir = Directory(targetDir);
      await dir.create(recursive: true);
      final safeName = defaultFileName.toLowerCase().endsWith(ext)
          ? defaultFileName
          : '$defaultFileName$ext';
      var file = File('${dir.path}${Platform.pathSeparator}$safeName');
      if (await file.exists()) {
        final stem = safeName.substring(0, safeName.length - ext.length);
        file = File(
          '${dir.path}${Platform.pathSeparator}${stem}_${DateTime.now().millisecondsSinceEpoch}$ext',
        );
      }
      await file.writeAsBytes(bytes);
      return file.path;
    }

    final Uri? saveUri = await FilePicker.saveFile(
      dialogTitle: '选择保存位置',
      fileName: defaultFileName,
      bytes: bytes,
    );
    if (saveUri == null) return null;

    String displayPath = saveUri.isScheme('file')
        ? saveUri.toFilePath()
        : saveUri.toString();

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
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _statusText = '正在解包...';
    });
    try {
      final bytes = await file.readAsBytes();
      final unpacked = await LivePackService.unpackBytes(bytes);
      if (!mounted) return;

      final fileName = file.uri.pathSegments.last;
      final openPath = HistoryService.isInsideDir(file.path, _historyDirPath)
          ? file.path
          : await HistoryService.saveLivePackCopy(
              historyDirPath: _historyDirPath,
              fileName: fileName,
              bytes: bytes,
            );

      await _addOrUpdateHistory(
        name: fileName,
        displayPath: file.path,
        openPath: openPath,
      );
      if (!mounted) return;
      setState(() {
        _setSinglePreview(
          _BatchPreviewItem(
            name: fileName,
            displayPath: file.path,
            openPath: openPath,
            photo: unpacked,
          ),
        );
        _currentNavIndex = 0;
        _statusText = '已加载：$fileName';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '打开失败：请确认是有效的 .livepack 文件 ($e)');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _openLivePack() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: '选择实况文件（支持多选）',
      type: FileType.any,
    );
    final files = result
        .where((e) => e.path != null)
        .map((e) => File(e.path!))
        .toList();
    if (files.isEmpty || !mounted) return;

    if (files.length == 1) {
      await _loadLivePackFile(files.first);
      return;
    }

    setState(() {
      _isLoading = true;
      _statusText = '正在批量打开 ${files.length} 个实况文件...';
    });

    final loadedItems = <_BatchPreviewItem>[];
    int failedCount = 0;
    for (final file in files) {
      try {
        final bytes = await file.readAsBytes();
        final unpacked = await LivePackService.unpackBytes(bytes);
        final fileName = file.uri.pathSegments.last;
        final openPath = HistoryService.isInsideDir(file.path, _historyDirPath)
            ? file.path
            : await HistoryService.saveLivePackCopy(
                historyDirPath: _historyDirPath,
                fileName: fileName,
                bytes: bytes,
              );
        await _addOrUpdateHistory(
          name: fileName,
          displayPath: file.path,
          openPath: openPath,
        );
        loadedItems.add(
          _BatchPreviewItem(
            name: fileName,
            displayPath: file.path,
            openPath: openPath,
            photo: unpacked,
          ),
        );
      } catch (_) {
        failedCount++;
      }
    }

    if (!mounted) return;
    setState(() {
      _isLoading = false;
      if (loadedItems.isNotEmpty) {
        _previewQueue
          ..clear()
          ..addAll(loadedItems);
        _selectedPreviewIndex = 0;
        _currentNavIndex = 0;
        _statusText = failedCount > 0
            ? '已加载 ${loadedItems.length} 个实况（$failedCount 个无效文件跳过）'
            : '已加载 ${loadedItems.length} 个实况文件，可在底部切换预览';
      } else {
        _statusText = '打开失败：所选文件不是有效的 .livepack 格式';
      }
    });
  }

  String _fileStem(File file) {
    final name = file.uri.pathSegments.last;
    final dot = name.lastIndexOf('.');
    return (dot > 0 ? name.substring(0, dot) : name).toLowerCase();
  }

  List<_MediaPair> _pairDesktopMedia(List<File> images, List<File> videos) {
    final pairs = <_MediaPair>[];
    final remainingVideos = List<File>.of(videos);
    final remainingImages = <File>[];

    for (final img in images) {
      final stem = _fileStem(img);
      final matchIdx = remainingVideos.indexWhere((v) => _fileStem(v) == stem);
      if (matchIdx != -1) {
        final vid = remainingVideos.removeAt(matchIdx);
        pairs.add(
          _MediaPair(coverFile: img, videoFile: vid, suggestedName: stem),
        );
      } else {
        remainingImages.add(img);
      }
    }

    final fallbackCount = remainingImages.length < remainingVideos.length
        ? remainingImages.length
        : remainingVideos.length;
    for (int i = 0; i < fallbackCount; i++) {
      final img = remainingImages[i];
      final vid = remainingVideos[i];
      pairs.add(
        _MediaPair(
          coverFile: img,
          videoFile: vid,
          suggestedName: _fileStem(img),
        ),
      );
    }

    return pairs;
  }

  Future<List<_MediaPair>?> _confirmBatchPairsDialog(
    List<_MediaPair> initialPairs,
    int skippedCount,
  ) async {
    final pairs = List<_MediaPair>.of(initialPairs);
    return showDialog<List<_MediaPair>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text('批量配对确认 (${pairs.length} 组)'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  skippedCount > 0
                      ? '已按文件名优先智能配对（另有 $skippedCount 个数量不匹配的未配对文件将跳过，源文件保持原位置与画质不变）：'
                      : '已按文件名优先智能配对（将无损打包，源文件位置与文件内信息保持不变）：',
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: pairs.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, idx) {
                      final p = pairs[idx];
                      return ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        tileColor: widget.isDarkMode
                            ? Colors.white.withValues(alpha: 0.05)
                            : Colors.black.withValues(alpha: 0.04),
                        title: Text(
                          '${idx + 1}. ${p.coverFile.uri.pathSegments.last}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '视频：${p.videoFile.uri.pathSegments.last}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                        trailing: pairs.length > 1
                            ? IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () {
                                  setModalState(() => pairs.removeAt(idx));
                                },
                              )
                            : null,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: pairs.isEmpty ? null : () => Navigator.pop(ctx, pairs),
              child: Text('开始批量生成 (${pairs.length})'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createLivePack() async {
    final pairs = <_MediaPair>[];

    try {
      if (Platform.isIOS) {
        setState(() {
          _isLoading = true;
          _statusText = '正在从相册多选无损提取实况...';
        });
        final pickedList = await IosLivePhotoService.pickAndConvertLivePhotos();
        if (!mounted) return;
        if (pickedList.isEmpty) {
          setState(() => _statusText = '已取消选择');
          return;
        }
        for (int i = 0; i < pickedList.length; i++) {
          final item = pickedList[i];
          final stem =
              (item.originalName != null && item.originalName!.trim().isNotEmpty)
              ? item.originalName!.trim()
              : 'anylive_${DateTime.now().millisecondsSinceEpoch}_$i';
          pairs.add(
            _MediaPair(
              coverFile: item.coverJpg,
              videoFile: item.motionMp4,
              suggestedName: stem,
              fromIosPhotos: true,
            ),
          );
        }
      } else {
        final imgResult = await FilePicker.pickFiles(
          dialogTitle: '第 1 步：选择静态封面图（支持多选）',
          type: FileType.image,
        );
        final images = imgResult
            .where((e) => e.path != null)
            .map((e) => File(e.path!))
            .toList();
        if (images.isEmpty) return;

        final vidResult = await FilePicker.pickFiles(
          dialogTitle: '第 2 步：选择对应的短视频（支持多选）',
          type: FileType.video,
        );
        final videos = vidResult
            .where((e) => e.path != null)
            .map((e) => File(e.path!))
            .toList();
        if (videos.isEmpty) return;

        final matched = _pairDesktopMedia(images, videos);
        if (matched.isEmpty) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('没有可配对的图片与视频')),
          );
          return;
        }

        if (matched.length > 1 || images.length != videos.length) {
          if (!mounted) return;
          final skipped = (images.length - matched.length).abs() +
              (videos.length - matched.length).abs();
          final confirmed = await _confirmBatchPairsDialog(matched, skipped);
          if (confirmed == null || confirmed.isEmpty || !mounted) return;
          pairs.addAll(confirmed);
        } else {
          pairs.addAll(matched);
        }
      }

      if (!mounted) return;

      final isDesktop =
          Platform.isWindows || Platform.isMacOS || Platform.isLinux;
      String? batchDir;
      if (pairs.length > 1 &&
          _settings.customOutputDir == null &&
          !(isDesktop && _settings.saveNextToSource)) {
        if (isDesktop) {
          final Uri? dirUri = await FilePicker.pickDirectory(
            dialogTitle: '批量保存：请选择这 ${pairs.length} 个实况的保存文件夹',
          );
          if (!mounted) return;
          if (dirUri == null) {
            setState(() => _statusText = '已取消保存');
            return;
          }
          if (dirUri.isScheme('file')) {
            batchDir = dirUri.toFilePath();
          }
        } else {
          batchDir = _historyDirPath;
        }
      }

      setState(() {
        _isLoading = true;
        _statusText = '正在无损打包 ${pairs.length} 个实况...';
      });

      final generatedItems = <_BatchPreviewItem>[];
      for (int i = 0; i < pairs.length; i++) {
        final pair = pairs[i];
        if (!mounted) return;
        setState(() {
          _statusText = '正在无损打包 (${i + 1}/${pairs.length})：${pair.suggestedName}';
        });

        String? modifiedIso;
        try {
          modifiedIso = pair.coverFile.lastModifiedSync().toIso8601String();
        } catch (_) {}

        final zipBytes = await LivePackService.packToBytes(
          coverImage: pair.coverFile,
          motionVideo: pair.videoFile,
          originalCoverName: pair.fromIosPhotos
              ? '${pair.suggestedName}.jpg'
              : pair.coverFile.uri.pathSegments.last,
          originalVideoName: pair.fromIosPhotos
              ? '${pair.suggestedName}.mp4'
              : pair.videoFile.uri.pathSegments.last,
          originalCoverPath: pair.fromIosPhotos
              ? '系统相册/${pair.suggestedName}'
              : pair.coverFile.path,
          originalVideoPath: pair.fromIosPhotos
              ? '系统相册/${pair.suggestedName}'
              : pair.videoFile.path,
          sourceModifiedAt: modifiedIso,
        );

        final fileName = '${pair.suggestedName}.livepack';
        final perItemOverrideDir =
            (isDesktop && _settings.saveNextToSource && !pair.fromIosPhotos)
            ? pair.coverFile.parent.path
            : batchDir;

        final savePath = await _resolveSavePath(
          defaultFileName: fileName,
          ext: '.livepack',
          bytes: zipBytes,
          overrideOutputDir: perItemOverrideDir,
        );
        if (!mounted) return;
        if (savePath == null) {
          if (pairs.length == 1) {
            setState(() => _statusText = '已取消保存');
            return;
          }
          continue;
        }

        final openPath = HistoryService.isInsideDir(savePath, _historyDirPath)
            ? savePath
            : await HistoryService.saveLivePackCopy(
                historyDirPath: _historyDirPath,
                fileName: fileName,
                bytes: zipBytes,
              );

        await _addOrUpdateHistory(
          name: fileName,
          displayPath: savePath,
          openPath: openPath,
        );

        final unpacked = await LivePackService.unpackBytes(zipBytes);
        generatedItems.add(
          _BatchPreviewItem(
            name: fileName,
            displayPath: savePath,
            openPath: openPath,
            photo: unpacked,
          ),
        );
      }

      if (!mounted || generatedItems.isEmpty) return;

      setState(() {
        if (generatedItems.length > 1) {
          _previewQueue
            ..clear()
            ..addAll(generatedItems);
          _selectedPreviewIndex = 0;
        } else {
          _setSinglePreview(generatedItems.first);
        }
        _currentNavIndex = 0;
        _statusText = generatedItems.length > 1
            ? '已无损制作 ${generatedItems.length} 个实况（源文件位置与信息已保持不变）'
            : '无损保存成功！（源文件位置与信息已保持不变）';
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            generatedItems.length > 1
                ? '批量无损制作完成（共 ${generatedItems.length} 个），可在下方选择预览'
                : '实况无损制作成功！',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '制作失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _showCurrentPhotoInfo() async {
    final photo = _currentPhoto;
    if (photo == null) return;

    int? width;
    int? height;
    int coverBytes = 0;
    int videoBytes = 0;

    try {
      final bytes = await photo.coverImage.readAsBytes();
      coverBytes = bytes.length;
      final completer = Completer<ui.Image>();
      ui.decodeImageFromList(bytes, completer.complete);
      final img = await completer.future;
      width = img.width;
      height = img.height;
      img.dispose();
    } catch (_) {}

    try {
      videoBytes = await photo.motionVideo.length();
    } catch (_) {}

    if (!mounted) return;

    String formatSize(int b) {
      if (b >= 1024 * 1024) {
        return '${(b / (1024 * 1024)).toStringAsFixed(2)} MB';
      }
      return '${(b / 1024).toStringAsFixed(1)} KB';
    }

    final meta = photo.meta;
    final currentItem =
        _previewQueue.isNotEmpty &&
            _selectedPreviewIndex < _previewQueue.length
        ? _previewQueue[_selectedPreviewIndex]
        : null;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('实况原画与元信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('文件名称：${currentItem?.name ?? meta.coverFileName}'),
            const SizedBox(height: 6),
            Text(
              '封面分辨率：${width != null && height != null ? '$width × $height 像素（原分辨率）' : '未知'}',
            ),
            const SizedBox(height: 6),
            Text('封面格式与体积：${meta.coverFileName}（${formatSize(coverBytes)}）'),
            const SizedBox(height: 6),
            Text('视频格式与体积：${meta.videoFileName}（${formatSize(videoBytes)}）'),
            if (meta.originalCoverPath != null) ...[
              const SizedBox(height: 6),
              Text('原图位置：${meta.originalCoverPath}'),
            ],
            if (meta.originalVideoPath != null) ...[
              const SizedBox(height: 6),
              Text('原视频位置：${meta.originalVideoPath}'),
            ],
            if (meta.sourceModifiedAt != null) ...[
              const SizedBox(height: 6),
              Text('源文件时间：${_formatDateTime(meta.sourceModifiedAt!)}'),
            ],
            if (currentItem != null) ...[
              const SizedBox(height: 6),
              Text('生成实况位置：${currentItem.displayPath}'),
            ],
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _sendPackToSpecificDevice(DiscoveredDevice target) async {
    final photo = _currentPhoto;
    if (photo == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在投送至 ${target.name}...';
    });

    try {
      final zipBytes = await LivePackService.packToBytes(
        coverImage: photo.coverImage,
        motionVideo: photo.motionVideo,
        originalCoverName: photo.meta.originalCoverName,
        originalVideoName: photo.meta.originalVideoName,
        originalCoverPath: photo.meta.originalCoverPath,
        originalVideoPath: photo.meta.originalVideoPath,
        sourceModifiedAt: photo.meta.sourceModifiedAt,
      );
      final currentName = _previewQueue[_selectedPreviewIndex].name;
      final success = await LanTransferService.sendToDevice(
        target: target,
        fileName: currentName.toLowerCase().endsWith('.livepack')
            ? currentName
            : 'anylive_${DateTime.now().millisecondsSinceEpoch}.livepack',
        fileBytes: zipBytes,
      );
      if (!mounted) return;
      setState(() {
        _statusText = success
            ? '✅ 已投送给 ${target.name}'
            : '❌ 投送失败，请检查网络连接';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            success ? '投送成功！对方设备已收到实况' : '投送失败，请确认对方仍处于同一 Wi-Fi 且保持软件打开',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '❌ 投送失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _sendToDevice() async {
    if (_currentPhoto == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在雷达搜索设备...';
    });

    final initialDevices = await LanTransferService.discoverDevices();
    if (!mounted) return;
    setState(() => _isLoading = false);

    final selectedDevice = await showModalBottomSheet<DiscoveredDevice>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _LanTransferSheet(
        initialDevices: initialDevices,
        isDark: widget.isDarkMode,
        initialManualIp: _lastManualIp,
        onManualIpUsed: (ip) => _lastManualIp = ip,
        onRequestQrScan: Platform.isIOS
            ? () async {
                Navigator.pop(context);
                await _scanQrAndProcess();
              }
            : null,
      ),
    );

    if (selectedDevice == null || !mounted) return;
    await _sendPackToSpecificDevice(selectedDevice);
  }

  /// 展示本机收件二维码，或当前实况的分享取图二维码
  Future<void> _showQrShareOrReceiveDialog() async {
    final ip = _receiverIp ?? await LanTransferService.getLocalIp();
    if (!mounted) return;

    if (ip == null || ip.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前未检测到局域网 Wi-Fi IP，请先连接同一 Wi-Fi')),
      );
      return;
    }

    final photo = _currentPhoto;
    String? shareUrl;
    String? shareFileName;

    if (photo != null) {
      setState(() {
        _isLoading = true;
        _statusText = '正在生成实况分享二维码...';
      });
      try {
        final packBytes = await LivePackService.packToBytes(
          coverImage: photo.coverImage,
          motionVideo: photo.motionVideo,
          originalCoverName: photo.meta.originalCoverName,
          originalVideoName: photo.meta.originalVideoName,
          originalCoverPath: photo.meta.originalCoverPath,
          originalVideoPath: photo.meta.originalVideoPath,
          sourceModifiedAt: photo.meta.sourceModifiedAt,
        );
        final htmlBytes = await HtmlExportService.buildHtmlBytes(photo);
        shareFileName = _previewQueue[_selectedPreviewIndex].name;
        shareUrl = LanTransferService.registerSharedPack(
          ip: ip,
          fileName: shareFileName,
          packBytes: packBytes,
          htmlBytes: htmlBytes,
        );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('生成二维码失败：$e')),
          );
        }
      } finally {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _statusText = '准备就绪 · 随时互传';
          });
        }
      }
    }

    if (!mounted) return;
    final receivePayload = LanTransferService.buildReceiveQrPayload(
      ip: ip,
      deviceName: _settings.deviceName,
    );

    showDialog(
      context: context,
      builder: (ctx) {
        int tab = shareUrl != null ? 0 : 1; // 0: 分享当前实况, 1: 本机收件码
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final qrData = (tab == 0 && shareUrl != null)
                ? shareUrl
                : receivePayload;
            final isShare = tab == 0 && shareUrl != null;

            return AlertDialog(
              title: Text(isShare ? '扫码接收当前实况' : '本机收件二维码'),
              content: SizedBox(
                width: 300,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (shareUrl != null) ...[
                      SegmentedButton<int>(
                        segments: const [
                          ButtonSegment(value: 0, label: Text('分享当前实况')),
                          ButtonSegment(value: 1, label: Text('本机收件码')),
                        ],
                        selected: {tab},
                        onSelectionChanged: (sel) {
                          setModalState(() => tab = sel.first);
                        },
                      ),
                      const SizedBox(height: 14),
                    ],
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: QrImageView(
                        data: qrData,
                        version: QrVersions.auto,
                        size: 210,
                        backgroundColor: Colors.white,
                        padding: const EdgeInsets.all(12),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      isShare
                          ? '用另一台手机打开 AnyLive「扫一扫」可直接无损收进软件；\n用微信或系统相机扫码也可直接预览与下载。'
                          : '设备：${_settings.deviceName} ($ip)\n用另一台手机的 AnyLive「扫一扫」即可直接向本机投送文件。',
                      style: const TextStyle(fontSize: 12),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
              actions: [
                if (Platform.isIOS)
                  TextButton.icon(
                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                    label: const Text('打开扫一扫'),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _scanQrAndProcess();
                    },
                  ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('完成'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// iOS 扫一扫二维码并自动执行投送或接收
  Future<void> _scanQrAndProcess() async {
    if (!Platform.isIOS) {
      await _showQrShareOrReceiveDialog();
      return;
    }

    try {
      final code = await IosLivePhotoService.scanQrCode();
      if (code == null || code.trim().isEmpty || !mounted) return;

      final action = LanTransferService.parseQrPayload(code);
      if (action == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未识别到有效的 AnyLive 二维码')),
        );
        return;
      }

      switch (action) {
        case QrSendToDeviceAction(:final device):
          if (_currentPhoto == null) {
            // 若当前还没选实况，先选好再自动发给扫到的设备
            await _createLivePack();
            if (!mounted || _currentPhoto == null) return;
          }
          await _sendPackToSpecificDevice(device);
        case QrPullPackAction(:final packUrl):
          setState(() {
            _isLoading = true;
            _statusText = '正在通过二维码接收实况...';
          });
          final downloaded =
              await LanTransferService.downloadPackFromUrl(packUrl);
          if (!mounted) return;
          if (downloaded == null) {
            setState(() {
              _isLoading = false;
              _statusText = '扫码下载失败，请确认双方在同一 Wi-Fi 下';
            });
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('接收失败：请确认双方连在同一个 Wi-Fi 且对方保持页面打开')),
            );
            return;
          }
          final unpacked = await LivePackService.unpackBytes(downloaded.bytes);
          final cachedPath = await HistoryService.saveLivePackCopy(
            historyDirPath: _historyDirPath,
            fileName: downloaded.fileName,
            bytes: downloaded.bytes,
          );
          if (!mounted) return;
          await _addOrUpdateHistory(
            name: downloaded.fileName,
            displayPath: cachedPath,
            openPath: cachedPath,
          );
          if (!mounted) return;
          setState(() {
            _isLoading = false;
            _setSinglePreview(
              _BatchPreviewItem(
                name: downloaded.fileName,
                displayPath: cachedPath,
                openPath: cachedPath,
                photo: unpacked,
              ),
            );
            _currentNavIndex = 0;
            _statusText = '扫码接收成功：${downloaded.fileName}';
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已通过二维码无损接收：${downloaded.fileName}'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('扫码失败：$e')),
      );
    }
  }

  Future<void> _exportHtml() async {
    final photo = _currentPhoto;
    if (photo == null) return;
    setState(() {
      _isLoading = true;
      _statusText = '正在生成网页实况...';
    });
    try {
      final htmlBytes = await HtmlExportService.buildHtmlBytes(photo);
      final saved = await _resolveSavePath(
        defaultFileName:
            'anylive_${DateTime.now().millisecondsSinceEpoch}.html',
        ext: '.html',
        bytes: htmlBytes,
      );
      if (!mounted) return;
      setState(() => _statusText = saved == null ? '已取消导出' : '网页实况导出成功！');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '导出失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showNetworkStatusDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('局域网互传状态'),
        content: Text(
          _receiverIp != null
              ? '当前设备：${_settings.deviceName}\n本机 IP：$_receiverIp\n接收端口：${LanTransferService.httpPort}\n\n同一 Wi-Fi 下可自动雷达搜索，或点击下方展示「收件二维码」让对方扫码直连。'
              : '尚未检测到有效 Wi-Fi IP，请确认已连接局域网并授权本地网络权限后点击刷新。',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _startLanReceiver();
            },
            child: const Text('刷新服务'),
          ),
          TextButton.icon(
            icon: const Icon(Icons.qr_code_2, size: 18),
            label: const Text('收件二维码'),
            onPressed: () {
              Navigator.pop(ctx);
              _showQrShareOrReceiveDialog();
            },
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  String _formatDateTime(String iso) {
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Widget _buildAmbientBackdrop(bool isDark, Widget child) {
    return Container(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.65, -0.75),
          radius: 1.35,
          colors: isDark
              ? const [
                  Color(0xFF1D1B17),
                  Color(0xFF111318),
                  Color(0xFF0A0B0E),
                ]
              : const [
                  Color(0xFFE3EFEA),
                  Color(0xFFF1F5F4),
                  Color(0xFFE7ECEB),
                ],
        ),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasPhoto = _currentPhoto != null;
    final isDark = widget.isDarkMode;
    final isMobile = Platform.isIOS || Platform.isAndroid;
    final accentColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);

    return Scaffold(
      extendBody: isMobile,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          'AnyLive',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: accentColor,
          ),
        ),
        actions: [
          if (isMobile) ...[
            if (Platform.isIOS)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: _isLoading ? null : _scanQrAndProcess,
                  child: LiquidGlassBox(
                    isDark: isDark,
                    borderRadius: 999,
                    blur: 20,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.qr_code_scanner,
                          size: 16,
                          color: accentColor,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '扫一扫',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? Colors.white
                                : const Color(0xFF1A1D1F),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: GestureDetector(
                onTap: _showNetworkStatusDialog,
                child: LiquidGlassBox(
                  isDark: isDark,
                  borderRadius: 999,
                  blur: 20,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 9,
                        color: _receiverIp != null
                            ? const Color(0xFF34D399)
                            : Colors.grey,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _receiverIp ?? '未连 Wi-Fi',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: isDark
                              ? Colors.white
                              : const Color(0xFF1A1D1F),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      body: _buildAmbientBackdrop(
        isDark,
        SafeArea(
          bottom: false,
          child: isMobile
              ? _buildMobileBody(hasPhoto, isDark)
              : _buildDesktopBody(hasPhoto, isDark),
        ),
      ),
      bottomNavigationBar: isMobile
          ? FloatingPillNavBar(
              isDark: isDark,
              currentIndex: _currentNavIndex,
              items: const [
                PillNavItem(
                  icon: Icons.add_photo_alternate_outlined,
                  activeIcon: Icons.add_photo_alternate,
                  label: '制作实况',
                ),
                PillNavItem(
                  icon: Icons.folder_open_outlined,
                  activeIcon: Icons.folder_open,
                  label: '打开文件',
                ),
                PillNavItem(
                  icon: Icons.history_outlined,
                  activeIcon: Icons.history,
                  label: '历史记录',
                ),
                PillNavItem(
                  icon: Icons.settings_outlined,
                  activeIcon: Icons.settings,
                  label: '偏好设置',
                ),
              ],
              onTap: (index) {
                setState(() => _currentNavIndex = index);
                if (index == 0) _createLivePack();
                if (index == 1) _openLivePack();
              },
            )
          : null,
    );
  }

  Widget _buildMobileBody(bool hasPhoto, bool isDark) {
    if (_currentNavIndex == 2) {
      return _buildHistoryView(isDark, isMobile: true);
    }
    if (_currentNavIndex == 3) {
      return _buildSettingsView(isDark, isMobile: true);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 92),
      child: _buildHomeView(hasPhoto, isDark),
    );
  }

  Widget _buildDesktopBody(bool hasPhoto, bool isDark) {
    final titleColor = isDark ? Colors.white : const Color(0xFF1A1D1F);
    final subColor = isDark ? Colors.white60 : const Color(0xFF5A6562);
    final accentColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);

    return Row(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
          child: LiquidGlassBox(
            width: 272,
            isDark: isDark,
            borderRadius: 24,
            blur: 24,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '功能菜单',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: subColor,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildNavItem(
                  icon: Icons.add_photo_alternate,
                  title: '制作/批量制作',
                  isSelected: _currentNavIndex == 0,
                  onTap: () {
                    setState(() => _currentNavIndex = 0);
                    _createLivePack();
                  },
                  isDark: isDark,
                ),
                const SizedBox(height: 8),
                _buildNavItem(
                  icon: Icons.folder_open,
                  title: '打开实况文件',
                  isSelected: _currentNavIndex == 1,
                  onTap: () {
                    setState(() => _currentNavIndex = 1);
                    _openLivePack();
                  },
                  isDark: isDark,
                ),
                const SizedBox(height: 8),
                _buildNavItem(
                  icon: Icons.history,
                  title: '历史记录 (${_historyList.length})',
                  isSelected: _currentNavIndex == 2,
                  onTap: () => setState(() => _currentNavIndex = 2),
                  isDark: isDark,
                ),
                const SizedBox(height: 8),
                _buildNavItem(
                  icon: Icons.settings_outlined,
                  title: '偏好设置',
                  isSelected: _currentNavIndex == 3,
                  onTap: () => setState(() => _currentNavIndex = 3),
                  isDark: isDark,
                ),
                const Spacer(),
                GestureDetector(
                  onTap: _showNetworkStatusDialog,
                  child: LiquidGlassBox(
                    isDark: isDark,
                    borderRadius: 16,
                    blur: 16,
                    tintColor: _receiverIp != null ? Colors.green : null,
                    tintAlpha: _receiverIp != null ? 0.10 : 0.06,
                    padding: const EdgeInsets.all(14),
                    boxShadow: const [],
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _receiverIp != null
                                    ? const Color(0xFF34D399)
                                    : Colors.grey,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _receiverIp != null ? '在线监听中' : '离线',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: titleColor,
                                ),
                              ),
                            ),
                            GestureDetector(
                              onTap: _showQrShareOrReceiveDialog,
                              child: Icon(
                                Icons.qr_code_2,
                                size: 20,
                                color: accentColor,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '设备名：${_settings.deviceName}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: accentColor,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '本机 IP：${_receiverIp ?? '未获取'}（点右侧码图标收件）',
                          style: TextStyle(fontSize: 11, color: subColor),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _statusText,
                          style: TextStyle(fontSize: 11, color: subColor),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 16, 16),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: _currentNavIndex == 2
                  ? _buildHistoryView(isDark)
                  : (_currentNavIndex == 3
                        ? _buildSettingsView(isDark)
                        : _buildHomeView(hasPhoto, isDark)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryView(bool isDark, {bool isMobile = false}) {
    final titleColor = isDark ? Colors.white : const Color(0xFF1A1D1F);
    final subColor = isDark ? Colors.white60 : const Color(0xFF5A6562);
    final accentColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isMobile ? 20 : 28,
        isMobile ? 12 : 24,
        isMobile ? 20 : 28,
        isMobile ? 100 : 24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '历史记录',
                      style: TextStyle(
                        fontSize: isMobile ? 22 : 26,
                        fontWeight: FontWeight.bold,
                        color: titleColor,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '存放位置：$_historyDirPath',
                      style: TextStyle(fontSize: 11, color: subColor),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              LiquidGlassButton(
                isDark: isDark,
                icon: Icons.drive_file_move_outline,
                label: '更改位置',
                fontSize: 12,
                iconSize: 15,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                onPressed: _isLoading ? null : _pickHistoryDirectory,
              ),
              if (_historyList.isNotEmpty) ...[
                const SizedBox(width: 8),
                LiquidGlassButton(
                  isDark: isDark,
                  icon: Icons.delete_sweep_outlined,
                  label: '清空',
                  fontSize: 12,
                  iconSize: 15,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  onPressed: _isLoading ? null : _clearAllHistory,
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: _historyList.isEmpty
                ? Center(
                    child: Text(
                      '暂无历史记录，快去制作或打开实况吧！',
                      style: TextStyle(color: subColor),
                    ),
                  )
                : ListView.builder(
                    itemCount: _historyList.length,
                    itemBuilder: (context, index) {
                      final item = _historyList[index];
                      final timeStr = _formatDateTime(item.createdAt);
                      final subLine = timeStr.isNotEmpty
                          ? '$timeStr · ${item.displayPath}'
                          : item.displayPath;

                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: isDark
                                ? [
                                    const Color(
                                      0xFF262933,
                                    ).withValues(alpha: 0.72),
                                    const Color(
                                      0xFF191B22,
                                    ).withValues(alpha: 0.56),
                                  ]
                                : [
                                    Colors.white.withValues(alpha: 0.86),
                                    Colors.white.withValues(alpha: 0.60),
                                  ],
                          ),
                          border: Border.all(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.14)
                                : Colors.white.withValues(alpha: 0.90),
                          ),
                        ),
                        child: ListTile(
                          leading: Icon(
                            Icons.motion_photos_on,
                            color: accentColor,
                            size: 30,
                          ),
                          title: Text(
                            item.name,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: titleColor,
                            ),
                          ),
                          subtitle: Text(
                            subLine,
                            style: TextStyle(fontSize: 11, color: subColor),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '删除记录',
                                icon: Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                  color: subColor,
                                ),
                                onPressed: () => _deleteHistoryItem(index),
                              ),
                              Icon(
                                Icons.arrow_forward_ios,
                                size: 14,
                                color: subColor,
                              ),
                            ],
                          ),
                          onTap: () async {
                            final file = File(item.openPath);
                            if (file.existsSync()) {
                              await _loadLivePackFile(file);
                            } else if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('文件已被移动或删除')),
                              );
                            }
                          },
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsView(bool isDark, {bool isMobile = false}) {
    final titleColor = isDark ? Colors.white : const Color(0xFF1A1D1F);
    final isCustomHistory = _settings.historyDir != null;
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        isMobile ? 20 : 28,
        isMobile ? 12 : 24,
        isMobile ? 20 : 28,
        isMobile ? 110 : 24,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '偏好设置',
            style: TextStyle(
              fontSize: isMobile ? 22 : 26,
              fontWeight: FontWeight.bold,
              color: titleColor,
            ),
          ),
          const SizedBox(height: 20),
          if (isDesktop) ...[
            _buildSettingTile(
              icon: Icons.drive_file_rename_outline,
              title: '制作后保存在源文件同目录',
              subtitle: _settings.saveNextToSource
                  ? '已开启：生成实况直接放在原图旁（不改动源文件）'
                  : '已关闭：使用默认输出目录或手动选择保存位置',
              onTap: () async {
                final next = !_settings.saveNextToSource;
                await _updateSettings(
                  _settings.copyWith(saveNextToSource: next),
                );
                if (mounted) setState(() {});
              },
              trailingAction: Switch(
                value: _settings.saveNextToSource,
                onChanged: (val) async {
                  await _updateSettings(
                    _settings.copyWith(saveNextToSource: val),
                  );
                  if (mounted) setState(() {});
                },
              ),
              isDark: isDark,
            ),
            const SizedBox(height: 14),
          ],
          _buildSettingTile(
            icon: Icons.folder_special,
            title: '更改文件保存位置',
            subtitle: _settings.customOutputDir ?? '当前：未设置（每次弹出保存窗口）',
            onTap: _pickDefaultExportDirectory,
            isDark: isDark,
          ),
          const SizedBox(height: 14),
          _buildSettingTile(
            icon: Icons.sd_storage_outlined,
            title: '更改历史记录存放位置',
            subtitle: '当前：$_historyDirPath',
            onTap: _pickHistoryDirectory,
            trailingAction: isCustomHistory
                ? TextButton(
                    onPressed: _resetHistoryDirectoryToDefault,
                    child: const Text('恢复默认'),
                  )
                : null,
            isDark: isDark,
          ),
          const SizedBox(height: 14),
          _buildSettingTile(
            icon: Icons.palette_outlined,
            title: '更换主题风格',
            subtitle: widget.isDarkMode ? '当前：炫酷黑金暗黑风' : '当前：清爽极简浅色风',
            onTap: _handleToggleTheme,
            isDark: isDark,
          ),
          const SizedBox(height: 14),
          _buildSettingTile(
            icon: Icons.devices_other,
            title: '自定义设备名称',
            subtitle: '当前名称：${_settings.deviceName}',
            onTap: _editDeviceName,
            isDark: isDark,
          ),
        ],
      ),
    );
  }

  Widget _buildSettingTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required bool isDark,
    Widget? trailingAction,
  }) {
    final titleColor = isDark ? Colors.white : const Color(0xFF1A1D1F);
    final subColor = isDark ? Colors.white60 : const Color(0xFF5A6562);
    final accentColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);

    return GestureDetector(
      onTap: onTap,
      child: LiquidGlassBox(
        isDark: isDark,
        borderRadius: 20,
        blur: 22,
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: accentColor.withValues(alpha: 0.25),
                ),
              ),
              child: Icon(icon, color: accentColor, size: 24),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 13, color: subColor),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            ?trailingAction,
            Icon(Icons.arrow_forward_ios, size: 15, color: subColor),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewThumbnailBar() {
    const accent = Color(0xFFF5B82E);
    return LiquidGlassBox(
      isDark: true,
      borderRadius: 20,
      blur: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: SizedBox(
        height: 52,
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left, color: Colors.white),
              tooltip: '上一张',
              onPressed: _selectedPreviewIndex > 0
                  ? () => setState(() => _selectedPreviewIndex--)
                  : null,
            ),
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _previewQueue.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final item = _previewQueue[index];
                  final isSelected = index == _selectedPreviewIndex;
                  return GestureDetector(
                    onTap: () => setState(() => _selectedPreviewIndex = index),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: isSelected ? 56 : 46,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isSelected
                              ? accent
                              : Colors.white.withValues(alpha: 0.25),
                          width: isSelected ? 2.4 : 1.0,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.file(
                              item.photo.coverImage,
                              fit: BoxFit.cover,
                            ),
                            if (!isSelected)
                              Container(
                                color: Colors.black.withValues(alpha: 0.28),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right, color: Colors.white),
              tooltip: '下一张',
              onPressed: _selectedPreviewIndex < _previewQueue.length - 1
                  ? () => setState(() => _selectedPreviewIndex++)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  /// 三段式零遮挡主视图：顶部状态栏 + 中间独立画布 + 底部独立控制坞
  Widget _buildHomeView(bool hasPhoto, bool isDark) {
    final titleColor = isDark ? Colors.white : const Color(0xFF1A1D1F);
    final subColor = isDark ? Colors.white60 : const Color(0xFF5A6562);
    final accentColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);

    if (_isLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: accentColor),
            const SizedBox(height: 14),
            Text(
              _statusText,
              style: TextStyle(fontSize: 13, color: subColor),
            ),
          ],
        ),
      );
    }

    if (!hasPhoto) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LiquidGlassBox(
                isDark: isDark,
                borderRadius: 999,
                blur: 24,
                tintColor: accentColor,
                tintAlpha: 0.14,
                padding: const EdgeInsets.all(28),
                child: Icon(
                  Icons.motion_photos_on,
                  size: 76,
                  color: accentColor,
                ),
              ),
              const SizedBox(height: 22),
              Text(
                'AnyLive 跨设备实况相册',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: titleColor,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _statusText,
                style: TextStyle(fontSize: 13, color: subColor),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 26),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  LiquidGlassButton(
                    isDark: isDark,
                    tintColor: accentColor,
                    foregroundColor: isDark
                        ? const Color(0xFFFFE082)
                        : const Color(0xFF14382F),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 14,
                    ),
                    icon: Icons.add_photo_alternate,
                    label: Platform.isIOS ? '从相册多选导入' : '制作/批量制作实况',
                    onPressed: _createLivePack,
                  ),
                  LiquidGlassButton(
                    isDark: isDark,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 14,
                    ),
                    icon: Platform.isIOS ? Icons.qr_code_scanner : Icons.qr_code_2,
                    label: Platform.isIOS ? '扫码收/传实况' : '本机收件二维码',
                    onPressed: Platform.isIOS
                        ? _scanQrAndProcess
                        : _showQrShareOrReceiveDialog,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final currentName = _previewQueue.isNotEmpty &&
            _selectedPreviewIndex < _previewQueue.length
        ? _previewQueue[_selectedPreviewIndex].name
        : '';

    return Column(
      children: [
        // 1. 顶部独立信息栏（完全在图片区域外）
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
          child: Row(
            children: [
              LiquidGlassBox(
                isDark: isDark,
                borderRadius: 999,
                blur: 18,
                tintColor: _isLivePlaying ? const Color(0xFFF5B82E) : null,
                tintAlpha: _isLivePlaying ? 0.30 : 0.10,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.motion_photos_on,
                      size: 15,
                      color: _isLivePlaying ? accentColor : titleColor,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      _isLivePlaying ? '正在播放' : '实况 LIVE · 点击或长按',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _isLivePlaying ? accentColor : titleColor,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  currentName,
                  style: TextStyle(fontSize: 12, color: subColor),
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_previewQueue.length > 1) ...[
                const SizedBox(width: 8),
                LiquidGlassBox(
                  isDark: isDark,
                  borderRadius: 999,
                  blur: 18,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Text(
                    '${_selectedPreviewIndex + 1}/${_previewQueue.length}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: titleColor,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              GestureDetector(
                onTap: _showCurrentPhotoInfo,
                child: LiquidGlassBox(
                  isDark: isDark,
                  borderRadius: 999,
                  blur: 18,
                  padding: const EdgeInsets.all(7),
                  child: Icon(
                    Icons.info_outline,
                    size: 17,
                    color: titleColor,
                  ),
                ),
              ),
            ],
          ),
        ),

        // 2. 中间独立画布（任何比例图片都能完整展示，0遮挡）
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: LivePhotoViewer(
                photo: _currentPhoto!,
                showBadge: false,
                onPlayingChanged: (playing) {
                  if (mounted && _isLivePlaying != playing) {
                    setState(() => _isLivePlaying = playing);
                  }
                },
              ),
            ),
          ),
        ),

        // 3. 底部独立液态玻璃操控坞（在图片下方，不压住任何画面）
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  LiquidGlassButton(
                    isDark: isDark,
                    tintColor: accentColor,
                    foregroundColor: isDark
                        ? const Color(0xFFFFE8A3)
                        : const Color(0xFF14382F),
                    icon: Icons.radar,
                    iconSize: 16,
                    fontSize: 13,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    label: '雷达投送',
                    onPressed: _sendToDevice,
                  ),
                  LiquidGlassButton(
                    isDark: isDark,
                    foregroundColor: titleColor,
                    icon: Icons.qr_code_2,
                    iconSize: 16,
                    fontSize: 13,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    label: '扫码互传',
                    onPressed: _showQrShareOrReceiveDialog,
                  ),
                  LiquidGlassButton(
                    isDark: isDark,
                    foregroundColor: titleColor,
                    icon: Icons.language,
                    iconSize: 16,
                    fontSize: 13,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    label: '导出网页',
                    onPressed: _exportHtml,
                  ),
                ],
              ),
              if (_previewQueue.length > 1) ...[
                const SizedBox(height: 8),
                _buildPreviewThumbnailBar(),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNavItem({
    required IconData icon,
    required String title,
    required bool isSelected,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    final accentColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);
    final normalColor = isDark ? Colors.white70 : const Color(0xFF1A1D1F);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            gradient: isSelected
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      accentColor.withValues(alpha: 0.24),
                      accentColor.withValues(alpha: 0.10),
                    ],
                  )
                : null,
            border: Border.all(
              color: isSelected
                  ? accentColor.withValues(alpha: 0.42)
                  : Colors.transparent,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                color: isSelected ? accentColor : normalColor,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                    color: isSelected ? accentColor : normalColor,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LanTransferSheet extends StatefulWidget {
  final List<DiscoveredDevice> initialDevices;
  final bool isDark;
  final String initialManualIp;
  final ValueChanged<String> onManualIpUsed;
  final Future<void> Function()? onRequestQrScan;

  const _LanTransferSheet({
    required this.initialDevices,
    required this.isDark,
    required this.initialManualIp,
    required this.onManualIpUsed,
    this.onRequestQrScan,
  });

  @override
  State<_LanTransferSheet> createState() => _LanTransferSheetState();
}

class _LanTransferSheetState extends State<_LanTransferSheet> {
  late List<DiscoveredDevice> _devices;
  late final TextEditingController _ipController;
  bool _isScanning = false;
  bool _isProbing = false;
  String? _manualError;

  @override
  void initState() {
    super.initState();
    _devices = List.of(widget.initialDevices);
    _ipController = TextEditingController(text: widget.initialManualIp);
  }

  @override
  void dispose() {
    _ipController.dispose();
    super.dispose();
  }

  IconData _iconForPlatform(String platform) {
    switch (platform) {
      case 'ios':
        return Icons.phone_iphone;
      case 'android':
        return Icons.phone_android;
      case 'macos':
        return Icons.laptop_mac;
      case 'windows':
        return Icons.laptop_windows;
      default:
        return Icons.devices;
    }
  }

  Future<void> _rescan() async {
    setState(() {
      _isScanning = true;
      _manualError = null;
    });
    final found = await LanTransferService.discoverDevices();
    if (!mounted) return;
    setState(() {
      _devices = found;
      _isScanning = false;
    });
  }

  Future<void> _connectManual() async {
    final raw = _ipController.text.trim();
    if (raw.isEmpty) {
      setState(() => _manualError = '请输入对方界面显示的局域网 IP');
      return;
    }
    setState(() {
      _isProbing = true;
      _manualError = null;
    });
    final device = await LanTransferService.probeDevice(raw);
    if (!mounted) return;
    setState(() => _isProbing = false);

    if (device == null) {
      setState(() {
        _manualError = '连接失败：请确认在同一 Wi-Fi 下、IP 正确且对方已打开 AnyLive';
      });
      return;
    }
    widget.onManualIpUsed(raw);
    Navigator.pop(context, device);
  }

  @override
  Widget build(BuildContext context) {
    final accentColor = widget.isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);
    final subColor = widget.isDark ? Colors.white60 : const Color(0xFF5A6562);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 12,
          right: 12,
          bottom: MediaQuery.of(context).viewInsets.bottom + 12,
        ),
        child: LiquidGlassBox(
          isDark: widget.isDark,
          borderRadius: 26,
          blur: 28,
          padding: const EdgeInsets.all(22),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '选择投送目标',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (widget.onRequestQrScan != null)
                      TextButton.icon(
                        onPressed: widget.onRequestQrScan,
                        icon: const Icon(Icons.qr_code_scanner, size: 18),
                        label: const Text('扫码'),
                      ),
                    TextButton.icon(
                      onPressed: _isScanning ? null : _rescan,
                      icon: _isScanning
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 18),
                      label: Text(_isScanning ? '扫描中' : '刷新'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_devices.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: widget.isDark
                          ? Colors.white.withValues(alpha: 0.06)
                          : Colors.black.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      '雷达暂未搜到设备。请确认双方连在同一个 Wi-Fi 且都打开了 AnyLive；也可点击右上角「扫码」或在下方输入对方 IP 直连。',
                      style: TextStyle(fontSize: 12, color: subColor),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _devices.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, index) {
                        final device = _devices[index];
                        return ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          tileColor: widget.isDark
                              ? Colors.white.withValues(alpha: 0.07)
                              : Colors.white.withValues(alpha: 0.65),
                          leading: Icon(
                            _iconForPlatform(device.platform),
                            color: accentColor,
                            size: 30,
                          ),
                          title: Text(
                            device.name,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text('${device.ip}:${device.port}'),
                          trailing: Icon(
                            Icons.send_rounded,
                            color: accentColor,
                            size: 18,
                          ),
                          onTap: () => Navigator.pop(context, device),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 16),
                Text(
                  '或输入对方 IP 直连投送',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: subColor,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ipController,
                        keyboardType: TextInputType.url,
                        decoration: InputDecoration(
                          hintText: '例如 192.168.1.105',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    LiquidGlassButton(
                      isDark: widget.isDark,
                      tintColor: accentColor,
                      foregroundColor: widget.isDark
                          ? const Color(0xFFFFE082)
                          : const Color(0xFF14382F),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      label: _isProbing ? '连接中...' : '直连发送',
                      onPressed: _isProbing ? null : _connectManual,
                    ),
                  ],
                ),
                if (_manualError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _manualError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: Colors.redAccent,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}