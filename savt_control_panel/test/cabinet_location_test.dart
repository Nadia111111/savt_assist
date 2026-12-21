import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/token_storage.dart';
import 'package:control_panel/utils/location_helper.dart';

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

  group('LocationHelper', () {
    test('Extracts valid coordinates and returns null when missing or out of bounds', () {
      expect(LocationHelper.extractCoordinates(null), isNull);
      expect(
        LocationHelper.extractCoordinates({'latitude': null, 'longitude': null}),
        isNull,
      );
      expect(
        LocationHelper.extractCoordinates({'latitude': 53.9, 'longitude': null}),
        isNull,
      );
      expect(
        LocationHelper.extractCoordinates({'latitude': 95.0, 'longitude': 27.56}),
        isNull,
      );
      expect(
        LocationHelper.extractCoordinates({'latitude': 53.9, 'longitude': -190.0}),
        isNull,
      );

      final coords = LocationHelper.extractCoordinates({
        'latitude': 53.9,
        'longitude': 27.56,
      });
      expect(coords, isNotNull);
      expect(coords!.latitude, equals(53.9));
      expect(coords.longitude, equals(27.56));
      expect(coords.format(), equals('53.90000, 27.56000'));
    });
  });

  group('CabinetService.setCabinetLocation', () {
    test('Validates latitude (-90..90) and longitude (-180..180) strictly', () async {
      final api = ApiClient(_StubTokenStorage());
      final service = CabinetService(api);

      await expectLater(
        service.setCabinetLocation(10, latitude: -90.1, longitude: 27.56),
        throwsA(
          isA<CabinetLocationException>()
              .having((e) => e.statusCode, 'statusCode', 422),
        ),
      );
      await expectLater(
        service.setCabinetLocation(10, latitude: 53.9, longitude: 180.5),
        throwsA(
          isA<CabinetLocationException>()
              .having((e) => e.statusCode, 'statusCode', 422),
        ),
      );
    });

    test('Sends PUT /cabinets/{id}/location and returns updated detail on 200', () async {
      final api = ApiClient(_StubTokenStorage());
      String? capturedMethod;
      String? capturedPath;
      Map<String, dynamic>? capturedData;

      api.dio.httpClientAdapter = _StubHttpClientAdapter((options) {
        capturedMethod = options.method;
        capturedPath = options.path;
        capturedData = Map<String, dynamic>.from(options.data as Map);
        return ResponseBody.fromString(
          jsonEncode({
            'id': 12,
            'cabinet_id': 12,
            'type': 'ШУ-КНС',
            'object_number': '1041',
            'latitude': 53.9,
            'longitude': 27.56,
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CabinetService(api);
      final updated = await service.setCabinetLocation(
        12,
        latitude: 53.9,
        longitude: 27.56,
      );

      expect(capturedMethod, equals('PUT'));
      expect(capturedPath, equals('/cabinets/12/location'));
      expect(capturedData?['latitude'], equals(53.9));
      expect(capturedData?['longitude'], equals(27.56));
      expect(updated['latitude'], equals(53.9));
      expect(updated['longitude'], equals(27.56));
    });

    test('Maps 409 conflict to CabinetLocationException(409)', () async {
      final api = ApiClient(_StubTokenStorage());
      api.dio.httpClientAdapter = _StubHttpClientAdapter((_) {
        return ResponseBody.fromString(
          jsonEncode({'detail': 'Местоположение ШУ уже указано'}),
          409,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CabinetService(api);
      await expectLater(
        service.setCabinetLocation(12, latitude: 53.9, longitude: 27.56),
        throwsA(
          isA<CabinetLocationException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.message, 'message', 'Местоположение ШУ уже указано'),
        ),
      );
    });
  });
}
