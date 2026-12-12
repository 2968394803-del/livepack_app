import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../models/livepack_model.dart';
import 'liquid_glass.dart';

class LivePhotoViewer extends StatefulWidget {
  final UnpackedLivePhoto photo;
  final bool showBadge;
  final ValueChanged<bool>? onPlayingChanged;
  final ValueChanged<bool>? onZoomChanged;

  const LivePhotoViewer({
    super.key,
    required this.photo,
    this.showBadge = true,
    this.onPlayingChanged,
    this.onZoomChanged,
  });

  @override
  State<LivePhotoViewer> createState() => _LivePhotoViewerState();
}

class _LivePhotoViewerState extends State<LivePhotoViewer>
    with SingleTickerProviderStateMixin {
  VideoPlayerController? _controller;
  bool _isPlaying = false;
  bool _isReady = false;

  final TransformationController _transController = TransformationController();
  late AnimationController _animController;
  Animation<Matrix4>? _zoomAnimation;
  TapDownDetails? _doubleTapDetails;

  @override
  void initState() {
    super.initState();
    _initVideo();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_zoomAnimation != null) {
          _transController.value = _zoomAnimation!.value;
        }
      });

    _transController.addListener(_onTransformChanged);
  }

  void _onTransformChanged() {
    final scale = _transController.value.getMaxScaleOnAxis();
    final isZoomed = scale > 1.05;
    widget.onZoomChanged?.call(isZoomed);
  }

  Future<void> _initVideo() async {
    final oldController = _controller;
    oldController?.removeListener(_onVideoTick);
    _controller = null;

    if (mounted) {
      setState(() {
        _isReady = false;
        _isPlaying = false;
      });
    } else {
      _isReady = false;
      _isPlaying = false;
    }
    widget.onPlayingChanged?.call(false);

    await oldController?.dispose();

    final controller = VideoPlayerController.file(widget.photo.motionVideo);
    _controller = controller;
    try {
      await controller.initialize();
      if (!mounted || _controller != controller) {
        await controller.dispose();
        return;
      }
      controller.addListener(_onVideoTick);
      setState(() => _isReady = true);
    } catch (_) {
      await controller.dispose();
      if (_controller == controller) {
        _controller = null;
      }
    }
  }

  void _onVideoTick() {
    final controller = _controller;
    if (controller == null || !_isPlaying) return;
    final val = controller.value;
    if (val.isInitialized &&
        val.duration > Duration.zero &&
        val.position > Duration.zero &&
        val.position >= val.duration - const Duration(milliseconds: 80) &&
        !val.isPlaying) {
      _stopLive();
    }
  }

  @override
  void didUpdateWidget(covariant LivePhotoViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photo.motionVideo.path != widget.photo.motionVideo.path ||
        oldWidget.photo.coverImage.path != widget.photo.coverImage.path) {
      _resetZoom(animated: false);
      _initVideo();
    }
  }

  void _resetZoom({bool animated = true}) {
    if (_transController.value.isIdentity()) return;
    if (!animated) {
      _transController.value = Matrix4.identity();
      return;
    }
    _zoomAnimation = Matrix4Tween(
      begin: _transController.value,
      end: Matrix4.identity(),
    ).animate(CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic));
    _animController.forward(from: 0);
  }

  void _handleDoubleTap() {
    final scale = _transController.value.getMaxScaleOnAxis();
    if (scale > 1.2) {
      _resetZoom(animated: true);
    } else {
      final position = _doubleTapDetails?.localPosition ?? Offset.zero;
      const targetScale = 2.6;
      final x = -position.dx * (targetScale - 1);
      final y = -position.dy * (targetScale - 1);
      final zoomedMatrix = Matrix4.identity()
        ..setTranslationRaw(x, y, 0)
        ..scaleByDouble(targetScale, targetScale, 1.0, 1.0);

      _zoomAnimation = Matrix4Tween(
        begin: _transController.value,
        end: zoomedMatrix,
      ).animate(CurvedAnimation(parent: _animController, curve: Curves.easeOutCubic));
      _animController.forward(from: 0);
    }
  }

  Future<void> _startLive() async {
    final controller = _controller;
    if (!_isReady || controller == null || _isPlaying) return;
    setState(() => _isPlaying = true);
    widget.onPlayingChanged?.call(true);
    await controller.seekTo(Duration.zero);
    if (!mounted || _controller != controller || !_isPlaying) return;
    await controller.play();
  }

  Future<void> _stopLive() async {
    final controller = _controller;
    if (!_isPlaying) return;
    if (mounted) {
      setState(() => _isPlaying = false);
    } else {
      _isPlaying = false;
    }
    widget.onPlayingChanged?.call(false);
    if (controller != null) {
      await controller.pause();
      await controller.seekTo(Duration.zero);
    }
  }

  @override
  void dispose() {
    _transController.removeListener(_onTransformChanged);
    _transController.dispose();
    _animController.dispose();
    _controller?.removeListener(_onVideoTick);
    _controller?.dispose();
    _controller = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;

    return GestureDetector(
      onDoubleTapDown: (details) => _doubleTapDetails = details,
      onDoubleTap: _handleDoubleTap,
      onLongPressStart: (_) => _startLive(),
      onLongPressEnd: (_) => _stopLive(),
      onLongPressCancel: _stopLive,
      child: Container(
        color: Colors.black,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                transformationController: _transController,
                minScale: 1.0,
                maxScale: 4.5,
                panEnabled: true,
                scaleEnabled: true,
                clipBehavior: Clip.none,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 底层静态原画
                    FittedBox(
                      fit: BoxFit.contain,
                      child: Image.file(widget.photo.coverImage),
                    ),

                    // 顶层动态视频，100% 同步放大位置与倍率
                    if (_isReady && controller != null && controller.value.isInitialized)
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _isPlaying ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 140),
                          child: FittedBox(
                            fit: BoxFit.contain,
                            child: SizedBox(
                              width: controller.value.size.width > 0
                                  ? controller.value.size.width
                                  : 1080,
                              height: controller.value.size.height > 0
                                  ? controller.value.size.height
                                  : 1920,
                              child: VideoPlayer(controller),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

            if (widget.showBadge)
              Positioned(
                top: 16,
                left: 16,
                child: LiquidGlassBox(
                  isDark: true,
                  borderRadius: 999,
                  blur: 18,
                  tintColor: _isPlaying ? const Color(0xFFF5B82E) : null,
                  tintAlpha: _isPlaying ? 0.36 : 0.14,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.motion_photos_on,
                        size: 16,
                        color: _isPlaying
                            ? const Color(0xFFFFE082)
                            : Colors.white,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _isPlaying ? '正在播放' : '实况 LIVE',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: _isPlaying
                              ? const Color(0xFFFFE082)
                              : Colors.white,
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


