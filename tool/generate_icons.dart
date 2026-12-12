import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _decodeImage(Uint8List bytes) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromList(bytes, completer.complete);
  return completer.future;
}

Future<Uint8List> _renderIconPng(
  int size, {
  required bool isIos,
  ui.Image? customImage,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final scale = size / 1024.0;
  canvas.scale(scale, scale);

  const center = ui.Offset(512, 512);
  const fullRect = ui.Rect.fromLTWH(0, 0, 1024, 1024);
  const bgColor = ui.Color(0xFF141519);

  if (!isIos) {
    final squircle = ui.RRect.fromRectAndRadius(
      const ui.Rect.fromLTWH(56, 56, 912, 912),
      const ui.Radius.circular(220),
    );
    canvas.clipRRect(squircle);
  }

  if (customImage != null) {
    if (isIos) {
      canvas.drawRect(fullRect, ui.Paint()..color = bgColor);
    }
    final src = ui.Rect.fromLTWH(
      0,
      0,
      customImage.width.toDouble(),
      customImage.height.toDouble(),
    );
    canvas.drawImageRect(
      customImage,
      src,
      fullRect,
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
  } else {
    // 1. 纯扁平哑光深炭黑底色（无渐变）
    canvas.drawRect(fullRect, ui.Paint()..color = bgColor);

    const ringColor = ui.Color(0xFFF5F5F7); // 苹果冷白
    const coreColor = ui.Color(0xFFF5B82E); // 扁平琥珀金

    // 2. 外圈缺口圆弧（对齐你发的图标比例，缺口在左上角 10:30 方向）
    const outerRadius = 265.0;
    const dotAngle = -3 * math.pi / 4; // -135°
    const halfGap = 0.56;
    const startAngle = dotAngle + halfGap;
    const sweepAngle = 2 * math.pi - halfGap * 2;

    canvas.drawArc(
      ui.Rect.fromCircle(center: center, radius: outerRadius),
      startAngle,
      sweepAngle,
      false,
      ui.Paint()
        ..color = ringColor
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 56
        ..strokeCap = ui.StrokeCap.round,
    );

    // 3. 左上角独立圆点
    final dotX = center.dx + outerRadius * math.cos(dotAngle);
    final dotY = center.dy + outerRadius * math.sin(dotAngle);
    canvas.drawCircle(
      ui.Offset(dotX, dotY),
      29,
      ui.Paint()
        ..color = ringColor
        ..style = ui.PaintingStyle.fill,
    );

    // 4. 中心实心圆核（纯扁平琥珀金）
    canvas.drawCircle(
      center,
      154,
      ui.Paint()
        ..color = coreColor
        ..style = ui.PaintingStyle.fill,
    );

    // 5. 桌面端圆角边缘极细扁平描边（深色任务栏上也能分清轮廓）
    if (!isIos) {
      final borderRRect = ui.RRect.fromRectAndRadius(
        const ui.Rect.fromLTWH(58, 58, 908, 908),
        const ui.Radius.circular(218),
      );
      canvas.drawRRect(
        borderRRect,
        ui.Paint()
          ..color = const ui.Color(0xFF282A33)
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 4,
      );
    }
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return byteData!.buffer.asUint8List();
}

Uint8List _buildIco(List<({int size, Uint8List png})> frames) {
  final builder = BytesBuilder(copy: false);

  final header = ByteData(6)
    ..setUint16(0, 0, Endian.little)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, frames.length, Endian.little);
  builder.add(header.buffer.asUint8List());

  int offset = 6 + frames.length * 16;
  for (final frame in frames) {
    final dim = frame.size >= 256 ? 0 : frame.size;
    final entry = ByteData(16)
      ..setUint8(0, dim)
      ..setUint8(1, dim)
      ..setUint8(2, 0)
      ..setUint8(3, 0)
      ..setUint16(4, 1, Endian.little)
      ..setUint16(6, 32, Endian.little)
      ..setUint32(8, frame.png.length, Endian.little)
      ..setUint32(12, offset, Endian.little);
    builder.add(entry.buffer.asUint8List());
    offset += frame.png.length;
  }

  for (final frame in frames) {
    builder.add(frame.png);
  }
  return builder.takeBytes();
}

void main() {
  testWidgets('生成扁平极简 Windows 与 iOS 图标', (tester) async {
    await tester.runAsync(() async {
      ui.Image? customImage;
      final customFile = File('custom_icon.png');
      if (customFile.existsSync()) {
        customImage = await _decodeImage(customFile.readAsBytesSync());
      }

      const winSizes = [256, 128, 64, 48, 32, 16];
      final winFrames = <({int size, Uint8List png})>[];
      for (final s in winSizes) {
        final png = await _renderIconPng(
          s,
          isIos: false,
          customImage: customImage,
        );
        winFrames.add((size: s, png: png));
      }
      final icoFile = File('windows/runner/resources/app_icon.ico');
      icoFile.parent.createSync(recursive: true);
      icoFile.writeAsBytesSync(_buildIco(winFrames));

      File('icon_preview.png').writeAsBytesSync(winFrames.first.png);

      const iosSpecs = [
        (
          file: 'Icon-App-20x20@1x.png',
          px: 20,
          size: '20x20',
          idiom: 'ipad',
          scale: '1x',
        ),
        (
          file: 'Icon-App-20x20@2x.png',
          px: 40,
          size: '20x20',
          idiom: 'iphone',
          scale: '2x',
        ),
        (
          file: 'Icon-App-20x20@2x.png',
          px: 40,
          size: '20x20',
          idiom: 'ipad',
          scale: '2x',
        ),
        (
          file: 'Icon-App-20x20@3x.png',
          px: 60,
          size: '20x20',
          idiom: 'iphone',
          scale: '3x',
        ),
        (
          file: 'Icon-App-29x29@1x.png',
          px: 29,
          size: '29x29',
          idiom: 'iphone',
          scale: '1x',
        ),
        (
          file: 'Icon-App-29x29@1x.png',
          px: 29,
          size: '29x29',
          idiom: 'ipad',
          scale: '1x',
        ),
        (
          file: 'Icon-App-29x29@2x.png',
          px: 58,
          size: '29x29',
          idiom: 'iphone',
          scale: '2x',
        ),
        (
          file: 'Icon-App-29x29@2x.png',
          px: 58,
          size: '29x29',
          idiom: 'ipad',
          scale: '2x',
        ),
        (
          file: 'Icon-App-29x29@3x.png',
          px: 87,
          size: '29x29',
          idiom: 'iphone',
          scale: '3x',
        ),
        (
          file: 'Icon-App-40x40@1x.png',
          px: 40,
          size: '40x40',
          idiom: 'ipad',
          scale: '1x',
        ),
        (
          file: 'Icon-App-40x40@2x.png',
          px: 80,
          size: '40x40',
          idiom: 'iphone',
          scale: '2x',
        ),
        (
          file: 'Icon-App-40x40@2x.png',
          px: 80,
          size: '40x40',
          idiom: 'ipad',
          scale: '2x',
        ),
        (
          file: 'Icon-App-40x40@3x.png',
          px: 120,
          size: '40x40',
          idiom: 'iphone',
          scale: '3x',
        ),
        (
          file: 'Icon-App-60x60@2x.png',
          px: 120,
          size: '60x60',
          idiom: 'iphone',
          scale: '2x',
        ),
        (
          file: 'Icon-App-60x60@3x.png',
          px: 180,
          size: '60x60',
          idiom: 'iphone',
          scale: '3x',
        ),
        (
          file: 'Icon-App-76x76@1x.png',
          px: 76,
          size: '76x76',
          idiom: 'ipad',
          scale: '1x',
        ),
        (
          file: 'Icon-App-76x76@2x.png',
          px: 152,
          size: '76x76',
          idiom: 'ipad',
          scale: '2x',
        ),
        (
          file: 'Icon-App-83.5x83.5@2x.png',
          px: 167,
          size: '83.5x83.5',
          idiom: 'ipad',
          scale: '2x',
        ),
        (
          file: 'Icon-App-1024x1024@1x.png',
          px: 1024,
          size: '1024x1024',
          idiom: 'ios-marketing',
          scale: '1x',
        ),
      ];

      final iosDir = Directory('ios/Runner/Assets.xcassets/AppIcon.appiconset');
      iosDir.createSync(recursive: true);

      final writtenPx = <String, Uint8List>{};
      for (final spec in iosSpecs) {
        if (!writtenPx.containsKey(spec.file)) {
          final png = await _renderIconPng(
            spec.px,
            isIos: true,
            customImage: customImage,
          );
          writtenPx[spec.file] = png;
          File('${iosDir.path}/${spec.file}').writeAsBytesSync(png);
        }
      }

      final contents = {
        'images': iosSpecs
            .map(
              (s) => {
                'size': s.size,
                'idiom': s.idiom,
                'filename': s.file,
                'scale': s.scale,
              },
            )
            .toList(),
        'info': {'version': 1, 'author': 'xcode'},
      };
      File(
        '${iosDir.path}/Contents.json',
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(contents));

      customImage?.dispose();
    });
  });
}
