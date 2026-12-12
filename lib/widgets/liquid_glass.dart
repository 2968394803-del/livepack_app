import 'dart:ui';

import 'package:material_ui/material_ui.dart';

/// 苹果液态玻璃容器（实时背景模糊 + 45° 镜面玻璃高光描边 + 通透层）
class LiquidGlassBox extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final double blur;
  final bool isDark;
  final Color? tintColor;
  final double tintAlpha;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final List<BoxShadow>? boxShadow;

  const LiquidGlassBox({
    super.key,
    required this.child,
    required this.isDark,
    this.borderRadius = 24,
    this.blur = 24,
    this.tintColor,
    this.tintAlpha = 0.14,
    this.padding,
    this.width,
    this.height,
    this.boxShadow,
  });

  @override
  Widget build(BuildContext context) {
    final baseColors = tintColor != null
        ? [
            tintColor!.withValues(alpha: (tintAlpha + 0.12).clamp(0.0, 1.0)),
            tintColor!.withValues(alpha: tintAlpha),
          ]
        : (isDark
              ? [
                  const Color(0xFF2C2F3A).withValues(alpha: 0.54),
                  const Color(0xFF191B22).withValues(alpha: 0.44),
                ]
              : [
                  Colors.white.withValues(alpha: 0.72),
                  Colors.white.withValues(alpha: 0.48),
                ]);

    final rimColors = isDark
        ? [
            Colors.white.withValues(alpha: 0.36),
            Colors.white.withValues(alpha: 0.08),
            (tintColor ?? Colors.white).withValues(alpha: 0.20),
          ]
        : [
            Colors.white.withValues(alpha: 0.94),
            Colors.white.withValues(alpha: 0.35),
            (tintColor ?? Colors.white).withValues(alpha: 0.65),
          ];

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow:
            boxShadow ??
            [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.36 : 0.10),
                blurRadius: 22,
                offset: const Offset(0, 8),
              ),
            ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: CustomPaint(
            foregroundPainter: _LiquidGlassRimPainter(
              borderRadius: borderRadius,
              rimColors: rimColors,
            ),
            child: Container(
              padding: padding,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(borderRadius),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: baseColors,
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidGlassRimPainter extends CustomPainter {
  final double borderRadius;
  final List<Color> rimColors;

  _LiquidGlassRimPainter({required this.borderRadius, required this.rimColors});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(0.6),
      Radius.circular(borderRadius),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: rimColors,
        stops: const [0.0, 0.52, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.rimColors != rimColors;
  }
}

/// 苹果液态玻璃交互按钮（支持轻弹按压、桌面端悬停提亮、可选主题着色）
class LiquidGlassButton extends StatefulWidget {
  final VoidCallback? onPressed;
  final IconData? icon;
  final String label;
  final bool isDark;
  final Color? tintColor;
  final Color? foregroundColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final double fontSize;
  final double iconSize;

  const LiquidGlassButton({
    super.key,
    required this.onPressed,
    required this.label,
    required this.isDark,
    this.icon,
    this.tintColor,
    this.foregroundColor,
    this.borderRadius = 999,
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
    this.fontSize = 14,
    this.iconSize = 17,
  });

  @override
  State<LiquidGlassButton> createState() => _LiquidGlassButtonState();
}

class _LiquidGlassButtonState extends State<LiquidGlassButton> {
  bool _isPressed = false;
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final fg =
        widget.foregroundColor ??
        (widget.isDark ? Colors.white : const Color(0xFF1A1D1F));
    final tint = widget.tintColor;
    final baseAlpha = tint != null ? (_isHovered ? 0.34 : 0.24) : 0.14;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _isPressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _isPressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _isPressed = false) : null,
        onTap: widget.onPressed,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 160),
          opacity: enabled ? 1.0 : 0.45,
          child: AnimatedScale(
            scale: _isPressed ? 0.95 : (_isHovered ? 1.02 : 1.0),
            duration: const Duration(milliseconds: 130),
            curve: Curves.easeOutCubic,
            child: LiquidGlassBox(
              isDark: widget.isDark,
              borderRadius: widget.borderRadius,
              blur: 22,
              tintColor: tint ?? (_isHovered ? Colors.white : null),
              tintAlpha: tint != null ? baseAlpha : (_isHovered ? 0.12 : 0.08),
              padding: widget.padding,
              boxShadow: [
                BoxShadow(
                  color: (tint ?? Colors.black).withValues(
                    alpha: tint != null ? 0.24 : (widget.isDark ? 0.36 : 0.10),
                  ),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null) ...[
                    Icon(widget.icon, size: widget.iconSize, color: fg),
                    const SizedBox(width: 7),
                  ],
                  Text(
                    widget.label,
                    style: TextStyle(
                      fontSize: widget.fontSize,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
