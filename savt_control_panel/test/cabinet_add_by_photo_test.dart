import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/offline_service.dart';
import 'package:control_panel/services/token_storage.dart';
import 'package:control_panel/services/upload_service.dart';
import 'package:control_panel/utils/notification_navigation.dart';

class _StubTokenStorage extends TokenStorage {
  @override
  Future<String?> getAccessToken() async => 'test_access_token';

  @override
  Future<String?> getRefreshToken() async => null;
}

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('UploadService photo upload & error handling', () {
    test('Validates supported photo extensions', () {
      expect(UploadService.isSupportedPhotoName('plate.jpg'), isTrue);
      expect(UploadService.isSupportedPhotoName('plate.JPEG'), isTrue);
      expect(UploadService.isSupportedPhotoName('plate.png'), isTrue);
      expect(UploadService.isSupportedPhotoName('plate.webp'), isTrue);
      expect(UploadService.isSupportedPhotoName('plate.heic'), isTrue);
      expect(UploadService.isSupportedPhotoName('plate.avif'), isTrue);
      expect(UploadService.isSupportedPhotoName('script.exe'), isFalse);
      expect(UploadService.isSupportedPhotoName('doc.pdf'), isFalse);
    });

    test('Returns exact signed URL and maps 415/422 errors', () async {
      final api = ApiClient(_StubTokenStorage());
      api.dio.httpClientAdapter = _StubHttpClientAdapter((_) {
        return ResponseBody.fromString(
          jsonEncode({'url': '/static/photos/a1b2c3.jpg?md5=xyz&expires=99999'}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      final uploadService = UploadService(api);
      final signed = await uploadService.uploadAttachmentBytes(
        Uint8List.fromList([1, 2, 3]),
        'tag.jpg',
      );
      expect(signed, equals('/static/photos/a1b2c3.jpg?md5=xyz&expires=99999'));

      api.dio.httpClientAdapter = _StubHttpClientAdapter((_) {
        return ResponseBody.fromString(
          jsonEncode({'detail': 'Вирус обнаружен'}),
          422,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });
      expect(
        () => uploadService.uploadAttachmentBytes(
          Uint8List.fromList([1, 2, 3]),
          'bad.jpg',
        ),
        throwsA('Вирус обнаружен'),
      );
    });
  });

  group('CabinetService.addCabinetByPhoto', () {
    test('Sends null user_comment when blank and keeps signed photo_url', () async {
      final api = ApiClient(_StubTokenStorage());
      Map<String, dynamic>? capturedBody;

      api.dio.httpClientAdapter = _StubHttpClientAdapter((options) {
        capturedBody = Map<String, dynamic>.from(options.data as Map);
        return ResponseBody.fromString(
          jsonEncode({
            'request_id': 15,
            'message': 'Заявка отправлена на рассмотрение',
          }),
          201,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CabinetService(api);
      final res = await service.addCabinetByPhoto(
        projectId: 3,
        photoUrl: '/static/photos/a1b2c3.jpg?md5=abc&expires=12345',
        userComment: '   ',
        projectName: 'Цех 3',
      );

      expect(res['request_id'], equals(15));
      expect(capturedBody?['project_id'], equals(3));
      expect(
        capturedBody?['photo_url'],
        equals('/static/photos/a1b2c3.jpg?md5=abc&expires=12345'),
      );
      expect(capturedBody?['user_comment'], isNull);

      final pending = await service.getPendingCabinetAddRequest();
      expect(pending?['request_id'], equals(15));
      expect(pending?['project_id'], equals(3));
    });

    test('Maps 409, 403 and 422 errors into CabinetAddRequestException', () async {
      final api = ApiClient(_StubTokenStorage());
      final service = CabinetService(api);

      for (final status in [409, 403, 422]) {
        api.dio.httpClientAdapter = _StubHttpClientAdapter((_) {
          return ResponseBody.fromString(
            jsonEncode({'detail': 'Err $status'}),
            status,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });

        await expectLater(
          service.addCabinetByPhoto(
            projectId: 3,
            photoUrl: '/static/photos/a1b2c3.jpg?md5=abc&expires=12345',
          ),
          throwsA(
            isA<CabinetAddRequestException>()
                .having((e) => e.statusCode, 'statusCode', status),
          ),
        );
      }
    });
  });

  group('OfflineService cabinet request queue', () {
    test('Removes item from queue when server responds with 409', () async {
      final api = ApiClient(_StubTokenStorage());
      api.dio.httpClientAdapter = _StubHttpClientAdapter((_) {
        return ResponseBody.fromString(
          jsonEncode({'detail': 'У вас уже есть необработанная заявка'}),
          409,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final cabService = CabinetService(api);
      final upService = UploadService(api);
      final offline = OfflineService();

      offline.addCabinetAddRequestToQueue(
        projectId: 7,
        photoUrl: '/static/photos/a1b2c3.jpg?md5=abc&expires=12345',
        userComment: 'Шкаф 7',
      );
      expect(offline.pendingCabinetAddRequests.length, equals(1));

      final synced = await offline.processCabinetAddRequestQueue(
        cabinetSvc: cabService,
        uploadSvc: upService,
      );

      expect(synced, equals(1));
      expect(offline.pendingCabinetAddRequests, isEmpty);
    });
  });

  group('cabinet_request notification routing', () {
    test('Approved notification with cabinet_id opens /shu-detail/<id>', () {
      final historyTarget = resolveNotificationRoute({
        'type': 'request_status',
        'title': 'Заявка на добавление ШУ одобрена',
        'body': 'ШУ 101 добавлен в ваш список',
        'data': {
          'type': 'cabinet_request',
          'cabinet_id': '88',
        },
      });
      expect(historyTarget.isCabinetRequest, isTrue);
      expect(historyTarget.cabinetId, equals('88'));
      expect(historyTarget.routeName, equals('/shu-detail/88'));

      final fcmTarget = resolveNotificationRoute({
        'type': 'cabinet_request',
        'cabinet_id': '88',
      });
      expect(fcmTarget.isCabinetRequest, isTrue);
      expect(fcmTarget.routeName, equals('/shu-detail/88'));
    });

    test('Rejected notification without cabinet_id returns rejection text', () {
      final target = resolveNotificationRoute({
        'type': 'request_status',
        'title': 'Заявка на добавление ШУ отклонена',
        'body': 'На фото не читается заводская табличка',
        'data': {
          'type': 'cabinet_request',
        },
      });
      expect(target.isCabinetRequest, isTrue);
      expect(target.cabinetId, isNull);
      expect(target.dialogTitle, equals('Заявка на добавление ШУ отклонена'));
      expect(
        target.dialogBody,
        equals('На фото не читается заводская табличка'),
      );
    });
  });
}
