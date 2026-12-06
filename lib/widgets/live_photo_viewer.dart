import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../models/livepack_model.dart';

class LivePhotoViewer extends StatefulWidget {
  final UnpackedLivePhoto photo;

  const LivePhotoViewer({super.key, required this.photo});

  @override
  State<LivePhotoViewer> createState() => _LivePhotoViewerState();
}

class _LivePhotoViewerState extends State<LivePhotoViewer> {
  VideoPlayerController? _controller;
  bool _isPlaying = false;
  bool _isReady = false;

  @override
  void initState() {
    super.initState();
    _initVideo();
  }

  Future<void> _initVideo() async {
    final oldController = _controller;
    _controller = null;
    _isReady = false;
    _isPlaying = false;
    await oldController?.dispose();

    final controller = VideoPlayerController.file(widget.photo.motionVideo);
    _controller = controller;
    await controller.initialize();
    controller.addListener(_onVideoTick);
    if (mounted) {
      setState(() => _isReady = true);
    }
  }

  void _onVideoTick() {
    final controller = _controller;
    if (controller == null || !_isPlaying) return;
    final val = controller.value;
    if (val.isInitialized &&
        val.duration > Duration.zero &&
        val.position >= val.duration &&
        !val.isPlaying) {
      _stopLive();
    }
  }

  @override
  void didUpdateWidget(covariant LivePhotoViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photo.motionVideo.path != widget.photo.motionVideo.path) {
      _initVideo();
    }
  }

  Future<void> _startLive() async {
    final controller = _controller;
    if (!_isReady || controller == null || _isPlaying) return;
    setState(() => _isPlaying = true);
    await controller.seekTo(Duration.zero);
    await controller.play();
  }

  Future<void> _stopLive() async {
    final controller = _controller;
    if (!_isPlaying) return;
    setState(() => _isPlaying = false);
    if (controller != null) {
      await controller.pause();
      await controller.seekTo(Duration.zero);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onVideoTick);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return GestureDetector(
      onLongPressStart: (_) => _startLive(),
      onLongPressEnd: (_) => _stopLive(),
      onTap: () => _isPlaying ? _stopLive() : _startLive(),
      child: Container(
        color: Colors.black,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // 底层：高清静态封面
            Positioned.fill(
              child: Image.file(widget.photo.coverImage, fit: BoxFit.contain),
            ),

            // 顶层：实况视频，平时透明，播放时 200ms 丝滑淡入
            if (_isReady && controller != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _isPlaying ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: controller.value.aspectRatio > 0
                            ? controller.value.aspectRatio
                            : 16 / 9,
                        child: VideoPlayer(controller),
                      ),
                    ),
                  ),
                ),
              ),

            // 左上角仿 iPhone "LIVE" 实况角标
            Positioned(
              top: 16,
              left: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: _isPlaying
                      ? Colors.amber.withValues(alpha: 0.9)
                      : Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white30),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.motion_photos_on,
                      size: 16,
                      color: _isPlaying ? Colors.black : Colors.white,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isPlaying ? '正在播放' : '实况 LIVE',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: _isPlaying ? Colors.black : Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
