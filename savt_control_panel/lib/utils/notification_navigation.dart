import 'dart:convert';

class NotificationRouteTarget {
  final String routeName;
  final Map<String, dynamic>? arguments;
  final bool isCabinetRequest;
  final String? cabinetId;
  final String? dialogTitle;
  final String? dialogBody;

  const NotificationRouteTarget(
    this.routeName, {
    this.arguments,
    this.isCabinetRequest = false,
    this.cabinetId,
    this.dialogTitle,
    this.dialogBody,
  });
}

String? _nonEmptyString(dynamic value) {
  if (value == null) return null;
  final str = value.toString().trim();
  if (str.isEmpty || str == 'null') return null;
  return str;
}

void _mergeNestedMap(Map<String, dynamic> target, dynamic candidate) {
  if (candidate is Map) {
    target.addAll(Map<String, dynamic>.from(candidate));
  } else if (candidate is String && candidate.isNotEmpty) {
    try {
      final decoded = jsonDecode(candidate);
      if (decoded is Map) {
        target.addAll(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
  }
}

/// Resolves the navigation route for both notification history records (`GET /notifications`)
/// and raw FCM data payloads (where values arrive as strings and `type` may be omitted).
NotificationRouteTarget resolveNotificationRoute(Map<String, dynamic> data) {
  final topType = _nonEmptyString(data['type']);
  final resolved = Map<String, dynamic>.from(data);
  _mergeNestedMap(resolved, resolved['data']);
  _mergeNestedMap(resolved, resolved['payload']);

  final chatId = _nonEmptyString(resolved['chat_id'] ?? resolved['chatId']);
  final type = _nonEmptyString(resolved['type']);
  final entityType =
      _nonEmptyString(resolved['entity_type'] ?? resolved['entityType']);
  final reclamationId = _nonEmptyString(
    resolved['reclamation_id'] ??
        resolved['reclamationId'] ??
        ((type == 'reclamation' ||
                type == 'reclamation_status' ||
                entityType == 'reclamation')
            ? (resolved['id'] ?? resolved['entity_id'])
            : null),
  );
  final requestId =
      _nonEmptyString(resolved['request_id'] ?? resolved['requestId']);
  final projectId =
      _nonEmptyString(resolved['project_id'] ?? resolved['projectId']);
  final cabinetId = _nonEmptyString(
    resolved['cabinet_id'] ?? resolved['shu_id'] ?? resolved['cabinetId'],
  );
  final daysLeft =
      _nonEmptyString(resolved['days_left'] ?? resolved['daysLeft']);
  final projectName = _nonEmptyString(
    resolved['project_name'] ??
        resolved['projectName'] ??
        resolved['object_name'],
  );
  final title = _nonEmptyString(resolved['title'] ?? resolved['message_title']);
  final body = _nonEmptyString(
    resolved['body'] ??
        resolved['message_body'] ??
        resolved['message'] ??
        resolved['admin_response'],
  );

  // Заявки на добавление ШУ (`data.type == 'cabinet_request'`) имеют приоритет
  // перед общим `request_status`, так как в истории у них верхний type == 'request_status'.
  if (type == 'cabinet_request' || topType == 'cabinet_request') {
    if (cabinetId != null) {
      return NotificationRouteTarget(
        '/shu-detail/$cabinetId',
        isCabinetRequest: true,
        cabinetId: cabinetId,
      );
    }
    return NotificationRouteTarget(
      '/notifications',
      isCabinetRequest: true,
      dialogTitle: title ?? 'Заявка на добавление ШУ отклонена',
      dialogBody: body ?? 'Заявка отклонена администратором.',
    );
  }

  if (chatId != null) {
    return NotificationRouteTarget('/chat/$chatId');
  }
  if (reclamationId != null) {
    return NotificationRouteTarget('/reclamation-detail/$reclamationId');
  }
  if (requestId != null) {
    return NotificationRouteTarget('/service-request-detail/$requestId');
  }
  if (type == 'reclamation' || type == 'reclamations') {
    return const NotificationRouteTarget('/reclamations');
  }
  if (type == 'request_status' || type == 'service_request') {
    return const NotificationRouteTarget('/my-requests');
  }

  final isWarrantyReminder = type == 'warranty_expiring' ||
      (daysLeft != null && (projectId != null || cabinetId != null));
  if (isWarrantyReminder) {
    if (projectId != null) {
      return NotificationRouteTarget(
        '/project/$projectId',
        arguments: projectName != null ? {'project_name': projectName} : null,
      );
    }
    if (cabinetId != null) {
      return NotificationRouteTarget('/shu-detail/$cabinetId');
    }
    return const NotificationRouteTarget('/notifications');
  }

  if (projectId != null) {
    return NotificationRouteTarget(
      '/project/$projectId',
      arguments: projectName != null ? {'project_name': projectName} : null,
    );
  }
  if (cabinetId != null) {
    return NotificationRouteTarget('/shu-detail/$cabinetId');
  }
  if (type == 'chat_message') {
    return const NotificationRouteTarget('/chats');
  }
  if (type == 'cabinet_alarm') {
    if (cabinetId != null) {
      return NotificationRouteTarget('/shu-detail/$cabinetId');
    }
    return const NotificationRouteTarget('/notifications');
  }
  return const NotificationRouteTarget('/notifications');
}
