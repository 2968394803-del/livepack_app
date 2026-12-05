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

  DiscoveredDevice({required this.name, required this.ip, required this.port});
}

class LanTransferService {
  static HttpServer? _httpServer;
  static RawDatagramSocket? _udpSocket;
  static const int httpPort = 8089;
  static const int udpPort = 8088;

  /// 获取局域网本机 IP
  static Future<String?> getLocalIp() async {
    try {
      final info = NetworkInfo();
      final wifiIp = await info.getWifiIP();
      if (wifiIp != null && wifiIp.isNotEmpty) return wifiIp;
    } catch (_) {}

    for (var interface in await NetworkInterface.list()) {
      for (var addr in interface.addresses) {
        if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
          return addr.address;
        }
      }
    }
    return null;
  }

  /// 【电脑端】启动接收服务 + 启动雷达响应广播
  static Future<String?> startReceiver({
    required String deviceName,
    required Function(String fileName, Uint8List bytes) onFileReceived,
  }) async {
    await stopReceiver();

    // 1. 启动 HTTP 接收服务
    final router = Router();
    router.post('/upload', (Request request) async {
      final fileNameHeader = request.headers['x-file-name'];
      final fileName = fileNameHeader != null
          ? Uri.decodeComponent(fileNameHeader)
          : 'received_${DateTime.now().millisecondsSinceEpoch}.livepack';

      final bytes = await request.read().expand((bit) => bit).toList();
      onFileReceived(fileName, Uint8List.fromList(bytes));
      return Response.ok('OK');
    });

    final handler = const Pipeline()
        .addMiddleware(logRequests())
        .addHandler(router.call);

    try {
      _httpServer = await shelf_io.serve(handler, InternetAddress.anyIPv4, httpPort);

      // 2. 启动 UDP 雷达监听（响应手机的搜索）
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udpSocket?.broadcastEnabled = true;
      _udpSocket?.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = _udpSocket?.receive();
          if (datagram != null) {
            final msg = utf8.decode(datagram.data);
            if (msg.startsWith('LIVEPACK_DISCOVERY_PING')) {
              // 告诉手机：我是这台电脑，这是我的名字和端口
              final responseData = utf8.encode(
                jsonEncode({
                  'name': deviceName,
                  'port': httpPort,
                }),
              );
              _udpSocket?.send(responseData, datagram.address, datagram.port);
            }
          }
        }
      });

      return await getLocalIp();
    } catch (e) {
      return null;
    }
  }

  /// 停止服务
  static Future<void> stopReceiver() async {
    _udpSocket?.close();
    _udpSocket = null;
    await _httpServer?.close(force: true);
    _httpServer = null;
  }

  /// 【手机端】发射雷达信号，自动搜索当前 Wi-Fi 下开着软件的电脑
  static Future<List<DiscoveredDevice>> discoverDevices({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final List<DiscoveredDevice> devices = [];
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      // 向局域网广播搜索信号
      final pingData = utf8.encode('LIVEPACK_DISCOVERY_PING');
      socket.send(pingData, InternetAddress('255.255.255.255'), udpPort);

      final completer = Completer<List<DiscoveredDevice>>();
      socket.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = socket?.receive();
          if (datagram != null) {
            try {
              final json = jsonDecode(utf8.decode(datagram.data));
              final name = json['name'] as String;
              final port = json['port'] as int;
              final ip = datagram.address.address;

              if (!devices.any((d) => d.ip == ip && d.port == port)) {
                devices.add(DiscoveredDevice(name: name, ip: ip, port: port));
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

  /// 【手机端】把实况照片直接全速发送给选中的电脑
  static Future<bool> sendToDevice({
    required DiscoveredDevice target,
    required String fileName,
    required Uint8List fileBytes,
  }) async {
    try {
      final url = Uri.parse('http://${target.ip}:${target.port}/upload');
      final response = await http.post(
        url,
        headers: {
          'x-file-name': Uri.encodeComponent(fileName),
          'Content-Type': 'application/octet-stream',
        },
        body: fileBytes,
      ).timeout(const Duration(seconds: 20));

      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}