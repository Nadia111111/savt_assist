import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../theme/app_colors.dart';

/// Единые правила отображения статуса гарантии объекта (`GET /projects`, `GET /projects/{id}`).
class ProjectWarrantyHelper {
  static String normalizeStatus(String? status) {
    final s = (status ?? '').trim().toLowerCase();
    if (s == 'active' || s == 'expiring_soon' || s == 'expired' || s == 'none') {
      return s;
    }
    return 'none';
  }

  static String getStatusText(String? status) {
    switch (normalizeStatus(status)) {
      case 'active':
        return 'Действует';
      case 'expiring_soon':
        return 'Истекает';
      case 'expired':
        return 'Истекла';
      case 'none':
      default:
        return 'Не задана';
    }
  }

  static Color getStatusColor(String? status, {required bool isDark}) {
    switch (normalizeStatus(status)) {
      case 'active':
        return AppColors.success;
      case 'expiring_soon':
        return AppColors.warning;
      case 'expired':
        return isDark ? AppColors.errorDark : AppColors.error;
      case 'none':
      default:
        return const Color(0xFF64748B);
    }
  }

  static IconData getStatusIcon(String? status) {
    switch (normalizeStatus(status)) {
      case 'active':
        return Icons.check_circle_outline;
      case 'expiring_soon':
        return Icons.warning_amber_rounded;
      case 'expired':
        return Icons.error_outline;
      case 'none':
      default:
        return Icons.help_outline;
    }
  }

  static String formatWarrantyDate(String? isoDate) {
    if (isoDate == null || isoDate.trim().isEmpty) {
      return 'Не задана';
    }
    try {
      final dt = DateTime.parse(isoDate).toLocal();
      return DateFormat('dd.MM.yyyy').format(dt);
    } catch (_) {
      return isoDate;
    }
  }

  static bool? parseWarrantyBool(dynamic raw) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) {
      final lower = raw.trim().toLowerCase();
      if (lower == 'true' || lower == '1') return true;
      if (lower == 'false' || lower == '0') return false;
    }
    return null;
  }

  static String? getRequestWarrantyText(bool? isUnderWarranty) {
    if (isUnderWarranty == null) return null;
    return isUnderWarranty ? 'По гарантии' : 'Вне гарантии';
  }

  static Color getRequestWarrantyColor(bool? isUnderWarranty,
      {required bool isDark}) {
    if (isUnderWarranty == null) return const Color(0xFF64748B);
    if (isUnderWarranty) return AppColors.success;
    return isDark ? AppColors.errorDark : AppColors.error;
  }
}
