import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../main.dart';

/// Единая система уведомлений приложения в фирменном синем стиле.
///
/// Все плашки имеют одинаковый синий цвет, не дублируются в очереди
/// и закрываются свайпом в любую сторону, кроме вверх.
class AppNotifications {
  static const Color bannerColor = Color(0xFF0A7AC2);

  static ScaffoldMessengerState? _resolveMessenger(BuildContext? context) {
    if (context != null) {
      try {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger != null) return messenger;
      } catch (_) {}
    }
    final navContext = ControlPanelApp.navigatorKey.currentContext;
    if (navContext != null) {
      try {
        return ScaffoldMessenger.maybeOf(navContext);
      } catch (_) {}
    }
    return null;
  }

  /// Показывает единую синюю плашку.
  static void show(
    BuildContext context,
    String message, {
    Duration duration = const Duration(seconds: 3),
    String? actionLabel,
    VoidCallback? onAction,
    SnackBarAction? action,
    bool replace = true,
  }) {
    final messenger = _resolveMessenger(context);
    if (messenger == null || !messenger.mounted) return;

    final effectiveActionLabel = actionLabel ?? action?.label;
    final effectiveOnAction = onAction ?? action?.onPressed;

    if (replace) {
      messenger.clearSnackBars();
      messenger.removeCurrentSnackBar();
    }

    messenger.showSnackBar(
      SnackBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        dismissDirection: DismissDirection.none,
        padding: EdgeInsets.zero,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        duration: duration,
        content: AppSwipeableNotificationBanner(
          message: message,
          actionLabel: effectiveActionLabel,
          onAction: effectiveOnAction,
          onDismissed: () {
            try {
              if (messenger.mounted) {
                messenger.removeCurrentSnackBar(
                  reason: SnackBarClosedReason.swipe,
                );
              }
            } catch (_) {}
          },
          onActionPressed: () {
            try {
              effectiveOnAction?.call();
            } finally {
              try {
                if (messenger.mounted) {
                  messenger.removeCurrentSnackBar(
                    reason: SnackBarClosedReason.action,
                  );
                }
              } catch (_) {}
            }
          },
        ),
      ),
    );
  }
}

/// Единая синяя плашка, которую можно смахнуть в любую сторону, кроме вверх.
class AppSwipeableNotificationBanner extends StatefulWidget {
  final String message;
  final IconData? leadingIcon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDismissed;
  final VoidCallback? onActionPressed;

  const AppSwipeableNotificationBanner({
    super.key,
    required this.message,
    required this.onDismissed,
    this.onActionPressed,
    this.leadingIcon,
    this.actionLabel,
    this.onAction,
  });

  @override
  State<AppSwipeableNotificationBanner> createState() =>
      _AppSwipeableNotificationBannerState();
}

class _AppSwipeableNotificationBannerState
    extends State<AppSwipeableNotificationBanner>
    with SingleTickerProviderStateMixin {
  Offset _dragOffset = Offset.zero;
  late final AnimationController _snapController;
  Animation<Offset>? _snapAnimation;
  bool _dismissed = false;

  static const double _horizontalThreshold = 56.0;
  static const double _downwardThreshold = 36.0;
  static const double _velocityThreshold = 320.0;

  @override
  void initState() {
    super.initState();
    _snapController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        if (_snapAnimation != null && mounted) {
          setState(() {
            _dragOffset = _snapAnimation!.value;
          });
        }
      });
  }

  @override
  void dispose() {
    _snapController.dispose();
    super.dispose();
  }

  void _animateTo(Offset target, {VoidCallback? onEnd}) {
    _snapController.stop();
    _snapAnimation = Tween<Offset>(
      begin: _dragOffset,
      end: target,
    ).animate(
      CurvedAnimation(parent: _snapController, curve: Curves.easeOut),
    );
    _snapController.forward(from: 0).whenComplete(() {
      if (mounted) onEnd?.call();
    });
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    if (_dismissed) return;
    _snapController.stop();
    setState(() {
      final nextDx = _dragOffset.dx + details.delta.dx;
      // Запрещаем свайп вверх (dy всегда >= 0)
      final nextDy =
          (_dragOffset.dy + details.delta.dy).clamp(0.0, double.infinity);
      _dragOffset = Offset(nextDx, nextDy);
    });
  }

  void _handlePanEnd(DragEndDetails details) {
    if (_dismissed) return;
    final velocity = details.velocity.pixelsPerSecond;
    final dismissHorizontal = _dragOffset.dx.abs() >= _horizontalThreshold ||
        velocity.dx.abs() >= _velocityThreshold;
    final dismissDown = _dragOffset.dy >= _downwardThreshold ||
        (velocity.dy >= _velocityThreshold && _dragOffset.dy > 4);

    if (dismissHorizontal || dismissDown) {
      _dismissed = true;
      widget.onDismissed();
    } else {
      _animateTo(Offset.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress = (
      (_dragOffset.dx.abs() / 160.0).clamp(0.0, 1.0) >
              (_dragOffset.dy / 100.0).clamp(0.0, 1.0)
          ? (_dragOffset.dx.abs() / 160.0).clamp(0.0, 1.0)
          : (_dragOffset.dy / 100.0).clamp(0.0, 1.0)
    );
    final opacity = (1.0 - progress * 0.65).clamp(0.25, 1.0);

    final banner = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: _handlePanUpdate,
      onPanEnd: _handlePanEnd,
      child: Transform.translate(
        offset: _dragOffset,
        child: Opacity(
          opacity: opacity,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: 16,
              vertical: widget.actionLabel != null ? 10 : 14,
            ),
            decoration: BoxDecoration(
              color: AppNotifications.bannerColor,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                if (widget.leadingIcon != null) ...[
                  Icon(widget.leadingIcon, color: Colors.white, size: 20),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    widget.message,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (widget.actionLabel != null && widget.onAction != null) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: widget.onActionPressed ?? widget.onAction,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      widget.actionLabel!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (kIsWeb) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: banner,
        ),
      );
    }
    return banner;
  }
}
