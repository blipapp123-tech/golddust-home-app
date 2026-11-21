
import 'dart:async';
import 'dart:io';
import 'salesiq_keys.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:salesiq_mobilisten/salesiq_mobilisten.dart';

class SalesIQService {
  SalesIQService._();

  static final SalesIQService instance = SalesIQService._();

  // ============================================================
  // LOCAL KEYS
  // ============================================================

  static const String _registeredVisitorPrefsKey =
      'salesiq_registered_visitor_id';

  /*
   * Event-driven cache of the currently OPEN SalesIQ chat.
   *
   * v2 is intentional: it ignores any stale chat ID that may have
   * been written by the previous polling/cached-chat experiment.
   */
  static const String _activeChatPrefsKeyPrefix =
      'salesiq_active_chat_v2_';

  // ============================================================
  // SDK STATE
  // ============================================================

  bool _isInitialized = false;

  Future<void>? _initializationFuture;

  String? _registeredVisitorId;

  String? _visitorInformationStartedFor;

  bool _supportLaunchInProgress = false;

  // Wait for the SDK's chatClosed event instead of awaiting endChat(),
  // whose MethodChannel Future can remain pending after the chat closes.
  final Map<String, Completer<void>> _pendingChatClosures = {};

  StreamSubscription<dynamic>? _chatEventSubscription;
  StreamSubscription<dynamic>? _salesIqEventSubscription;

  /*
   * Incremented whenever SalesIQ tells us that a chat VIEW actually
   * opened. This lets us detect the silent no-op case where
   * openChatWithID() is requested but no ChatActivity appears.
   */
  int _chatViewOpenSequence = 0;
  String _lastOpenedChatViewId = '';

  /*
   * Keep the active chat ID only for this running app session.
   * Persisting it across app launches caused old chat IDs to be
   * reused the next day even when Mobilisten could no longer open
   * them.
   */
  String _activeChatIdThisSession = '';
  bool _didAttemptSessionRecovery = false;

  String _currentGoldDustUserId = '';

  bool get isInitialized => _isInitialized;

  // ============================================================
  // INITIALIZE SALESIQ
  // ============================================================

  Future<void> initialize() {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return Future<void>.value();
    }

    if (_isInitialized) {
      return Future<void>.value();
    }

    /*
     * If multiple parts of the application request SalesIQ
     * initialization at the same time, they will all share
     * the same Future.
     */
    _initializationFuture ??= _initializeInternal();

    return _initializationFuture!;
  }

  Future<void> _initializeInternal() async {
    final String appKey;
    final String accessKey;

    // ============================================================
    // SALESIQ CLIENT KEYS
    // ============================================================

    if (Platform.isAndroid) {
      appKey = 'W3OqHW0sbHNmwcW59ALJpESBZHwFatKP6GHuTNgddR%2FonGyP8cVmmjVsopNOEnwD_in';
      accessKey = '0z5aM0izOBmK9hJK7ev6Q9uQhkCc5yeQjHBgpfSCrLVocR0vWzxTE0Bqgbo0Bo4TzcBdNLK9cetFzmoumG7%2FfyM2YiewW1AaxC%2FXmsm8v%2FwZ1kPEDj5x0Q91D0lDhdWWTDOUAM1Ose3FKRkiJo82rw%3D%3D';
    } else {
      appKey = 'PASTE_YOUR_IOS_APP_KEY_HERE';
      accessKey = 'PASTE_YOUR_IOS_ACCESS_KEY_HERE';
    }

    debugPrint(
      '🔑 SalesIQ platform: '
          '${Platform.isAndroid ? 'Android' : 'iOS'}',
    );

    debugPrint(
      '🔑 SalesIQ app key available: ${appKey.trim().isNotEmpty}',
    );

    debugPrint(
      '🔑 SalesIQ access key available: ${accessKey.trim().isNotEmpty}',
    );

    if (appKey.trim().isEmpty ||
        accessKey.trim().isEmpty ||
        appKey.contains('PASTE_YOUR_') ||
        accessKey.contains('PASTE_YOUR_')) {
      _initializationFuture = null;

      throw StateError(
        'SalesIQ App Key or Access Key has not been configured.',
      );
    }

    try {
      final configuration = SalesIQConfiguration(
        appKey: appKey,
        accessKey: accessKey,
      );

      debugPrint(
        'ℹ️ Initializing SalesIQ SDK...',
      );

      await ZohoSalesIQ.initialize(
        configuration,
      ).timeout(
        const Duration(seconds: 15),
      );

      debugPrint(
        '✅ SalesIQ native SDK initialize returned',
      );

      /*
       * IMPORTANT:
       *
       * Do NOT await setLanguage().
       *
       * On the current Mobilisten Flutter build this native Future
       * can remain pending even after the setting is applied. In the
       * previous version openSupport() therefore stayed blocked in
       * initialize(), which is why every tap only printed:
       *
       *   SalesIQ support launch already in progress
       *
       * Fire it in the background instead so it can never prevent
       * the support window from opening.
       */
      _runDetachedOperation(
        label: 'language',
        operation: ZohoSalesIQ.setLanguage(
          'en',
        ),
      );

      ZohoSalesIQ.launcher.show(
        VisibilityMode.never,
      );

      /*
       * Listen to SalesIQ's own chat lifecycle events.
       *
       * This is much safer than polling getChats() after the native
       * screen closes. chatOpened gives us the real SDK chat ID and
       * chatClosed tells us exactly when that ID must be removed.
       */
      _ensureChatEventListener();

      /*
       * GoldDust customers are already authenticated in our app.
       * Never ask them for Name / Email again before support starts.
       */
      _disablePreChatForm();

      _runDetachedOperation(
        label: 'conversation visibility',
        operation: ZohoSalesIQ.setConversationVisibility(
          true,
        ),
      );

      _isInitialized = true;

      debugPrint(
        '✅ SalesIQ initialized successfully',
      );
    } on TimeoutException catch (error, stackTrace) {
      _isInitialized = false;
      _initializationFuture = null;

      debugPrint(
        '❌ SalesIQ initialization timed out: $error',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );

      rethrow;
    } catch (error, stackTrace) {
      _isInitialized = false;
      _initializationFuture = null;

      debugPrint(
        '❌ SalesIQ initialization failed: $error',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );

      rethrow;
    }
  }

  // ============================================================
  // OPEN SUPPORT
  // ============================================================

  Future<void> openSupport() async {
    /*
     * Protect against double tapping.
     */
    if (_supportLaunchInProgress) {
      debugPrint(
        'ℹ️ SalesIQ support launch already in progress',
      );

      return;
    }

    _supportLaunchInProgress = true;

    // Do not release the tap lock on a fixed four-second watchdog:
    // the native recovery is still running and another tap would race it.
    // All awaited native preparation operations below have bounded waits.

    try {
      // ----------------------------------------------------------
      // STEP 1: Ensure SDK is initialized
      // ----------------------------------------------------------

      debugPrint(
        'ℹ️ Support tap: ensuring SalesIQ is initialized...',
      );

      await initialize();

      debugPrint(
        '✅ Support tap: SalesIQ initialization ready',
      );

      final prefs = await SharedPreferences.getInstance();

      // ----------------------------------------------------------
      // STEP 2: Resolve logged-in GoldDust customer
      // ----------------------------------------------------------

      final userId = _firstNonEmpty([
        prefs.getString('userId'),
        prefs.getString('userID'),
        prefs.getString('maaliUserId'),
      ]);

      final phone = _firstNonEmpty([
        prefs.getString('userPhone'),
        prefs.getString('bookingPhone'),
        prefs.getString('phoneNumber'),
      ]);

      final userName = _firstNonEmpty([
        prefs.getString('userName'),
        prefs.getString('customerName'),
        prefs.getString('fullName'),
      ]);

      final email = _firstNonEmpty([
        prefs.getString('email'),
        prefs.getString('userEmail'),
      ]);

      if (userId.isEmpty) {
        throw StateError(
          'Logged-in customer ID was not found.',
        );
      }

      if (_currentGoldDustUserId != userId) {
        _activeChatIdThisSession = '';
        _didAttemptSessionRecovery = false;
      }

      _currentGoldDustUserId = userId;

      /*
       * Clean up chat IDs written by older versions. V14 does not
       * persist active chat IDs anymore.
       */
      await prefs.remove(
        '$_activeChatPrefsKeyPrefix$userId',
      );

      debugPrint(
        'ℹ️ Opening SalesIQ for customer: $userId',
      );

      // ----------------------------------------------------------
      // STEP 3: Remove old obsolete locally cached chat ID
      // ----------------------------------------------------------

      /*
       * Older versions of this service stored chat IDs such as
       * "3" locally. We no longer use those IDs.
       */
      await prefs.remove(
        'salesiq_last_chat_id_$userId',
      );

      // ----------------------------------------------------------
      // STEP 4: Restore previously registered visitor
      // ----------------------------------------------------------

      final persistedRegisteredVisitorId =
          prefs.getString(_registeredVisitorPrefsKey)?.trim() ?? '';

      /*
       * Flutter hot restart/reload resets Dart variables but
       * Mobilisten's native registration may still exist.
       *
       * Therefore restore our Dart state from SharedPreferences.
       */
      if (_registeredVisitorId == null &&
          persistedRegisteredVisitorId == userId) {
        _registeredVisitorId = userId;

        debugPrint(
          '✅ Restored existing SalesIQ visitor registration: '
              '$userId',
        );
      }

      // ----------------------------------------------------------
      // STEP 5: Register visitor only when necessary
      // ----------------------------------------------------------

      if (_registeredVisitorId != userId) {
        await _registerVisitor(
          prefs: prefs,
          userId: userId,
        );
      }

      // ----------------------------------------------------------
      // STEP 6: Apply visitor information BEFORE opening chat
      // ----------------------------------------------------------

      /*
       * Re-apply this every time Support is opened.
       *
       * Mobilisten visitor setter Futures can remain pending even
       * after the native SDK has received the values, so these calls
       * are deliberately detached. We then give the native SDK a
       * short moment to receive them before starting a new chat.
       */
      _disablePreChatForm();

      _applyVisitorInformationBeforeChat(
        userId: userId,
        phone: phone,
        userName: userName,
        email: email,
      );

      await Future<void>.delayed(
        const Duration(milliseconds: 400),
      );

      // ----------------------------------------------------------
      // STEP 7: Launch GoldDust Support Assistant only
      // ----------------------------------------------------------

      /*
       * Don't await the native chat window in HomeView.
       *
       * Some SalesIQ UI Futures remain alive until the native
       * activity closes.
       */
      // Wait only for the trigger/setup, never for the native chat view
      // to close. Preparation errors can then reach the HomeView snackbar.
      await _openBestSupportConversation(userId: userId);

      /*
       * At this point preparation is complete and the native chat
       * launch has been handed off. Do not keep the Home button
       * locked while SalesIQ owns the UI lifecycle.
       */
      _supportLaunchInProgress = false;

      debugPrint(
        'ℹ️ SalesIQ support preparation completed; tap lock released',
      );
    } catch (error, stackTrace) {
      _supportLaunchInProgress = false;

      debugPrint(
        '❌ SalesIQ support preparation failed: $error',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );

      /*
       * Genuine preparation errors should reach HomeView so the
       * customer receives the "Unable to open support" message.
       */
      rethrow;
    }
  }

  // ============================================================
  // REGISTER VISITOR
  // ============================================================

  Future<void> _registerVisitor({
    required SharedPreferences prefs,
    required String userId,
  }) async {
    try {
      debugPrint(
        'ℹ️ Registering SalesIQ visitor: $userId',
      );

      await ZohoSalesIQ.registerVisitor(
        userId,
      ).timeout(
        const Duration(seconds: 15),
      );

      _registeredVisitorId = userId;

      _visitorInformationStartedFor = null;

      await prefs.setString(
        _registeredVisitorPrefsKey,
        userId,
      );

      debugPrint(
        '✅ SalesIQ visitor registered: $userId',
      );

      /*
       * Give native Mobilisten a short time to switch from
       * anonymous visitor state to registered visitor state.
       */
      await Future<void>.delayed(
        const Duration(milliseconds: 500),
      );
    } on TimeoutException catch (error) {
      /*
       * This can happen after a Flutter restart when the native
       * SDK already retains the registration but its callback
       * does not return to the newly-created Dart isolate.
       *
       * Continue rather than blocking customer support.
       */
      debugPrint(
        '⚠️ SalesIQ registerVisitor timeout: $error',
      );

      _registeredVisitorId = userId;

      await prefs.setString(
        _registeredVisitorPrefsKey,
        userId,
      );

      debugPrint(
        'ℹ️ Continuing with existing/native SalesIQ visitor: '
            '$userId',
      );
    } on PlatformException catch (error, stackTrace) {
      debugPrint(
        '❌ SalesIQ visitor registration platform error: '
            'code=${error.code}, message=${error.message}',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );

      rethrow;
    }
  }

  // ============================================================
  // SALESIQ CHAT EVENTS
  // ============================================================

  void _ensureChatEventListener() {
    if (_chatEventSubscription != null) {
      return;
    }

    _chatEventSubscription =
        ZohoSalesIQ.chatEventChannel.listen(
              (event) {
            if (event is Map) {
              unawaited(
                _handleChatEvent(
                  Map<String, dynamic>.from(event),
                ),
              );
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            debugPrint(
              '⚠️ SalesIQ chatEventChannel error: $error',
            );

            debugPrintStack(
              stackTrace: stackTrace,
            );
          },
        );

    debugPrint(
      '✅ SalesIQ chat lifecycle listener attached',
    );

    if (_salesIqEventSubscription == null) {
      _salesIqEventSubscription =
          ZohoSalesIQ.eventChannel.listen(
                (event) {
              if (event is! Map) {
                return;
              }

              final map =
              Map<String, dynamic>.from(event);

              final eventName =
              (map['eventName'] ?? '')
                  .toString()
                  .trim();

              final normalized =
              eventName.toLowerCase();

              if (normalized == 'chatviewopened') {
                final chatId =
                (map['chatID'] ??
                    map['chatId'] ??
                    '')
                    .toString()
                    .trim();

                _chatViewOpenSequence += 1;
                _lastOpenedChatViewId = chatId;

                debugPrint(
                  '✅ SalesIQ chat view actually opened: '
                      'chatId=$chatId, seq=$_chatViewOpenSequence',
                );
              }

              if (normalized == 'chatviewclosed') {
                final chatId =
                (map['chatID'] ??
                    map['chatId'] ??
                    '')
                    .toString()
                    .trim();

                debugPrint(
                  'ℹ️ SalesIQ chat view closed: $chatId',
                );
              }
            },
            onError: (
                Object error,
                StackTrace stackTrace,
                ) {
              debugPrint(
                '⚠️ SalesIQ eventChannel error: $error',
              );

              debugPrintStack(
                stackTrace: stackTrace,
              );
            },
          );

      debugPrint(
        '✅ SalesIQ UI event listener attached',
      );
    }
  }

  Future<void> _handleChatEvent(
      Map<String, dynamic> event,
      ) async {
    final eventName =
        event['eventName']?.toString().trim() ?? '';

    final rawChat = event['chat'];

    String chatId = '';

    if (rawChat is Map) {
      chatId =
          rawChat['id']?.toString().trim() ?? '';
    }

    debugPrint(
      'ℹ️ SalesIQ chat event: '
          'event=$eventName, chatId=$chatId',
    );

    if (eventName == 'chatOpened' ||
        eventName == 'chatAttended' ||
        eventName == 'chatReopened') {
      if (chatId.isNotEmpty &&
          chatId != 'null') {
        _activeChatIdThisSession = chatId;

        debugPrint(
          '✅ Active SalesIQ chat remembered for this app session: '
              '$chatId',
        );
      }

      return;
    }

    if (eventName == 'chatClosed' ||
        eventName == 'chatMissed') {
      if (chatId.isEmpty ||
          chatId == _activeChatIdThisSession) {
        _activeChatIdThisSession = '';

        // Allow recovery on the next Support tap
        _didAttemptSessionRecovery = false;
      }

      final closure = _pendingChatClosures.remove(chatId);
      if (closure != null && !closure.isCompleted) {
        closure.complete();
      }

      debugPrint(
        '✅ Ended SalesIQ chat cleared from session state',
      );
    }
  }

  // ============================================================
  // OPEN GOLD DUST SUPPORT ASSISTANT ONLY
  // ============================================================

  // This is the exact custom action configured in SalesIQ for
  // GoldDust Support Assistant (confirmed in the bot configuration).
  static const String _supportBotAction = 'gold_dust_support';
  static const String _supportBotName = 'GoldDust Support Assistant';

  Future<void> _openBestSupportConversation({
    required String userId,
  }) async {
    final rememberedId = _activeChatIdThisSession.trim();

    if (rememberedId.isNotEmpty) {
      try {
        final chats = await ZohoSalesIQ.getChats()
            .timeout(const Duration(seconds: 5));

        for (final chat in chats) {
          final id = chat.id?.toString().trim() ?? '';

          if (id != rememberedId) continue;

          final active = _isActiveSupportChatStatus(chat.status);

          if (active) {
            debugPrint(
              '✅ Reopening existing GoldDust Support chat: $id',
            );
            _openChatWindow(id);
            return;
          }
        }

        // Remembered conversation is no longer active.
        _activeChatIdThisSession = '';
      } catch (error) {
        debugPrint(
          '⚠️ Unable to verify remembered support chat: $error',
        );
        // Do not clear the remembered ID on a transient SDK failure.
        rethrow;
      }
    }

    // Recover an existing support conversation after app restart
    // or if Dart session state was reset.
    if (!_didAttemptSessionRecovery) {
      _didAttemptSessionRecovery = true;

      final chats = await ZohoSalesIQ.getChats()
          .timeout(const Duration(seconds: 5));

      for (final chat in chats) {
        if (!_isActiveSupportChatStatus(chat.status)) continue;

        final id = chat.id?.toString().trim() ?? '';
        if (id.isEmpty || id == 'null') continue;

        final attender =
            chat.attenderName?.toString().trim().toLowerCase() ?? '';

        final department =
            chat.departmentName?.toString().trim().toLowerCase() ?? '';

        if (
        attender == _supportBotName.toLowerCase() ||
            (
                attender == 'gold dust gardening' &&
                    department == 'visit operations'
            )
        ) {
          debugPrint('✅ Recovering existing GoldDust chat: $id');

          _activeChatIdThisSession = id;
          _openChatWindow(id);
          return;
        }
      }
    }

    // No verified support conversation: start a new one.
    await _startSupportBot(
      userId: userId,
      allowRecovery: true,
    );
  }

  bool _isActiveSupportChatStatus(SIQChatStatus? status) {
    return status == SIQChatStatus.open ||
        status == SIQChatStatus.connected ||
        status == SIQChatStatus.waiting ||
        status == SIQChatStatus.triggered ||
        status == SIQChatStatus.proactive;
  }

  Future<void> _startSupportBot({
    required String userId,
    required bool allowRecovery,
  }) async {
    try {
      _disablePreChatForm();

      final before = _chatViewOpenSequence;
      final chat = await ZohoSalesIQ.chat
          .initiateWithTrigger(_supportBotAction)
          .timeout(const Duration(seconds: 12));

      final chatId = chat?.id?.toString().trim() ?? '';
      if (chatId.isEmpty || chatId == 'null') {
        throw StateError('SalesIQ returned no chat ID for $_supportBotAction');
      }

      _activeChatIdThisSession = chatId;
      debugPrint('✅ $_supportBotName triggered. Chat ID: $chatId');

      // Some native SDK versions display ChatActivity while the trigger
      // Future completes. Only explicitly open if no view-open event arrived.
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (_chatViewOpenSequence == before) {
        _openChatWindow(chatId);
      }
    } on PlatformException catch (error) {
      debugPrint('⚠️ Support bot trigger error: ${error.code}: ${error.message}');
      if (allowRecovery && error.code == '715') {
        await _handleExistingOpenChat(userId: userId);
        return;
      }
      rethrow;
    }
  }

  Future<void> _handleExistingOpenChat({
    required String userId,
  }) async {
    // 715 means SalesIQ refuses a new conversation while another is open.
    // Never blindly reopen that other chat: it could be a WhatsApp bot.
    final chats = await ZohoSalesIQ.getChats()
        .timeout(const Duration(seconds: 5));

    for (final chat in chats) {
      final isActive = chat.status == SIQChatStatus.open ||
          chat.status == SIQChatStatus.connected ||
          chat.status == SIQChatStatus.waiting ||
          chat.status == SIQChatStatus.triggered ||
          chat.status == SIQChatStatus.proactive;
      if (!isActive) continue;

      final chatId = chat.id?.toString().trim() ?? '';
      if (chatId.isEmpty || chatId == 'null') continue;

      final attender = chat.attenderName?.toString().trim() ?? '';
      final department = chat.departmentName?.toString().trim() ?? '';
      debugPrint('ℹ️ Active chat $chatId: attender=$attender, department=$department, bot=${chat.isBotAttender}');

      if (
      chatId == _activeChatIdThisSession ||
          attender.toLowerCase() ==
              _supportBotName.toLowerCase() ||
          (
              attender.toLowerCase() == 'gold dust gardening' &&
                  department.toLowerCase() == 'visit operations'
          )
      ) {
        // Proven support-assistant chat, so it is safe to reopen.
        _activeChatIdThisSession = chatId;
        debugPrint('✅ Reopening verified $_supportBotName conversation');
        _openChatWindow(chatId);
        return;
      }

      // Automatically retire only a positively identified legacy WhatsApp
      // bot chat. Do not end unidentified chats or live human conversations.
      if (chat.isBotAttender == true &&
          attender.toLowerCase().contains('whatsapp')) {
        debugPrint('ℹ️ Ending old WhatsApp bot chat $chatId before support launch');

        // Register BEFORE invoking endChat so we cannot miss a fast
        // chatClosed callback. In this SDK, endChat's Future sometimes
        // never completes even though chatClosed arrives successfully.
        final closeEvent = Completer<void>();
        _pendingChatClosures[chatId] = closeEvent;
        _runDetachedOperation(
          label: 'closing old WhatsApp bot chat $chatId',
          operation: ZohoSalesIQ.endChat(chatId),
        );

        try {
          await closeEvent.future.timeout(const Duration(seconds: 4));
          debugPrint('✅ Old WhatsApp chat $chatId closed; launching support');
        } on TimeoutException {
          // Do not start another chat until the SDK confirms the old
          // chat is actually gone; otherwise trigger 715 recurs.
          debugPrint('⚠️ No chatClosed event for $chatId; checking SDK state');
          final latest = await ZohoSalesIQ.getChats()
              .timeout(const Duration(seconds: 5));
          final stillOpen = latest.any((item) {
            final sameId = item.id?.toString().trim() == chatId;
            final active = item.status == SIQChatStatus.open ||
                item.status == SIQChatStatus.connected ||
                item.status == SIQChatStatus.waiting ||
                item.status == SIQChatStatus.triggered ||
                item.status == SIQChatStatus.proactive;
            return sameId && active;
          });
          if (stillOpen) {
            throw StateError(
              'Previous WhatsApp chat is still open. '
                  'Please try Support again after closing it.',
            );
          }
        } finally {
          if (identical(_pendingChatClosures[chatId], closeEvent)) {
            _pendingChatClosures.remove(chatId);
          }
        }

        _activeChatIdThisSession = '';
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await _startSupportBot(userId: userId, allowRecovery: false);
        return;
      }

      // Preserve all other open chats; the SDK cannot safely attach a new
      // bot to an already-running operator/unknown-bot conversation.
      throw StateError(
        'Another SalesIQ conversation is already active '
            '(attender: ${attender.isEmpty ? "unknown" : attender}). '
            'End it in SalesIQ before launching $_supportBotName.',
      );
    }

    // No active chat found despite 715; retry only once.
    await _startSupportBot(userId: userId, allowRecovery: false);
  }

  void _openChatWindow(String chatId) {
    // The UI Future may complete only after closing the native screen.
    unawaited(
      ZohoSalesIQ.openChatWithID(chatId).then<void>(
            (_) => debugPrint('ℹ️ Support chat window closed: $chatId'),
        onError: (Object error, StackTrace stackTrace) {
          debugPrint('❌ Could not display support chat $chatId: $error');
          debugPrintStack(stackTrace: stackTrace);
        },
      ),
    );
  }

  // ============================================================
  // CUSTOMER INFORMATION
  // ============================================================

  // ============================================================
  // PRE-CHAT + CUSTOMER INFORMATION
  // ============================================================

  void _disablePreChatForm() {
    try {
      ZohoSalesIQ.chat.setVisibility(
        ZSIQChatComponent.preChatForm,
        false,
      );

      debugPrint(
        '✅ SalesIQ pre-chat Name/Email form disabled',
      );
    } catch (error, stackTrace) {
      /*
       * Never block support if a native SDK build rejects a UI
       * configuration call.
       */
      debugPrint(
        '⚠️ Unable to disable SalesIQ pre-chat form: $error',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );
    }
  }

  void _applyVisitorInformationBeforeChat({
    required String userId,
    required String phone,
    required String userName,
    required String email,
  }) {
    /*
     * Do not wait on these native Futures. In earlier testing some
     * remained pending even though SalesIQ had already applied the
     * visitor information.
     *
     * Re-running them on each Support tap is intentional so that a
     * newly created conversation already knows the logged-in
     * GoldDust customer's details.
     */
    _visitorInformationStartedFor = userId;

    if (userName.isNotEmpty) {
      _runDetachedOperation(
        label: 'visitor name',
        operation: ZohoSalesIQ.setVisitorName(
          userName,
        ),
      );
    }

    if (phone.isNotEmpty) {
      _runDetachedOperation(
        label: 'visitor contact number',
        operation: ZohoSalesIQ.setVisitorContactNumber(
          _normalizeIndianPhone(
            phone,
          ),
        ),
      );
    }

    if (email.isNotEmpty) {
      _runDetachedOperation(
        label: 'visitor email',
        operation: ZohoSalesIQ.setVisitorEmail(
          email,
        ),
      );
    }

    _runDetachedOperation(
      label: 'GoldDust user ID',
      operation: ZohoSalesIQ.setVisitorAddInfo(
        'GoldDust User ID',
        userId,
      ),
    );

    _runDetachedOperation(
      label: 'app platform',
      operation: ZohoSalesIQ.setVisitorAddInfo(
        'App Platform',
        Platform.isAndroid ? 'Android' : 'iOS',
      ),
    );

    debugPrint(
      '✅ SalesIQ visitor information pushed before chat: '
          'userId=$userId, '
          'phoneAvailable=${phone.isNotEmpty}, '
          'nameAvailable=${userName.isNotEmpty}, '
          'emailAvailable=${email.isNotEmpty}',
    );
  }

  // ============================================================
  // DETACHED SDK OPERATION
  // ============================================================

  void _runDetachedOperation({
    required String label,
    required Future<dynamic> operation,
  }) {
    unawaited(
      operation.then<void>(
            (_) {
          debugPrint(
            '✅ SalesIQ $label updated',
          );
        },
        onError: (
            Object error,
            StackTrace stackTrace,
            ) {
          /*
           * These updates should never stop the customer from
           * accessing Support.
           */
          debugPrint(
            '⚠️ SalesIQ $label update failed: $error',
          );

          debugPrintStack(
            stackTrace: stackTrace,
          );
        },
      ),
    );
  }

  // ============================================================
  // LOGOUT
  // ============================================================

  Future<void> logoutCustomer() async {
    _supportLaunchInProgress = false;
    for (final closure in _pendingChatClosures.values) {
      if (!closure.isCompleted) closure.complete();
    }
    _pendingChatClosures.clear();

    _visitorInformationStartedFor = null;
    _activeChatIdThisSession = '';
    _didAttemptSessionRecovery = false;

    final prefs = await SharedPreferences.getInstance();

    final supportUserId =
    _currentGoldDustUserId.trim().isNotEmpty
        ? _currentGoldDustUserId.trim()
        : (_registeredVisitorId?.trim() ?? '');

    if (supportUserId.isNotEmpty) {
      await prefs.remove(
        '$_activeChatPrefsKeyPrefix$supportUserId',
      );
    }

    _currentGoldDustUserId = '';

    /*
     * Remove the locally remembered registration regardless
     * of whether native unregister succeeds.
     */
    await prefs.remove(
      _registeredVisitorPrefsKey,
    );

    if (!_isInitialized) {
      _registeredVisitorId = null;

      return;
    }

    try {
      await ZohoSalesIQ.unregisterVisitor().timeout(
        const Duration(seconds: 15),
      );

      debugPrint(
        '✅ SalesIQ visitor unregistered',
      );
    } on TimeoutException catch (error) {
      debugPrint(
        '⚠️ SalesIQ unregisterVisitor timeout: $error',
      );
    } catch (error, stackTrace) {
      /*
       * A SalesIQ logout failure must never block normal
       * GoldDust logout.
       */
      debugPrint(
        '⚠️ SalesIQ visitor logout failed: $error',
      );

      debugPrintStack(
        stackTrace: stackTrace,
      );
    } finally {
      _registeredVisitorId = null;
    }
  }

  // ============================================================
  // HELPERS
  // ============================================================

  String _firstNonEmpty(
      List<String?> values,
      ) {
    for (final value in values) {
      final text = value?.trim() ?? '';

      if (text.isNotEmpty &&
          text.toLowerCase() != 'null') {
        return text;
      }
    }

    return '';
  }

  String _normalizeIndianPhone(
      String phone,
      ) {
    final digits = phone.replaceAll(
      RegExp(r'[^0-9]'),
      '',
    );

    if (digits.length == 10) {
      return '+91$digits';
    }

    if (digits.length == 12 &&
        digits.startsWith('91')) {
      return '+$digits';
    }

    return phone.trim();
  }
}
