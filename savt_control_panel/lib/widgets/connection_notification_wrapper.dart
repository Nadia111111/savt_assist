// lib/widgets/connection_notification_wrapper.dart
import 'dart:async';
import 'package:flutter/material.dart';
import '../services/network_service.dart';
import '../services/offline_service.dart';
import '../utils/app_notifications.dart';

class ConnectionNotificationWrapper extends StatefulWidget {
  final Widget child;
  const ConnectionNotificationWrapper({super.key, required this.child});

  @override
  State<ConnectionNotificationWrapper> createState() =>
      _ConnectionNotificationWrapperState();
}

class _ConnectionNotificationWrapperState
    extends State<ConnectionNotificationWrapper> {
  bool _lastStatus = true;
  bool _showToast = false;
  bool _isToastOnline = true;
  bool _hasShownOffline = false;
  Timer? _dismissTimer;
  String? _syncMessage;
  Timer? _syncDismissTimer;

  @override
  void initState() {
    super.initState();
    _lastStatus = NetworkService.isOnline;
    NetworkService.isOnlineNotifier.addListener(_onConnectionChanged);
    OfflineService.syncConflictNotifier.addListener(_onSyncConflict);
    OfflineService.queueLimitNotifier.addListener(_onQueueLimit);
    OfflineService.syncedCountNotifier.addListener(_onSynced);
  }

  @override
  void dispose() {
    NetworkService.isOnlineNotifier.removeListener(_onConnectionChanged);
    OfflineService.syncConflictNotifier.removeListener(_onSyncConflict);
    OfflineService.queueLimitNotifier.removeListener(_onQueueLimit);
    OfflineService.syncedCountNotifier.removeListener(_onSynced);
    _dismissTimer?.cancel();
    _syncDismissTimer?.cancel();
    super.dispose();
  }

  void _onSyncConflict() {
    final msg = OfflineService.syncConflictNotifier.value;
    if (msg != null && mounted) {
      setState(() {
        _syncMessage = msg;
      });
      _syncDismissTimer?.cancel();
      _syncDismissTimer = Timer(const Duration(milliseconds: 4000), () {
        if (mounted) {
          setState(() {
            _syncMessage = null;
          });
        }
      });
    }
  }

  void _onQueueLimit() {
    final msg = OfflineService.queueLimitNotifier.value;
    if (msg != null && mounted) {
      AppNotifications.show(
        context,
        msg,
        duration: const Duration(seconds: 5),
        actionLabel: 'Очистить',
        onAction: () async {
          await OfflineService().clearAllQueues();
        },
      );
    }
  }

  void _onSynced() {
    final count = OfflineService.syncedCountNotifier.value;
    if (count > 0 && mounted) {
      setState(() {
        _syncMessage = 'Отправлено $count отложенных действий';
      });
      _syncDismissTimer?.cancel();
      _syncDismissTimer = Timer(const Duration(milliseconds: 4000), () {
        if (mounted) {
          setState(() {
            _syncMessage = null;
          });
          OfflineService.syncedCountNotifier.value = 0;
        }
      });
    }
  }

  void _onConnectionChanged() {
    final newStatus = NetworkService.isOnline;
    if (newStatus != _lastStatus) {
      _dismissTimer?.cancel();

      bool shouldShow = true;
      if (newStatus) {
        // We went online. Only show toast if we previously showed the offline toast.
        shouldShow = _hasShownOffline;
        _hasShownOffline = false;
      } else {
        // We went offline. Mark that we've shown offline.
        _hasShownOffline = true;
      }

      setState(() {
        _lastStatus = newStatus;
        _isToastOnline = newStatus;
        _showToast = shouldShow;
      });

      if (shouldShow) {
        // Dismiss toast after 3.5 seconds
        _dismissTimer = Timer(const Duration(milliseconds: 3500), () {
          if (mounted) {
            setState(() {
              _showToast = false;
            });
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        // Toast для синхронизации и конфликтов
        if (_syncMessage != null)
          Positioned(
            left: 16,
            right: 16,
            bottom: 40,
            child: Material(
              color: Colors.transparent,
              child: AppSwipeableNotificationBanner(
                key: ValueKey('sync_${_syncMessage!}'),
                message: _syncMessage!,
                leadingIcon: Icons.info_outline,
                onDismissed: () {
                  _syncDismissTimer?.cancel();
                  setState(() {
                    _syncMessage = null;
                  });
                  OfflineService.syncedCountNotifier.value = 0;
                },
              ),
            ),
          ),
        // Toast для online/offline статуса (убирается свайпом в любую сторону, кроме вверх)
        if (_showToast)
          Positioned(
            left: 16,
            right: 16,
            bottom: 40,
            child: Material(
              color: Colors.transparent,
              child: AppSwipeableNotificationBanner(
                key: ValueKey('conn_$_isToastOnline'),
                message: _isToastOnline
                    ? 'Подключение восстановлено. Вы снова в сети!'
                    : 'Соединение потеряно. Переход в оффлайн-режим.',
                leadingIcon: _isToastOnline ? Icons.wifi : Icons.wifi_off,
                onDismissed: () {
                  _dismissTimer?.cancel();
                  setState(() {
                    _showToast = false;
                  });
                },
              ),
            ),
          ),
      ],
    );
  }
}
