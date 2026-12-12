import 'package:material_ui/material_ui.dart';

import 'liquid_glass.dart';

class PillNavItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;

  const PillNavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });
}

class FloatingPillNavBar extends StatelessWidget {
  final List<PillNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final bool isDark;

  const FloatingPillNavBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();

    final safeIndex = currentIndex.clamp(0, items.length - 1);
    final activeColor = isDark
        ? const Color(0xFFF5B82E)
        : const Color(0xFF235347);
    final inactiveColor = isDark
        ? Colors.white.withValues(alpha: 0.68)
        : const Color(0xFF4B5563);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: LiquidGlassBox(
          isDark: isDark,
          borderRadius: 34,
          blur: 28,
          height: 68,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.48 : 0.14),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ],
          child: LayoutBuilder(
            builder: (context, constraints) {
              final itemWidth = constraints.maxWidth / items.length;
              return Stack(
                children: [
                  // 内部悬浮液态玻璃透镜滑块
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOutCubic,
                    left: safeIndex * itemWidth + 6,
                    top: 6,
                    bottom: 6,
                    width: itemWidth - 12,
                    child: Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(28),
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: isDark
                              ? [
                                  const Color(0xFFF5B82E)
                                      .withValues(alpha: 0.28),
                                  const Color(0xFFF5B82E)
                                      .withValues(alpha: 0.12),
                                ]
                              : [
                                  Colors.white.withValues(alpha: 0.88),
                                  const Color(0xFF235347)
                                      .withValues(alpha: 0.12),
                                ],
                        ),
                        border: Border.all(
                          color: isDark
                              ? const Color(0xFFF5B82E).withValues(alpha: 0.42)
                              : Colors.white.withValues(alpha: 0.92),
                          width: 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color:
                                (isDark
                                        ? const Color(0xFFF5B82E)
                                        : Colors.black)
                                    .withValues(alpha: isDark ? 0.16 : 0.06),
                            blurRadius: 12,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                    ),
                  ),

                  Row(
                    children: List.generate(items.length, (index) {
                      final item = items[index];
                      final isSelected = index == safeIndex;
                      return Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onTap(index),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              AnimatedScale(
                                scale: isSelected ? 1.14 : 1.0,
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutBack,
                                child: Icon(
                                  isSelected ? item.activeIcon : item.icon,
                                  size: 22,
                                  color: isSelected
                                      ? activeColor
                                      : inactiveColor,
                                ),
                              ),
                              const SizedBox(height: 3),
                              AnimatedDefaultTextStyle(
                                duration: const Duration(milliseconds: 200),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? activeColor
                                      : inactiveColor,
                                ),
                                child: Text(item.label, maxLines: 1),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
