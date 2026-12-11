import '../widgets/plant_care_plan_widget.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../widgets/liquid_glass_instruction_card.dart';
import '../app/app_constants.dart';
import '../app/app_text_styles.dart';
import 'add_products_for_next_visit_screen.dart';
import 'reschedule_booking_screen.dart';
import 'view_products_for_booking_screen.dart';
import 'payment_history_screen.dart';
import '../services/booking_service.dart';
import 'visit_feedback_screen.dart';

class SubscriptionDetailsScreen extends StatefulWidget {
  final Map<String, dynamic> booking;
  final String userId;
  final String userName;
  final String profilePhotoUrl;
  final List<Map<String, dynamic>> cartItems;
  final String nextEligibleBookingDate;
  final String nextFutureDate;
  final String timeRemaining;
  final bool isWithinCutoff;
  final String fetchCatalogUrl;
  final ValueChanged<List<Map<String, dynamic>>> onCartUpdated;
  final Future<void> Function() onRefreshRequested;
  final Future<void> Function({
  required Map<String, dynamic> booking,
  required String dueDate,
  }) onSkipWeek;
  final bool Function(String dateStr) canModifyVisit;
  final String Function(String dateStr) getVisitModificationCutoffText;
  final String Function(String bookingDate) getCutoffDateString;

  // Used by the /reschedule-visit deep link. When true,
  // this screen opens the next eligible visit's reschedule screen.
  final bool autoOpenReschedule;

  const SubscriptionDetailsScreen({
    super.key,
    required this.booking,
    required this.userId,
    required this.userName,
    required this.profilePhotoUrl,
    required this.cartItems,
    required this.nextEligibleBookingDate,
    required this.nextFutureDate,
    required this.timeRemaining,
    required this.isWithinCutoff,
    required this.fetchCatalogUrl,
    required this.onCartUpdated,
    required this.onRefreshRequested,
    required this.onSkipWeek,
    required this.canModifyVisit,
    required this.getVisitModificationCutoffText,
    required this.getCutoffDateString,
    this.autoOpenReschedule = false,
  });

  @override
  State<SubscriptionDetailsScreen> createState() =>
      _SubscriptionDetailsScreenState();
}

class _SubscriptionDetailsScreenState extends State<SubscriptionDetailsScreen>
    with WidgetsBindingObserver {
  int _plantCareRefreshVersion = 0;
  int _subscriptionTab = 0;
  int _selectedDateIndex = -1;
  //bool _isSkipping = false;
  bool _isCancellingPlan = false;
  bool _isUnpaidInvoiceLoading = false;
  bool _isRenewalLoading = true;
  bool _isRefreshingAfterPayment = false;
  String _renewalError = '';
  Map<String, dynamic>? _renewal;
  List<Map<String, dynamic>> _unpaidInvoices = [];
  late List<Map<String, dynamic>> _cart;
  late Map<String, dynamic> _booking;

  Timer? _countdownTimer;
  Timer? _visitStatusRefreshTimer;
  bool _isVisitStatusRefreshing = false;
  bool _autoRescheduleHandled = false;
  DateTime _now = DateTime.now();

  static const String _cancelPlanApiUrl = 'YOUR_CANCEL_PLAN_API_URL';
  static const String _fetchUnpaidInvoicesApiUrl =
      'https://wdr48h16e8.execute-api.ap-south-1.amazonaws.com/default/fetchCustomerUnpaidInvoices';
  static const String _getRenewalStatusApiUrl =
      'https://kq0urpel7k.execute-api.ap-south-1.amazonaws.com/default/getRenewalStatus';
  static const Color _darkGreen = Color(0xFF063F20);
  static const Color _cardGreen = Color(0xFF174F2D);
  static const Color _gold = Color(0xFFFFB72B);
  static const Color _softBg = Colors.white;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _cart = List<Map<String, dynamic>>.from(widget.cartItems);
    _booking = Map<String, dynamic>.from(widget.booking);

    final initialLoad = _loadInitialPaymentData();
    unawaited(initialLoad);
    unawaited(_refreshVisitStatuses());

    if (widget.autoOpenReschedule) {
      unawaited(
        initialLoad.whenComplete(() {
          if (!mounted) return;

          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _openRescheduleFromDeepLink();
          });
        }),
      );
    }

    // Task completion may happen from the Maali app while this screen is open.
    // Poll briefly so the visit status and progress update without reopening.
    _visitStatusRefreshTimer = Timer.periodic(
      const Duration(seconds: 10),
          (_) => unawaited(_refreshVisitStatuses()),
    );

    _countdownTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _visitStatusRefreshTimer?.cancel();
    super.dispose();
  }

  List<Map<String, dynamic>> _copyCartItems(List<Map<String, dynamic>> items) {
    return items
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  void _syncCartToParent() {
    widget.onCartUpdated(_copyCartItems(_cart));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshAfterPaymentReturn());
      unawaited(_refreshVisitStatuses());
    }
  }

  Future<void> _loadInitialPaymentData() async {
    // Renewal status tells us which deal belongs to the new cycle.
    // Fetch it first, then load that cycle's visits.
    await _fetchRenewalStatus();
    await _refreshVisitStatuses();
    await _fetchUnpaidInvoices();
  }

  Future<void> _refreshScreenData() async {
    await Future.wait([
      widget.onRefreshRequested(),
      _refreshVisitStatuses(),
      _fetchRenewalStatus(showLoader: false),
      _fetchUnpaidInvoices(showLoader: false),
    ]);
  }

  String _bookingDateValue(Map<String, dynamic> booking) {
    return (
        booking['dueDate'] ??
            booking['date'] ??
            booking['dateOfVisit'] ??
            booking['bookingDate'] ??
            ''
    ).toString().trim();
  }

  // Exact DynamoDB sort key used by zohoBookings.
  // BookingService keeps this separately because the visible date is
  // normalized to DD-MM-YYYY for the UI.
  String _bookingDdbDueDateValue(Map<String, dynamic> booking) {
    final direct = (booking['ddbDueDate'] ?? '').toString().trim();
    if (direct.isNotEmpty) return direct;

    final rawZohoBooking = booking['rawZohoBooking'];
    if (rawZohoBooking is Map) {
      final rawDueDate = (rawZohoBooking['dueDate'] ?? '').toString().trim();
      if (rawDueDate.isNotEmpty) return rawDueDate;
    }

    return _toDdbDueDate(_bookingDateValue(booking));
  }

  String _toDdbDueDate(String value) {
    final clean = value.trim();
    if (clean.isEmpty) return '';

    try {
      final parts = clean.split('-');
      if (parts.length != 3) return clean;

      final day = int.parse(parts[0]);
      final month = int.parse(parts[1]);
      final rawYear = int.parse(parts[2]);

      if (parts[2].length == 2) {
        return '${day.toString().padLeft(2, '0')}-'
            '${month.toString().padLeft(2, '0')}-'
            '${rawYear.toString().padLeft(2, '0')}';
      }

      return '${day.toString().padLeft(2, '0')}-'
          '${month.toString().padLeft(2, '0')}-'
          '${(rawYear % 100).toString().padLeft(2, '0')}';
    } catch (_) {
      return clean;
    }
  }

  String _visitDdbDueDateValue(Map<String, dynamic> visit) {
    final direct = (visit['ddbDueDate'] ?? '').toString().trim();
    if (direct.isNotEmpty) return direct;

    final nestedBooking = visit['booking'];
    if (nestedBooking is Map) {
      final nestedDirect =
      (nestedBooking['ddbDueDate'] ?? '').toString().trim();
      if (nestedDirect.isNotEmpty) return nestedDirect;

      final rawZohoBooking = nestedBooking['rawZohoBooking'];
      if (rawZohoBooking is Map) {
        final rawDueDate =
        (rawZohoBooking['dueDate'] ?? '').toString().trim();
        if (rawDueDate.isNotEmpty) return rawDueDate;
      }
    }

    final rawZohoBooking = visit['rawZohoBooking'];
    if (rawZohoBooking is Map) {
      final rawDueDate =
      (rawZohoBooking['dueDate'] ?? '').toString().trim();
      if (rawDueDate.isNotEmpty) return rawDueDate;
    }

    final displayDate = (
        visit['dueDate'] ??
            visit['date'] ??
            ''
    ).toString().trim();

    return _toDdbDueDate(displayDate);
  }

  String _bookingStatusValue(Map<String, dynamic> booking) {
    return (
        booking['taskStatus'] ??
            booking['TaskStatus'] ??
            booking['task_status'] ??
            booking['status'] ??
            booking['bookingStatus'] ??
            booking['visitStatus'] ??
            booking['serviceStatus'] ??
            ''
    ).toString().trim();
  }

  String _bookingTimeSlotValue(Map<String, dynamic> booking) {
    return (
        booking['visitTimeSlot1'] ??
            booking['timeSlot'] ??
            booking['slot'] ??
            booking['scheduleTime'] ??
            ''
    ).toString().trim();
  }

  String _bookingDealIdValue(Map<String, dynamic> booking) {
    return (
        booking['dealID'] ??
            booking['dealId'] ??
            booking['deal_id'] ??
            booking['Deal_ID'] ??
            ''
    ).toString().trim();
  }

  String _bookingCycleStartValue(Map<String, dynamic> booking) {
    return (
        booking['Current_Cycle_Subscription_Start_Date'] ??
            booking['currentCycleStartDate'] ??
            booking['cycleStartDate'] ??
            ''
    ).toString().trim();
  }

  Future<void> _refreshVisitStatuses() async {
    if (_isVisitStatusRefreshing || widget.userId.trim().isEmpty) return;

    _isVisitStatusRefreshing = true;

    try {
      final response = await BookingService.fetchZohoBookings(
        widget.userId.trim(),
      );

      final allBookings = response
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();

      if (allBookings.isEmpty) return;

      String currentDealId = _renewalCurrentDealId.isNotEmpty
          ? _renewalCurrentDealId
          : (
          _booking['currentCycleDealID'] ??
              _booking['dealID'] ??
              _booking['dealId'] ??
              ''
      ).toString().trim();

      final renewalCycleStart = (
          _renewal?['cycleStartDate'] ??
              _renewal?['renewalCycleStartDate'] ??
              ''
      ).toString().trim();

      String currentCycleStart = renewalCycleStart.isNotEmpty
          ? renewalCycleStart
          : (
          _booking['currentCycleStartDate'] ??
              _booking['Current_Cycle_Subscription_Start_Date'] ??
              ''
      ).toString().trim();

      List<Map<String, dynamic>> cycleBookings = allBookings.where((booking) {
        final dealId = _bookingDealIdValue(booking);
        final cycleStart = _bookingCycleStartValue(booking);

        if (currentDealId.isNotEmpty) {
          return dealId == currentDealId;
        }

        if (currentCycleStart.isNotEmpty) {
          return cycleStart == currentCycleStart;
        }

        return true;
      }).toList();

      // If the existing screen payload did not contain a usable cycle key,
      // identify the current cycle from the nearest today/future visit.
      if (cycleBookings.isEmpty ||
          (currentDealId.isEmpty && currentCycleStart.isEmpty)) {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);

        final candidates = allBookings.where((booking) {
          final date = _parseVisitDate(_bookingDateValue(booking));
          if (date == null) return false;

          final dateOnly = DateTime(date.year, date.month, date.day);
          return !dateOnly.isBefore(today);
        }).toList();

        candidates.sort((a, b) {
          final aDate =
              _parseVisitDate(_bookingDateValue(a)) ?? DateTime(2100);
          final bDate =
              _parseVisitDate(_bookingDateValue(b)) ?? DateTime(2100);
          return aDate.compareTo(bDate);
        });

        if (candidates.isNotEmpty) {
          currentDealId = _bookingDealIdValue(candidates.first);
          currentCycleStart = _bookingCycleStartValue(candidates.first);

          cycleBookings = allBookings.where((booking) {
            if (currentDealId.isNotEmpty) {
              return _bookingDealIdValue(booking) == currentDealId;
            }

            if (currentCycleStart.isNotEmpty) {
              return _bookingCycleStartValue(booking) == currentCycleStart;
            }

            return true;
          }).toList();
        }
      }

      if (cycleBookings.isEmpty) return;

      cycleBookings.sort((a, b) {
        final aDate =
            _parseVisitDate(_bookingDateValue(a)) ?? DateTime(2100);
        final bDate =
            _parseVisitDate(_bookingDateValue(b)) ?? DateTime(2100);
        return aDate.compareTo(bDate);
      });

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);

      final scheduledVisits = <Map<String, dynamic>>[];
      final bookedDates = <String>[];

      for (final booking in cycleBookings) {
        final date = _bookingDateValue(booking);
        final ddbDueDate = _bookingDdbDueDateValue(booking);
        final parsedDate = _parseVisitDate(date);

        if (date.isEmpty || parsedDate == null) continue;

        final dateOnly = DateTime(
          parsedDate.year,
          parsedDate.month,
          parsedDate.day,
        );

        final status = _bookingStatusValue(booking);

        if (!bookedDates.contains(date)) {
          bookedDates.add(date);
        }

        scheduledVisits.add({
          // Display date used by the UI.
          'date': date,
          'dueDate': date,

          // Exact DynamoDB sort key used by feedback/API calls.
          'ddbDueDate': ddbDueDate,

          'dealID': _bookingDealIdValue(booking),
          'taskID': (
              booking['taskID'] ??
                  booking['taskId'] ??
                  booking['Task_ID'] ??
                  ''
          ).toString(),
          'mali': (
              booking['assignedMali'] ??
                  booking['assignedMaali'] ??
                  booking['maaliName'] ??
                  'Not assigned'
          ).toString(),
          'assignedMaliId': (
              booking['assignedMaliId'] ??
                  booking['assignedMaliID'] ??
                  booking['assignedMaaliId'] ??
                  booking['assignedMaaliID'] ??
                  ''
          ).toString(),
          'timeSlot': _bookingTimeSlotValue(booking).isEmpty
              ? 'N/A'
              : _bookingTimeSlotValue(booking),
          'status': status,
          'taskStatus': status,
          'visitStatus': status,
          'isDone': _isVisitDoneFromStatus(status),

          // Rating eligibility must use actual completed status,
          // never merely the fact that the visit date has passed.
          'feedbackEligible': _isVisitDoneFromStatus(
            (
                booking['status'] ??
                    booking['taskStatus'] ??
                    booking['visitStatus'] ??
                    ''
            ).toString(),
          ),
          'feedbackSubmitted': _feedbackSubmittedValue(
            booking['feedbackSubmitted'],
          ),
          'feedbackId': (
              booking['feedbackId'] ?? ''
          ).toString(),
          'feedbackRating': booking['feedbackRating'],
          'bookingID': (
              booking['bookingID'] ??
                  booking['bookingId'] ??
                  ''
          ).toString(),

          'booking': booking,
          'isPast': dateOnly.isBefore(today),
          'isToday': dateOnly.isAtSameMomentAs(today),
          'isFuture': dateOnly.isAfter(today),
        });
      }

      if (scheduledVisits.isEmpty) return;

      final upcomingRows = cycleBookings.where((booking) {
        final date = _parseVisitDate(_bookingDateValue(booking));
        if (date == null) return false;

        final dateOnly = DateTime(date.year, date.month, date.day);
        return !dateOnly.isBefore(today);
      }).toList();

      final representative = upcomingRows.isNotEmpty
          ? upcomingRows.first
          : cycleBookings.last;

      final refreshedBooking = Map<String, dynamic>.from(_booking)
        ..addAll(representative)
        ..['allScheduledVisits'] = scheduledVisits
        ..['bookedDates'] = bookedDates
        ..['rawZohoBookings'] = cycleBookings
        ..['currentCycleDealID'] = currentDealId
        ..['currentCycleStartDate'] = currentCycleStart
        ..['bookingType'] = 'monthlySubscription';

      if (!mounted) return;

      setState(() {
        _booking = refreshedBooking;

        if (_selectedDateIndex >= scheduledVisits.length) {
          _selectedDateIndex = -1;
        }
      });

      debugPrint(
        '✅ Subscription visit statuses refreshed: '
            '${scheduledVisits.where((visit) => visit['isDone'] == true).length}'
            '/${scheduledVisits.length} completed',
      );
    } catch (e) {
      debugPrint('⚠️ Live visit status refresh failed: $e');
    } finally {
      _isVisitStatusRefreshing = false;
    }
  }

  Map<String, dynamic> _decodeApiBody(String rawBody) {
    final decoded = jsonDecode(rawBody);

    if (decoded is! Map) {
      return <String, dynamic>{};
    }

    final envelope = Map<String, dynamic>.from(decoded);

    if (envelope['body'] is String) {
      final nested = jsonDecode(envelope['body'] as String);
      if (nested is Map) {
        return Map<String, dynamic>.from(nested);
      }
    }

    if (envelope['body'] is Map) {
      return Map<String, dynamic>.from(envelope['body'] as Map);
    }

    return envelope;
  }

  Future<void> _fetchRenewalStatus({bool showLoader = true}) async {
    if (widget.userId.trim().isEmpty) return;

    if (showLoader && mounted) {
      setState(() {
        _isRenewalLoading = true;
        _renewalError = '';
      });
    }

    try {
      final uri = Uri.parse(_getRenewalStatusApiUrl).replace(
        queryParameters: {
          'userID': widget.userId.trim(),
        },
      );

      final response = await http.get(uri);

      if (response.statusCode != 200) {
        throw Exception(
          'Unable to fetch renewal status (${response.statusCode})',
        );
      }

      final body = _decodeApiBody(response.body);
      final hasRenewal = body['success'] == true &&
          body['hasRenewal'] == true &&
          body['renewal'] is Map;

      if (!mounted) return;

      setState(() {
        _renewal = hasRenewal
            ? Map<String, dynamic>.from(body['renewal'] as Map)
            : null;
        _renewalError = '';
        _isRenewalLoading = false;
      });
    } catch (e) {
      debugPrint('Failed to fetch renewal status: $e');

      if (!mounted) return;

      setState(() {
        _renewalError = e.toString();
        _isRenewalLoading = false;
      });
    }
  }

  Future<void> _refreshAfterPaymentReturn() async {
    if (_isRefreshingAfterPayment) return;

    _isRefreshingAfterPayment = true;

    try {
      for (int attempt = 0; attempt < 3; attempt++) {
        await _fetchRenewalStatus(showLoader: false);
        await widget.onRefreshRequested();
        await _refreshVisitStatuses();

        if (_isRenewalPaid) {
          break;
        }

        if (attempt < 2) {
          await Future.delayed(const Duration(seconds: 3));
        }
      }

      await _fetchUnpaidInvoices(showLoader: false);
    } finally {
      _isRefreshingAfterPayment = false;
    }
  }

  bool _toBool(dynamic value, {bool defaultValue = false}) {
    if (value == null) return defaultValue;
    if (value is bool) return value;
    if (value is num) return value != 0;

    final normalized = value.toString().trim().toLowerCase();

    if (const {'true', '1', 'yes', 'y'}.contains(normalized)) {
      return true;
    }

    if (const {'false', '0', 'no', 'n', ''}.contains(normalized)) {
      return false;
    }

    return defaultValue;
  }

  bool get _hasRenewal => _renewal != null;

  String get _renewalInvoiceStatus =>
      (_renewal?['invoicePaymentStatus'] ?? '')
          .toString()
          .trim()
          .toLowerCase();

  String get _renewalServiceAccessStatus =>
      (_renewal?['serviceAccessStatus'] ?? '')
          .toString()
          .trim()
          .toLowerCase();

  String get _renewalCurrentDealId =>
      (_renewal?['currentDealID'] ?? '').toString().trim();

  bool get _isRenewalPaid => _renewalInvoiceStatus == 'paid';

  bool get _isRenewalPending =>
      _hasRenewal && !_isRenewalPaid;

  bool get _isRenewalBlockingApplicable =>
      _toBool(_renewal?['paymentBlockingApplicable']);

  bool get _isRenewalGraceMode =>
      _isRenewalPending && _isRenewalBlockingApplicable;

  bool get _isRenewalStopped =>
      _renewalServiceAccessStatus == 'stopped';

  int get _renewalTotalVisitCount =>
      _toNum(_renewal?['totalVisitCount']).toInt();

  int get _renewalVisibleVisitCount =>
      _toNum(_renewal?['visibleVisitCount']).toInt();

  int get _renewalHeldVisitCount =>
      _toNum(_renewal?['heldVisitCount']).toInt();

  String get _renewalInvoiceId =>
      (_renewal?['invoiceID'] ?? '').toString().trim();

  String get _renewalInvoiceNumber =>
      (_renewal?['invoiceNumber'] ?? '').toString().trim();

  String get _renewalPaymentUrl =>
      (_renewal?['paymentUrl'] ?? '').toString().trim();

  bool _isCurrentRenewalInvoice(Map<String, dynamic> invoice) {
    final invoiceId = (
        invoice['invoiceID'] ??
            invoice['invoiceId'] ??
            invoice['invoice_id'] ??
            ''
    ).toString().trim();

    final invoiceNumber = (
        invoice['invoiceNumber'] ??
            invoice['invoice_number'] ??
            ''
    ).toString().trim();

    if (_renewalInvoiceId.isNotEmpty &&
        invoiceId.isNotEmpty &&
        invoiceId == _renewalInvoiceId) {
      return true;
    }

    return _renewalInvoiceNumber.isNotEmpty &&
        invoiceNumber.isNotEmpty &&
        invoiceNumber == _renewalInvoiceNumber;
  }

  List<Map<String, dynamic>> get _otherUnpaidInvoices {
    return _unpaidInvoices
        .where((invoice) => !_isCurrentRenewalInvoice(invoice))
        .toList();
  }

  num _toNum(dynamic value) {
    if (value is num) return value;

    final cleanValue = value
        ?.toString()
        .replaceAll(',', '')
        .replaceAll('₹', '')
        .replaceAll('Rs.', '')
        .trim();

    return num.tryParse(cleanValue ?? '0') ?? 0;
  }

  String _formatCurrency(num amount) {
    final isNegative = amount < 0;
    final rounded = amount.abs().round().toString();

    final buffer = StringBuffer();

    for (int i = 0; i < rounded.length; i++) {
      final remainingFromRight = rounded.length - i;

      buffer.write(rounded[i]);

      if (remainingFromRight > 1 && (remainingFromRight - 1) % 3 == 0) {
        buffer.write(',');
      }
    }

    return '${isNegative ? '-' : ''}₹${buffer.toString()}';
  }

  bool _isVisibleUnpaidInvoice(Map<String, dynamic> invoice) {
    final status = (invoice['status'] ?? '').toString().trim().toLowerCase();
    final syncStatus =
    (invoice['syncStatus'] ?? '').toString().trim().toLowerCase();
    final balance = _toNum(invoice['balance']);
    final paymentUrl = (invoice['paymentUrl'] ?? '').toString().trim();

    if (status == 'paid' ||
        status == 'closed' ||
        status == 'void' ||
        status == 'cancelled' ||
        status == 'canceled') {
      return false;
    }

    if (syncStatus == 'paid') return false;
    if (balance <= 0) return false;
    if (paymentUrl.isEmpty) return false;

    return true;
  }

  Future<void> _fetchUnpaidInvoices({bool showLoader = true}) async {
    if (widget.userId.trim().isEmpty) return;

    try {
      if (showLoader && mounted) {
        setState(() => _isUnpaidInvoiceLoading = true);
      }

      final uri = Uri.parse(_fetchUnpaidInvoicesApiUrl).replace(
        queryParameters: {
          'userID': widget.userId.trim(),
        },
      );

      final response = await http.get(uri);

      if (response.statusCode != 200) {
        throw Exception('Unable to fetch pending invoices');
      }

      final decoded = jsonDecode(response.body);

      final Map<String, dynamic> body = decoded is Map<String, dynamic>
          ? (decoded['body'] is String
          ? Map<String, dynamic>.from(jsonDecode(decoded['body']))
          : Map<String, dynamic>.from(decoded))
          : <String, dynamic>{};

      final rawInvoices = body['invoices'];

      final invoices = rawInvoices is List
          ? rawInvoices
          .whereType<Map>()
          .map((invoice) => Map<String, dynamic>.from(invoice))
          .where(_isVisibleUnpaidInvoice)
          .toList()
          : <Map<String, dynamic>>[];

      if (!mounted) return;

      setState(() {
        _unpaidInvoices = invoices;
        _isUnpaidInvoiceLoading = false;
      });
    } catch (e) {
      debugPrint('Failed to fetch unpaid invoices: $e');

      if (!mounted) return;

      setState(() => _isUnpaidInvoiceLoading = false);
    }
  }

  Future<void> _openPaymentUrl(String paymentUrl) async {
    final cleanUrl = paymentUrl.trim();

    if (cleanUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Payment link is not available right now.'),
        ),
      );
      return;
    }

    final uri = Uri.tryParse(cleanUrl);

    if (uri == null || !uri.hasScheme) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Invalid payment link.'),
        ),
      );
      return;
    }

    final opened = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );

    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open payment link.'),
        ),
      );
      return;
    }

    Future.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      unawaited(_refreshAfterPaymentReturn());
    });
  }

  String _invoiceDisplayName(Map<String, dynamic> invoice) {
    final invoiceNumber = (invoice['invoiceNumber'] ?? '').toString().trim();
    final invoiceId = (invoice['invoiceID'] ?? '').toString().trim();

    if (invoiceNumber.isNotEmpty) return invoiceNumber;
    if (invoiceId.isNotEmpty) return 'Invoice $invoiceId';
    return 'Invoice';
  }

  String _invoiceStatusLabel(Map<String, dynamic> invoice) {
    final status = (invoice['status'] ?? 'Pending')
        .toString()
        .replaceAll('_', ' ')
        .trim();

    if (status.isEmpty) return 'Pending';

    return status
        .split(' ')
        .where((word) => word.trim().isNotEmpty)
        .map((word) {
      final cleanWord = word.trim();
      return '${cleanWord[0].toUpperCase()}${cleanWord.substring(1).toLowerCase()}';
    }).join(' ');
  }

  num _totalPendingAmount([
    List<Map<String, dynamic>>? invoices,
  ]) {
    final source = invoices ?? _otherUnpaidInvoices;

    return source.fold<num>(
      0,
          (sum, invoice) => sum + _toNum(invoice['balance']),
    );
  }

  void _showPendingInvoicesSheet() {
    final invoices = _otherUnpaidInvoices;
    if (invoices.isEmpty) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withOpacity(0.28),
      builder: (_) {
        return DraggableScrollableSheet(
          initialChildSize: invoices.length > 2 ? 0.72 : 0.50,
          minChildSize: 0.38,
          maxChildSize: 0.88,
          expand: false,
          builder: (context, scrollController) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
              child: LiquidGlassInstructionCard(
                radius: 30,
                minHeight: 0,
                padding: EdgeInsets.zero,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(30),
                  child: Container(
                    color: Colors.white,
                    child: Column(
                      children: [
                        const SizedBox(height: 10),
                        Container(
                          width: 42,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.16),
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        Expanded(
                          child: ListView(
                            controller: scrollController,
                            padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 52,
                                    height: 52,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFFB72B)
                                          .withOpacity(0.18),
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    child: const Icon(
                                      Icons.receipt_long_rounded,
                                      color: _darkGreen,
                                      size: 28,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Pending Payments',
                                          style: AppTextStyles.bodyLarge.copyWith(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w900,
                                            color: _darkGreen,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          '${invoices.length} invoice${invoices.length == 1 ? '' : 's'} • ${_formatCurrency(_totalPendingAmount(invoices))}',
                                          style: AppTextStyles.caption.copyWith(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 18),
                              ...invoices.map(_pendingInvoiceTile),
                              const SizedBox(height: 14),
                              Text(
                                'Payment may take a few minutes to reflect after completion.',
                                textAlign: TextAlign.center,
                                style: AppTextStyles.caption.copyWith(
                                  fontSize: 11,
                                  color: AppColors.textSecondary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _pendingInvoiceTile(Map<String, dynamic> invoice) {
    final dueDate = (invoice['dueDate'] ?? '').toString().trim();
    final amount = _toNum(invoice['balance']);
    final paymentUrl = (invoice['paymentUrl'] ?? '').toString().trim();

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: LiquidGlassInstructionCard(
        radius: 22,
        minHeight: 0,
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    _invoiceDisplayName(invoice),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyLarge.copyWith(
                      fontWeight: FontWeight.w900,
                      color: _darkGreen,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFE3E3),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _invoiceStatusLabel(invoice),
                    style: const TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      color: Color(0xFFC93535),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  _formatCurrency(amount),
                  style: AppTextStyles.cardTitle.copyWith(
                    color: _darkGreen,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(width: 10),
                if (dueDate.isNotEmpty)
                  Expanded(
                    child: Text(
                      'Due: $dueDate',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton.icon(
                onPressed: () => _openPaymentUrl(paymentUrl),
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: const Text(
                  'View & Pay',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _gold,
                  foregroundColor: Colors.black,
                  elevation: 0,
                  shadowColor: Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(23),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pendingPaymentWidget() {
    final invoices = _otherUnpaidInvoices;

    if (_isUnpaidInvoiceLoading || invoices.isEmpty) {
      return const SizedBox.shrink();
    }

    final invoiceCount = invoices.length;
    final amount = _totalPendingAmount(invoices);

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: InkWell(
        onTap: _showPendingInvoicesSheet,
        borderRadius: BorderRadius.circular(24),
        child: LiquidGlassInstructionCard(
          radius: 24,
          minHeight: 0,
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFE3E3),
                  borderRadius: BorderRadius.circular(17),
                  border: Border.all(
                    color: const Color(0xFFC93535).withOpacity(0.18),
                  ),
                ),
                child: const Icon(
                  Icons.warning_amber_rounded,
                  color: Color(0xFFC93535),
                  size: 28,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Other Payments Pending',
                      style: AppTextStyles.bodyLarge.copyWith(
                        fontWeight: FontWeight.w900,
                        color: _darkGreen,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      invoiceCount == 1
                          ? 'You have 1 other unpaid invoice of ${_formatCurrency(amount)}.'
                          : 'You have $invoiceCount other unpaid invoices of ${_formatCurrency(amount)}.',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.caption.copyWith(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: _gold,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Text(
                  'View',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _isDoneStatus(String status) {
    final s = status.trim().toLowerCase();
    return s == 'done' ||
        s == 'completed' ||
        s == 'Completed' ||
        s == 'complete' ||
        s == 'closed' ||
        s == 'finished' ||
        s == 'visit completed' ||
        s == 'service completed';
  }

  String _readVisitValue(
      Map<String, dynamic> visit,
      List<String> keys, {
        String fallback = '',
      }) {
    for (final key in keys) {
      final value = visit[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        return value.toString().trim();
      }
    }

    final nestedBooking = visit['booking'];
    if (nestedBooking is Map) {
      final nested = Map<String, dynamic>.from(nestedBooking);
      for (final key in keys) {
        final value = nested[key];
        if (value != null && value.toString().trim().isNotEmpty) {
          return value.toString().trim();
        }
      }
    }

    return fallback;
  }

  String _getCurrentCycleDealIdFromVisits(List<Map<String, dynamic>> rawVisits) {
    if (_renewalCurrentDealId.isNotEmpty) {
      return _renewalCurrentDealId;
    }

    final today = DateTime(_now.year, _now.month, _now.day);

    final Map<String, List<Map<String, dynamic>>> groupedByDeal = {};

    for (final visit in rawVisits) {
      final dealId = _readVisitValue(
        visit,
        [
          'dealID',
          'dealId',
          'deal_id',
          'Deal_ID',
        ],
      );

      if (dealId.isEmpty) continue;

      groupedByDeal.putIfAbsent(dealId, () => []);
      groupedByDeal[dealId]!.add(visit);
    }

    if (groupedByDeal.isEmpty) return '';

    String currentDealId = '';
    DateTime? nearestUpcomingDate;

    groupedByDeal.forEach((dealId, visits) {
      for (final visit in visits) {
        final dateStr = _readVisitValue(
          visit,
          [
            'date',
            'dueDate',
            'Due_Date',
            'bookingDate',
          ],
        );

        final visitDate = _parseVisitDate(dateStr);
        if (visitDate == null) continue;

        final visitDateOnly = DateTime(
          visitDate.year,
          visitDate.month,
          visitDate.day,
        );

        if (visitDateOnly.isBefore(today)) continue;

        if (nearestUpcomingDate == null ||
            visitDateOnly.isBefore(nearestUpcomingDate!)) {
          nearestUpcomingDate = visitDateOnly;
          currentDealId = dealId;
        }
      }
    });

    // Fallback: if no upcoming visit exists, choose the deal having the latest visit.
    if (currentDealId.isEmpty) {
      DateTime? latestDate;

      groupedByDeal.forEach((dealId, visits) {
        for (final visit in visits) {
          final dateStr = _readVisitValue(
            visit,
            [
              'date',
              'dueDate',
              'Due_Date',
              'bookingDate',
            ],
          );

          final visitDate = _parseVisitDate(dateStr);
          if (visitDate == null) continue;

          if (latestDate == null || visitDate.isAfter(latestDate!)) {
            latestDate = visitDate;
            currentDealId = dealId;
          }
        }
      });
    }

    debugPrint('✅ Current cycle dealID detected: $currentDealId');

    return currentDealId;
  }

  bool _isVisitDoneFromStatus(String status) {
    final s = status.trim().toLowerCase();

    return s == 'completed' ||
        s == 'complete' ||
        s == 'done' ||
        s == 'closed' ||
        s == 'finished' ||
        s == 'visit completed' ||
        s == 'service completed';
  }

  String _rawVisitValue(
      Map<String, dynamic> visit,
      List<String> keys,
      ) {
    for (final key in keys) {
      if (visit.containsKey(key)) {
        final value = visit[key];
        if (value != null) return value.toString();
      }
    }

    final nestedBooking = visit['booking'];
    if (nestedBooking is Map) {
      final nested = Map<String, dynamic>.from(nestedBooking);
      for (final key in keys) {
        if (nested.containsKey(key)) {
          final value = nested[key];
          if (value != null) return value.toString();
        }
      }
    }

    return '';
  }

  bool _hasVisitControlField(
      Map<String, dynamic> visit,
      List<String> keys,
      ) {
    for (final key in keys) {
      if (visit.containsKey(key)) return true;
    }

    final nestedBooking = visit['booking'];
    if (nestedBooking is Map) {
      for (final key in keys) {
        if (nestedBooking.containsKey(key)) return true;
      }
    }

    return false;
  }

  List<Map<String, dynamic>> _applyRenewalVisitVisibility(
      List<Map<String, dynamic>> visits,
      String currentCycleDealId,
      ) {
    // Once payment is received, every visit becomes active in the customer app.
    if (!_isRenewalGraceMode) {
      return visits
          .map(
            (visit) => <String, dynamic>{
          ...visit,
          'isFrozen': false,
        },
      )
          .toList();
    }

    if (_renewalCurrentDealId.isNotEmpty &&
        currentCycleDealId.isNotEmpty &&
        currentCycleDealId != _renewalCurrentDealId) {
      return visits
          .map(
            (visit) => <String, dynamic>{
          ...visit,
          'isFrozen': false,
        },
      )
          .toList();
    }

    final graceTaskId =
    (_renewal?['graceVisitTaskID'] ?? '').toString().trim();

    bool isExplicitGraceVisit(Map<String, dynamic> visit) {
      final taskId = (visit['taskID'] ?? '').toString().trim();
      final cycleVisitNumber =
      _toNum(visit['cycleVisitNumber']).toInt();

      return visit['isGraceVisit'] == true ||
          (graceTaskId.isNotEmpty && taskId == graceTaskId) ||
          cycleVisitNumber == 1;
    }

    final hasControlledVisits = visits.any(
          (visit) => visit['hasRenewalVisibilityControl'] == true,
    );

    if (hasControlledVisits) {
      // Customer app behavior:
      // show every next-cycle visit, but freeze held/hidden visits.
      // visibleInMaaliApp still controls Maali access; it must not hide
      // the schedule from the customer.
      return visits.map((visit) {
        final isGrace = isExplicitGraceVisit(visit);
        final isHeld = visit['paymentHold'] == true;
        final hiddenFromMaali = visit['visibleInMaaliApp'] == false;

        return <String, dynamic>{
          ...visit,
          'isGraceVisit': isGrace,
          'isFrozen': !isGrace && (isHeld || hiddenFromMaali),
        };
      }).toList();
    }

    final explicitGraceIndex =
    visits.indexWhere(isExplicitGraceVisit);

    final activeGraceIndex = explicitGraceIndex >= 0
        ? explicitGraceIndex
        : (visits.isNotEmpty ? 0 : -1);

    // Legacy fallback where the backend has not yet added hold flags:
    // show all visits, keep the grace visit active, freeze the rest.
    return List<Map<String, dynamic>>.generate(
      visits.length,
          (index) => <String, dynamic>{
        ...visits[index],
        'isGraceVisit': index == activeGraceIndex,
        'isFrozen': index != activeGraceIndex,
      },
    );
  }

  List<Map<String, dynamic>> _buildScheduledVisits() {
    final List<Map<String, dynamic>> visits = [];

    final today = DateTime(
      DateTime.now().year,
      DateTime.now().month,
      DateTime.now().day,
    );

    final rawScheduledVisits = _booking['allScheduledVisits'];

    if (rawScheduledVisits is List && rawScheduledVisits.isNotEmpty) {
      final rawVisits = rawScheduledVisits
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      String currentCycleDealId = _renewalCurrentDealId;

      if (currentCycleDealId.isEmpty) {
        currentCycleDealId = (
            _booking['currentCycleDealID'] ??
                _booking['dealID'] ??
                _booking['dealId'] ??
                _booking['deal_id'] ??
                _booking['Deal_ID'] ??
                ''
        ).toString().trim();
      }

      if (currentCycleDealId.isEmpty) {
        currentCycleDealId = _getCurrentCycleDealIdFromVisits(rawVisits);
      }

      debugPrint('🧾 Total raw visits received: ${rawVisits.length}');
      debugPrint(
        '🧾 Filtering visits for current cycle dealID: $currentCycleDealId',
      );

      for (final visit in rawVisits) {
        final visitDealId = _readVisitValue(
          visit,
          [
            'dealID',
            'dealId',
            'deal_id',
            'Deal_ID',
          ],
        );

        if (currentCycleDealId.isNotEmpty &&
            visitDealId.isNotEmpty &&
            visitDealId != currentCycleDealId) {
          continue;
        }

        final date = _readVisitValue(
          visit,
          [
            'date',
            'dueDate',
            'Due_Date',
            'bookingDate',
          ],
        );

        if (date.isEmpty) continue;

        final visitDate = _parseVisitDate(date);
        if (visitDate == null) continue;

        final visitStatus = _readVisitValue(
          visit,
          [
            'taskStatus',
            'TaskStatus',
            'task_status',
            'status',
            'bookingStatus',
            'visitStatus',
            'serviceStatus',
          ],
        );

        final isDone = _isVisitDoneFromStatus(visitStatus);

        final nestedBooking = visit['booking'] is Map
            ? Map<String, dynamic>.from(visit['booking'] as Map)
            : Map<String, dynamic>.from(visit);

        final ddbDueDate = _visitDdbDueDateValue(visit);

        final paymentHoldKeys = const [
          'paymentHold',
          'Payment_Hold',
        ];
        final visibilityKeys = const [
          'visibleInMaaliApp',
          'Visible_In_Maali_App',
        ];

        final paymentHoldRaw = _rawVisitValue(
          visit,
          paymentHoldKeys,
        );
        final visibleRaw = _rawVisitValue(
          visit,
          visibilityKeys,
        );

        final hasVisibilityControl = _hasVisitControlField(
          visit,
          paymentHoldKeys,
        ) ||
            _hasVisitControlField(
              visit,
              visibilityKeys,
            );

        visits.add({
          // Display date.
          'date': date,
          'dueDate': date,

          // Exact DynamoDB sort key.
          'ddbDueDate': ddbDueDate,

          'dealID': visitDealId,
          'taskID': _readVisitValue(
            visit,
            [
              'taskID',
              'taskId',
              'Task_ID',
            ],
          ),
          'mali': _readVisitValue(
            visit,
            [
              'mali',
              'assignedMali',
              'assignedMaali',
              'visitingPerson',
              'visitingPersonName',
            ],
            fallback: 'Not assigned',
          ),
          'assignedMaliId': _readVisitValue(
            visit,
            [
              'assignedMaliId',
              'assignedMaliID',
              'assignedMaaliId',
              'assignedMaaliID',
              'maaliNo',
              'maliNo',
            ],
          ),
          'timeSlot': _readVisitValue(
            visit,
            [
              'timeSlot',
              'visitTimeSlot1',
              'slot',
              'scheduleTime',
            ],
            fallback: 'N/A',
          ),
          'status': visitStatus,
          'isDone': isDone,
          'feedbackEligible': _isVisitDoneFromStatus(
            (
                nestedBooking['status'] ??
                    nestedBooking['taskStatus'] ??
                    nestedBooking['visitStatus'] ??
                    visitStatus
            ).toString(),
          ),
          'feedbackSubmitted': _feedbackSubmittedValue(
            nestedBooking['feedbackSubmitted'],
          ),
          'feedbackId': (
              nestedBooking['feedbackId'] ?? ''
          ).toString(),
          'feedbackRating': nestedBooking['feedbackRating'],
          'bookingID': _readVisitValue(
            visit,
            [
              'bookingID',
              'bookingId',
              'visitID',
            ],
          ),
          'booking': nestedBooking,
          'isPast': visitDate.isBefore(today),
          'isToday': visitDate.isAtSameMomentAs(today),
          'isFuture': visitDate.isAfter(today),
          'visitDate': visitDate,
          'isGraceVisit': _toBool(
            _rawVisitValue(
              visit,
              const ['isGraceVisit', 'Is_Grace_Visit'],
            ),
          ),
          'paymentHold': _toBool(paymentHoldRaw),
          'visibleInMaaliApp': visibleRaw.trim().isEmpty
              ? true
              : _toBool(visibleRaw, defaultValue: true),
          'hasRenewalVisibilityControl': hasVisibilityControl,
          'cycleVisitNumber': _toNum(
            _rawVisitValue(
              visit,
              const ['cycleVisitNumber', 'Cycle_Visit_Number'],
            ),
          ).toInt(),
        });
      }

      visits.sort(
            (a, b) => (a['visitDate'] as DateTime)
            .compareTo(b['visitDate'] as DateTime),
      );

      final visibleVisits = _applyRenewalVisitVisibility(
        visits,
        currentCycleDealId,
      );

      debugPrint(
        '✅ Current cycle visits shown: ${visibleVisits.length}',
      );

      for (final visit in visibleVisits) {
        debugPrint(
          '✅ Visit shown => date=${visit['date']}, '
              'dealID=${visit['dealID']}, '
              'status=${visit['status']}, '
              'grace=${visit['isGraceVisit']}, '
              'hold=${visit['paymentHold']}, '
              'visible=${visit['visibleInMaaliApp']}',
        );
      }

      return visibleVisits;
    }

    final bookedDates = (_booking['bookedDates'] as List<dynamic>?)
        ?.map((e) => e.toString())
        .toList() ??
        [];

    final dayTimeSlots =
        (_booking['dayTimeSlots'] as List<dynamic>?) ?? [];

    final assignedMali = _booking['assignedMali'] ?? 'Not assigned';

    String timeSlot = 'N/A';
    if (dayTimeSlots.isNotEmpty && dayTimeSlots.first is Map) {
      final firstSlot = Map<String, dynamic>.from(dayTimeSlots.first as Map);
      timeSlot = (firstSlot['timeSlot'] ?? 'N/A').toString();
    }

    for (int index = 0; index < bookedDates.length; index++) {
      final date = bookedDates[index];
      final visitDate = _parseVisitDate(date);
      if (visitDate == null) continue;

      final visitStatus = (
          _booking['taskStatus'] ??
              _booking['TaskStatus'] ??
              _booking['task_status'] ??
              _booking['status'] ??
              _booking['bookingStatus'] ??
              _booking['visitStatus'] ??
              _booking['serviceStatus'] ??
              ''
      ).toString().trim();

      final isDone = _isVisitDoneFromStatus(visitStatus);

      visits.add({
        'date': date,
        'dueDate': date,
        'ddbDueDate': _toDdbDueDate(date),
        'dealID': (
            _booking['currentCycleDealID'] ??
                _booking['dealID'] ??
                ''
        ).toString(),
        'taskID': '',
        'mali': assignedMali,
        'timeSlot': timeSlot,
        'status': visitStatus,
        'isDone': isDone,
        'feedbackEligible': _isVisitDoneFromStatus(
          (
              _booking['status'] ??
                  _booking['taskStatus'] ??
                  _booking['visitStatus'] ??
                  visitStatus
          ).toString(),
        ),
        'feedbackSubmitted': _feedbackSubmittedValue(
          _booking['feedbackSubmitted'],
        ),
        'feedbackId': (
            _booking['feedbackId'] ?? ''
        ).toString(),
        'feedbackRating': _booking['feedbackRating'],
        'bookingID': (
            _booking['bookingID'] ??
                _booking['bookingId'] ??
                ''
        ).toString(),
        'booking': _booking,
        'isPast': visitDate.isBefore(today),
        'isToday': visitDate.isAtSameMomentAs(today),
        'isFuture': visitDate.isAfter(today),
        'visitDate': visitDate,
        'isGraceVisit': index == 0,
        'paymentHold': false,
        'visibleInMaaliApp': true,
        'hasRenewalVisibilityControl': false,
        'cycleVisitNumber': index + 1,
      });
    }

    visits.sort(
          (a, b) => (a['visitDate'] as DateTime)
          .compareTo(b['visitDate'] as DateTime),
    );

    final fallbackDealId = _renewalCurrentDealId.isNotEmpty
        ? _renewalCurrentDealId
        : (
        _booking['currentCycleDealID'] ??
            _booking['dealID'] ??
            ''
    ).toString();

    return _applyRenewalVisitVisibility(
      visits,
      fallbackDealId,
    );
  }

  DateTime? _parseVisitDate(String dateStr) {
    try {
      final parts = dateStr.split('-');
      if (parts.length != 3) return null;

      final day = int.parse(parts[0]);
      final month = int.parse(parts[1]);
      final yearRaw = int.parse(parts[2]);
      final year = parts[2].length == 2 ? 2000 + yearRaw : yearRaw;

      return DateTime(year, month, day);
    } catch (_) {
      return null;
    }
  }

  String _weekdayShort(DateTime date) {
    const days = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
    return days[date.weekday - 1];
  }

  String _monthShort(DateTime date) {
    const months = [
      'JAN',
      'FEB',
      'MAR',
      'APR',
      'MAY',
      'JUN',
      'JUL',
      'AUG',
      'SEP',
      'OCT',
      'NOV',
      'DEC',
    ];
    return months[date.month - 1];
  }

  String _getUpcomingVisitLabel(Map<String, dynamic>? visit) {
    if (visit == null) return 'Not scheduled';

    final dateStr = visit['date']?.toString() ?? '';
    final timeSlot = visit['timeSlot']?.toString() ?? '';

    if (dateStr.isEmpty && timeSlot.isEmpty) return 'Not scheduled';
    if (dateStr.isEmpty) return timeSlot;

    final date = _parseVisitDate(dateStr);
    if (date == null) return '$dateStr, $timeSlot';

    final month = _monthShort(date);
    final formatted =
        '${month.substring(0, 1)}${month.substring(1).toLowerCase()} ${date.day.toString().padLeft(2, '0')}';

    if (timeSlot.isEmpty || timeSlot == 'N/A') return formatted;
    return '$formatted, $timeSlot';
  }

  int _defaultSelectedIndex(List<Map<String, dynamic>> visits) {
    if (_selectedDateIndex >= 0 && _selectedDateIndex < visits.length) {
      final selectedVisit = visits[_selectedDateIndex];

      if (selectedVisit['isFrozen'] != true) {
        return _selectedDateIndex;
      }
    }

    final nextActiveIndex = visits.indexWhere((visit) {
      final isUpcoming =
          visit['isToday'] == true || visit['isFuture'] == true;
      return isUpcoming && visit['isFrozen'] != true;
    });

    if (nextActiveIndex >= 0) return nextActiveIndex;

    final firstActiveIndex = visits.indexWhere(
          (visit) => visit['isFrozen'] != true,
    );

    if (firstActiveIndex >= 0) return firstActiveIndex;
    return visits.isNotEmpty ? 0 : -1;
  }

  Map<String, dynamic>? _getSelectedVisit(List<Map<String, dynamic>> visits) {
    final index = _defaultSelectedIndex(visits);
    if (index < 0 || index >= visits.length) return null;
    return visits[index];
  }

  int _getDaysLeftForPlan(List<Map<String, dynamic>> visits) {
    DateTime? lastFutureDate;

    for (final visit in visits) {
      final date = visit['visitDate'];
      if (date is DateTime) {
        if (lastFutureDate == null || date.isAfter(lastFutureDate)) {
          lastFutureDate = date;
        }
      }
    }

    if (lastFutureDate == null) return 0;

    final today = DateTime(_now.year, _now.month, _now.day);
    return lastFutureDate.difference(today).inDays.clamp(0, 999);
  }

  bool _isPlanExpired(List<Map<String, dynamic>> visits) {
    if (visits.isEmpty) return false;

    final dates = visits
        .map((visit) => visit['visitDate'])
        .whereType<DateTime>()
        .toList();

    if (dates.isEmpty) return false;

    dates.sort((a, b) => b.compareTo(a));

    final lastVisitDate = DateTime(
      dates.first.year,
      dates.first.month,
      dates.first.day,
    );

    final today = DateTime(_now.year, _now.month, _now.day);

    return lastVisitDate.isBefore(today);
  }

  DateTime? _getLastVisitDate(List<Map<String, dynamic>> visits) {
    final dates = visits
        .map((visit) => visit['visitDate'])
        .whereType<DateTime>()
        .toList();

    if (dates.isEmpty) return null;

    dates.sort((a, b) => b.compareTo(a));
    return dates.first;
  }

  List<DateTime> _buildNextRenewalDates(List<Map<String, dynamic>> visits) {
    final lastVisitDate = _getLastVisitDate(visits);
    final baseDate = lastVisitDate ?? DateTime.now();

    final List<DateTime> dates = [];
    DateTime nextDate = baseDate.add(const Duration(days: 7));

    final today = DateTime(_now.year, _now.month, _now.day);

    while (DateTime(nextDate.year, nextDate.month, nextDate.day)
        .isBefore(today)) {
      nextDate = nextDate.add(const Duration(days: 7));
    }

    for (int i = 0; i < 4; i++) {
      dates.add(nextDate.add(Duration(days: i * 7)));
    }

    return dates;
  }

  String _formatDateForDb(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}-${date.month.toString().padLeft(2, '0')}-${date.year}';
  }

  String _formatReadableDate(DateTime date) {
    return '${_weekdayShort(date)}, ${date.day.toString().padLeft(2, '0')} ${_monthShort(date)}';
  }

  String _getBookingDateForProducts() {
    if (widget.nextEligibleBookingDate.isNotEmpty) {
      return widget.nextEligibleBookingDate;
    }

    if (widget.nextFutureDate.isNotEmpty) {
      return widget.nextFutureDate;
    }

    final visits = _buildScheduledVisits();
    final selectedVisit = _getSelectedVisit(visits);

    return selectedVisit?['date']?.toString() ?? '';
  }

  DateTime? _getProductOrderingCutoff(String bookingDate) {
    final visitDate = _parseVisitDate(bookingDate);
    if (visitDate == null) return null;

    final previousDay = visitDate.subtract(const Duration(days: 1));

    return DateTime(
      previousDay.year,
      previousDay.month,
      previousDay.day,
      15,
      30,
    );
  }

  bool _isProductOrderingOpen(String bookingDate) {
    final cutoff = _getProductOrderingCutoff(bookingDate);
    if (cutoff == null) return false;
    return _now.isBefore(cutoff);
  }

  String _getProductOrderingCountdown(String bookingDate) {
    final cutoff = _getProductOrderingCutoff(bookingDate);
    if (cutoff == null) return 'Ordering date unavailable';

    final diff = cutoff.difference(_now);

    if (diff.isNegative || diff.inSeconds <= 0) {
      return 'Ordering closed';
    }

    final hours = diff.inHours;
    final minutes = diff.inMinutes.remainder(60);

    if (hours <= 0) {
      return 'Ordering closes in $minutes mins';
    }

    return 'Ordering closes in $hours hrs $minutes mins';
  }

  String _getCutoffDisplayText(String bookingDate) {
    final cutoff = _getProductOrderingCutoff(bookingDate);
    if (cutoff == null) return '';

    final day = cutoff.day.toString().padLeft(2, '0');
    final month = cutoff.month.toString().padLeft(2, '0');
    final year = cutoff.year.toString();

    return '$day-$month-$year, 3:30 PM';
  }

  void _openPaymentHistory() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentHistoryScreen(
          userId: widget.userId,
        ),
      ),
    );
  }

  void _openOrdersScreen() {
    String bookingDate = '';

    if (_booking['bookingType'] == 'monthlySubscription') {
      final rawDates = _booking['bookedDates'] as List<dynamic>? ?? [];
      final cleanedDates = rawDates.map((e) => e.toString()).toList();

      cleanedDates.sort((a, b) {
        final aDate = _parseVisitDate(a) ?? DateTime(2100);
        final bDate = _parseVisitDate(b) ?? DateTime(2100);
        return aDate.compareTo(bDate);
      });

      for (final dateStr in cleanedDates) {
        final date = _parseVisitDate(dateStr);
        if (date == null) continue;

        final today = DateTime(_now.year, _now.month, _now.day);
        if (!date.isBefore(today)) {
          bookingDate = dateStr;
          break;
        }
      }

      if (bookingDate.isEmpty && cleanedDates.isNotEmpty) {
        bookingDate = cleanedDates.last;
      }
    } else {
      bookingDate = _booking['date']?.toString() ?? '';
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ViewProductsForBookingScreen(
          bookingID: _booking['bookingID'],
          date: bookingDate,
          userID: widget.userId,
        ),
      ),
    );
  }

  /*void _showSkipWeekDialog(String selectedDate) {
    final canModify = widget.canModifyVisit(selectedDate);

    if (!canModify) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Skipping visit for $selectedDate is allowed only until ${widget.getVisitModificationCutoffText(selectedDate)}.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Skip Week', style: TextStyle(fontWeight: FontWeight.bold)),
        content: const Text('Are you sure you want to skip this week\'s visit?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);

              String dueDate = selectedDate;
              final parts = selectedDate.split('-');

              if (parts.length == 3 && parts[2].length == 4) {
                dueDate = '${parts[0]}-${parts[1]}-${parts[2].substring(2)}';
              }

              setState(() => _isSkipping = true);

              try {
                await widget.onSkipWeek(
                  booking: _booking,
                  dueDate: dueDate,
                );

                if (mounted) {
                  await widget.onRefreshRequested();
                }
              } finally {
                if (mounted) setState(() => _isSkipping = false);
              }
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            child: const Text('Skip Week', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }*/

  bool _canRescheduleVisit(String dateStr) {
    try {
      final parts = dateStr.split('-');
      if (parts.length != 3) return false;

      final day = int.parse(parts[0]);
      final month = int.parse(parts[1]);

      int year = int.parse(parts[2]);
      if (year < 100) year += 2000;

      final visitDate = DateTime(year, month, day);
      final cutoffDate = visitDate.subtract(const Duration(days: 1));

      final cutoffTime = DateTime(
        cutoffDate.year,
        cutoffDate.month,
        cutoffDate.day,
        23,
        59,
      );

      return DateTime.now().isBefore(cutoffTime);
    } catch (_) {
      return false;
    }
  }

  String _getRescheduleCutoffText(String dateStr) {
    try {
      final parts = dateStr.split('-');
      if (parts.length != 3) return '11:59 PM one day before';

      final day = int.parse(parts[0]);
      final month = int.parse(parts[1]);

      int year = int.parse(parts[2]);
      if (year < 100) year += 2000;

      final visitDate = DateTime(year, month, day);
      final cutoffDate = visitDate.subtract(const Duration(days: 1));

      return '${cutoffDate.day.toString().padLeft(2, '0')}-'
          '${cutoffDate.month.toString().padLeft(2, '0')}-'
          '${cutoffDate.year} at 11:59 PM';
    } catch (_) {
      return '11:59 PM one day before';
    }
  }




  void _openRescheduleFromDeepLink() {
    if (_autoRescheduleHandled ||
        !widget.autoOpenReschedule ||
        !mounted) {
      return;
    }

    _autoRescheduleHandled = true;

    final visits = _buildScheduledVisits();

    if (visits.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No upcoming visit is currently available to reschedule.',
          ),
        ),
      );
      return;
    }

    final today = DateTime(
      DateTime.now().year,
      DateTime.now().month,
      DateTime.now().day,
    );

    int selectedIndex = -1;

    for (int i = 0; i < visits.length; i++) {
      final visit = visits[i];

      if (visit['isFrozen'] == true) {
        continue;
      }

      final selectedDate =
      (visit['date'] ?? visit['dueDate'] ?? '')
          .toString()
          .trim();

      if (selectedDate.isEmpty) {
        continue;
      }

      final parsedDate = _parseVisitDate(selectedDate);

      if (parsedDate == null) {
        continue;
      }

      final visitDay = DateTime(
        parsedDate.year,
        parsedDate.month,
        parsedDate.day,
      );

      if (visitDay.isBefore(today)) {
        continue;
      }

      if (!_canRescheduleVisit(selectedDate)) {
        continue;
      }

      selectedIndex = i;
      break;
    }

    if (selectedIndex < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No upcoming visit is currently eligible for rescheduling.',
          ),
        ),
      );
      return;
    }

    final selectedVisit = visits[selectedIndex];
    final selectedDate =
    (selectedVisit['date'] ?? selectedVisit['dueDate'] ?? '')
        .toString()
        .trim();

    setState(() {
      _selectedDateIndex = selectedIndex;
    });

    debugPrint(
      '🔗 Subscription Details opening reschedule for $selectedDate',
    );

    _openRescheduleScreen(selectedDate);
  }

  void _openRescheduleScreen(String selectedDate) {
    final canModify = _canRescheduleVisit(selectedDate);

    if (!canModify) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Rescheduling for $selectedDate is allowed only until ${_getRescheduleCutoffText(selectedDate)}.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final parts = selectedDate.split('-');

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RescheduleBookingScreen(
          userId: widget.userId,
          userName: widget.userName,
          booking: _booking,
          oldDate: '${parts[0]}-${parts[1]}-${parts[2].substring(2)}',
          assignedMaliId: (
              _booking['maaliNo'] ??
                  _booking['maliNo'] ??
                  _booking['assignedMaliId'] ??
                  _booking['assignedMaaliId'] ??
                  ''
          ).toString(),
        ),
      ),
    ).then((val) async {
      if (val == true) {
        await Future.delayed(const Duration(milliseconds: 800));
        await widget.onRefreshRequested();

        if (!mounted) return;

        Navigator.pop(context, true);
      }
    });
  }

  void _openAddProducts() async {
    final bookingDate = _getBookingDateForProducts();

    if (bookingDate.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No upcoming visit found for adding products.'),
        ),
      );
      return;
    }

    if (!_isProductOrderingOpen(bookingDate)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Ordering for this visit is closed. Cutoff was ${_getCutoffDisplayText(bookingDate)}.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AddProductsForNextVisitScreen(
          userID: widget.userId,
          bookingID: (_booking['bookingID'] ?? '').toString(),
          visitDate: bookingDate,
          cartItems: _copyCartItems(_cart),
          fetchCatalogUrl: widget.fetchCatalogUrl,
          assignedMali: _booking['assignedMali']?.toString() ?? '',
          onCartUpdated: (updatedCart) {
            final copiedCart = _copyCartItems(updatedCart);

            if (mounted) {
              setState(() {
                _cart = copiedCart;
              });
            }

            widget.onCartUpdated(copiedCart);
          },
        ),
      ),
    );

    if (!mounted) return;

    if (result is Map && result['orderConfirmed'] == true) {
      setState(() {
        _cart = [];
      });

      _syncCartToParent();
      return;
    }

    if (result is Map && result['cartItems'] != null) {
      final updatedCart = List<Map<String, dynamic>>.from(result['cartItems']);

      setState(() {
        _cart = _copyCartItems(updatedCart);
      });

      _syncCartToParent();
      return;
    }

    // Backward compatibility with older AddProducts/CartScreen versions.
    if (result == true) {
      setState(() {
        _cart = [];
      });

      _syncCartToParent();
    }
  }

  Future<void> _cancelPlan() async {
    final bookingID = (_booking['bookingID'] ??
        _booking['bookingId'] ??
        _booking['id'] ??
        '')
        .toString();

    final dueDate = (_booking['dueDate'] ??
        _booking['date'] ??
        _booking['nextFutureDate'] ??
        '')
        .toString();

    final userID = widget.userId;

    if (_cancelPlanApiUrl == 'YOUR_CANCEL_PLAN_API_URL') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please connect cancel plan API URL first.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    if (userID.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to cancel plan. User details missing.')),
      );
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Cancel Plan?', style: TextStyle(fontWeight: FontWeight.w800)),
        content: const Text(
          'This will mark your subscription as inactive. This plan will no longer appear as an active plan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('No'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Cancel Plan'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _isCancellingPlan = true);

    try {
      final response = await http.post(
        Uri.parse(_cancelPlanApiUrl),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'userID': userID,
          'userId': userID,
          'bookingID': bookingID,
          'bookingId': bookingID,
          'dueDate': dueDate,
          'status': 'Inactive',
          'subscriptionStatus': 'Inactive',
        }),
      );

      dynamic body;
      try {
        body = jsonDecode(response.body);
      } catch (_) {
        body = {'success': false, 'message': response.body};
      }

      final isSuccess = response.statusCode >= 200 &&
          response.statusCode < 300 &&
          (body['success'] == true || body['status'] == 'success');

      if (!isSuccess) {
        throw Exception(body['message'] ?? 'Unable to cancel plan');
      }

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Plan cancelled successfully.')),
      );

      await widget.onRefreshRequested();

      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Cancel failed: $e'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _isCancellingPlan = false);
    }
  }

  void _startRenewalPayment(List<DateTime> renewalDates) {
    final formattedDates = renewalDates.map(_formatDateForDb).toList();

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Payment flow will start for renewal dates: ${formattedDates.join(', ')}',
        ),
      ),
    );
  }

  Map<String, dynamic> _getVisitProgressStats(
      List<Map<String, dynamic>> visits,
      ) {
    final totalVisits = visits.length;

    final completedVisits = visits.where((visit) {
      final status = (
          visit['taskStatus'] ??
              visit['TaskStatus'] ??
              visit['task_status'] ??
              visit['status'] ??
              visit['visitStatus'] ??
              visit['bookingStatus'] ??
              visit['serviceStatus'] ??
              ''
      ).toString().trim();

      return _isVisitDoneFromStatus(status);
    }).length;

    final remainingVisits =
    (totalVisits - completedVisits).clamp(0, totalVisits);

    final progress =
    totalVisits == 0 ? 0.0 : completedVisits / totalVisits;

    return {
      'totalVisits': totalVisits,
      'completedVisits': completedVisits,
      'remainingVisits': remainingVisits,
      'progress': progress,
    };
  }

  Widget _softCard({
    required Widget child,
    EdgeInsets padding = const EdgeInsets.all(16),
    double radius = 24,
    Color color = Colors.white,
  }) {
    return LiquidGlassInstructionCard(
      radius: radius,
      minHeight: 0,
      padding: padding,
      child: child,
    );
  }



  Widget _currentPlanCard({
    required String planName,
    required String status,
    required Map<String, dynamic>? upcomingVisit,
    required List<Map<String, dynamic>> visits,
    required bool isExpired,
  }) {
    final visitStats = _getVisitProgressStats(visits);

    final backendTotal = _renewalTotalVisitCount;
    final totalVisits = backendTotal > 0
        ? backendTotal
        : visitStats['totalVisits'] as int;

    final completedVisits = visits.where((visit) {
      return visit['isDone'] == true;
    }).length;

    final remainingVisits =
    (totalVisits - completedVisits).clamp(0, totalVisits);

    final progress = totalVisits == 0
        ? 0.0
        : completedVisits / totalVisits;

    final progressPercent = (progress * 100).round();

    final String chipLabel;
    final String upcomingTitle;
    final String upcomingText;
    final String remainingText;

    if (_isRenewalStopped) {
      chipLabel = 'Payment Due';
      upcomingTitle = 'SERVICE STATUS';
      upcomingText = 'Pay now to unlock the remaining visits';
      remainingText = 'Visits paused';
    } else if (_isRenewalGraceMode) {
      chipLabel = 'Grace Active';
      upcomingTitle = 'GRACE VISIT';
      upcomingText = upcomingVisit == null
          ? 'One grace visit is being scheduled'
          : _getUpcomingVisitLabel(upcomingVisit);
      remainingText = '1 grace visit available';
    } else if (_isRenewalPaid) {
      chipLabel = 'Active';
      upcomingTitle = 'NEXT VISIT';
      upcomingText = _getUpcomingVisitLabel(upcomingVisit);
      remainingText = remainingVisits == 1
          ? '1 visit left'
          : '$remainingVisits visits left';
    } else {
      chipLabel = isExpired
          ? 'Renewal Due'
          : (status.isEmpty ? 'Active' : status);
      upcomingTitle = isExpired ? 'NEXT ACTION' : 'NEXT VISIT';
      upcomingText =
      isExpired ? 'Cycle completed' : _getUpcomingVisitLabel(upcomingVisit);
      remainingText = isExpired
          ? 'Cycle completed'
          : remainingVisits == 1
          ? '1 visit left'
          : '$remainingVisits visits left';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: _darkGreen,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: _darkGreen.withOpacity(0.26),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'CURRENT PLAN',
                  style: TextStyle(
                    fontSize: 10,
                    letterSpacing: 1.5,
                    fontWeight: FontWeight.w800,
                    color: _gold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: _isRenewalStopped
                      ? Colors.red.withOpacity(0.26)
                      : _isRenewalGraceMode || isExpired
                      ? Colors.orange.withOpacity(0.25)
                      : Colors.white.withOpacity(0.20),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  chipLabel,
                  style: AppTextStyles.chip.copyWith(
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            planName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.heroTitle.copyWith(fontSize: 21),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                'Visit Progress',
                style: AppTextStyles.chip.copyWith(
                  fontWeight: FontWeight.w500,
                  color: const Color(0xFFD7E7D9),
                ),
              ),
              const Spacer(),
              Text(
                remainingText,
                style: AppTextStyles.chip.copyWith(
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: Colors.white.withOpacity(0.20),
              valueColor: AlwaysStoppedAnimation<Color>(
                _isRenewalStopped ? Colors.redAccent : _gold,
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            '$completedVisits of $totalVisits visits completed • $progressPercent%',
            style: AppTextStyles.tiny.copyWith(
              fontWeight: FontWeight.w700,
              color: const Color(0xFFD7E7D9),
            ),
          ),
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: _cardGreen,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Icon(
                  _isRenewalStopped
                      ? Icons.lock_clock_rounded
                      : _isRenewalGraceMode
                      ? Icons.card_giftcard_rounded
                      : isExpired
                      ? Icons.restart_alt_rounded
                      : Icons.event_available_rounded,
                  color: _gold,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        upcomingTitle,
                        style: AppTextStyles.tiny.copyWith(
                          letterSpacing: 1.2,
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFFD7E7D9),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        upcomingText,
                        style: AppTextStyles.body.copyWith(
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _dateTabTitleForVisit(DateTime date) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];

    return '${date.day} ${months[date.month - 1]}';
  }

  Widget _upcomingVisitsSection(List<Map<String, dynamic>> visits) {
    if (visits.isEmpty) {
      return _softCard(
        child: Text(
          'No scheduled visits found.',
          style: AppTextStyles.body.copyWith(color: AppColors.textSecondary),
        ),
      );
    }

    final selectedIndex = _defaultSelectedIndex(visits);

    return SizedBox(
      height: 114,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 2),
        itemCount: visits.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final visit = visits[index];
          final date = visit['visitDate'] as DateTime;

          final isSelected = selectedIndex == index;
          final isToday = visit['isToday'] == true;
          final isDone = visit['isDone'] == true;
          final isFrozen = visit['isFrozen'] == true;
          final isGraceVisit = visit['isGraceVisit'] == true;
          final isFeedbackSubmitted =
          _feedbackSubmittedValue(
            visit['feedbackSubmitted'],
          );

          final String statusLabel;
          final IconData statusIcon;
          final Color statusColor;

          if (isDone && isFeedbackSubmitted) {
            statusLabel = 'Rated';
            statusIcon = Icons.star_rounded;
            statusColor = _gold;
          } else if (isDone) {
            statusLabel = 'Done';
            statusIcon = Icons.check_circle_rounded;
            statusColor = Colors.red.shade600;
          } else if (isFrozen) {
            statusLabel = 'Frozen';
            statusIcon = Icons.lock_rounded;
            statusColor = Colors.grey.shade600;
          } else if (isGraceVisit && _isRenewalGraceMode) {
            statusLabel = 'Grace';
            statusIcon = Icons.card_giftcard_rounded;
            statusColor = _gold;
          } else if (isToday) {
            statusLabel = 'Today';
            statusIcon = Icons.event_available_rounded;
            statusColor = _gold;
          } else {
            statusLabel = 'Active';
            statusIcon = Icons.event_available_rounded;
            statusColor = isSelected ? _gold : _darkGreen;
          }

          return GestureDetector(
            onTap: isFrozen
                ? null
                : () => setState(() => _selectedDateIndex = index),
            child: Opacity(
              opacity: isFrozen ? 0.68 : 1,
              child: SizedBox(
                width: 94,
                child: LiquidGlassInstructionCard(
                  radius: 24,
                  minHeight: 106,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 10,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        statusIcon,
                        size: 17,
                        color: statusColor,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        statusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.tiny.copyWith(
                          fontWeight: FontWeight.w900,
                          color: statusColor,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        _dateTabTitleForVisit(date),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.body.copyWith(
                          fontWeight: FontWeight.w900,
                          color: isFrozen
                              ? Colors.grey.shade700
                              : isSelected
                              ? _gold
                              : _darkGreen,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _weekdayShort(date),
                        maxLines: 1,
                        textAlign: TextAlign.center,
                        style: AppTextStyles.tiny.copyWith(
                          fontWeight: FontWeight.w800,
                          color: isFrozen
                              ? Colors.grey.shade500
                              : AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showContactSupportForWateringDialog() {
    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.28),
      builder: (_) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 22),
          child: LiquidGlassInstructionCard(
            radius: 30,
            minHeight: 0,
            padding: EdgeInsets.zero,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(30),
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: 18,
                  sigmaY: 18,
                ),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.82),
                    borderRadius: BorderRadius.circular(30),
                    border: Border.all(
                      color: Colors.white.withOpacity(0.65),
                      width: 1,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 58,
                        height: 58,
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFB72B).withOpacity(0.18),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Icon(
                          Icons.support_agent_rounded,
                          color: _darkGreen,
                          size: 32,
                        ),
                      ),

                      const SizedBox(height: 18),

                      Text(
                        'Contact Support',
                        textAlign: TextAlign.center,
                        style: AppTextStyles.cardTitle.copyWith(
                          color: _darkGreen,
                          fontWeight: FontWeight.w900,
                        ),
                      ),

                      const SizedBox(height: 10),

                      Text(
                        'Please contact our support team to book watering visits for your plants.',
                        textAlign: TextAlign.center,
                        style: AppTextStyles.body.copyWith(
                          height: 1.45,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                        ),
                      ),

                      const SizedBox(height: 20),

                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 46,
                              child: OutlinedButton(
                                onPressed: () => Navigator.pop(context),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: _darkGreen,
                                  side: BorderSide(
                                    color: _darkGreen.withOpacity(0.18),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(23),
                                  ),
                                ),
                                child: const Text(
                                  'Okay',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(width: 10),

                          Expanded(
                            child: SizedBox(
                              height: 46,
                              child: ElevatedButton(
                                onPressed: () {
                                  Navigator.pop(context);
                                  // Optional: call WhatsApp/support flow here later.
                                },
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _gold,
                                  foregroundColor: Colors.black,
                                  elevation: 0,
                                  shadowColor: Colors.transparent,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(23),
                                  ),
                                ),
                                child: const Text(
                                  'Contact Support',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showWateringAddOnSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withOpacity(0.28),
      builder: (_) {
        return DraggableScrollableSheet(
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.88,
          expand: false,
          builder: (context, scrollController) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
              child: LiquidGlassInstructionCard(
                radius: 30,
                minHeight: 0,
                padding: EdgeInsets.zero,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(30),
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Colors.white,
                    ),
                    child: Column(
                      children: [
                        const SizedBox(height: 10),
                        Container(
                          width: 42,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.16),
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        Expanded(
                          child: ListView(
                            controller: scrollController,
                            padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    width: 52,
                                    height: 52,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFEAF8EF),
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    child: const Icon(
                                      Icons.water_drop_rounded,
                                      color: _darkGreen,
                                      size: 28,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '+Watering Add-On',
                                          style: AppTextStyles.bodyLarge.copyWith(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w900,
                                            color: _darkGreen,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          'Optional watering visit service',
                                          style: AppTextStyles.caption.copyWith(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),

                              const SizedBox(height: 18),

                              Text(
                                'Plant Care Advisory',
                                style: AppTextStyles.bodyLarge.copyWith(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: _darkGreen,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'To support customers requiring regular watering assistance, Gold Dust has introduced an optional plant watering visit service.',
                                style: AppTextStyles.caption.copyWith(
                                  fontSize: 12,
                                  height: 1.45,
                                  color: AppColors.textSecondary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),

                              const SizedBox(height: 18),

                              _wateringDetailTile(
                                icon: Icons.local_florist_rounded,
                                title: 'Service Type',
                                value: 'Watering-only visit by maali',
                              ),
                              const SizedBox(height: 10),
                              _wateringDetailTile(
                                icon: Icons.timer_rounded,
                                title: 'Duration',
                                value: '30 minutes',
                              ),
                              const SizedBox(height: 10),
                              _wateringDetailTile(
                                icon: Icons.currency_rupee_rounded,
                                title: 'Charge',
                                value: '₹39 per visit',
                              ),
                              const SizedBox(height: 10),
                              _wateringDetailTile(
                                icon: Icons.receipt_long_rounded,
                                title: 'Billing',
                                value: 'Monthly billing applicable',
                              ),

                              const SizedBox(height: 18),

                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFEAF8EF),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: _darkGreen.withOpacity(0.10),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Example',
                                      style: AppTextStyles.bodyLarge.copyWith(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w900,
                                        color: _darkGreen,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      '15 visits in a month = ₹585',
                                      style: AppTextStyles.title.copyWith(
                                        fontWeight: FontWeight.w900,
                                        color: _darkGreen,
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 18),

                              _wateringNote(
                                icon: Icons.access_time_filled_rounded,
                                text:
                                'Watering visits will only be available in the 4:00 PM to 5:00 PM slot.',
                              ),
                              const SizedBox(height: 10),
                              _wateringNote(
                                icon: Icons.groups_rounded,
                                text:
                                'Same maali may or may not be allocated, as watering can be done by any of our trained maalis.',
                              ),
                              const SizedBox(height: 10),
                              _wateringNote(
                                icon: Icons.event_busy_rounded,
                                text:
                                'Rescheduling is not allowed for watering visits.',
                              ),

                              const SizedBox(height: 24),

                              SizedBox(
                                width: double.infinity,
                                height: 52,
                                child: ElevatedButton(
                                  onPressed: () {
                                    Navigator.pop(context);

                                    Future.delayed(const Duration(milliseconds: 180), () {
                                      if (!mounted) return;
                                      _showContactSupportForWateringDialog();
                                    });
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: _gold,
                                    foregroundColor: Colors.black,
                                    elevation: 0,
                                    shadowColor: Colors.transparent,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(26),
                                    ),
                                  ),
                                  child: const Text(
                                    'Book Watering Service',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _wateringDetailTile({
    required IconData icon,
    required String title,
    required String value,
  }) {
    return LiquidGlassInstructionCard(
      radius: 20,
      minHeight: 0,
      padding: const EdgeInsets.all(13),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: const Color(0xFFFFB72B).withOpacity(0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              icon,
              color: _gold,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.toUpperCase(),
                  style: AppTextStyles.tiny.copyWith(
                    letterSpacing: 1.1,
                    fontWeight: FontWeight.w900,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  style: AppTextStyles.caption.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _darkGreen,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _wateringNote({
    required IconData icon,
    required String text,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: 18,
          color: _gold,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: AppTextStyles.caption.copyWith(
              fontSize: 11,
              height: 1.35,
              fontWeight: FontWeight.w700,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionButtons(Map<String, dynamic>? selectedVisit) {
    final selectedDate = selectedVisit?['date']?.toString() ?? '';

    return SizedBox(
      height: 79,
      child: Row(
        children: [
          _smallActionButton(
            icon: Icons.calendar_month_rounded,
            title: 'Reschedule',
            onTap: selectedDate.isEmpty
                ? null
                : () => _openRescheduleScreen(selectedDate),
          ),

          const Spacer(),

          _smallActionButton(
            icon: Icons.water_drop_rounded,
            title: '+Watering',
            onTap: _showWateringAddOnSheet,
          ),

          const Spacer(),

          _smallActionButton(
            icon: Icons.receipt_long_rounded,
            title: 'View Order',
            onTap: _openOrdersScreen,
          ),
        ],
      ),
    );
  }

  Widget _smallActionButton({
    required IconData icon,
    required String title,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        width: 96,
        height: 75,
        child: LiquidGlassInstructionCard(
          radius: 24,
          minHeight: 75,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 21,
                color: onTap == null ? Colors.grey : _gold,
              ),
              const SizedBox(height: 8),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTextStyles.tiny.copyWith(
                  fontWeight: FontWeight.w800,
                  color: onTap == null ? Colors.grey : _darkGreen,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _normalizeMaaliId(String value) {
    final raw = value.trim().toUpperCase();

    if (raw.isEmpty) return '';

    final match = RegExp(r'^KLM0*(\d+)$').firstMatch(raw);

    if (match == null) return raw;

    final number = int.tryParse(match.group(1) ?? '');

    if (number == null) return raw;

    return 'KLM${number.toString().padLeft(5, '0')}';
  }

  String _getMaaliPhotoUrl(String maaliId, String maaliName) {
    final id = _normalizeMaaliId(maaliId);
    final name = maaliName.trim().toLowerCase();

    final Map<String, String> maaliPhotosById = {
      'KLM00017': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00017/e5f1fb444bec4081aa1b01dd4a668029.jpg',
      'KLM00030': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00017/e5f1fb444bec4081aa1b01dd4a668029.jpg',
      'KLM00029': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00017/e5f1fb444bec4081aa1b01dd4a668029.jpg',
      'KLM00022': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00022/88c00393155c4acd96f8d7385a8597c1.jpg',
      'KLM00005': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00005/cfdeead0f57e4516a8fc104a966c6784.jpg',
      'KLM00026': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00026/46277e4a398c4b2498926ca78bb42514.jpg',
      'KLM00024': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00024/cf1e534a9df5448dbc5472a51500ef0e.jpg',
      'KLM00009': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00009/b0d95ed61339491090733cc23de05273.jpg',
      'KLM00025': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00025/18fb7ee819954e56b538384cbf7cf820.jpg',
      'KLM00001': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00001/089174d561494caba78a7c02bc70869c.jpg',
      'KLM00016': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00016/02641b7761ce4f9691012d8f6ac2588a.jpg',
      'KLM00032': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00017/e5f1fb444bec4081aa1b01dd4a668029.jpg',
      'KLM00027': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00027/1a7226c3d0fd4d23bf75fa576c299c73.jpg',
      'KLM00019': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00019/abf58c94419b4fbea6dc936298819450.jpg',
      'KLM00015': 'https://supervisormaalitask.s3.amazonaws.com/employee-docs/KLM00015/5bd3c47cb06a4c308d98c3355081197c.jpg',
    };

    final Map<String, String> maaliPhotosByName = {
      'aakash': maaliPhotosById['KLM00017']!,
      'dharmend': maaliPhotosById['KLM00030']!,
      'gobind': maaliPhotosById['KLM00029']!,
      'indrakesh': maaliPhotosById['KLM00022']!,
      'keshav': maaliPhotosById['KLM00005']!,
      'lavkush': maaliPhotosById['KLM00026']!,
      'pankaj': maaliPhotosById['KLM00024']!,
      'ravi': maaliPhotosById['KLM00009']!,
      'ritesh': maaliPhotosById['KLM00025']!,
      'sachin': maaliPhotosById['KLM00001']!,
      'samar': maaliPhotosById['KLM00016']!,
      'vijay': maaliPhotosById['KLM00032']!,
      'vikas': maaliPhotosById['KLM00027']!,
      'vineet': maaliPhotosById['KLM00019']!,
      'yogender': maaliPhotosById['KLM00015']!,
    };

    debugPrint('🧑‍🌾 Maali photo lookup => rawId=$maaliId, normalizedId=$id, name=$name');

    if (maaliPhotosById.containsKey(id)) {
      debugPrint('✅ Maali photo found by ID: ${maaliPhotosById[id]}');
      return maaliPhotosById[id]!;
    }

    if (maaliPhotosByName.containsKey(name)) {
      debugPrint('✅ Maali photo found by name: ${maaliPhotosByName[name]}');
      return maaliPhotosByName[name]!;
    }

    debugPrint('❌ No maali photo found for id=$id name=$name');

    return '';
  }


  Widget _assignedExpertCard(String assignedMali) {
    final societyCount = (_booking['societyCount'] ??
        _booking['societies'] ??
        _booking['assignedSocieties'] ??
        '121')
        .toString();

    final maaliId = (_booking['maaliNo'] ??
        _booking['maaliID'] ??
        _booking['maliNo'] ??
        _booking['maliID'] ??
        _booking['assignedMaliId'] ??
        _booking['assignedMaliID'] ??
        _booking['assignedMaaliId'] ??
        _booking['assignedMaaliID'] ??
        _booking['maaliId'] ??
        _booking['maaliID'] ??
        '')
        .toString();

    debugPrint('🧑‍🌾 Assigned maali name: $assignedMali');
    debugPrint('🧑‍🌾 Booking maali raw fields: ${_booking}');
    debugPrint('🧑‍🌾 Extracted maaliId: $maaliId');

    final maaliPhotoUrl = _getMaaliPhotoUrl(maaliId, assignedMali);

    return LiquidGlassInstructionCard(
      radius: 24,
      minHeight: 92,
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  width: 58,
                  height: 64,
                  color: const Color(0xFFEAF8EF),
                  child: maaliPhotoUrl.trim().isNotEmpty
                      ? Image.network(
                    maaliPhotoUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const Icon(
                      Icons.person_rounded,
                      size: 34,
                      color: _darkGreen,
                    ),
                  )
                      : const Icon(
                    Icons.person_rounded,
                    size: 34,
                    color: _darkGreen,
                  ),
                ),
              ),
              Positioned(
                right: -1,
                bottom: -1,
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: const BoxDecoration(
                    color: _gold,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.verified_rounded,
                    size: 13,
                    color: _darkGreen,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'ASSIGNED EXPERT (MAALI)',
                  style: AppTextStyles.tiny.copyWith(
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  assignedMali,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyLarge.copyWith(
                    fontWeight: FontWeight.w800,
                    color: _darkGreen,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  maaliId.isNotEmpty ? maaliId : '$societyCount Sessions',
                  style: AppTextStyles.chip.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.star_rounded, size: 18, color: _gold),
          const SizedBox(width: 3),
          const Text(
            '5.0',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: _darkGreen,
            ),
          ),
        ],
      ),
    );
  }

  // Horticulturist details are resolved from the existing Zoho booking fields.
  // The ID is used internally only; it is never shown to the customer.
  Map<String, String>? _assignedHorticulturistDetails() {
    final sources = <Map>[_booking];

    final rawBooking = _booking['rawZohoBooking'];
    if (rawBooking is Map) sources.add(rawBooking);

    // BookingService may preserve original fields in nested booking records.
    final rawBookings = _booking['rawZohoBookings'];
    if (rawBookings is List) {
      for (final item in rawBookings) {
        if (item is Map) sources.add(item);
      }
    }

    for (final source in sources) {
      final id = (source['Supervisor_Assigned_ID'] ?? '')
          .toString()
          .trim()
          .toUpperCase();
      final rawName = (source['supervisorName'] ?? '')
          .toString()
          .trim()
          .toLowerCase();

      // Prefer assigned ID when available; use name only for older records
      // where the ID was not delivered to the app.
      final isBasant = id == 'KLS00002' ||
          (id.isEmpty && rawName.contains('basant'));
      final isVinay = id == 'KLS00003' ||
          (id.isEmpty && rawName.contains('vinay'));

      if (isBasant) {
        return {
          'name': 'Basant',
          'phone': '9211238004',
          'photo': 'https://supervisormaalitask.s3.ap-south-1.amazonaws.com/employee-docs/KLS00002/Basant_MugShot.png',
        };
      }
      if (isVinay) {
        return {
          'name': 'Vinay',
          'phone': '9211237008',
          'photo': 'https://supervisormaalitask.s3.ap-south-1.amazonaws.com/employee-docs/KLS00003/Vinay_MugShot.png',
        };
      }
    }
    return null;
  }

  Future<void> _callHorticulturist(String phone) async {
    final uri = Uri(scheme: 'tel', path: phone);
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unable to open the phone dialer.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unable to open the phone dialer.')),
        );
      }
    }
  }

  Widget _assignedHorticulturistCard() {
    final person = _assignedHorticulturistDetails();
    if (person == null) return const SizedBox.shrink();

    final photo = person['photo']!;
    final phone = person['phone']!;

    return LiquidGlassInstructionCard(
      radius: 24,
      minHeight: 92,
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  width: 58,
                  height: 64,
                  color: const Color(0xFFEAF8EF),
                  child: Image.network(
                    photo,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const Icon(
                      Icons.person_rounded,
                      size: 34,
                      color: _darkGreen,
                    ),
                  ),
                ),
              ),
              Positioned(
                right: -1,
                bottom: -1,
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: const BoxDecoration(
                    color: _gold,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.verified_rounded,
                    size: 13,
                    color: _darkGreen,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'ASSIGNED HORTICULTURIST',
                  style: AppTextStyles.tiny.copyWith(
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  person['name']!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyLarge.copyWith(
                    fontWeight: FontWeight.w800,
                    color: _darkGreen,
                  ),
                ),
                const SizedBox(height: 4),
                InkWell(
                  onTap: () => _callHorticulturist(phone),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      phone,
                      style: AppTextStyles.chip.copyWith(
                        fontWeight: FontWeight.w700,
                        color: _darkGreen,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Call horticulturist',
            onPressed: () => _callHorticulturist(phone),
            icon: const Icon(Icons.call_rounded, size: 21, color: _darkGreen),
          ),
        ],
      ),
    );
  }

  Widget _enhanceNextVisitHeader(String bookingDate) {
    final countdownText =
    bookingDate.isEmpty ? 'No upcoming visit found' : _getProductOrderingCountdown(bookingDate);

    final isOpen = bookingDate.isNotEmpty && _isProductOrderingOpen(bookingDate);

    return InkWell(
      onTap: isOpen ? _openAddProducts : null,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Enhance Your Next Visit',
                  style: AppTextStyles.sectionTitle.copyWith(
                    fontWeight: FontWeight.w500,
                    color: _darkGreen,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(
                      isOpen ? Icons.timer_outlined : Icons.lock_clock_rounded,
                      size: 13,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        countdownText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.caption.copyWith(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFFFFE3E3),
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Text(
              'SHOP NOW',
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w900,
                color: Color(0xFFC93535),
              ),
            ),
          ),
          const SizedBox(width: 8),
          const Padding(
            padding: EdgeInsets.only(top: 3),
            child: Icon(Icons.arrow_forward_ios_rounded, size: 14, color: _darkGreen),
          ),
        ],
      ),
    );
  }

  Widget _recommendedProductsPreview() {
    final products = [
      {
        'title': 'Sikotiya Palm - 10 inch',
        'subtitle': 'Dense Indoor Plant',
        'price': '₹359.00',
        'image': 'assets/images/sikotiya_palm.webp',
      },
      {
        'title': 'Metal Rectangular Railing Planter - White',
        'subtitle': 'Outdoor Planter',
        'price': '₹310.00',
        'image': 'assets/images/railing_planter.webp',
      },
      {
        'title': 'Ixora - 6 inch',
        'subtitle': 'Outdoor Flowering Plant',
        'price': '₹129.00',
        'image': 'assets/images/ixora.webp',
      },
    ];

    return Column(
      children: [
        _largeRecommendedProduct(products[0]),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: _smallRecommendedProduct(products[1])),
            const SizedBox(width: 14),
            Expanded(child: _smallRecommendedProduct(products[2])),
          ],
        ),
      ],
    );
  }

  Widget _largeRecommendedProduct(Map<String, dynamic> product) {
    return InkWell(
      onTap: _openAddProducts,
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        width: double.infinity,
        height: 118,
        child: LiquidGlassInstructionCard(
          radius: 24,
          minHeight: 118,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.asset(
                  product['image'].toString(),
                  width: 86,
                  height: 86,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    width: 86,
                    height: 86,
                    color: const Color(0xFFEAF8EF),
                    child: const Icon(Icons.image_outlined, color: _darkGreen),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      product['title'].toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyLarge.copyWith(
                        fontWeight: FontWeight.w700,
                        color: _darkGreen,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      product['subtitle'].toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      product['price'].toString(),
                      style: AppTextStyles.cardTitle.copyWith(
                        fontWeight: FontWeight.w900,
                        color: _darkGreen,
                      ),
                    ),
                  ],
                ),
              ),
              _orangePlusButton(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _smallRecommendedProduct(Map<String, dynamic> product) {
    return InkWell(
      onTap: _openAddProducts,
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        height: 218,
        child: LiquidGlassInstructionCard(
          radius: 24,
          minHeight: 218,
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.asset(
                  product['image'].toString(),
                  height: 96,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    height: 96,
                    width: double.infinity,
                    color: const Color(0xFFEAF8EF),
                    child: const Icon(Icons.image_outlined, color: _darkGreen),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                product['title'].toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.body.copyWith(
                  fontWeight: FontWeight.w700,
                  color: _darkGreen,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                product['subtitle'].toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.chip.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              const Spacer(),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      product['price'].toString(),
                      style: AppTextStyles.title.copyWith(
                        fontWeight: FontWeight.w900,
                        color: _darkGreen,
                      ),
                    ),
                  ),
                  _orangePlusButton(size: 34, iconSize: 20),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _orangePlusButton({double size = 42, double iconSize = 24}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _gold,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: _gold.withOpacity(0.45),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Icon(Icons.add, color: Colors.black, size: iconSize),
    );
  }

  DateTime? _parseFlexibleDate(dynamic value) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return null;

    final isoDate = DateTime.tryParse(text);
    if (isoDate != null) return isoDate;

    return _parseVisitDate(text);
  }

  String _formatRenewalDate(dynamic value) {
    final date = _parseFlexibleDate(value);
    if (date == null) return '';

    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];

    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }

  String _renewalPeriodText() {
    final start = _formatRenewalDate(_renewal?['cycleStartDate']);
    final end = _formatRenewalDate(_renewal?['cycleEndDate']);

    if (start.isNotEmpty && end.isNotEmpty) {
      return '$start – $end';
    }

    if (start.isNotEmpty) return 'From $start';
    if (end.isNotEmpty) return 'Until $end';
    return '';
  }

  Future<void> _payRenewal() async {
    if (_renewalPaymentUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'The renewal payment link is not available yet. Please try again shortly.',
          ),
        ),
      );
      return;
    }

    await _openPaymentUrl(_renewalPaymentUrl);
  }

  Widget _renewalStatusCard() {
    if (_isRenewalLoading && _renewal == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 16),
        child: _softCard(
          radius: 22,
          child: const Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Text('Checking renewal status...'),
              ),
            ],
          ),
        ),
      );
    }

    if (_renewal == null) {
      if (_renewalError.isEmpty) {
        return const SizedBox.shrink();
      }

      return Padding(
        padding: const EdgeInsets.only(top: 16),
        child: _softCard(
          radius: 22,
          child: Row(
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                color: Colors.orange,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Renewal status could not be refreshed.',
                  style: AppTextStyles.body.copyWith(
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _fetchRenewalStatus(),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final amount = _toNum(_renewal?['amount']);
    final period = _renewalPeriodText();
    final invoiceNumber = _renewalInvoiceNumber;

    final String title;
    final String message;
    final IconData icon;
    final Color iconBackground;
    final Color iconColor;

    if (_isRenewalPaid) {
      title = 'Renewal payment received';
      message = _renewalTotalVisitCount > 0
          ? 'All ${_renewalTotalVisitCount} visits in your renewed cycle are unlocked.'
          : 'Your renewed subscription is active and all visits are unlocked.';
      icon = Icons.verified_rounded;
      iconBackground = const Color(0xFFEAF8EF);
      iconColor = _darkGreen;
    } else if (_isRenewalStopped) {
      title = 'Grace visit completed';
      message = _renewalHeldVisitCount > 0
          ? 'Your remaining ${_renewalHeldVisitCount} visits are paused. Complete payment to unlock them.'
          : 'Your remaining visits are paused. Complete payment to unlock them.';
      icon = Icons.lock_clock_rounded;
      iconBackground = const Color(0xFFFFE3E3);
      iconColor = const Color(0xFFC93535);
    } else if (_isRenewalGraceMode) {
      title = 'One grace visit is available';
      message = _renewalHeldVisitCount > 0
          ? 'Complete the renewal payment to unlock the remaining ${_renewalHeldVisitCount} visits.'
          : 'Complete the renewal payment to unlock all remaining visits.';
      icon = Icons.card_giftcard_rounded;
      iconBackground = const Color(0xFFFFF2D7);
      iconColor = const Color(0xFF9B6500);
    } else {
      title = 'Renewal payment pending';
      message =
      'Your visits will continue. Please complete the renewal payment.';
      icon = Icons.receipt_long_rounded;
      iconBackground = const Color(0xFFFFF2D7);
      iconColor = const Color(0xFF9B6500);
    }

    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: _softCard(
        radius: 24,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: iconBackground,
                    borderRadius: BorderRadius.circular(17),
                  ),
                  child: Icon(
                    icon,
                    color: iconColor,
                    size: 27,
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AppTextStyles.bodyLarge.copyWith(
                          fontWeight: FontWeight.w900,
                          color: _darkGreen,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        message,
                        style: AppTextStyles.caption.copyWith(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (invoiceNumber.isNotEmpty ||
                amount > 0 ||
                period.isNotEmpty) ...[
              const SizedBox(height: 15),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7FAF8),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _darkGreen.withOpacity(0.08),
                  ),
                ),
                child: Column(
                  children: [
                    if (invoiceNumber.isNotEmpty)
                      _renewalDetailRow(
                        'Invoice',
                        invoiceNumber,
                      ),
                    if (invoiceNumber.isNotEmpty &&
                        (amount > 0 || period.isNotEmpty))
                      const SizedBox(height: 8),
                    if (amount > 0)
                      _renewalDetailRow(
                        'Amount',
                        _formatCurrency(amount),
                      ),
                    if (amount > 0 && period.isNotEmpty)
                      const SizedBox(height: 8),
                    if (period.isNotEmpty)
                      _renewalDetailRow(
                        'Renewal period',
                        period,
                      ),
                  ],
                ),
              ),
            ],
            if (_isRenewalPending) ...[
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _renewalPaymentUrl.isEmpty
                      ? null
                      : _payRenewal,
                  icon: const Icon(
                    Icons.lock_open_rounded,
                    size: 18,
                  ),
                  label: Text(
                    amount > 0
                        ? 'Pay ${_formatCurrency(amount)} & Unlock Visits'
                        : 'Pay Now & Unlock Visits',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _gold,
                    foregroundColor: Colors.black,
                    disabledBackgroundColor: Colors.grey.shade300,
                    disabledForegroundColor: Colors.grey.shade600,
                    elevation: 0,
                    shadowColor: Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                  ),
                ),
              ),
              if (_renewalPaymentUrl.isEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Payment link is being prepared. Pull down to refresh shortly.',
                  textAlign: TextAlign.center,
                  style: AppTextStyles.tiny.copyWith(
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _renewalDetailRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            label,
            style: AppTextStyles.caption.copyWith(
              color: AppColors.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: AppTextStyles.caption.copyWith(
              color: _darkGreen,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ],
    );
  }

  Widget _renewalPreparingCard() {
    return _softCard(
      radius: 22,
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: const Color(0xFFFFF2D7),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(
              Icons.schedule_rounded,
              color: Color(0xFF9B6500),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Your renewal cycle is being prepared. Pull down to refresh shortly.',
              style: AppTextStyles.body.copyWith(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /* Widget _viewOrdersButton() {
    return TextButton.icon(
      onPressed: _openOrdersScreen,
      icon: const Icon(Icons.receipt_long_outlined, size: 18),
      label: const Text('View Product Orders'),
      style: TextButton.styleFrom(
        foregroundColor: _darkGreen,
        textStyle: AppTextStyles.body.copyWith(fontWeight: FontWeight.w800),
      ),
    );
  }*/

  bool _feedbackSubmittedValue(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;

    final normalized =
        value?.toString().trim().toLowerCase() ?? '';

    return const {
      'true',
      '1',
      'yes',
      'y',
    }.contains(normalized);
  }

  Map<String, dynamic>? _latestPendingFeedbackVisit(
      List<Map<String, dynamic>> visits,
      ) {
    // Feedback is available only for the most recent actually completed visit.
    // Once a newer visit is completed, any older unrated feedback expires.
    final completed = visits.where((visit) {
      return visit['feedbackEligible'] == true ||
          _isVisitDoneFromStatus(
            (
                visit['status'] ??
                    visit['visitStatus'] ??
                    visit['taskStatus'] ??
                    ''
            ).toString(),
          );
    }).toList();

    if (completed.isEmpty) {
      return null;
    }

    completed.sort((a, b) {
      final aDate =
      a['visitDate'] is DateTime
          ? a['visitDate'] as DateTime
          : _parseVisitDate(
        (
            a['date'] ??
                a['dueDate'] ??
                ''
        ).toString(),
      ) ??
          DateTime(2000);

      final bDate =
      b['visitDate'] is DateTime
          ? b['visitDate'] as DateTime
          : _parseVisitDate(
        (
            b['date'] ??
                b['dueDate'] ??
                ''
        ).toString(),
      ) ??
          DateTime(2000);

      return bDate.compareTo(aDate);
    });

    final latestCompletedVisit = completed.first;

    final alreadySubmitted =
    _feedbackSubmittedValue(
      latestCompletedVisit['feedbackSubmitted'],
    );

    if (alreadySubmitted) {
      return null;
    }

    return latestCompletedVisit;
  }

  Future<void> _openVisitFeedback(
      Map<String, dynamic> visit,
      ) async {
    final nestedBooking =
    visit['booking'] is Map
        ? Map<String, dynamic>.from(
      visit['booking'] as Map,
    )
        : <String, dynamic>{};

    final ddbDueDate = _visitDdbDueDateValue(visit);

    final displayDate = (
        visit['date'] ??
            visit['dueDate'] ??
            nestedBooking['dueDate'] ??
            ''
    ).toString().trim();

    debugPrint(
      '⭐ SUBSCRIPTION FEEDBACK OPEN => '
          'userID=${widget.userId}, '
          'displayDate=$displayDate, '
          'ddbDueDate=$ddbDueDate, '
          'bookingID=${visit['bookingID'] ?? nestedBooking['bookingID'] ?? ''}',
    );

    if (widget.userId.trim().isEmpty ||
        ddbDueDate.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Unable to open feedback for this visit.',
          ),
        ),
      );
      return;
    }

    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => VisitFeedbackScreen(
          userId: widget.userId,

          // IMPORTANT:
          // submitVisitFeedback does an exact GetItem on
          // PK=userID + SK=dueDate, so send the original DDB key.
          dueDate: ddbDueDate,

          maaliName: (
              visit['mali'] ??
                  nestedBooking['assignedMali'] ??
                  nestedBooking['maaliName'] ??
                  ''
          ).toString(),
          taskId: (
              visit['taskID'] ??
                  nestedBooking['taskID'] ??
                  ''
          ).toString(),
          bookingId: (
              visit['bookingID'] ??
                  nestedBooking['bookingID'] ??
                  ''
          ).toString(),
        ),
      ),
    );

    if (result == true &&
        mounted) {
      await _refreshVisitStatuses();
      await widget.onRefreshRequested();
    }
  }

  Widget _feedbackPromptCard(
      Map<String, dynamic> visit,
      ) {
    final maaliName =
    (visit['mali'] ?? 'your maali')
        .toString();

    final dueDate =
    (visit['date'] ?? visit['dueDate'] ?? '')
        .toString();

    return LiquidGlassInstructionCard(
      radius: 24,
      minHeight: 0,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment:
        CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.check_circle_rounded,
                color: Color(0xFF00875A),
                size: 21,
              ),
              SizedBox(width: 8),
              Text(
                'VISIT COMPLETED',
                style: TextStyle(
                  fontSize: 10,
                  letterSpacing: 1.1,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF00875A),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'How was your visit with $maaliName?',
            style: AppTextStyles.bodyLarge.copyWith(
              color: _darkGreen,
              fontWeight: FontWeight.w900,
            ),
          ),
          if (dueDate.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Visit: $dueDate',
              style: AppTextStyles.caption.copyWith(
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 11),
          const Row(
            children: [
              Icon(Icons.star_rounded, color: _gold, size: 24),
              Icon(Icons.star_rounded, color: _gold, size: 24),
              Icon(Icons.star_rounded, color: _gold, size: 24),
              Icon(Icons.star_rounded, color: _gold, size: 24),
              Icon(Icons.star_rounded, color: _gold, size: 24),
            ],
          ),
          const SizedBox(height: 13),
          SizedBox(
            width: double.infinity,
            height: 46,
            child: ElevatedButton.icon(
              onPressed: () => _openVisitFeedback(
                visit,
              ),
              icon: const Icon(
                Icons.rate_review_rounded,
                size: 18,
              ),
              label: const Text(
                'Rate This Visit',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: _gold,
                foregroundColor: Colors.black,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius:
                  BorderRadius.circular(23),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visits = _buildScheduledVisits();
    final selectedVisit = _getSelectedVisit(visits);
    final pendingFeedbackVisit =
    _latestPendingFeedbackVisit(visits);

    final planName = (_booking['planName'] ?? 'Plan').toString();
    final assignedMali =
    (_booking['assignedMali'] ?? 'Not assigned').toString();
    final status =
    (_booking['subscriptionStatus'] ?? 'Active').toString();

    final bookingDate = _getBookingDateForProducts();

    final rawPlanExpired = _isPlanExpired(visits);
    final isPlanExpired = rawPlanExpired &&
        !_isRenewalPending &&
        !_isRenewalStopped;

    final String visitSectionTitle;
    if (_isRenewalStopped) {
      visitSectionTitle = 'Grace Visit Completed';
    } else if (_isRenewalGraceMode) {
      visitSectionTitle = 'Your Renewal Visits';
    } else if (isPlanExpired) {
      visitSectionTitle = 'Completed Visits';
    } else {
      visitSectionTitle = 'Upcoming Visits';
    }

    final selectedVisitIsFrozen =
        selectedVisit?['isFrozen'] == true;

    final canUseVisitActions =
        !isPlanExpired &&
            !_isRenewalStopped &&
            selectedVisit != null &&
            !selectedVisitIsFrozen;

    final canEnhanceVisit =
        !isPlanExpired &&
            !_isRenewalStopped &&
            selectedVisit != null &&
            !selectedVisitIsFrozen;

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        _syncCartToParent();
      },
      child: Scaffold(
        backgroundColor: _softBg,
        appBar: AppBar(
          backgroundColor: _softBg,
          elevation: 0,
          foregroundColor: AppColors.textPrimary,
          leadingWidth: 58,
          leading: Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Center(
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: _gold,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: IconButton(
                  tooltip: 'Back',
                  padding: EdgeInsets.zero,
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(
                    Icons.arrow_back_rounded,
                    size: 21,
                    color: _darkGreen,
                  ),
                ),
              ),
            ),
          ),
          title: Text(
            'Subscription Details',
            style: AppTextStyles.cardTitle.copyWith(
              color: AppColors.textPrimary,
            ),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: IconButton(
                tooltip: 'Payment History',
                onPressed: _openPaymentHistory,
                icon: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: _gold.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.account_balance_wallet_rounded,
                    size: 21,
                    color: _gold,
                  ),
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
              child: LiquidGlassInstructionCard(
                radius: 20,
                minHeight: 0,
                padding: const EdgeInsets.all(5),
                child: Row(children: [
                  for (var index = 0; index < 2; index++)
                    Expanded(
                      child: Semantics(
                        selected: _subscriptionTab == index,
                        button: true,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(15),
                          onTap: () => setState(() => _subscriptionTab = index),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                            decoration: BoxDecoration(
                              color: _subscriptionTab == index ? _darkGreen : Colors.transparent,
                              borderRadius: BorderRadius.circular(15),
                            ),
                            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Icon(index == 0 ? Icons.calendar_month_rounded : Icons.eco_rounded,
                                  size: 17, color: _subscriptionTab == index ? _gold : _darkGreen),
                              const SizedBox(width: 6),
                              Flexible(child: Text(index == 0 ? 'Overview' : 'Garden Care',
                                textAlign: TextAlign.center,
                                style: AppTextStyles.body.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: _subscriptionTab == index ? Colors.white : _darkGreen,
                                ),
                              )),
                            ]),
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
            ),
            Expanded(child: IndexedStack(
              index: _subscriptionTab,
              children: [
                RefreshIndicator(
          onRefresh: () async { if (mounted) setState(() => _plantCareRefreshVersion++); await _refreshScreenData(); },
          color: AppColors.primaryColor,
          child: ListView(
            key: const PageStorageKey('subscription-overview'),
            primary: false,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
            children: [
              _currentPlanCard(
                planName: planName,
                status: status,
                upcomingVisit: selectedVisit,
                visits: visits,
                isExpired: isPlanExpired,
              ),
              _renewalStatusCard(),
              _pendingPaymentWidget(),
              const SizedBox(height: 24),
              Text(
                visitSectionTitle,
                style: AppTextStyles.sectionTitle.copyWith(
                  fontWeight: FontWeight.w500,
                  color: _darkGreen,
                ),
              ),
              const SizedBox(height: 14),
              _upcomingVisitsSection(visits),
              const SizedBox(height: 18),

              if (pendingFeedbackVisit != null) ...[
                _feedbackPromptCard(
                  pendingFeedbackVisit,
                ),
                const SizedBox(height: 18),
              ],

              if (canUseVisitActions) ...[
                _actionButtons(selectedVisit),
                const SizedBox(height: 18),
              ],
              _assignedExpertCard(assignedMali),
              // Temporarily hidden: Assigned Horticulturist card.
              // Restore these lines when the feature is required again.
              // if (_assignedHorticulturistDetails() != null) ...[
              //   const SizedBox(height: 12),
              //   _assignedHorticulturistCard(),
              // ],
              const SizedBox(height: 22),
              if (isPlanExpired && !_hasRenewal) ...[
                _renewalPreparingCard(),
              ] else if (canEnhanceVisit) ...[
                _enhanceNextVisitHeader(bookingDate),
                const SizedBox(height: 16),
                _recommendedProductsPreview(),
                const SizedBox(height: 8),
              ],
              const SizedBox(height: 18),
            ],
          ),
        ),
                RefreshIndicator(
                  color: AppColors.primaryColor,
                  onRefresh: () async {
                    if (mounted) setState(() => _plantCareRefreshVersion++);
                    await _refreshScreenData();
                  },
                  child: ListView(
                    key: const PageStorageKey('subscription-garden-care'),
                    primary: false,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                    children: [
                      PlantCarePlanWidget(userId: widget.userId, refreshVersion: _plantCareRefreshVersion),
                    ],
                  ),
                ),
              ],
            )),
          ],
        ),
      ),
    );
  }
}