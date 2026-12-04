import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/screens/qr_scanner_screen.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/token_storage.dart';

class _MockTokenStorage extends TokenStorage {
  @override
  Future<String?> getAccessToken() async => 'valid-token';
}

class _StubHttpClientAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _StubHttpClientAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Google Drive Folder QR detection', () {
    test('recognizes https://drive.google.com/drive/folders/{id}?usp=sharing as cabinet QR', () {
      const url = 'https://drive.google.com/drive/folders/EXAMPLE_FOLDER_ID?usp=sharing';
      expect(isGoogleDriveFolderQr(url), isTrue);
      expect(inferScannerTargetFromQr(url), ScannerTarget.cabinet);
    });

    test('recognizes trailing slash and whitespace trimmed', () {
      const url = '  https://drive.google.com/drive/folders/1AbCdEfGhIjK/  ';
      expect(isGoogleDriveFolderQr(url), isTrue);
      expect(inferScannerTargetFromQr(url), ScannerTarget.cabinet);
    });

    test('rejects non-https, empty folder id, and non-folder drive links', () {
      expect(isGoogleDriveFolderQr('http://drive.google.com/drive/folders/abc'), isFalse);
      expect(isGoogleDriveFolderQr('https://drive.google.com/drive/folders/'), isFalse);
      expect(isGoogleDriveFolderQr('https://drive.google.com/file/d/abc/view'), isFalse);
      expect(isGoogleDriveFolderQr('https://example.com/drive/folders/abc'), isFalse);
      expect(inferScannerTargetFromQr('https://drive.google.com/file/d/abc/view'), isNull);
    });

    test('preserves standard cabinet and project QR detection', () {
      expect(inferScannerTargetFromQr('https://helper.savt.by/add/cabinet/SHU-1'), ScannerTarget.cabinet);
      expect(inferScannerTargetFromQr('savt://cabinet/SHU-2'), ScannerTarget.cabinet);
      expect(inferScannerTargetFromQr('https://helper.savt.by/add/project/PRJ-1'), ScannerTarget.project);
      expect(inferScannerTargetFromQr('savt://project/PRJ-2'), ScannerTarget.project);
    });
  });

  group('CabinetService.addCabinetByQr contract', () {
    test('sends full Google Drive URL with query params and handles 200 linked', () async {
      final apiClient = ApiClient(_MockTokenStorage());
      RequestOptions? captured;
      apiClient.dio.httpClientAdapter = _StubHttpClientAdapter((options) async {
        captured = options;
        return ResponseBody.fromString(
          jsonEncode({'status': 'linked', 'cabinet_id': 42}),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CabinetService(apiClient);
      const url = 'https://drive.google.com/drive/folders/EXAMPLE_FOLDER_ID?usp=sharing';
      final result = await service.addCabinetByQr('  $url  ');

      expect(captured, isNotNull);
      expect(captured!.method, 'POST');
      expect(captured!.path, '/cabinets/add-by-qr');
      expect(captured!.headers['Authorization'], 'Bearer valid-token');
      expect(captured!.data, {'qr_data': url});
      expect(result['status'], 'linked');
    });

    test('returns expected Russian message on 404', () async {
      final apiClient = ApiClient(_MockTokenStorage());
      apiClient.dio.httpClientAdapter = _StubHttpClientAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode({'detail': 'Not found'}),
          404,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CabinetService(apiClient);
      final result = await service.addCabinetByQr(
        'https://drive.google.com/drive/folders/UNKNOWN_ID?usp=sharing',
      );

      expect(result['status'], 'not_found');
      expect(result['message'], 'ШУ с таким кодом не найден');
    });

    test('returns expected Russian message on 409', () async {
      final apiClient = ApiClient(_MockTokenStorage());
      apiClient.dio.httpClientAdapter = _StubHttpClientAdapter((options) async {
        return ResponseBody.fromString(
          jsonEncode({'detail': 'Already exists'}),
          409,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final service = CabinetService(apiClient);
      final result = await service.addCabinetByQr(
        'https://drive.google.com/drive/folders/EXAMPLE_FOLDER_ID?usp=sharing',
      );

      expect(result['status'], 'conflict');
      expect(result['message'], 'Этот ШУ уже есть в вашем списке');
    });
  });
}
