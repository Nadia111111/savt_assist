import 'package:flutter/material.dart';

/// Анимированный индикатор набора сообщения / ответа внизу ленты чата.
class BotTypingIndicator extends StatefulWidget {
  final String senderName;
  final String actionVerb;
  final String? textOverride;

  const BotTypingIndicator({
    super.key,
    this.senderName = 'Ася',
    this.actionVerb = 'думает…',
    this.textOverride,
  });

  @override
  State<BotTypingIndicator> createState() => _BotTypingIndicatorState();
}

class _BotTypingIndicatorState extends State<BotTypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = widget.senderName.trim().isNotEmpty
        ? widget.senderName.trim()
        : 'Ася';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _AnimatedDots(controller: _controller, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Text(
                widget.textOverride ?? '$name ${widget.actionVerb}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnimatedDots extends StatelessWidget {
  final AnimationController controller;
  final Color color;

  const _AnimatedDots({
    required this.controller,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final phase = (controller.value - i * 0.2) % 1.0;
            final intensity = phase < 0.5 ? (phase * 2) : ((1.0 - phase) * 2);
            final scale = 0.65 + 0.45 * intensity;
            final opacity = 0.35 + 0.65 * intensity;
            return Container(
              margin: EdgeInsets.only(right: i < 2 ? 3 : 0),
              child: Transform.scale(
                scale: scale,
                child: Opacity(
                  opacity: opacity.clamp(0.3, 1.0),
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}
