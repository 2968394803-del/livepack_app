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

class LanTransferService {
  static HttpServer? _httpServer;
  static RawDatagramSocket? _udpSocket;
  static const int httpPort = 8089;
  static const int udpPort = 8088;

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

  /// 获取最优先的局域网本机 IP（优先 Wi-Fi / 192.168 段）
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

  /// 【电脑端 & 手机端通用】启动 HTTP 接收服务 + UDP 雷达响应广播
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
                _udpSocket?.send(responseData, datagram.address, datagram.port);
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

  /// 停止接收服务
  static Future<void> stopReceiver() async {
    _udpSocket?.close();
    _udpSocket = null;
    await _httpServer?.close(force: true);
    _httpServer = null;
  }

  /// 收集广播目标地址（全局广播 + 各网卡 /24 子网广播）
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

  /// 【电脑端 & 手机端通用】雷达搜索同一 Wi-Fi 下在线设备（自动排除自己）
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
              if (localIps.contains(ip)) return; // 过滤本机回环

              final json = jsonDecode(
                utf8.decode(datagram.data, allowMalformed: true),
              );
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

  /// 【直连兜底】通过对方显示的 IP 验证并获取设备信息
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

  /// 全速发送实况包到目标设备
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
