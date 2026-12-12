import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

class DiscoveredDevice {
  final String name;
  final String ip;
  final int port;
  final String platform;

  DiscoveredDevice({
    required this.name,
    required this.ip,
    required this.port,
    this.platform = 'unknown',
  });
}

sealed class QrActionResult {}

class QrSendToDeviceAction extends QrActionResult {
  final DiscoveredDevice device;
  QrSendToDeviceAction(this.device);
}

class QrPullPackAction extends QrActionResult {
  final String packUrl;
  QrPullPackAction(this.packUrl);
}

class LanTransferService {
  static HttpServer? _httpServer;
  static RawDatagramSocket? _udpSocket;
  static const int httpPort = 8089;
  static const int udpPort = 8088;

  static final Map<String, ({String fileName, Uint8List packBytes, Uint8List htmlBytes})>
      _sharedPacks = {};

  /// 生成本机收件二维码内容
  static String buildReceiveQrPayload({
    required String ip,
    required String deviceName,
  }) {
    return 'anylive://send?ip=${Uri.encodeComponent(ip)}&port=$httpPort&name=${Uri.encodeComponent(deviceName)}';
  }

  /// 注册当前实况到本机 HTTP 服务，返回供扫码预览和直链下载的 URL
  static String registerSharedPack({
    required String ip,
    required String fileName,
    required Uint8List packBytes,
    required Uint8List htmlBytes,
  }) {
    final token = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    if (_sharedPacks.length >= 10) {
      _sharedPacks.remove(_sharedPacks.keys.first);
    }
    _sharedPacks[token] = (
      fileName: fileName,
      packBytes: packBytes,
      htmlBytes: htmlBytes,
    );
    return 'http://$ip:$httpPort/live/$token';
  }

  /// 解析扫码得到的二维码内容
  static QrActionResult? parseQrPayload(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;

    final uri = Uri.tryParse(text);
    if (uri != null && uri.scheme == 'anylive' && uri.host == 'send') {
      final ip = uri.queryParameters['ip']?.trim() ?? '';
      final port =
          int.tryParse(uri.queryParameters['port'] ?? '') ?? httpPort;
      final name = uri.queryParameters['name']?.trim();
      if (ip.isNotEmpty) {
        return QrSendToDeviceAction(
          DiscoveredDevice(
            name: (name != null && name.isNotEmpty) ? name : ip,
            ip: ip,
            port: port,
          ),
        );
      }
    }

    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      final path = uri.path;
      if (path.startsWith('/live/')) {
        final token = path.substring('/live/'.length);
        if (token.isNotEmpty) {
          final packUri = uri.replace(path: '/pack/$token');
          return QrPullPackAction(packUri.toString());
        }
      }
      if (path.startsWith('/pack/')) {
        return QrPullPackAction(text);
      }
    }

    return null;
  }

  /// 从分享二维码 URL 拉取 .livepack 文件
  static Future<({String fileName, Uint8List bytes})?> downloadPackFromUrl(
    String packUrl,
  ) async {
    try {
      final resp = await http
          .get(Uri.parse(packUrl))
          .timeout(const Duration(seconds: 60));
      if (resp.statusCode != 200) return null;

      final headerName = resp.headers['x-file-name'];
      final fileName = (headerName != null && headerName.isNotEmpty)
          ? Uri.decodeComponent(headerName)
          : 'qr_live_${DateTime.now().millisecondsSinceEpoch}.livepack';
      return (fileName: fileName, bytes: resp.bodyBytes);
    } catch (_) {
      return null;
    }
  }

  /// 获取所有本机局域网 IPv4 地址
  static Future<List<String>> getAllLocalIps() async {
    final ips = <String>[];
    try {
      for (final iface in await NetworkInterface.list()) {
        for (final addr in iface.addresses) {
          if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
            ips.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return ips;
  }

  /// 获取最优先的局域网本机 IP（优先 192.168 段）
  static Future<String?> getLocalIp() async {
    try {
      final info = NetworkInfo();
      final wifiIp = await info.getWifiIP();
      if (wifiIp != null && wifiIp.isNotEmpty) return wifiIp;
    } catch (_) {}

    final ips = await getAllLocalIps();
    if (ips.isEmpty) return null;

    for (final ip in ips) {
      if (ip.startsWith('192.168.')) return ip;
    }
    for (final ip in ips) {
      if (ip.startsWith('10.')) return ip;
    }
    return ips.first;
  }

  /// 启动 HTTP 接收与二维码分享服务 + UDP 雷达响应广播
  static Future<String?> startReceiver({
    required String deviceName,
    required Function(String fileName, Uint8List bytes) onFileReceived,
  }) async {
    await stopReceiver();

    final router = Router();

    router.get('/ping', (Request request) {
      return Response.ok(
        jsonEncode({
          'name': deviceName,
          'port': httpPort,
          'platform': Platform.operatingSystem,
        }),
        headers: {'Content-Type': 'application/json; charset=utf-8'},
      );
    });

    router.get('/live/<token>', (Request request, String token) {
      final entry = _sharedPacks[token];
      if (entry == null) {
        return Response.notFound(
          '分享链接已失效，请在原设备重新生成二维码',
          headers: {'Content-Type': 'text/plain; charset=utf-8'},
        );
      }
      return Response.ok(
        entry.htmlBytes,
        headers: {'Content-Type': 'text/html; charset=utf-8'},
      );
    });

    router.get('/pack/<token>', (Request request, String token) {
      final entry = _sharedPacks[token];
      if (entry == null) {
        return Response.notFound('Not found');
      }
      return Response.ok(
        entry.packBytes,
        headers: {
          'Content-Type': 'application/octet-stream',
          'x-file-name': Uri.encodeComponent(entry.fileName),
          'Content-Disposition':
              'attachment; filename="${Uri.encodeComponent(entry.fileName)}"',
        },
      );
    });

    router.post('/upload', (Request request) async {
      final fileNameHeader = request.headers['x-file-name'];
      final fileName = fileNameHeader != null
          ? Uri.decodeComponent(fileNameHeader)
          : 'received_${DateTime.now().millisecondsSinceEpoch}.livepack';

      final builder = BytesBuilder(copy: false);
      await for (final chunk in request.read()) {
        builder.add(chunk);
      }
      onFileReceived(fileName, builder.takeBytes());
      return Response.ok('OK');
    });

    final handler = const Pipeline()
        .addMiddleware(logRequests())
        .addHandler(router.call);

    try {
      _httpServer = await shelf_io.serve(
        handler,
        InternetAddress.anyIPv4,
        httpPort,
      );

      _udpSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        udpPort,
      );
      _udpSocket?.broadcastEnabled = true;
      _udpSocket?.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = _udpSocket?.receive();
          if (datagram != null) {
            try {
              final msg = utf8.decode(datagram.data, allowMalformed: true);
              if (msg.startsWith('LIVEPACK_DISCOVERY_PING')) {
                final responseData = utf8.encode(
                  jsonEncode({
                    'name': deviceName,
                    'port': httpPort,
                    'platform': Platform.operatingSystem,
                  }),
                );
                _udpSocket?.send(
                  responseData,
                  datagram.address,
                  datagram.port,
                );
              }
            } catch (_) {}
          }
        }
      });

      return await getLocalIp();
    } catch (_) {
      await stopReceiver();
      return null;
    }
  }

  static Future<void> stopReceiver() async {
    _udpSocket?.close();
    _udpSocket = null;
    await _httpServer?.close(force: true);
    _httpServer = null;
  }

  static Future<List<InternetAddress>> _collectBroadcastTargets() async {
    final targets = <String, InternetAddress>{
      '255.255.255.255': InternetAddress('255.255.255.255'),
    };
    final ips = await getAllLocalIps();
    for (final ip in ips) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        final subnetBroadcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
        targets.putIfAbsent(
          subnetBroadcast,
          () => InternetAddress(subnetBroadcast),
        );
      }
    }
    return targets.values.toList();
  }

  static Future<List<DiscoveredDevice>> discoverDevices({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final List<DiscoveredDevice> devices = [];
    final localIps = (await getAllLocalIps()).toSet();
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final pingData = utf8.encode('LIVEPACK_DISCOVERY_PING');
      final targets = await _collectBroadcastTargets();

      void sendPings() {
        for (final target in targets) {
          try {
            socket?.send(pingData, target, udpPort);
          } catch (_) {}
        }
      }

      sendPings();
      Future.delayed(const Duration(milliseconds: 400), sendPings);
      Future.delayed(const Duration(milliseconds: 900), sendPings);

      final completer = Completer<List<DiscoveredDevice>>();
      socket.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = socket?.receive();
          if (datagram != null) {
            try {
              final ip = datagram.address.address;
              if (localIps.contains(ip)) return;

              final json =
                  jsonDecode(utf8.decode(datagram.data, allowMalformed: true));
              if (json is! Map<String, dynamic>) return;
              final name = json['name'] as String?;
              final port = (json['port'] as num?)?.toInt();
              final platform = json['platform']?.toString() ?? 'unknown';
              if (name == null || port == null) return;

              if (!devices.any((d) => d.ip == ip && d.port == port)) {
                devices.add(
                  DiscoveredDevice(
                    name: name,
                    ip: ip,
                    port: port,
                    platform: platform,
                  ),
                );
              }
            } catch (_) {}
          }
        }
      });

      Future.delayed(timeout, () {
        if (!completer.isCompleted) completer.complete(devices);
      });

      return await completer.future;
    } catch (_) {
      return devices;
    } finally {
      socket?.close();
    }
  }

  static Future<DiscoveredDevice?> probeDevice(String rawInput) async {
    var cleaned = rawInput.trim().replaceFirst(RegExp(r'^https?://'), '');
    if (cleaned.isEmpty) return null;

    String ip = cleaned;
    int port = httpPort;
    if (cleaned.contains(':')) {
      final parts = cleaned.split(':');
      ip = parts[0].trim();
      port = int.tryParse(parts[1].trim()) ?? httpPort;
    }
    if (ip.isEmpty) return null;

    try {
      final url = Uri.parse('http://$ip:$port/ping');
      final response = await http.get(url).timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        return DiscoveredDevice(
          name: json['name']?.toString() ?? ip,
          ip: ip,
          port: (json['port'] as num?)?.toInt() ?? port,
          platform: json['platform']?.toString() ?? 'unknown',
        );
      }
    } catch (_) {}
    return null;
  }

  static Future<bool> sendToDevice({
    required DiscoveredDevice target,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    try {
      final url = Uri.parse('http://${target.ip}:${target.port}/upload');
      final response = await http
          .post(
            url,
            headers: {
              'x-file-name': Uri.encodeComponent(fileName),
              'Content-Type': 'application/octet-stream',
            },
            body: fileBytes,
          )
          .timeout(const Duration(seconds: 60));

      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}