import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';

class DeviceCoordinates {
  final double latitude;
  final double longitude;

  const DeviceCoordinates({
    required this.latitude,
    required this.longitude,
  });

  String format([int fractionDigits = 5]) =>
      '${latitude.toStringAsFixed(fractionDigits)}, ${longitude.toStringAsFixed(fractionDigits)}';
}

class LocationHelper {
  static double? parseCoordinate(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) {
      final val = raw.toDouble();
      return val.isFinite ? val : null;
    }
    if (raw is String) {
      final trimmed = raw.trim().replaceAll(',', '.');
      if (trimmed.isEmpty) return null;
      final val = double.tryParse(trimmed);
      return (val != null && val.isFinite) ? val : null;
    }
    return null;
  }

  static bool isValidLatitude(double lat) =>
      lat.isFinite && lat >= -90.0 && lat <= 90.0;

  static bool isValidLongitude(double lon) =>
      lon.isFinite && lon >= -180.0 && lon <= 180.0;

  static DeviceCoordinates? extractCoordinates(Map<String, dynamic>? detail) {
    if (detail == null) return null;
    final lat = parseCoordinate(detail['latitude']);
    final lon = parseCoordinate(detail['longitude']);
    if (lat == null || lon == null) return null;
    if (!isValidLatitude(lat) || !isValidLongitude(lon)) return null;
    return DeviceCoordinates(latitude: lat, longitude: lon);
  }

  /// Определяет текущие GPS-координаты устройства с проверкой служб и разрешений.
  static Future<DeviceCoordinates> getCurrentDeviceCoordinates() async {
    final bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw 'Служба геолокации отключена на устройстве. Включите GPS.';
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        throw 'Доступ к геолокации отклонён.';
      }
    }

    if (permission == LocationPermission.deniedForever) {
      throw 'Доступ к геолокации запрещён навсегда. Разрешите его в настройках устройства.';
    }

    Position? position;
    try {
      position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
    } catch (_) {
      if (!kIsWeb) {
        try {
          position = await Geolocator.getLastKnownPosition();
        } catch (_) {}
      }
    }

    if (position == null) {
      throw 'Не удалось определить текущие координаты. Попробуйте позже.';
    }

    return DeviceCoordinates(
      latitude: position.latitude,
      longitude: position.longitude,
    );
  }

  static Future<void> openOnMap(double latitude, double longitude) async {
    final yandexUri = Uri.parse(
        'https://yandex.ru/maps/?pt=$longitude,$latitude&z=16&l=map');
    if (kIsWeb) {
      await launchUrl(yandexUri, mode: LaunchMode.platformDefault);
      return;
    }
    final geoUri = Uri.parse('geo:$latitude,$longitude?q=$latitude,$longitude');
    try {
      final launched =
          await launchUrl(geoUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        final webLaunched =
            await launchUrl(yandexUri, mode: LaunchMode.externalApplication);
        if (!webLaunched) {
          await launchUrl(yandexUri, mode: LaunchMode.platformDefault);
        }
      }
    } catch (_) {
      await launchUrl(yandexUri, mode: LaunchMode.platformDefault);
    }
  }
}
