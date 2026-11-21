import 'dart:math' as math;

import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';

/// Ground distance to the Sector 108 hub, measured as the crow flies.
/// These are the currently configured hub coordinates; verify the pin
/// matches the exact intended centre of Parx Laureate before publishing.
class ConsumerServiceArea {
  static const double centerLatitude = 28.52660665;
  static const double centerLongitude = 77.37679363;
  static const double serviceRadiusKm = 10.0;

  static double distanceKm(double latitude, double longitude) {
    const earthRadiusKm = 6371.0088;
    const degToRad = math.pi / 180;
    final lat1 = centerLatitude * degToRad;
    final lat2 = latitude * degToRad;
    final deltaLat = (latitude - centerLatitude) * degToRad;
    final deltaLon = (longitude - centerLongitude) * degToRad;
    final a = math.pow(math.sin(deltaLat / 2), 2) +
        math.cos(lat1) * math.cos(lat2) *
            math.pow(math.sin(deltaLon / 2), 2);
    final safeA = a.toDouble().clamp(0.0, 1.0);
    return 2 * earthRadiusKm * math.asin(math.sqrt(safeA));
  }

  static bool isServiceAvailable(double latitude, double longitude) {
    if (!latitude.isFinite || !longitude.isFinite ||
        latitude < -90 || latitude > 90 ||
        longitude < -180 || longitude > 180) {
      return false;
    }
    return distanceKm(latitude, longitude) <= serviceRadiusKm;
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
      throw StateError('Location services are switched off');
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw StateError('Location permission was not granted');
    }
    final position = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
      timeLimit: const Duration(seconds: 15),
    );

    // Coordinates alone determine serviceability. Reverse geocoding is
    // best-effort and must never incorrectly classify a valid GPS fix.
    var title = 'Current location';
    var line =
        '${position.latitude.toStringAsFixed(6)}, ${position.longitude.toStringAsFixed(6)}';
    try {
      final placemarks = await placemarkFromCoordinates(
        position.latitude, position.longitude,
      ).timeout(const Duration(seconds: 8));
      if (placemarks.isNotEmpty) {
        final place = placemarks.first;
        title = [place.name, place.street, place.subLocality, place.locality]
            .whereType<String>()
            .map((v) => v.trim())
            .firstWhere((v) => v.isNotEmpty && v.length <= 30,
            orElse: () => 'Current location');
        final address = [
          place.subLocality, place.locality, place.subAdministrativeArea,
          place.administrativeArea, place.postalCode,
        ].whereType<String>().map((v) => v.trim()).where((v) => v.isNotEmpty)
            .toSet().join(', ');
        if (address.isNotEmpty) line = address;
      }
    } catch (_) {
      // GPS is available even if the address lookup fails.
    }
    return ConsumerDetectedLocation(
      latitude: position.latitude,
      longitude: position.longitude,
      title: title,
      line: line,
      serviceAvailable: ConsumerServiceArea.isServiceAvailable(
          position.latitude, position.longitude),
    );
  }
}
