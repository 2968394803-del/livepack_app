import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

class HistoryEntry {
  final String id;
  final String name;
  final String displayPath;
  final String openPath;
  final String createdAt;

  const HistoryEntry({
    required this.id,
    required this.name,
    required this.displayPath,
    required this.openPath,
    required this.createdAt,
  });

  HistoryEntry copyWith({
    String? id,
    String? name,
    String? displayPath,
    String? openPath,
    String? createdAt,
  }) {
    return HistoryEntry(
      id: id ?? this.id,
      name: name ?? this.name,
      displayPath: displayPath ?? this.displayPath,
      openPath: openPath ?? this.openPath,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'displayPath': displayPath,
        'openPath': openPath,
        'createdAt': createdAt,
      };

  factory HistoryEntry.fromJson(Map<String, dynamic> json) {
    return HistoryEntry(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '未命名实况',
      displayPath: json['displayPath']?.toString() ?? '',
      openPath: json['openPath']?.toString() ?? '',
      createdAt: json['createdAt']?.toString() ?? '',
    );
  }
}

class AppSettingsData {
  final String? historyDir;
  final String? customOutputDir;
  final String deviceName;
  final bool isDarkMode;
  final bool saveNextToSource;

  const AppSettingsData({
    this.historyDir,
    this.customOutputDir,
    required this.deviceName,
    required this.isDarkMode,
    this.saveNextToSource = false,
  });

  AppSettingsData copyWith({
    String? historyDir,
    bool clearHistoryDir = false,
    String? customOutputDir,
    bool clearCustomOutputDir = false,
    String? deviceName,
    bool? isDarkMode,
    bool? saveNextToSource,
  }) {
    return AppSettingsData(
      historyDir: clearHistoryDir ? null : (historyDir ?? this.historyDir),
      customOutputDir: clearCustomOutputDir
          ? null
          : (customOutputDir ?? this.customOutputDir),
      deviceName: deviceName ?? this.deviceName,
      isDarkMode: isDarkMode ?? this.isDarkMode,
      saveNextToSource: saveNextToSource ?? this.saveNextToSource,
    );
  }

  Map<String, dynamic> toJson() => {
        'historyDir': historyDir,
        'customOutputDir': customOutputDir,
        'deviceName': deviceName,
        'isDarkMode': isDarkMode,
        'saveNextToSource': saveNextToSource,
      };

  static String defaultDeviceName() {
    if (Platform.isWindows) return 'Windows 电脑';
    if (Platform.isIOS) return 'iPhone 手机';
    if (Platform.isMacOS) return 'Mac 电脑';
    return '移动终端';
  }

  factory AppSettingsData.defaults() => AppSettingsData(
        deviceName: defaultDeviceName(),
        isDarkMode: true,
        saveNextToSource: false,
      );

  factory AppSettingsData.fromJson(Map<String, dynamic> json) {
    return AppSettingsData(
      historyDir: json['historyDir']?.toString(),
      customOutputDir: json['customOutputDir']?.toString(),
      deviceName: json['deviceName']?.toString().trim().isNotEmpty == true
          ? json['deviceName'].toString().trim()
          : defaultDeviceName(),
      isDarkMode: json['isDarkMode'] is bool ? json['isDarkMode'] as bool : true,
      saveNextToSource: json['saveNextToSource'] is bool
          ? json['saveNextToSource'] as bool
          : false,
    );
  }
}

class HistoryService {
  static const String _configFileName = 'anylive_config.json';
  static const String _historyIndexFileName = 'history_index.json';

  static Future<File> _getConfigFile() async {
    final supportDir = await getApplicationSupportDirectory();
    await supportDir.create(recursive: true);
    return File('${supportDir.path}${Platform.pathSeparator}$_configFileName');
  }

  static Future<Directory> getDefaultHistoryDir() async {
    final baseDir = (Platform.isIOS || Platform.isAndroid)
        ? await getApplicationDocumentsDirectory()
        : await getApplicationSupportDirectory();
    final dir = Directory(
      '${baseDir.path}${Platform.pathSeparator}livepack_history',
    );
    await dir.create(recursive: true);
    return dir;
  }

  static Future<AppSettingsData> loadSettings() async {
    try {
      final file = await _getConfigFile();
      if (!await file.exists()) return AppSettingsData.defaults();
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return AppSettingsData.fromJson(json);
    } catch (_) {
      return AppSettingsData.defaults();
    }
  }

  static Future<void> saveSettings(AppSettingsData settings) async {
    try {
      final file = await _getConfigFile();
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(settings.toJson()),
      );
    } catch (_) {}
  }

  static Future<String> resolveActiveHistoryDir(
    AppSettingsData settings,
  ) async {
    final custom = settings.historyDir;
    if (custom != null && custom.trim().isNotEmpty) {
      try {
        final dir = Directory(custom);
        await dir.create(recursive: true);
        return dir.path;
      } catch (_) {}
    }
    final fallback = await getDefaultHistoryDir();
    return fallback.path;
  }

  static bool isInsideDir(String filePath, String dirPath) {
    if (filePath.isEmpty || dirPath.isEmpty) return false;
    final f = File(filePath).absolute.path;
    final d = Directory(dirPath).absolute.path;
    final normF = Platform.isWindows ? f.toLowerCase() : f;
    final normD = Platform.isWindows ? d.toLowerCase() : d;
    final prefix = normD.endsWith(Platform.pathSeparator)
        ? normD
        : '$normD${Platform.pathSeparator}';
    return normF.startsWith(prefix);
  }

  static Future<List<HistoryEntry>> loadHistory(String historyDirPath) async {
    try {
      final indexFile = File(
        '$historyDirPath${Platform.pathSeparator}$_historyIndexFileName',
      );
      if (!await indexFile.exists()) return [];
      final raw = jsonDecode(await indexFile.readAsString());
      if (raw is! List) return [];
      return raw
          .whereType<Map<String, dynamic>>()
          .map(HistoryEntry.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveHistory(
    String historyDirPath,
    List<HistoryEntry> items,
  ) async {
    final dir = Directory(historyDirPath);
    await dir.create(recursive: true);
    final indexFile = File(
      '${dir.path}${Platform.pathSeparator}$_historyIndexFileName',
    );
    await indexFile.writeAsString(
      const JsonEncoder.withIndent('  ')
          .convert(items.map((e) => e.toJson()).toList()),
    );
  }

  static Future<String> saveLivePackCopy({
    required String historyDirPath,
    required String fileName,
    required Uint8List bytes,
  }) async {
    final dir = Directory(historyDirPath);
    await dir.create(recursive: true);
    final baseName = fileName.split(RegExp(r'[/\\]')).last;
    final safeName = baseName.toLowerCase().endsWith('.livepack')
        ? baseName
        : '$baseName.livepack';
    final targetFile = File(
      '${dir.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_$safeName',
    );
    await targetFile.writeAsBytes(bytes);
    return targetFile.path;
  }

  static Future<({List<HistoryEntry> updatedItems, int migratedCount})>
      changeHistoryDirectory({
    required String oldDirPath,
    required String newDirPath,
    required List<HistoryEntry> currentItems,
  }) async {
    final newDir = Directory(newDirPath);
    await newDir.create(recursive: true);

    final probeFile = File(
      '${newDir.path}${Platform.pathSeparator}.anylive_write_test',
    );
    await probeFile.writeAsString('ok');
    await probeFile.delete();

    int migratedCount = 0;
    final updated = <HistoryEntry>[];

    for (final item in currentItems) {
      var nextItem = item;
      if (item.openPath.isNotEmpty && isInsideDir(item.openPath, oldDirPath)) {
        final srcFile = File(item.openPath);
        if (await srcFile.exists()) {
          final fileName = srcFile.uri.pathSegments.last;
          var destFile = File(
            '${newDir.path}${Platform.pathSeparator}$fileName',
          );
          if (await destFile.exists()) {
            destFile = File(
              '${newDir.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_$fileName',
            );
          }
          await srcFile.copy(destFile.path);
          try {
            await srcFile.delete();
          } catch (_) {}

          final updateDisplay = item.displayPath == item.openPath ||
              isInsideDir(item.displayPath, oldDirPath);
          nextItem = item.copyWith(
            openPath: destFile.path,
            displayPath: updateDisplay ? destFile.path : item.displayPath,
          );
          migratedCount++;
        }
      }
      updated.add(nextItem);
    }

    await saveHistory(newDir.path, updated);

    try {
      final oldIndex = File(
        '$oldDirPath${Platform.pathSeparator}$_historyIndexFileName',
      );
      if (await oldIndex.exists() && oldDirPath != newDir.path) {
        await oldIndex.delete();
      }
    } catch (_) {}

    return (updatedItems: updated, migratedCount: migratedCount);
  }

  static Future<void> deleteManagedFileIfInside(
    HistoryEntry entry,
    String historyDirPath,
  ) async {
    if (entry.openPath.isEmpty) return;
    if (isInsideDir(entry.openPath, historyDirPath)) {
      try {
        final f = File(entry.openPath);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
  }
}