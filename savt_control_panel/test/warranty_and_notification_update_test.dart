import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:control_panel/models/notification.dart';
import 'package:control_panel/models/project.dart';
import 'package:control_panel/models/service_request.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/token_storage.dart';
import 'package:control_panel/utils/notification_navigation.dart';
import 'package:control_panel/utils/warranty_helper.dart';

class _StubHttpClientAdapter implements HttpClientAdapter {
  final ResponseBody Function(RequestOptions options) handler;

  _StubHttpClientAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

class _StubTokenStorage extends TokenStorage {
  @override
  Future<String?> getAccessToken() async => null;

  @override
  Future<String?> getRefreshToken() async => null;
}

void main() {
  group('Project warranty model & helper', () {
    test('Maps project warranty statuses to expected Russian labels', () {
      expect(ProjectWarrantyHelper.getStatusText('active'), equals('Действует'));
      expect(ProjectWarrantyHelper.getStatusText('expiring_soon'), equals('Истекает'));
      expect(ProjectWarrantyHelper.getStatusText('expired'), equals('Истекла'));
      expect(ProjectWarrantyHelper.getStatusText('none'), equals('Не задана'));
      expect(ProjectWarrantyHelper.getStatusText(null), equals('Не задана'));
    });

    test('Formats nullable warranty dates safely', () {
      expect(ProjectWarrantyHelper.formatWarrantyDate(null), equals('Не задана'));
      expect(ProjectWarrantyHelper.formatWarrantyDate(''), equals('Не задана'));
      expect(
        ProjectWarrantyHelper.formatWarrantyDate('2026-05-01T00:00:00Z'),
        matches(RegExp(r'^\d{2}\.\d{2}\.2026$')),
      );
    });

    test('Project and ProjectDetails parse warranty fields with null dates', () {
      final project = Project.fromJson({
        'id': 11,
        'name': 'Объект Южный',
        'cabinet_count': 3,
        'warranty_status': 'expiring_soon',
      });
      expect(project.warrantyStatus, equals('expiring_soon'));

      final details = ProjectDetails.fromJson({
        'id': 11,
        'name': 'Объект Южный',
        'warranty_status': 'active',
        'warranty_starts_at': '2025-01-15T00:00:00Z',
        'warranty_ends_at': null,
        'cabinets': [],
        'documents': [],
      });
      expect(details.warrantyStatus, equals('active'));
      expect(details.warrantyStartsAt, equals('2025-01-15T00:00:00Z'));
      expect(details.warrantyEndsAt, isNull);
    });

    test('CabinetService.getProjectDetails throws "Объект недоступен" on 404', () async {
      final apiClient = ApiClient(_StubTokenStorage());
      apiClient.dio.httpClientAdapter = _StubHttpClientAdapter(
        (_) => ResponseBody.fromString(
          '{"detail":"Not Found"}',
          404,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        ),
      );
      final service = CabinetService(apiClient);

      expect(
        () => service.getProjectDetails(999),
        throwsA('Объект недоступен'),
      );
    });
  });

  group('ServiceRequest is_under_warranty', () {
    test('Parses is_under_warranty and formats warranty text', () {
      final underWarranty = ServiceRequest.fromJson({
        'id': 1,
        'cabinet_id': 10,
        'request_type': 'repair',
        'status': 'new',
        'description': 'Проверка',
        'created_at': '2026-12-01T10:00:00Z',
        'is_under_warranty': true,
      });
      final outOfWarranty = ServiceRequest.fromJson({
        'id': 2,
        'cabinet_id': 10,
        'request_type': 'diagnostics',
        'status': 'new',
        'description': 'Диагностика',
        'created_at': '2026-12-01T10:00:00Z',
        'is_under_warranty': false,
      });

      expect(underWarranty.isUnderWarranty, isTrue);
      expect(outOfWarranty.isUnderWarranty, isFalse);
      expect(
        ProjectWarrantyHelper.getRequestWarrantyText(underWarranty.isUnderWarranty),
        equals('По гарантии'),
      );
      expect(
        ProjectWarrantyHelper.getRequestWarrantyText(outOfWarranty.isUnderWarranty),
        equals('Вне гарантии'),
      );
      expect(ProjectWarrantyHelper.getRequestWarrantyText(null), isNull);
    });
  });

  group('Notification warranty routing (history & FCM push)', () {
    test('NotificationItem extracts project_id and days_left', () {
      final item = NotificationItem.fromJson({
        'id': 50,
        'title': 'Гарантия скоро истекает',
        'body': 'Осталось 7 дней',
        'type': 'warranty_expiring',
        'is_read': false,
        'created_at': '2026-12-08T09:00:00Z',
        'data': {
          'project_id': 42,
          'days_left': 7,
        },
      });

      expect(item.type, equals('warranty_expiring'));
      expect(item.projectId, equals(42));
      expect(item.daysLeft, equals(7));

      final stringItem = NotificationItem.fromJson({
        'id': 51,
        'title': 'Гарантия скоро истекает',
        'body': 'Осталось 5 дней',
        'type': 'warranty_expiring',
        'is_read': false,
        'created_at': '2026-12-08T09:00:00Z',
        'data': {
          'project_id': '42',
          'days_left': '5',
        },
      });
      expect(stringItem.projectId, equals(42));
      expect(stringItem.daysLeft, equals(5));
    });

    test('History warranty_expiring with project_id routes to object screen', () {
      final target = resolveNotificationRoute({
        'type': 'warranty_expiring',
        'data': {
          'project_id': 42,
          'days_left': 7,
        },
      });
      expect(target.routeName, equals('/project/42'));
    });

    test('Legacy history warranty_expiring with cabinet_id routes to cabinet screen', () {
      final target = resolveNotificationRoute({
        'type': 'warranty_expiring',
        'data': {
          'cabinet_id': 9,
          'days_left': 5,
        },
      });
      expect(target.routeName, equals('/shu-detail/9'));
    });

    test('FCM payload without type recognizes days_left + string project_id', () {
      final target = resolveNotificationRoute({
        'project_id': '42',
        'days_left': '5',
      });
      expect(target.routeName, equals('/project/42'));
    });

    test('FCM payload without type recognizes days_left + string cabinet_id', () {
      final target = resolveNotificationRoute({
        'cabinet_id': '9',
        'days_left': '5',
      });
      expect(target.routeName, equals('/shu-detail/9'));
    });
  });
}
