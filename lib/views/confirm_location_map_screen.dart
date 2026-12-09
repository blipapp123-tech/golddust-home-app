import 'package:flutter/material.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app/app_text_styles.dart';
import '../widgets/liquid_glass_instruction_card.dart';
import '../app/app_constants.dart';
import '../app/routes.dart';
import '../services/consumer_service_area.dart';

class ConfirmLocationMapScreen extends StatefulWidget {
  final String userId;
  final double? initialLatitude;
  final double? initialLongitude;
  final String? initialAddress;

  const ConfirmLocationMapScreen({
    super.key,
    required this.userId,
    this.initialLatitude,
    this.initialLongitude,
    this.initialAddress,
  });

  @override
  State<ConfirmLocationMapScreen> createState() =>
      _ConfirmLocationMapScreenState();
}

class _ConfirmLocationMapScreenState extends State<ConfirmLocationMapScreen> {
  GoogleMapController? _mapController;

  bool _isLoading = true;
  bool _isResolvingAddress = false;
  bool _isConfirmingLocation = false;
  bool _manualPinSelected = true;
  LatLng? _currentLatLng;
  LatLng? _selectedLatLng;

  String _locationTitle = 'Fetching location...';
  String _locationLine = 'Please wait';

  static const LatLng _defaultNoidaLatLng = LatLng(28.5355, 77.3910);

  @override
  void initState() {
    super.initState();

    final hasInitialLocation =
        widget.initialLatitude != null && widget.initialLongitude != null;

    if (hasInitialLocation) {
      final passedLatLng = LatLng(
        widget.initialLatitude!,
        widget.initialLongitude!,
      );

      _selectedLatLng = passedLatLng;

      final passedAddress = widget.initialAddress?.trim() ?? '';

      if (passedAddress.isNotEmpty) {
        _locationTitle = _extractTitleFromAddress(passedAddress);
        _locationLine = passedAddress;
      } else {
        _locationTitle = 'Selected location';
        _locationLine =
        '${passedLatLng.latitude.toStringAsFixed(6)}, ${passedLatLng.longitude.toStringAsFixed(6)}';
      }

      _isLoading = false;

      debugPrint(
        '✅ ConfirmLocationMapScreen opened with passed location: '
            'lat=${passedLatLng.latitude}, lng=${passedLatLng.longitude}, '
            'address=$passedAddress',
      );

      WidgetsBinding.instance.addPostFrameCallback((_) {
        _moveCameraTo(passedLatLng);

        // Optional: resolve exact address again only if address was not passed.
        if (passedAddress.isEmpty) {
          _resolveAddress(passedLatLng);
        }
      });
    } else {
      debugPrint('ℹ️ No passed location. Loading current location.');
      _loadCurrentLocation();
    }
  }

  @override
  void dispose() {
    _mapController?.dispose();
    super.dispose();
  }

  String _extractTitleFromAddress(String address) {
    final parts = address
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    if (parts.isEmpty) return 'Selected location';

    return parts.first.length > 35 ? 'Selected location' : parts.first;
  }

  Future<void> _moveCameraTo(LatLng latLng) async {
    if (_mapController == null) return;

    await _mapController!.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(
          target: latLng,
          zoom: 17,
        ),
      ),
    );
  }


  Future<void> _loadCurrentLocation() async {
    if (!mounted) return;

    setState(() {
      _isLoading = true;
    });

    try {
      // Step 1: Check whether device location is enabled.
      final serviceEnabled =
      await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        debugPrint(
          '⚠️ GPS disabled. Switching to manual map selection.',
        );

        _useManualMapFallback();
        return;
      }

      // Step 2: Check location permission.
      LocationPermission permission =
      await Geolocator.checkPermission();

      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        debugPrint(
          '⚠️ Location permission denied. '
              'Switching to manual map selection.',
        );

        _useManualMapFallback();
        return;
      }

      // Step 3: Detect actual GPS location.
      // Timeout prevents the map from loading indefinitely.
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 15),
      );

      if (!mounted) return;

      final latLng = LatLng(
        position.latitude,
        position.longitude,
      );

      debugPrint('========== GPS LOCATION ==========');
      debugPrint('Latitude: ${position.latitude}');
      debugPrint('Longitude: ${position.longitude}');
      debugPrint('Accuracy: ${position.accuracy} metres');

      // Coverage is checked with fresh backend configuration when the
      // customer confirms the selected service address, not the GPS fix.
      debugPrint('==================================');

      // Step 4: Update map location.
      setState(() {
        _currentLatLng = latLng;
        _selectedLatLng = latLng;
        _isLoading = false;
      });

      // Step 5: Move map camera.
      await _moveCameraTo(latLng);

      // Step 6: Resolve readable address.
      await _resolveAddress(latLng);

    } catch (e, stackTrace) {
      debugPrint('❌ _loadCurrentLocation failed: $e');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted) return;

      // GPS errors must not prevent manual location selection.
      _useManualMapFallback();

      _showSnack(
        'Unable to detect your location. '
            'Move the map to select your address.',
      );
    }
  }




  void _useManualMapFallback() {
    if (!mounted) return;

    final fallback = _selectedLatLng ?? _defaultNoidaLatLng;

    setState(() {
      _currentLatLng = null;
      _selectedLatLng = fallback;
      _isLoading = false;
      _isResolvingAddress = false;
      _locationTitle = 'Select your address';
      _locationLine = 'Move the map to your service address';
    });

    debugPrint(
      'Manual location selection enabled at '
          '${fallback.latitude}, ${fallback.longitude}',
    );
  }



  Future<void> _goToCurrentLocation() async {
    if (_currentLatLng == null) {
      await _loadCurrentLocation();
      return;
    }

    await _moveCameraTo(_currentLatLng!);

    setState(() {
      _selectedLatLng = _currentLatLng;
    });

    await _resolveAddress(_currentLatLng!);
  }

  Future<void> _resolveAddress(LatLng latLng) async {
    if (!mounted) return;

    setState(() {
      _isResolvingAddress = true;
    });

    try {
      final placemarks = await placemarkFromCoordinates(
        latLng.latitude,
        latLng.longitude,
      );

      if (!mounted) return;

      if (placemarks.isEmpty) {
        setState(() {
          _locationTitle = 'Selected location';
          _locationLine =
          '${latLng.latitude.toStringAsFixed(6)}, ${latLng.longitude.toStringAsFixed(6)}';
          _isResolvingAddress = false;
        });
        return;
      }

      final place = placemarks.first;

      final title = _buildLocationTitle(place);
      final line = _buildLocationLine(place);

      setState(() {
        _locationTitle = title;
        _locationLine = line;
        _isResolvingAddress = false;
      });
    } catch (e) {
      debugPrint('❌ _resolveAddress error: $e');

      if (!mounted) return;

      setState(() {
        _locationTitle = 'Selected location';
        _locationLine =
        '${latLng.latitude.toStringAsFixed(6)}, ${latLng.longitude.toStringAsFixed(6)}';
        _isResolvingAddress = false;
      });
    }
  }

  String _buildLocationTitle(Placemark place) {
    final name = (place.name ?? '').trim();
    final subLocality = (place.subLocality ?? '').trim();
    final locality = (place.locality ?? '').trim();
    final street = (place.street ?? '').trim();

    if (name.isNotEmpty && name.length <= 30) return name;
    if (street.isNotEmpty && street.length <= 30) return street;
    if (subLocality.isNotEmpty) return subLocality;
    if (locality.isNotEmpty) return locality;

    return 'Selected location';
  }

  String _buildLocationLine(Placemark place) {
    final parts = [
      place.subLocality,
      place.locality,
      place.subAdministrativeArea,
      place.administrativeArea,
      place.postalCode,
    ]
        .where((e) => e != null && e.trim().isNotEmpty)
        .map((e) => e!.trim())
        .toSet()
        .toList();

    if (parts.isEmpty) return 'Address not available';

    return parts.join(', ');
  }


  Future<void> _confirmLocation() async {
    if (!mounted || _isConfirmingLocation) return;

    final selected = _selectedLatLng;
    if (selected == null) {
      _showSnack('Please select a location first.');
      return;
    }

    if (_isResolvingAddress) {
      _showSnack('Please wait while we confirm the address.');
      return;
    }

    setState(() => _isConfirmingLocation = true);

    try {
      // Always refresh before classifying the confirmed service address.
      final configOk = await ConsumerServiceArea.refreshConfiguration();
      if (!mounted) return;

      // Do not save a different pin or an address still being resolved.
      if (_selectedLatLng != selected || _isResolvingAddress) {
        _showSnack('Location changed. Please confirm your address again.');
        return;
      }

      final isServiceAvailable = configOk &&
          ConsumerServiceArea.isServiceAvailable(
            selected.latitude,
            selected.longitude,
          );
      final title = _locationTitle;
      final line = _locationLine;

      if (configOk) {
        debugPrint('Service radius: ${ConsumerServiceArea.serviceRadiusKm} km');
        debugPrint('Service available: $isServiceAvailable');
      } else {
        debugPrint('Service configuration unavailable; Home will retry.');
      }

      // Save valid selected addresses even if outside coverage or offline.
      // HomeView independently refreshes configuration and preserves access
      // for existing customers. A failed check never authorizes a new booking.
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final key = 'consumer_service_location_${widget.userId}';
      final saved = await prefs.setStringList(key, [
        selected.latitude.toString(),
        selected.longitude.toString(),
        title,
        line,
      ]);
      if (!mounted) return;
      if (!saved) {
        _showSnack('Unable to save the address. Please try again.');
        return;
      }

      Get.offNamed(
        AppRoutes.home,
        arguments: {
          'userId': widget.userId,
          'isServiceAvailable': isServiceAvailable,
          'locationTitle': title,
          'locationLine': line,
          'locationMessage': !configOk
              ? 'Unable to check service availability right now. Please try again.'
              : isServiceAvailable
              ? 'Service available in your area'
              : 'This location is outside our service area. '
              'We will be expanding soon.',
          'latitude': selected.latitude,
          'longitude': selected.longitude,
        },
      );
    } catch (e) {
      debugPrint('Failed to confirm selected location: $e');
      _showSnack('Unable to confirm the address. Please try again.');
    } finally {
      if (mounted) {
        setState(() => _isConfirmingLocation = false);
      }
    }
  }


  void _showSnack(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final initialTarget = _selectedLatLng ?? _defaultNoidaLatLng;

    return Scaffold(
      backgroundColor: Colors.white,
      extendBody: true,
      body: _isLoading
          ? const Center(
        child: CircularProgressIndicator(
          color: AppColors.primaryColor,
        ),
      )
          : Stack(
        children: [
          Positioned.fill(
            child: AbsorbPointer(
              absorbing: _isConfirmingLocation,
              child: GoogleMap(
                initialCameraPosition: CameraPosition(
                  target: initialTarget,
                  zoom: 17,
                ),
                myLocationEnabled: _currentLatLng != null,
                myLocationButtonEnabled: false,
                zoomControlsEnabled: false,
                compassEnabled: false,
                mapToolbarEnabled: false,
                onMapCreated: (controller) async {
                  _mapController = controller;

                  final selected = _selectedLatLng ?? _defaultNoidaLatLng;

                  debugPrint(
                    '🗺️ Map created. Moving camera to: '
                        '${selected.latitude}, ${selected.longitude}',
                  );

                  await Future.delayed(const Duration(milliseconds: 300));
                  await _moveCameraTo(selected);
                },
                onCameraMove: (position) {
                  _selectedLatLng = position.target;
                },
                onCameraIdle: () {
                  final selected = _selectedLatLng;
                  if (selected != null) {
                    _resolveAddress(selected);
                  }
                },
              ),
            ),
          ),

          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
              child: _buildTopBackArea(),
            ),
          ),

          Center(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 70),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LiquidGlassInstructionCard(
                    radius: 22,
                    minHeight: 0,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    child: Column(
                      children: [
                        Text(
                          'SET THIS AS YOUR LOCATION',
                          style: AppTextStyles.tiny.copyWith(
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.1,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _locationTitle.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyLarge.copyWith(
                            color: AppColors.primaryColor,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Icon(
                    Icons.location_on_rounded,
                    size: 52,
                    color: Color(0xFFFFB72B),
                  ),
                ],
              ),
            ),
          ),

          Positioned(
            left: 18,
            right: 18,
            bottom: 18,
            child: _buildBottomConfirmSheet(),
          ),

          Positioned(
            right: 18,
            bottom: 180,
            child: GestureDetector(
              onTap: _isConfirmingLocation ? null : _goToCurrentLocation,
              child: SizedBox(
                width: 116,
                height: 52,
                child: LiquidGlassInstructionCard(
                  radius: 24,
                  minHeight: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.my_location_rounded,
                        size: 22,
                        color: Color(0xFFFFB72B),
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Current',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: AppColors.primaryColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopBackArea() {
    return Row(
      children: [
        GestureDetector(
          onTap: () => Get.back(),
          child: SizedBox(
            width: 42,
            height: 42,
            child: LiquidGlassInstructionCard(
              radius: 21,
              minHeight: 42,
              padding: EdgeInsets.zero,
              child: const Center(
                child: Icon(
                  Icons.arrow_back_rounded,
                  size: 24,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: LiquidGlassInstructionCard(
            radius: 24,
            minHeight: 52,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                const Icon(
                  Icons.location_on_rounded,
                  color: Color(0xFFFFB72B),
                  size: 24,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Confirm your location',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.body.copyWith(
                      fontWeight: FontWeight.w800,
                      color: AppColors.primaryColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomConfirmSheet() {
    return LiquidGlassInstructionCard(
      radius: 30,
      minHeight: 0,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFB72B).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(
                  Icons.location_on_rounded,
                  color: Color(0xFFFFB72B),
                  size: 30,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _isResolvingAddress
                    ? Text(
                  'Fetching address...',
                  style: AppTextStyles.bodyLarge.copyWith(
                    fontWeight: FontWeight.w800,
                    color: AppColors.primaryColor,
                  ),
                )
                    : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _locationTitle.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyLarge.copyWith(
                        fontWeight: FontWeight.w900,
                        color: AppColors.primaryColor,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _locationLine,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.body.copyWith(
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 54,
            child: ElevatedButton(
              onPressed: _isResolvingAddress || _isConfirmingLocation
                  ? null
                  : _confirmLocation,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFFB72B),
                foregroundColor: Colors.black,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(27),
                ),
              ),
              child: Text(
                _isConfirmingLocation ? 'Checking availability...' : 'Confirm Location',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
