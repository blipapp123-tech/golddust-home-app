import 'dart:math' as math;
import 'dart:convert';

import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

class ConsumerServiceArea {
  // Local defaults. Backend configuration overrides these.
  static double _centerLatitude = 28.52660665;
  static double _centerLongitude = 77.37679363;
  static double _serviceRadiusKm = 10.0;

  static double get centerLatitude => _centerLatitude;
  static double get centerLongitude => _centerLongitude;
  static double get serviceRadiusKm => _serviceRadiusKm;

  static String serviceAreaName = 'Sector 108, Noida';

  static bool configurationLoaded = false;

  static const String _configUrl =
      'https://9d0rs4im1b.execute-api.ap-south-1.amazonaws.com/default/golddustServiceAvailabilityCheck';

  static Future<bool>? _pendingRefresh;

  // Prevent duplicate simultaneous API calls.
  static Future<bool> refreshConfiguration() async {
    if (_pendingRefresh != null) {
      return await _pendingRefresh!;
    }

    final request = _fetchConfiguration();
    _pendingRefresh = request;

    try {
      return await request;
    } finally {
      _pendingRefresh = null;
    }
  }

  static Future<bool> _fetchConfiguration() async {
    try {
      final response = await http.post(
        Uri.parse(_configUrl),
        headers: {
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'action': 'GET_CONFIG',
        }),
      ).timeout(const Duration(seconds: 8));

      if (response.statusCode != 200) {
        return false;
      }

      final data = jsonDecode(response.body);

      if (data is! Map ||
          data['success'] != true) {
        return false;
      }

      final lat = double.tryParse(
        data['centerLatitude'].toString(),
      );

      final lng = double.tryParse(
        data['centerLongitude'].toString(),
      );

      final radius = double.tryParse(
        data['radiusKm'].toString(),
      );

      if (lat == null ||
          lng == null ||
          radius == null ||
          !lat.isFinite ||
          !lng.isFinite ||
          !radius.isFinite ||
          lat < -90 ||
          lat > 90 ||
          lng < -180 ||
          lng > 180 ||
          radius <= 0) {
        return false;
      }

      _centerLatitude = lat;
      _centerLongitude = lng;
      _serviceRadiusKm = radius;

      serviceAreaName =
          data['serviceArea']?.toString() ??
              'Sector 108, Noida';

      configurationLoaded = true;

      return true;
    } catch (_) {
      // Retain the last valid configuration.
      return false;
    }
  }

  static double distanceKm(
      double latitude,
      double longitude,
      ) {
    const earthRadiusKm = 6371.0088;
    const degToRad = math.pi / 180;

    final lat1 = centerLatitude * degToRad;
    final lat2 = latitude * degToRad;

    final deltaLat =
        (latitude - centerLatitude) * degToRad;

    final deltaLon =
        (longitude - centerLongitude) * degToRad;

    final a =
        math.pow(math.sin(deltaLat / 2), 2) +
            math.cos(lat1) *
                math.cos(lat2) *
                math.pow(math.sin(deltaLon / 2), 2);

    final safeA =
    a.toDouble().clamp(0.0, 1.0);

    return 2 *
        earthRadiusKm *
        math.asin(math.sqrt(safeA));
  }

  static bool isServiceAvailable(
      double latitude,
      double longitude,
      ) {
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      return false;
    }

    return distanceKm(latitude, longitude) <=
        serviceRadiusKm;
  }
}

class ConsumerDetectedLocation {
  final double latitude;
  final double longitude;
  final String title;
  final String line;
  final bool serviceAvailable;

  const ConsumerDetectedLocation({
    required this.latitude,
    required this.longitude,
    required this.title,
    required this.line,
    required this.serviceAvailable,
  });
}

class ConsumerLocationDetector {
  static Future<ConsumerDetectedLocation> detect() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError(
        'Location services are switched off',
      );
    }

    var permission =
    await Geolocator.checkPermission();

    if (permission == LocationPermission.denied) {
      permission =
      await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw StateError(
        'Location permission was not granted',
      );
    }

    final position =
    await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
      timeLimit: const Duration(seconds: 15),
    );

    var title = 'Current location';

    var line =
        '${position.latitude.toStringAsFixed(6)}, '
        '${position.longitude.toStringAsFixed(6)}';

    try {
      final placemarks =
      await placemarkFromCoordinates(
        position.latitude,
        position.longitude,
      ).timeout(const Duration(seconds: 8));

      if (placemarks.isNotEmpty) {
        final place = placemarks.first;

        title = [
          place.name,
          place.street,
          place.subLocality,
          place.locality,
        ]
            .whereType<String>()
            .map((v) => v.trim())
            .firstWhere(
              (v) =>
          v.isNotEmpty && v.length <= 30,
          orElse: () => 'Current location',
        );

        final address = [
          place.subLocality,
          place.locality,
          place.subAdministrativeArea,
          place.administrativeArea,
          place.postalCode,
        ]
            .whereType<String>()
            .map((v) => v.trim())
            .where((v) => v.isNotEmpty)
            .toSet()
            .join(', ');

        if (address.isNotEmpty) {
          line = address;
        }
      }
    } catch (_) {
      // GPS remains valid even if geocoding fails.
    }

    return ConsumerDetectedLocation(
      latitude: position.latitude,
      longitude: position.longitude,
      title: title,
      line: line,
      serviceAvailable:
      ConsumerServiceArea.isServiceAvailable(
        position.latitude,
        position.longitude,
      ),
    );
  }
}