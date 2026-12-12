import 'dart:convert';
import 'dart:typed_data';
import '../models/livepack_model.dart';

class HtmlExportService {
  static String _imageMime(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  static String _videoMime(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.mov')) return 'video/quicktime';
    return 'video/mp4';
  }

  static String _ext(String path, String fallback) {
    final dot = path.lastIndexOf('.');
    if (dot != -1 && dot < path.length - 1) {
      return path.substring(dot).toLowerCase();
    }
    return fallback;
  }

  static Future<Uint8List> buildHtmlBytes(UnpackedLivePhoto photo) async {
    final imgBytes = await photo.coverImage.readAsBytes();
    final vidBytes = await photo.motionVideo.readAsBytes();

    final imgBase64 = base64Encode(imgBytes);
    final vidBase64 = base64Encode(vidBytes);
    final imgMime = _imageMime(photo.coverImage.path);
    final vidMime = _videoMime(photo.motionVideo.path);
    final imgExt = _ext(photo.coverImage.path, '.jpg');
    final vidExt = _ext(photo.motionVideo.path, '.mp4');

    final html = '''<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <title>AnyLive 实况照片</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      background: #0e0e10;
      color: #f5f5f7;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      min-height: 100vh;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      padding: 16px;
    }
    .card {
      position: relative;
      max-width: 92vw;
      max-height: 78vh;
      border-radius: 16px;
      overflow: hidden;
      background: #000;
      box-shadow: 0 20px 50px rgba(0, 0, 0, 0.6);
      cursor: pointer;
      -webkit-user-select: none;
      user-select: none;
      -webkit-touch-callout: none;
    }
    .cover {
      display: block;
      max-width: 92vw;
      max-height: 78vh;
      object-fit: contain;
      pointer-events: none;
    }
    .motion {
      position: absolute;
      inset: 0;
      width: 100%;
      height: 100%;
      object-fit: contain;
      opacity: 0;
      transition: opacity 0.22s ease;
      pointer-events: none;
      background: #000;
    }
    .card.playing .motion {
      opacity: 1;
    }
    .badge {
      position: absolute;
      top: 14px;
      left: 14px;
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 6px 12px;
      border-radius: 999px;
      font-size: 13px;
      font-weight: 600;
      background: rgba(0, 0, 0, 0.55);
      color: #fff;
      border: 1px solid rgba(255, 255, 255, 0.25);
      backdrop-filter: blur(8px);
      -webkit-backdrop-filter: blur(8px);
      transition: all 0.2s ease;
      z-index: 2;
    }
    .card.playing .badge {
      background: rgba(255, 193, 7, 0.92);
      color: #111;
      border-color: transparent;
    }
    .dot {
      width: 8px;
      height: 8px;
      border-radius: 50%;
      border: 2px solid currentColor;
    }
    .toolbar {
      margin-top: 16px;
      display: flex;
      gap: 12px;
      flex-wrap: wrap;
      justify-content: center;
    }
    .btn {
      padding: 8px 16px;
      border-radius: 999px;
      background: #232329;
      color: #e4e4e7;
      text-decoration: none;
      font-size: 13px;
      border: 1px solid #35353e;
    }
    .btn:hover { background: #303038; }
    .tip {
      margin-top: 10px;
      font-size: 12px;
      color: #8e8e93;
    }
  </style>
</head>
<body>
  <div class="card" id="liveCard">
    <img class="cover" id="coverImg" src="data:$imgMime;base64,$imgBase64" alt="AnyLive Photo" />
    <video class="motion" id="motionVid" playsinline webkit-playsinline preload="auto"
           src="data:$vidMime;base64,$vidBase64"></video>
    <div class="badge" id="badge">
      <span class="dot"></span>
      <span id="badgeText">LIVE 点击播放</span>
    </div>
  </div>

  <div class="toolbar">
    <a class="btn" href="data:$imgMime;base64,$imgBase64" download="anylive_cover$imgExt">保存原画封面图</a>
    <a class="btn" href="data:$vidMime;base64,$vidBase64" download="anylive_video$vidExt">保存实况视频</a>
  </div>
  <div class="tip">AnyLive · 无损跨设备实况导出 · 无需安装软件即可播放</div>

  <script>
    const card = document.getElementById('liveCard');
    const vid = document.getElementById('motionVid');
    const badgeText = document.getElementById('badgeText');
    let isPlaying = false;

    function startLive(allowMuteFallback) {
      if (isPlaying) return;
      isPlaying = true;
      card.classList.add('playing');
      badgeText.textContent = '正在播放实况';
      vid.currentTime = 0;
      vid.muted = false;
      const p = vid.play();
      if (p && p.catch) {
        p.catch(() => {
          if (allowMuteFallback) {
            vid.muted = true;
            vid.play().catch(() => stopLive());
          } else {
            stopLive();
          }
        });
      }
    }

    function stopLive() {
      isPlaying = false;
      card.classList.remove('playing');
      badgeText.textContent = 'LIVE 点击播放';
      vid.pause();
      vid.currentTime = 0;
    }

    card.addEventListener('click', () => {
      if (isPlaying) stopLive();
      else startLive(false);
    });

    card.addEventListener('pointerenter', (e) => {
      if (e.pointerType === 'mouse') startLive(true);
    });

    card.addEventListener('pointerleave', (e) => {
      if (e.pointerType === 'mouse') stopLive();
    });

    card.addEventListener('contextmenu', (e) => e.preventDefault());
    vid.addEventListener('ended', stopLive);
  </script>
</body>
</html>''';

    return Uint8List.fromList(utf8.encode(html));
  }
}