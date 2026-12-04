// lib/services/token_storage.dart
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';

class TokenStorage {
  static const String _accessKey = 'access_token';
  static const String _refreshKey = 'refresh_token';

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
  );

  String? _memoryAccessToken;
  String? _memoryRefreshToken;
  bool _isGuestMode = false;

  bool get useSecureStorage => true;

  bool get isGuestMode => _isGuestMode;

  Future<void> saveTokens(String access, String refresh, {bool rememberMe = true}) async {
    try {
      _memoryAccessToken = access;
      _memoryRefreshToken = refresh;
      _isGuestMode = false;

      bool savedToSecure = false;
      if (!kIsWeb) {
        try {
          await _secureStorage.write(key: _accessKey, value: access);
          await _secureStorage.write(key: _refreshKey, value: refresh);
          savedToSecure = true;
        } catch (ex) {
          debugPrint('⚠️ Secure storage write error: $ex');
        }
      }

      // Remove legacy plaintext tokens once secure storage succeeds; use SharedPreferences only on Web or as fallback
      try {
        final prefs = await SharedPreferences.getInstance();
        if (savedToSecure) {
          await prefs.remove(_accessKey);
          await prefs.remove(_refreshKey);
        } else {
          await prefs.setString(_accessKey, access);
          await prefs.setString(_refreshKey, refresh);
        }
      } catch (ex) {
        debugPrint('⚠️ SharedPreferences sync error: $ex');
      }

      debugPrint('✅ Tokens saved successfully');
    } catch (ex) {
      debugPrint('❌ TokenStorage write error: $ex');
      rethrow;
    }
  }

  Future<void> saveGuestToken(String accessToken) async {
    _memoryAccessToken = accessToken;
    _memoryRefreshToken = null;
    _isGuestMode = true;
    debugPrint('✅ Guest token saved in memory');
  }

  Future<void> clearGuestToken() async {
    _memoryAccessToken = null;
    _memoryRefreshToken = null;
    _isGuestMode = false;
    debugPrint('✅ Guest token cleared');
  }

  Future<String?> _readToken(String key) async {
    String? token;
    if (!kIsWeb) {
      try {
        token = await _secureStorage.read(key: key);
      } catch (e) {
        debugPrint('❌ TokenStorage read $key error: $e');
      }
    }
    if (token == null || token.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final legacyToken = prefs.getString(key);
        if (legacyToken != null && legacyToken.isNotEmpty) {
          token = legacyToken;
          if (!kIsWeb) {
            try {
              await _secureStorage.write(key: key, value: legacyToken);
              await prefs.remove(key);
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    return token;
  }

  Future<String?> getAccessToken() async {
    if (_memoryAccessToken != null && _memoryAccessToken!.isNotEmpty) {
      return _memoryAccessToken;
    }
    final token = await _readToken(_accessKey);
    if (token != null && token.isNotEmpty) {
      _memoryAccessToken = token;
    }
    return token;
  }

  Future<String?> getRefreshToken() async {
    if (_memoryRefreshToken != null && _memoryRefreshToken!.isNotEmpty) {
      return _memoryRefreshToken;
    }
    final token = await _readToken(_refreshKey);
    if (token != null && token.isNotEmpty) {
      _memoryRefreshToken = token;
    }
    return token;
  }

  Future<String?> getGuestToken() async {
    return _memoryAccessToken;
  }

  Future<void> clearTokens() async {
    try {
      await _secureStorage.delete(key: _accessKey);
      await _secureStorage.delete(key: _refreshKey);
    } catch (e) {
      debugPrint('❌ TokenStorage delete error: $e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_accessKey);
      await prefs.remove(_refreshKey);
    } catch (_) {}
    _memoryAccessToken = null;
    _memoryRefreshToken = null;
    _isGuestMode = false;
    debugPrint('✅ Tokens cleared');
  }
}