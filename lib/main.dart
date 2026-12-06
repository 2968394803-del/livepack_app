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

class AnyLiveApp extends StatefulWidget {
  final String? initialFilePath;
  const AnyLiveApp({super.key, this.initialFilePath});

  @override
  State<AnyLiveApp> createState() => _AnyLiveAppState();
}

class _AnyLiveAppState extends State<AnyLiveApp> {
  bool _isDarkMode = true;

  void _toggleTheme() {
    setState(() {
      _isDarkMode = !_isDarkMode;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AnyLive',
      debugShowCheckedModeBanner: false,
      themeMode: _isDarkMode ? ThemeMode.dark : ThemeMode.light,
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: const Color(0xFFF8FBFB),
        colorSchemeSeed: const Color(0xFF235347),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121214),
        colorSchemeSeed: Colors.amber,
        useMaterial3: true,
      ),
      home: HomePage(
        initialFilePath: widget.initialFilePath,
        isDarkMode: _isDarkMode,
        onToggleTheme: _toggleTheme,
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final String? initialFilePath;
  final bool isDarkMode;
  final VoidCallback onToggleTheme;

  const HomePage({
    super.key,
    this.initialFilePath,
    required this.isDarkMode,
    required this.onToggleTheme,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  UnpackedLivePhoto? _currentPhoto;
  String _statusText = '准备就绪 · 随时互传';
  bool _isLoading = false;
  String? _receiverIp;
  String? _customOutputDir;
  String _deviceName = Platform.isWindows ? 'Windows 电脑' : (Platform.isIOS ? 'iPhone 手机' : '跨设备终端');
  
  int _currentNavIndex = 0; // 0: 主页, 1: 打开/导入, 2: 历史, 3: 设置
  final List<Map<String, String>> _historyList = [];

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
      deviceName: _deviceName,
      onFileReceived: (fileName, bytes) async {
        setState(() {
          _isLoading = true;
          _statusText = '收到实况：$fileName';
        });
        try {
          final unpacked = await LivePackService.unpackBytes(bytes);
          _addToHistory(fileName, unpacked.coverImage.path);
          setState(() {
            _currentPhoto = unpacked;
            _statusText = '已接收：$fileName';
          });
        } catch (e) {
          setState(() => _statusText = '解析失败：$e');
        } finally {
          setState(() => _isLoading = false);
        }
      },
    );
    if (mounted) setState(() => _receiverIp = ip);
  }

  void _addToHistory(String name, String path) {
    if (!_historyList.any((item) => item['path'] == path)) {
      _historyList.insert(0, {'name': name, 'path': path});
    }
  }

  Future<void> _pickDefaultExportDirectory() async {
    final selectedDir = await FilePicker.getDirectoryPath(
      dialogTitle: '选择实况文件的默认导出文件夹',
    );
    if (selectedDir != null) {
      setState(() {
        _customOutputDir = selectedDir;
        _statusText = '默认目录：$selectedDir';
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

  Future<void> _editDeviceName() async {
    final controller = TextEditingController(text: _deviceName);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('自定义设备名称'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: '请输入新的设备名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              if (controller.text.trim().isNotEmpty) {
                setState(() => _deviceName = controller.text.trim());
                if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
                  _startComputerReceiver();
                }
              }
              Navigator.pop(ctx);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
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
      _statusText = '正在解包...';
    });
    try {
      final unpacked = await LivePackService.unpack(file);
      _addToHistory(file.uri.pathSegments.last, file.path);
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
          _statusText = '正在提取相册实况...';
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
          dialogTitle: '选择封面图',
          type: FileType.image,
        );
        if (imgResult.isEmpty || imgResult.first.path == null) return;

        final vidResult = await FilePicker.pickFiles(
          dialogTitle: '选择短视频',
          type: FileType.video,
        );
        if (vidResult.isEmpty || vidResult.first.path == null) return;

        coverFile = File(imgResult.first.path!);
        videoFile = File(vidResult.first.path!);

        setState(() {
          _isLoading = true;
          _statusText = '正在打包...';
        });
      }

      final zipBytes = await LivePackService.packToBytes(
        coverImage: coverFile,
        motionVideo: videoFile,
      );

      final fileName = 'anylive_${DateTime.now().millisecondsSinceEpoch}.livepack';
      final savePath = await _resolveSavePath(
        defaultFileName: fileName,
        ext: '.livepack',
        bytes: zipBytes,
      );

      if (savePath == null) {
        setState(() => _statusText = '已取消保存');
        return;
      }

      _addToHistory(fileName, savePath);
      final unpacked = await LivePackService.unpackBytes(zipBytes);
      setState(() {
        _currentPhoto = unpacked;
        _statusText = '保存成功！';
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
      _statusText = '正在雷达搜索设备...';
    });

    final devices = await LanTransferService.discoverDevices();
    setState(() => _isLoading = false);

    if (!mounted) return;

    if (devices.isEmpty) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('未发现局域网设备'),
          content: const Text('请确认：\n1. 手机与电脑连在同一个 Wi-Fi 下；\n2. 对方设备的 AnyLive 正在打开。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('好的')),
          ],
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: widget.isDarkMode ? const Color(0xFF1E1E24) : Colors.white,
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
              '选择投送目标',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            ...devices.map(
              (device) => ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                tileColor: Colors.white.withValues(alpha: 0.05),
                leading: const Icon(Icons.laptop, color: Colors.amber, size: 32),
                title: Text(device.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${device.ip}:${device.port}', style: const TextStyle(color: Colors.white54)),
                onTap: () async {
                  Navigator.pop(ctx);
                  setState(() {
                    _isLoading = true;
                    _statusText = '正在投送...';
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
                    _statusText = success ? '✅ 投送成功！' : '❌ 投送失败';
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
      _statusText = '正在生成网页实况...';
    });
    try {
      final htmlBytes = await HtmlExportService.buildHtmlBytes(photo);
      await _resolveSavePath(
        defaultFileName: 'anylive_${DateTime.now().millisecondsSinceEpoch}.html',
        ext: '.html',
        bytes: htmlBytes,
      );
      setState(() => _statusText = '网页实况导出成功！');
    } catch (e) {
      setState(() => _statusText = '导出失败：$e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasPhoto = _currentPhoto != null;
    final isDark = widget.isDarkMode;
    final isMobile = Platform.isIOS || Platform.isAndroid;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          'AnyLive',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.amber),
        ),
      ),
      body: isMobile ? _buildMobileBody(hasPhoto, isDark) : _buildDesktopBody(hasPhoto, isDark),
      bottomNavigationBar: isMobile ? _buildMobileNavBar(isDark) : null,
    );
  }

  Widget _buildMobileBody(bool hasPhoto, bool isDark) {
    if (_currentNavIndex == 2) return _buildHistoryView(isDark);
    if (_currentNavIndex == 3) return _buildSettingsView(isDark);

    return Stack(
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
                            ),
                            child: const Icon(
                              Icons.motion_photos_on,
                              size: 72,
                              color: Colors.amber,
                            ),
                          ),
                          const SizedBox(height: 16),
                          const Text(
                            'AnyLive 实况相册',
                            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            '点击下方「导入实况」开始使用',
                            style: TextStyle(fontSize: 13, color: Colors.grey),
                          ),
                        ],
                      ),
                    )
                  : LivePhotoViewer(photo: _currentPhoto!),
        ),
        if (hasPhoto)
          Positioned(
            top: 16,
            right: 16,
            child: Row(
              children: [
                FilledButton.icon(
                  onPressed: _isLoading ? null : _sendToDevice,
                  icon: const Icon(Icons.radar, size: 14),
                  label: const Text('雷达投送'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.amber,
                    foregroundColor: Colors.black,
                  ),
                ),
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  onPressed: _isLoading ? null : _exportHtml,
                  icon: const Icon(Icons.language, size: 14),
                  label: const Text('导出'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildMobileNavBar(bool isDark) {
    return BottomNavigationBar(
      currentIndex: _currentNavIndex > 3 ? 0 : _currentNavIndex,
      onTap: (index) {
        setState(() => _currentNavIndex = index);
        if (index == 0) _createLivePack();
        if (index == 1) _openLivePack();
      },
      backgroundColor: isDark ? const Color(0xFF18181C) : Colors.white,
      selectedItemColor: Colors.amber,
      unselectedItemColor: Colors.grey,
      type: BottomNavigationBarType.fixed,
      items: const [
        BottomNavigationBarItem(icon: Icon(Icons.add_photo_alternate), label: '导入实况'),
        BottomNavigationBarItem(icon: Icon(Icons.folder_open), label: '打开文件'),
        BottomNavigationBarItem(icon: Icon(Icons.history), label: '历史记录'),
        BottomNavigationBarItem(icon: Icon(Icons.settings), label: '偏好设置'),
      ],
    );
  }

  Widget _buildDesktopBody(bool hasPhoto, bool isDark) {
    return Row(
      children: [
        Container(
          width: 280,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF18181C) : Colors.white,
            border: Border(
              right: BorderSide(color: isDark ? Colors.white12 : const Color(0xFFE0E8E6)),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('功能菜单', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.grey)),
              const SizedBox(height: 12),
              _buildNavItem(icon: Icons.add_photo_alternate, title: '制作/导入实况', isSelected: _currentNavIndex == 0, onTap: () { setState(() => _currentNavIndex = 0); _createLivePack(); }, isDark: isDark),
              const SizedBox(height: 8),
              if (!Platform.isIOS)
                _buildNavItem(icon: Icons.folder_open, title: '打开实况文件', isSelected: _currentNavIndex == 1, onTap: () { setState(() => _currentNavIndex = 1); _openLivePack(); }, isDark: isDark),
              const SizedBox(height: 8),
              _buildNavItem(icon: Icons.history, title: '历史记录 (${_historyList.length})', isSelected: _currentNavIndex == 2, onTap: () => setState(() => _currentNavIndex = 2), isDark: isDark),
              const SizedBox(height: 8),
              _buildNavItem(icon: Icons.settings_outlined, title: '偏好设置', isSelected: _currentNavIndex == 3, onTap: () => setState(() => _currentNavIndex = 3), isDark: isDark),
              const Spacer(),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF23232A) : const Color(0xFFF3F7F6),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(width: 10, height: 10, decoration: BoxDecoration(shape: BoxShape.circle, color: _receiverIp != null ? Colors.green : Colors.grey)),
                        const SizedBox(width: 8),
                        Text(_receiverIp != null ? '在线监听中' : '离线', style: TextStyle(fontWeight: FontWeight.bold, color: isDark ? Colors.white : Colors.black87)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text('设备名：$_deviceName', style: const TextStyle(fontSize: 12, color: Colors.amber)),
                    const SizedBox(height: 4),
                    Text(_statusText, style: TextStyle(fontSize: 11, color: isDark ? Colors.white60 : Colors.black54), maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: isDark ? const Color(0xFF121214) : const Color(0xFFF8FBFB),
            child: _currentNavIndex == 2
                ? _buildHistoryView(isDark)
                : (_currentNavIndex == 3 ? _buildSettingsView(isDark) : _buildHomeView(hasPhoto, isDark)),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryView(bool isDark) {
    return Padding(
      padding: const EdgeInsets.all(36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('历史记录', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
          const SizedBox(height: 20),
          Expanded(
            child: _historyList.isEmpty
                ? const Center(child: Text('暂无历史记录', style: TextStyle(color: Colors.grey)))
                : ListView.builder(
                    itemCount: _historyList.length,
                    itemBuilder: (context, index) {
                      final item = _historyList[index];
                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(color: isDark ? const Color(0xFF1E1E24) : Colors.white, borderRadius: BorderRadius.circular(14)),
                        child: ListTile(
                          leading: const Icon(Icons.motion_photos_on, color: Colors.amber, size: 32),
                          title: Text(item['name']!, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(item['path']!, style: const TextStyle(fontSize: 11, color: Colors.grey), maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: Colors.grey),
                          onTap: () async {
                            final file = File(item['path']!);
                            if (file.existsSync()) {
                              await _loadLivePackFile(file);
                              setState(() => _currentNavIndex = 0);
                            } else {
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('文件已被移动或删除')));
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

  Widget _buildSettingsView(bool isDark) {
    return Padding(
      padding: const EdgeInsets.all(36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('偏好设置', style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
          const SizedBox(height: 24),
          _buildSettingTile(icon: Icons.folder_special, title: '更改文件保存位置', subtitle: _customOutputDir ?? '当前：未设置', onTap: _pickDefaultExportDirectory, isDark: isDark),
          const SizedBox(height: 16),
          _buildSettingTile(icon: Icons.palette_outlined, title: '更换主题风格', subtitle: widget.isDarkMode ? '当前：炫酷黑金暗黑风' : '当前：清爽极简浅色风', onTap: widget.onToggleTheme, isDark: isDark),
          const SizedBox(height: 16),
          _buildSettingTile(icon: Icons.devices_other, title: '自定义设备名称', subtitle: '当前名称：$_deviceName', onTap: _editDeviceName, isDark: isDark),
        ],
      ),
    );
  }

  Widget _buildSettingTile({required IconData icon, required String title, required String subtitle, required VoidCallback onTap, required bool isDark}) {
    return Material(
      color: isDark ? const Color(0xFF1E1E24) : Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              Container(padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: Colors.amber.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)), child: Icon(icon, color: Colors.amber, size: 28)),
              const SizedBox(width: 20),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)), const SizedBox(height: 4), Text(subtitle, style: const TextStyle(fontSize: 13, color: Colors.grey))])),
              const Icon(Icons.arrow_forward_ios, size: 16, color: Colors.grey),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHomeView(bool hasPhoto, bool isDark) {
    return Stack(
      children: [
        Positioned.fill(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: Colors.amber))
              : !hasPhoto
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(padding: const EdgeInsets.all(32), decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.amber.withValues(alpha: 0.08)), child: const Icon(Icons.motion_photos_on, size: 80, color: Colors.amber)),
                          const SizedBox(height: 20),
                          Text('AnyLive 跨设备实况相册', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: isDark ? Colors.white : const Color(0xFF235347))),
                          const SizedBox(height: 8),
                          const Text('在菜单中点击「导入实况」，开始跨设备互传', style: TextStyle(fontSize: 13, color: Colors.grey)),
                        ],
                      ),
                    )
                  : LivePhotoViewer(photo: _currentPhoto!),
        ),
        if (hasPhoto)
          Positioned(
            top: 20,
            right: 20,
            child: Row(
              children: [
                FilledButton.icon(
                  onPressed: _isLoading ? null : _sendToDevice,
                  icon: const Icon(Icons.radar, size: 16),
                  label: const Text('雷达投送'),
                  style: FilledButton.styleFrom(backgroundColor: Colors.amber, foregroundColor: Colors.black),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _isLoading ? null : _exportHtml,
                  icon: const Icon(Icons.language, size: 16),
                  label: const Text('导出网页'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildNavItem({required IconData icon, required String title, required bool isSelected, required VoidCallback onTap, required bool isDark}) {
    return Material(
      color: isSelected ? Colors.amber.withValues(alpha: 0.15) : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, color: isSelected ? Colors.amber : (isDark ? Colors.white70 : Colors.black87), size: 20),
              const SizedBox(width: 12),
              Expanded(child: Text(title, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.w600, color: isSelected ? Colors.amber : (isDark ? Colors.white : Colors.black87), fontSize: 14))),
            ],
          ),
        ),
      ),
    );
  }
}