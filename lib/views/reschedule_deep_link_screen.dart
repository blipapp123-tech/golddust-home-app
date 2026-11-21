import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../app/routes.dart';
import '../services/booking_service.dart';
import 'reschedule_booking_screen.dart';

class RescheduleDeepLinkScreen extends StatefulWidget {
  final String userId;

  const RescheduleDeepLinkScreen({
    super.key,
    required this.userId,
  });

  @override
  State<RescheduleDeepLinkScreen> createState() =>
      _RescheduleDeepLinkScreenState();
}

class _RescheduleDeepLinkScreenState
    extends State<RescheduleDeepLinkScreen> {
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resolveVisit();
    });
  }

  Future<void> _resolveVisit() async {
    try {
      setState(() {
        _loading = true;
        _error = null;
      });

      final bookings =
      await BookingService.fetchZohoBookings(widget.userId);

      debugPrint(
        '🔗 Reschedule resolver fetched ${bookings.length} bookings',
      );

      final candidates = <_VisitCandidate>[];

      for (final booking in bookings) {
        final dealStatus =
        (booking['dealStatus'] ?? '')
            .toString()
            .trim()
            .toLowerCase();

        final subscriptionStatus =
        (booking['subscriptionStatus'] ?? '')
            .toString()
            .trim()
            .toLowerCase();

        // Ignore clearly inactive deals.
        if (dealStatus.isNotEmpty &&
            dealStatus != 'active') {
          continue;
        }

        if (subscriptionStatus == 'cancelled' ||
            subscriptionStatus == 'canceled' ||
            subscriptionStatus == 'inactive') {
          continue;
        }

        final dates = _extractVisitDates(booking);

        for (final visitDate in dates) {
          if (!_canStillReschedule(visitDate)) {
            continue;
          }

          candidates.add(
            _VisitCandidate(
              booking: booking,
              visitDate: visitDate,
            ),
          );
        }
      }

      if (candidates.isEmpty) {
        if (!mounted) return;

        setState(() {
          _loading = false;
          _error =
          'No upcoming visit is currently available to reschedule.';
        });

        return;
      }

      // Nearest upcoming eligible visit first.
      candidates.sort(
            (a, b) => a.visitDate.compareTo(b.visitDate),
      );

      final selected = candidates.first;

      final booking = selected.booking;

      final assignedMaliId =
      (booking['maaliNo'] ??
          booking['maliNo'] ??
          booking['assignedMaliId'] ??
          booking['assignedMaaliId'] ??
          '')
          .toString()
          .trim();

      debugPrint(
        '🔗 Reschedule resolver selected visit: '
            '${_formatFullDate(selected.visitDate)}',
      );

      if (!mounted) return;

      final result = await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => RescheduleBookingScreen(
            userId: widget.userId,

            // Your current RescheduleBookingScreen requires
            // this field, but does not currently use it.
            userName: '',

            booking: booking,

            // Existing reschedule screen expects dd-MM-yy.
            oldDate: _formatShortDate(
              selected.visitDate,
            ),

            assignedMaliId: assignedMaliId,
          ),
        ),
      );

      if (!mounted) return;

      debugPrint(
        '🔗 Reschedule screen closed. result=$result',
      );

      // After reschedule/back, take customer to My Visits.
      Get.offAllNamed(
        AppRoutes.bookings,
        arguments: {
          'userId': widget.userId,
        },
      );
    } catch (e, stackTrace) {
      debugPrint(
        '❌ Reschedule deep-link resolver failed: $e',
      );
      debugPrint('$stackTrace');

      if (!mounted) return;

      setState(() {
        _loading = false;
        _error =
        'Unable to load your upcoming visit. Please try again.';
      });
    }
  }

  List<DateTime> _extractVisitDates(
      Map<String, dynamic> booking,
      ) {
    final dates = <DateTime>[];

    void addDate(dynamic raw) {
      if (raw == null) return;

      final parsed = _parseDate(raw.toString());

      if (parsed != null) {
        final exists = dates.any(
              (existing) =>
          existing.year == parsed.year &&
              existing.month == parsed.month &&
              existing.day == parsed.day,
        );

        if (!exists) {
          dates.add(parsed);
        }
      }
    }

    final bookedDates = booking['bookedDates'];

    if (bookedDates is List) {
      for (final date in bookedDates) {
        addDate(date);
      }
    }

    addDate(booking['dueDate']);
    addDate(booking['nextFutureDate']);
    addDate(booking['visitDate1']);

    return dates;
  }

  DateTime? _parseDate(String raw) {
    final value = raw.trim();

    if (value.isEmpty) return null;

    try {
      final parts = value.split('-');

      // DD-MM-YYYY or DD-MM-YY
      if (parts.length == 3 &&
          parts[0].length <= 2 &&
          parts[1].length <= 2) {
        final day = int.parse(parts[0]);
        final month = int.parse(parts[1]);

        int year = int.parse(parts[2]);

        if (year < 100) {
          year += 2000;
        }

        return DateTime(year, month, day);
      }

      // YYYY-MM-DD
      if (parts.length == 3 &&
          parts[0].length == 4) {
        return DateTime(
          int.parse(parts[0]),
          int.parse(parts[1]),
          int.parse(parts[2]),
        );
      }
    } catch (_) {}

    return null;
  }

  bool _canStillReschedule(DateTime visitDate) {
    final todayVisit = DateTime(
      visitDate.year,
      visitDate.month,
      visitDate.day,
    );

    // Existing booking flow allows modification
    // until 11:59 PM one day before the visit.
    final cutoffDay =
    todayVisit.subtract(const Duration(days: 1));

    final cutoff = DateTime(
      cutoffDay.year,
      cutoffDay.month,
      cutoffDay.day,
      23,
      59,
      59,
    );

    return DateTime.now().isBefore(cutoff);
  }

  String _formatShortDate(DateTime date) {
    final year =
    (date.year % 100).toString().padLeft(2, '0');

    return '${date.day.toString().padLeft(2, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-$year';
  }

  String _formatFullDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.year}';
  }

  void _openMyVisits() {
    Get.offAllNamed(
      AppRoutes.bookings,
      arguments: {
        'userId': widget.userId,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text('Reschedule Visit'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0,
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _loading
              ? const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 18),
              Text(
                'Loading your upcoming visit...',
                textAlign: TextAlign.center,
              ),
            ],
          )
              : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error ??
                    'Unable to find an upcoming visit.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: _resolveVisit,
                child: const Text('Try Again'),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: _openMyVisits,
                child: const Text('View My Visits'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VisitCandidate {
  final Map<String, dynamic> booking;
  final DateTime visitDate;

  const _VisitCandidate({
    required this.booking,
    required this.visitDate,
  });
}