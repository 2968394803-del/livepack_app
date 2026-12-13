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
import 'services/motion_photo_service.dart';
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
  bool _isPhotoZoomed = false;

  late final PageController _pageController;
  late final ScrollController _thumbnailScrollController;

  UnpackedLivePhoto? get _currentPhoto =>
      _previewQueue.isNotEmpty &&
          _selectedPreviewIndex >= 0 &&
          _selectedPreviewIndex < _previewQueue.length
      ? _previewQueue[_selectedPreviewIndex].photo
      : null;

  String _statusText = '准备就绪 · 随时互传';
  bool _isLoading = false;
  String? _receiverIp;

  late AppSettingsData _settings;
  late String _historyDirPath;
  late List<HistoryEntry> _historyList;

  int _currentNavIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController(initialPage: _selectedPreviewIndex);
    _thumbnailScrollController = ScrollController();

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
    _pageController.dispose();
    _thumbnailScrollController.dispose();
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
      if (_pageController.hasClients) {
        _pageController.jumpToPage(existingIdx);
      }
    } else {
      _previewQueue.insert(0, item);
      _selectedPreviewIndex = 0;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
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
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('该系统目录不支持直接写入，请选择本地文件夹')));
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('设置失败，该文件夹可能没有写入权限：$e')));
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('恢复失败：$e')));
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
            _statusText = '已成功接收：$fileName';
          });

          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已成功收到来自局域网的实况：$fileName'),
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
            : '已加载 ${loadedItems.length} 个实况文件';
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
              (item.originalName != null &&
                  item.originalName!.trim().isNotEmpty)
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
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('没有可配对的图片与视频')));
          return;
        }
        pairs.addAll(matched);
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
          _statusText =
              '正在无损打包 (${i + 1}/${pairs.length})：${pair.suggestedName}';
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
            ? '已无损制作 ${generatedItems.length} 个实况'
            : '无损保存成功！';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '制作失败：$e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _exportUniversalMotionPhoto() async {
    final photo = _currentPhoto;
    if (photo == null) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在生成全平台通用动图 (Motion JPG)...';
    });

    try {
      final jpgBytes = await MotionPhotoService.buildMotionPhotoJpg(photo);
      final currentName = _previewQueue[_selectedPreviewIndex].name;
      final stem = currentName.contains('.')
          ? currentName.substring(0, currentName.lastIndexOf('.'))
          : currentName;

      final saved = await _resolveSavePath(
        defaultFileName: '${stem}_motion.jpg',
        ext: '.jpg',
        bytes: jpgBytes,
      );

      if (!mounted) return;
      setState(() {
        _statusText = saved == null ? '已取消导出' : '万能动图导出成功！安卓与PC均可直接打开';
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved == null ? '已取消导出' : '万能动图已生成！在安卓相册识别为动态照片，在PC与微信中可直接看图',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusText = '导出失败：$e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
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
        _previewQueue.isNotEmpty && _selectedPreviewIndex < _previewQueue.length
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
              '封面分辨率：${width != null && height != null ? '$width × $height 像素（原画质）' : '未知'}',
            ),
            const SizedBox(height: 6),
            Text('封面大小：${meta.coverFileName}（${formatSize(coverBytes)}）'),
            const SizedBox(height: 6),
            Text('实况视频大小：${meta.videoFileName}（${formatSize(videoBytes)}）'),
            if (meta.sourceModifiedAt != null) ...[
              const SizedBox(height: 6),
              Text('源文件时间：${_formatDateTime(meta.sourceModifiedAt!)}'),
            ],
            if (currentItem != null) ...[
              const SizedBox(height: 6),
              Text('本地存放：${currentItem.displayPath}'),
            ],
          ],
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.motion_photos_on_outlined, size: 18),
            label: const Text('导出为安卓/PC万能动图 (.jpg)'),
            onPressed: () {
              Navigator.pop(ctx);
              _exportUniversalMotionPhoto();
            },
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _sendPacksToDevice(
    DiscoveredDevice target,
    List<_BatchPreviewItem> items,
  ) async {
    if (items.isEmpty) return;

    setState(() {
      _isLoading = true;
      _statusText = '正在投送 (0/${items.length}) 至 ${target.name}...';
    });

    int successCount = 0;
    for (int i = 0; i < items.length; i++) {
      final item = items[i];
      if (!mounted) return;
      setState(() {
        _statusText = '正在投送 (${i + 1}/${items.length})：${item.name}';
      });

      try {
        final zipBytes = await LivePackService.packToBytes(
          coverImage: item.photo.coverImage,
          motionVideo: item.photo.motionVideo,
          originalCoverName: item.photo.meta.originalCoverName,
          originalVideoName: item.photo.meta.originalVideoName,
          originalCoverPath: item.photo.meta.originalCoverPath,
          originalVideoPath: item.photo.meta.originalVideoPath,
          sourceModifiedAt: item.photo.meta.sourceModifiedAt,
        );

        final fileName = item.name.toLowerCase().endsWith('.livepack')
            ? item.name
            : '${item.name}.livepack';

        final ok = await LanTransferService.sendToDevice(
          target: target,
          fileName: fileName,
          fileBytes: zipBytes,
        );
        if (ok) successCount++;
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _statusText = successCount == items.length
          ? '✅ 成功投送 $successCount 份实况至 ${target.name}'
          : '⚠️ 投送完成：$successCount/${items.length} 份成功';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已向 ${target.name} 发送 $successCount 份实况照片'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _handleUniversalTransfer() async {
    final ip = _receiverIp ?? await LanTransferService.getLocalIp();
    if (!mounted) return;

    if (ip == null || ip.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前未连 Wi-Fi，请先确保与对方连在同一个 Wi-Fi 局域网')),
      );
      return;
    }

    final hasPhotos = _previewQueue.isNotEmpty;
    final Set<int> selectedIndices = {
      if (hasPhotos) _selectedPreviewIndex.clamp(0, _previewQueue.length - 1),
    };

    String? singleShareUrl;
    if (_currentPhoto != null) {
      try {
        final photo = _currentPhoto!;
        final packBytes = await LivePackService.packToBytes(
          coverImage: photo.coverImage,
          motionVideo: photo.motionVideo,
        );
        final htmlBytes = await HtmlExportService.buildHtmlBytes(photo);
        singleShareUrl = LanTransferService.registerSharedPack(
          ip: ip,
          fileName: _previewQueue[_selectedPreviewIndex].name,
          packBytes: packBytes,
          htmlBytes: htmlBytes,
        );
      } catch (_) {}
    }

    final receiveQr = LanTransferService.buildReceiveQrPayload(
      ip: ip,
      deviceName: _settings.deviceName,
    );

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        int activeTab = 0;
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final isDark = widget.isDarkMode;
            final accentColor = isDark
                ? const Color(0xFFF5B82E)
                : const Color(0xFF235347);
            final titleColor = isDark ? Colors.white : const Color(0xFF1A1D1F);

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 12,
                  right: 12,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 12,
                ),
                child: LiquidGlassBox(
                  isDark: isDark,
                  borderRadius: 26,
                  blur: 28,
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.qr_code_2, color: accentColor, size: 24),
                          const SizedBox(width: 8),
                          Text(
                            '扫码极速互传',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: titleColor,
                            ),
                          ),
                          const Spacer(),
                          if (Platform.isIOS)
                            LiquidGlassButton(
                              isDark: isDark,
                              icon: Icons.qr_code_scanner,
                              label: '打开扫一扫',
                              fontSize: 12,
                              iconSize: 15,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _scanQrAndProcess();
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      SegmentedButton<int>(
                        segments: [
                          const ButtonSegment(
                            value: 0,
                            label: Text('我的收件码'),
                            icon: Icon(Icons.download, size: 16),
                          ),
                          ButtonSegment(
                            value: 1,
                            label: Text(
                              hasPhotos
                                  ? '多选投送 (${selectedIndices.length})'
                                  : '多选投送',
                            ),
                            icon: const Icon(Icons.upload, size: 16),
                          ),
                          if (hasPhotos)
                            const ButtonSegment(
                              value: 3,
                              label: Text('万能动图'),
                              icon: Icon(Icons.auto_awesome, size: 16),
                            ),
                          if (singleShareUrl != null)
                            const ButtonSegment(
                              value: 2,
                              label: Text('扫码看网页'),
                              icon: Icon(Icons.language, size: 16),
                            ),
                        ],
                        selected: {activeTab},
                        onSelectionChanged: (s) {
                          setSheetState(() => activeTab = s.first);
                        },
                      ),
                      const SizedBox(height: 16),
                      if (activeTab == 0) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: QrImageView(
                            data: receiveQr,
                            size: 190,
                            backgroundColor: Colors.white,
                            padding: const EdgeInsets.all(10),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '让对方用 AnyLive「扫一扫」此码，即可秒传实况至本机\n当前设备：${_settings.deviceName} ($ip)',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      if (activeTab == 1) ...[
                        if (!hasPhotos)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              '当前暂无制作好的实况文件，请先在主页制作或打开实况',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey,
                              ),
                            ),
                          )
                        else ...[
                          Row(
                            children: [
                              Text(
                                '已选 ${selectedIndices.length} / ${_previewQueue.length} 份实况',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const Spacer(),
                              TextButton(
                                onPressed: () {
                                  setSheetState(() {
                                    if (selectedIndices.length ==
                                        _previewQueue.length) {
                                      selectedIndices.clear();
                                    } else {
                                      selectedIndices.addAll(
                                        List.generate(
                                          _previewQueue.length,
                                          (i) => i,
                                        ),
                                      );
                                    }
                                  });
                                },
                                child: Text(
                                  selectedIndices.length == _previewQueue.length
                                      ? '取消全选'
                                      : '全选',
                                ),
                              ),
                            ],
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 180),
                            child: ListView.builder(
                              shrinkWrap: true,
                              itemCount: _previewQueue.length,
                              itemBuilder: (_, idx) {
                                final item = _previewQueue[idx];
                                final checked = selectedIndices.contains(idx);
                                return CheckboxListTile(
                                  dense: true,
                                  value: checked,
                                  title: Text(
                                    item.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  secondary: ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: Image.file(
                                      item.photo.coverImage,
                                      width: 36,
                                      height: 36,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  onChanged: (v) {
                                    setSheetState(() {
                                      if (v == true) {
                                        selectedIndices.add(idx);
                                      } else {
                                        selectedIndices.remove(idx);
                                      }
                                    });
                                  },
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              if (Platform.isIOS)
                                Expanded(
                                  child: LiquidGlassButton(
                                    isDark: isDark,
                                    icon: Icons.qr_code_scanner,
                                    label: '扫对方码投送 (${selectedIndices.length})',
                                    onPressed: selectedIndices.isEmpty
                                        ? null
                                        : () {
                                            final toSend = selectedIndices
                                                .map((i) => _previewQueue[i])
                                                .toList();
                                            Navigator.pop(ctx);
                                            _scanQrAndSendSpecificItems(toSend);
                                          },
                                  ),
                                ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: LiquidGlassButton(
                                  isDark: isDark,
                                  tintColor: accentColor,
                                  foregroundColor: isDark
                                      ? const Color(0xFFFFE082)
                                      : const Color(0xFF14382F),
                                  icon: Icons.radar,
                                  label: '雷达搜设备投送',
                                  onPressed: selectedIndices.isEmpty
                                      ? null
                                      : () async {
                                          final toSend = selectedIndices
                                              .map((i) => _previewQueue[i])
                                              .toList();
                                          Navigator.pop(ctx);
                                          final devices =
                                              await LanTransferService.discoverDevices();
                                          if (!mounted || devices.isEmpty) {
                                            if (mounted) {
                                              ScaffoldMessenger.of(context)
                                                  .showSnackBar(
                                                    const SnackBar(
                                                      content: Text(
                                                        '未发现局域网设备，请直接用手机互相扫码',
                                                      ),
                                                    ),
                                                  );
                                            }
                                            return;
                                          }
                                          await _sendPacksToDevice(
                                            devices.first,
                                            toSend,
                                          );
                                        },
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                      if (activeTab == 3 && hasPhotos) ...[
                        const SizedBox(height: 14),
                        const Icon(
                          Icons.auto_awesome,
                          color: Color(0xFFF5B82E),
                          size: 48,
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          '国际标准 Google / 安卓 Motion Photo 格式\n• 安卓手机（小米/华为/OPPO/vivo）保存后相册长按即动\n• Windows/Mac 电脑双击可当普通高清图秒开\n• 微信发原图对方保存后仍可保留实况',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        LiquidGlassButton(
                          isDark: isDark,
                          tintColor: accentColor,
                          icon: Icons.download_for_offline,
                          label: '立即导出为单文件动图 (.jpg)',
                          onPressed: () {
                            Navigator.pop(ctx);
                            _exportUniversalMotionPhoto();
                          },
                        ),
                      ],
                      if (activeTab == 2 && singleShareUrl != null) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: QrImageView(
                            data: singleShareUrl,
                            size: 190,
                            backgroundColor: Colors.white,
                            padding: const EdgeInsets.all(10),
                          ),
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          '微信、系统相机或其他手机扫一扫\n无需安装 AnyLive 即可直接播放实况与保存原画',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _scanQrAndSendSpecificItems(
    List<_BatchPreviewItem> items,
  ) async {
    if (!Platform.isIOS || items.isEmpty) return;
    try {
      final code = await IosLivePhotoService.scanQrCode();
      if (code == null || code.trim().isEmpty || !mounted) return;

      final action = LanTransferService.parseQrPayload(code);
      if (action is QrSendToDeviceAction) {
        await _sendPacksToDevice(action.device, items);
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('请扫描对方设备展示的「我的收件码」')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('扫码失败：$e')));
      }
    }
  }

  Future<void> _scanQrAndProcess() async {
    if (!Platform.isIOS) {
      await _handleUniversalTransfer();
      return;
    }

    try {
      final code = await IosLivePhotoService.scanQrCode();
      if (code == null || code.trim().isEmpty || !mounted) return;

      final action = LanTransferService.parseQrPayload(code);
      if (action == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未识别到有效的 AnyLive 二维码')));
        return;
      }

      switch (action) {
        case QrSendToDeviceAction(:final device):
          if (_previewQueue.isEmpty) {
            await _createLivePack();
            if (!mounted || _previewQueue.isEmpty) return;
          }
          await _sendPacksToDevice(device, [
            _previewQueue[_selectedPreviewIndex],
          ]);
        case QrPullPackAction(:final packUrl):
          setState(() {
            _isLoading = true;
            _statusText = '正在通过二维码接收实况...';
          });
          final downloaded = await LanTransferService.downloadPackFromUrl(
            packUrl,
          );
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('扫码失败：$e')));
    }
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
              ? const [Color(0xFF1D1B17), Color(0xFF111318), Color(0xFF0A0B0E)]
              : const [Color(0xFFE3EFEA), Color(0xFFF1F5F4), Color(0xFFE7ECEB)],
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
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: GestureDetector(
              onTap: _isLoading ? null : _handleUniversalTransfer,
              child: LiquidGlassBox(
                isDark: isDark,
                borderRadius: 999,
                blur: 20,
                tintColor: accentColor,
                tintAlpha: 0.18,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.qr_code_2,
                      size: 17,
                      color: isDark ? const Color(0xFFFFE082) : accentColor,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '扫码互传',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isDark ? const Color(0xFFFFE082) : accentColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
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
      padding: const EdgeInsets.only(bottom: 138),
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
                  onTap: _handleUniversalTransfer,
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
                            Icon(Icons.qr_code_2, size: 20, color: accentColor),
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
                          '本机 IP：${_receiverIp ?? '未获取'}（点此弹码）',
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
                                    const Color(0xFF262933)
                                        .withValues(alpha: 0.72),
                                    const Color(0xFF191B22)
                                        .withValues(alpha: 0.56),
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
                border: Border.all(color: accentColor.withValues(alpha: 0.25)),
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
            if (trailingAction != null) trailingAction,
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
      borderRadius: 18,
      blur: 22,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            IconButton(
              icon: const Icon(
                Icons.chevron_left,
                color: Colors.white,
                size: 20,
              ),
              tooltip: '上一张',
              onPressed: _selectedPreviewIndex > 0
                  ? () {
                      final next = _selectedPreviewIndex - 1;
                      setState(() => _selectedPreviewIndex = next);
                      if (_pageController.hasClients) {
                        _pageController.animateToPage(
                          next,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    }
                  : null,
            ),
            Expanded(
              child: ListView.separated(
                controller: _thumbnailScrollController,
                scrollDirection: Axis.horizontal,
                itemCount: _previewQueue.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, index) {
                  final item = _previewQueue[index];
                  final isSelected = index == _selectedPreviewIndex;
                  return GestureDetector(
                    onTap: () {
                      setState(() => _selectedPreviewIndex = index);
                      if (_pageController.hasClients) {
                        _pageController.animateToPage(
                          index,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: isSelected ? 50 : 40,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: isSelected
                              ? accent
                              : Colors.white.withValues(alpha: 0.25),
                          width: isSelected ? 2.2 : 1.0,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.file(
                              item.photo.coverImage,
                              fit: BoxFit.cover,
                            ),
                            if (!isSelected)
                              Container(
                                color: Colors.black.withValues(alpha: 0.32),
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
              icon: const Icon(
                Icons.chevron_right,
                color: Colors.white,
                size: 20,
              ),
              tooltip: '下一张',
              onPressed: _selectedPreviewIndex < _previewQueue.length - 1
                  ? () {
                      final next = _selectedPreviewIndex + 1;
                      setState(() => _selectedPreviewIndex = next);
                      if (_pageController.hasClients) {
                        _pageController.animateToPage(
                          next,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                        );
                      }
                    }
                  : null,
            ),
          ],
        ),
      ),
    );
  }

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
            Text(_statusText, style: TextStyle(fontSize: 13, color: subColor)),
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
              LiquidGlassButton(
                isDark: isDark,
                tintColor: accentColor,
                foregroundColor: isDark
                    ? const Color(0xFFFFE082)
                    : const Color(0xFF14382F),
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 14,
                ),
                icon: Icons.add_photo_alternate,
                label: Platform.isIOS ? '从相册多选导入实况' : '制作/批量制作实况',
                onPressed: _createLivePack,
              ),
            ],
          ),
        ),
      );
    }

    final currentName =
        _previewQueue.isNotEmpty && _selectedPreviewIndex < _previewQueue.length
        ? _previewQueue[_selectedPreviewIndex].name
        : '';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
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
                  child: Icon(Icons.info_outline, size: 17, color: titleColor),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: PageView.builder(
                controller: _pageController,
                physics: _isPhotoZoomed
                    ? const NeverScrollableScrollPhysics()
                    : const BouncingScrollPhysics(),
                itemCount: _previewQueue.length,
                onPageChanged: (idx) {
                  setState(() => _selectedPreviewIndex = idx);
                  if (_thumbnailScrollController.hasClients) {
                    final target = (idx * 56.0) - 100.0;
                    _thumbnailScrollController.animateTo(
                      target.clamp(
                        0.0,
                        _thumbnailScrollController.position.maxScrollExtent,
                      ),
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                itemBuilder: (context, index) {
                  return LivePhotoViewer(
                    photo: _previewQueue[index].photo,
                    showBadge: false,
                    onPlayingChanged: (playing) {
                      if (mounted &&
                          _isLivePlaying != playing &&
                          index == _selectedPreviewIndex) {
                        setState(() => _isLivePlaying = playing);
                      }
                    },
                    onZoomChanged: (zoomed) {
                      if (mounted &&
                          _isPhotoZoomed != zoomed &&
                          index == _selectedPreviewIndex) {
                        setState(() => _isPhotoZoomed = zoomed);
                      }
                    },
                  );
                },
              ),
            ),
          ),
        ),
        if (_previewQueue.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 2),
            child: _buildPreviewThumbnailBar(),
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
