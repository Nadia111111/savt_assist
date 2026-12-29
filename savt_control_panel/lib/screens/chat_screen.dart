// lib/screens/chat_screen.dart
import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'dart:ui';
import 'package:dio/dio.dart';
import '../services/file_save_helper.dart';
import '../services/api_client.dart';
import '../services/chat_service.dart';
import '../services/download_manager.dart';
import '../services/upload_service.dart';
import 'package:open_file/open_file.dart';
import '../utils/app_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import '../services/offline_service.dart';
import '../services/db_service.dart';
import '../services/network_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:geolocator/geolocator.dart';
import '../widgets/gradient_scaffold.dart';
import '../widgets/auth_image.dart';
import '../widgets/voice_message_player.dart';
import '../widgets/offline_aware_button.dart';
import '../services/preferences_service.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../widgets/keep_alive_wrapper.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/chat_video_bubble.dart';
import 'fullscreen_image_viewer.dart';
import 'photo_preview_screen.dart';
import 'shared_media_screen.dart';
import '../services/user_events_service.dart';
import '../services/push_service.dart';
import '../widgets/bot_typing_indicator.dart';
import '../widgets/markdown_message_text.dart';
import '../utils/markdown_preview.dart';
import '../models/chat_message.dart';
import '../models/chat_theme_presets.dart';
import '../widgets/telegram_doodle_pattern.dart';
import '../main.dart';
import '../utils/web_paste_listener.dart';
import '../utils/mobile_clipboard_helper.dart';
import '../widgets/ios_emoji_picker.dart';
import '../theme/app_spacing.dart';

class ChatScreen extends StatefulWidget {
  final String chatId;
  final int? aroundId;

  const ChatScreen({super.key, required this.chatId, this.aroundId});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  final TextEditingController _messageController = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  
  List<ChatMessage> _messages = [];
  List<ChatMessage> _pinnedMessages = [];
  int _currentPinnedIndex = 0;
  Map<String, dynamic> _chatSettings = {};
  ChatMessage? _replyTo;
  ChatMessage? _editingMessage;
  
  final _audioRecorder = AudioRecorder();
  final _audioPlayer = AudioPlayer();
  bool _isRecording = false;
  bool _isRecordLocked = false;
  bool _isSendingVoice = false;
  Timer? _recordTimer;
  int _recordDurationSeconds = 0;
  String? _currentRecordingPath;

  bool _isLoading = true;
  int? _myUserId;
  String _myLastName = '';
  String _chatTitle = 'Чат';
  int _realChatId = 0;
  Map<String, dynamic>? _chatDetail;
  bool _isChatArchived = false;

  bool _showScrollToBottom = false;
  int _unreadMessagesCount = 0;
  String? _highlightedMessageId;
  final Map<String, GlobalKey> _messageKeys = {};
  final Map<String, Set<String>> _myReactions = {};

  final Set<String> _selectedMessages = {};
  final Set<String> _deletedMessageIds = {};
  bool _isSelectionMode = false;

  bool _isSearching = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final List<int> _matchingIndices = [];
  int _currentMatchIndex = 0;
  
  bool _isLoadingMoreMessages = false;
  bool _hasMoreMessages = true;

  Timer? _pollingTimer;
  Timer? _readDebounceTimer;
  Timer? _myTypingIdleTimer;
  final CancelToken _screenTranscribeCancelToken = CancelToken();
  final Map<String, Future<String>> _inFlightTranscriptions = {};
  bool _showEmojiPicker = false;

  bool _isBotActive = true;
  final Map<String, ChatTypingEvent> _activeTypers = {};
  final Map<String, Timer> _typerTimers = {};
  static const Duration _typingSafetyTimeout = Duration(seconds: 8);
  bool _isAppInForeground = true;
  bool _hasPendingIncomingRead = false;
  bool _hasRoomConnectedOnce = false;
  bool _wsDisconnectedWhileBackground = false;
  bool _isSyncingMissed = false;
  bool _hasClosedForDeletedOrInaccessible = false;
  int _clientTokenSeq = 0;
  bool _isMeTyping = false;
  DateTime? _lastTypingSentAt;
  void Function(Map<String, dynamic> data)? _prevOnChatUpdated;

  bool get _isBotTyping => _activeTypers.containsKey('bot');
  String get _botTypingName => _activeTypers['bot']?.senderName ?? 'Ася';
  String get _typingDisplayText =>
      ChatTypingEvent.formatTypingSummary(_activeTypers.values);
  bool get _isSendingBlockedByBot => _isBotTyping && _isBotActive;

  String _nextClientToken() {
    _clientTokenSeq++;
    return 'ct_${DateTime.now().microsecondsSinceEpoch}_${_myUserId ?? 0}_$_clientTokenSeq';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focusNode.addListener(() {
      if (_focusNode.hasFocus && _showEmojiPicker) {
        setState(() => _showEmojiPicker = false);
      }
    });
    if (kIsWeb) {
      try {
        BrowserContextMenu.disableContextMenu();
      } catch (_) {}
    }
    _realChatId = int.tryParse(widget.chatId) ?? 0;
    final lifeState = WidgetsBinding.instance.lifecycleState;
    _isAppInForeground =
        lifeState == null || lifeState == AppLifecycleState.resumed;
    if (_realChatId > 0) {
      PushService.currentOpenChatId = _realChatId;
      PreferencesService.saveLastChatId(_realChatId);
    }
    _loadInitialData();

    WebPasteListener.initialize(
      onFilePasted: (bytes, fileName, mimeType) {
        if (!mounted) return;
        _handlePastedAttachment(bytes, fileName, mimeType);
      },
    );

    _scrollController.addListener(() {
      if (_scrollController.hasClients) {
        final show = _scrollController.offset > 200;
        if (show != _showScrollToBottom) {
          setState(() {
            _showScrollToBottom = show;
            if (!show) {
              _unreadMessagesCount = 0;
            }
          });
        }

        if (_scrollController.offset >= _scrollController.position.maxScrollExtent - 200) {
          _loadMoreMessages();
        }
      }
    });

    _audioPlayer.onPlayerStateChanged.listen((state) {
      if (state == PlayerState.completed) {
        if (mounted) {
          setState(() {});
        }
      }
    });

    OfflineService().syncCompletedNotifier.addListener(_onSyncCompleted);
    _initChatRoomEvents();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_realChatId <= 0 || _hasClosedForDeletedOrInaccessible) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _isAppInForeground = false;
      _readDebounceTimer?.cancel();
      _stopMessagePolling();
      _notifyTyping(false);
      if (PushService.currentOpenChatId == _realChatId) {
        PushService.currentOpenChatId = null;
      }
      if (!_wsDisconnectedWhileBackground) {
        _wsDisconnectedWhileBackground = true;
        userEventsService.stopChatRoom();
      }
    } else if (state == AppLifecycleState.resumed) {
      _isAppInForeground = true;
      PushService.currentOpenChatId = _realChatId;
      if (_wsDisconnectedWhileBackground) {
        _wsDisconnectedWhileBackground = false;
        userEventsService.startChatRoom(_realChatId);
        _syncMissedMessagesAfterId(markReadIfHasUnread: true);
      } else if (_hasUnreadIncomingMessages()) {
        _scheduleMarkAsRead(immediate: true);
      }
    }
  }

  void _initChatRoomEvents() {
    userEventsService.onBotTyping = _handleBotTypingEvent;
    userEventsService.onChatTyping = _handleChatTypingEvent;
    userEventsService.onChatRoomConnectionChanged = (chatId, isConnected) {
      if (chatId != _realChatId || !mounted) return;
      if (isConnected) {
        _stopMessagePolling();
      } else if (_isAppInForeground && !_hasClosedForDeletedOrInaccessible) {
        _startMessagePolling();
      }
    };
    userEventsService.onChatRoomEvent = (chatId, event) {
      if (chatId != _realChatId || !mounted) return;
      final type = event['type']?.toString();
      if (type == 'connected') {
        _stopMessagePolling();
        if (_hasRoomConnectedOnce) {
          _syncMissedMessagesAfterId(markReadIfHasUnread: _isAppInForeground);
        } else {
          _hasRoomConnectedOnce = true;
        }
        return;
      }
      if (type == 'message.created') {
        _handleIncomingMessageCreatedEvent(event);
        return;
      }
      if (type == 'message.read') {
        _handleMessageReadEvent(event);
        return;
      }
      if (type == 'message.pinned' || type == 'message.unpinned') {
        _refreshPinnedMessages();
        return;
      }
      if (type == 'message.reaction_changed' ||
          type == 'message.reactions_updated') {
        _handleMessageReactionChangedEvent(event);
        return;
      }
      if (type == 'chat.deleted') {
        _handleChatDeletedEvent();
        return;
      }
      if (type == 'chat.cleared') {
        _handleChatClearedEvent();
        return;
      }
      if (type == 'message.updated' || type == 'message.edited') {
        _handleIncomingMessageUpdatedEvent(event);
        return;
      }
      if (type == 'message.deleted') {
        _handleIncomingMessageDeletedEvent(event);
        return;
      }
      if (type == 'chat.updated') {
        final data = event['data'];
        if (data is Map) {
          _applyChatUpdatedPayload(Map<String, dynamic>.from(data));
        }
      }
    };
    _prevOnChatUpdated = userEventsService.onChatUpdated;
    userEventsService.onChatUpdated = (data) {
      _prevOnChatUpdated?.call(data);
      if (!mounted || _realChatId <= 0) return;
      final rawId = data['chat_id'] ?? data['id'];
      final updatedId = rawId is num
          ? rawId.toInt()
          : int.tryParse(rawId?.toString() ?? '');
      if (updatedId == _realChatId) {
        _applyChatUpdatedPayload(data);
      }
    };
  }

  void _applyChatUpdatedPayload(Map<String, dynamic> data) {
    if (!mounted) return;
    bool changed = false;
    bool nextBotActive = _isBotActive;
    bool nextArchived = _isChatArchived;

    if (data.containsKey('bot_active')) {
      nextBotActive = data['bot_active'] == true;
      if (nextBotActive != _isBotActive) changed = true;
    }
    if (data.containsKey('archived_at') || data.containsKey('archived')) {
      nextArchived = data['archived'] == true || data['archived_at'] != null;
      if (nextArchived != _isChatArchived) changed = true;
    }
    if (changed) {
      setState(() {
        _isBotActive = nextBotActive;
        _isChatArchived = nextArchived;
        if (!_isBotActive) {
          _removeTyperByKey('bot');
        }
      });
    }
  }

  void _clearAllTypers() {
    for (final timer in _typerTimers.values) {
      timer.cancel();
    }
    _typerTimers.clear();
    _activeTypers.clear();
  }

  void _removeTyperByKey(String key) {
    _typerTimers.remove(key)?.cancel();
    _activeTypers.remove(key);
  }

  void _clearTypingForIncomingMessage(ChatMessage msg) {
    if (msg.isOwn) return;
    final bool looksLikeBot =
        msg.senderId == null || msg.senderId == 0;
    if (looksLikeBot && _activeTypers.containsKey('bot')) {
      _removeTyperByKey('bot');
      return;
    }
    if (msg.senderId != null && msg.senderId! > 0) {
      _removeTyperByKey('user_${msg.senderId}');
    }
  }

  void _handleBotTypingEvent(BotTypingEvent event) {
    if (!mounted || event.chatId != _realChatId) return;
    _handleChatTypingEvent(
      ChatTypingEvent(
        chatId: event.chatId,
        active: event.active,
        senderName: event.senderName,
        senderRole: 'bot',
      ),
    );
  }

  void _handleChatTypingEvent(ChatTypingEvent event) {
    if (!mounted || event.chatId != _realChatId) return;
    // Игнорируем собственные события по data.user_id == currentUser.id
    if (event.userId != null && _myUserId != null && event.userId == _myUserId) {
      return;
    }

    final key = event.senderKey;
    _typerTimers.remove(key)?.cancel();
    if (event.active) {
      setState(() {
        _activeTypers[key] = event;
      });
      _typerTimers[key] = Timer(_typingSafetyTimeout, () {
        _typerTimers.remove(key);
        if (mounted && _activeTypers.containsKey(key)) {
          setState(() => _activeTypers.remove(key));
        }
      });
    } else if (_activeTypers.containsKey(key)) {
      setState(() => _activeTypers.remove(key));
    }
  }

  void _notifyTyping(bool active, {bool sendRemote = true}) {
    if (_realChatId <= 0 || _isChatArchived) return;
    if (active) {
      _myTypingIdleTimer?.cancel();
      _myTypingIdleTimer = Timer(const Duration(seconds: 4), () {
        _notifyTyping(false);
      });
      final now = DateTime.now();
      if (_isMeTyping &&
          _lastTypingSentAt != null &&
          now.difference(_lastTypingSentAt!) < const Duration(milliseconds: 2500)) {
        return;
      }
      _isMeTyping = true;
      _lastTypingSentAt = now;
      if (!sendRemote) return;
      final sentOverWs =
          userEventsService.sendChatTypingFrame(_realChatId, active: true);
      if (!sentOverWs) {
        chatService.sendTyping(_realChatId, active: true);
      }
    } else {
      _myTypingIdleTimer?.cancel();
      _myTypingIdleTimer = null;
      if (!_isMeTyping) return;
      _isMeTyping = false;
      _lastTypingSentAt = null;
      if (!sendRemote) return;
      final sentOverWs =
          userEventsService.sendChatTypingFrame(_realChatId, active: false);
      if (!sentOverWs) {
        chatService.sendTyping(_realChatId, active: false);
      }
    }
  }

  Map<String, dynamic>? _extractWsMessageMap(Map<String, dynamic> event) {
    final data = event['data'];
    if (data is Map) {
      if (data['message'] is Map) {
        return Map<String, dynamic>.from(data['message'] as Map);
      }
      return Map<String, dynamic>.from(data);
    }
    if (event['message'] is Map) {
      return Map<String, dynamic>.from(event['message'] as Map);
    }
    if (event.containsKey('id')) {
      return Map<String, dynamic>.from(event);
    }
    return null;
  }

  ChatMessage _attachReplyPreviewIfNeeded(
    ChatMessage msg, {
    List<ChatMessage> extraPool = const [],
  }) {
    if (msg.replyTo != null || msg.replyToId == null) return msg;
    final replyMsg = [..._messages, ...extraPool].firstWhere(
      (m) => m.id == msg.replyToId,
      orElse: () => ChatMessage(
        id: msg.replyToId!,
        text: 'Сообщение',
        isOwn: false,
        time: '',
      ),
    );
    return msg.copyWith(replyTo: replyMsg);
  }

  void _handleIncomingMessageCreatedEvent(Map<String, dynamic> event) {
    final rawMap = _extractWsMessageMap(event);
    if (rawMap == null || !mounted) return;
    final parsed = _enrichMessageReactions(
      ChatMessage.fromJson(rawMap, _myUserId ?? 0),
    );
    if (parsed.isDeleted ||
        (parsed.id.isNotEmpty && _deletedMessageIds.contains(parsed.id))) {
      return;
    }

    bool insertedNew = false;
    setState(() {
      _clearTypingForIncomingMessage(parsed);
      final idxById = parsed.id.isNotEmpty
          ? _messages.indexWhere((m) => m.id == parsed.id)
          : -1;
      final idxByToken = (idxById == -1 &&
              parsed.clientToken != null &&
              parsed.clientToken!.isNotEmpty)
          ? _messages.indexWhere((m) => m.clientToken == parsed.clientToken)
          : -1;
      final existingIdx = idxById != -1 ? idxById : idxByToken;
      final enrichedMsg = _attachReplyPreviewIfNeeded(parsed);

      if (existingIdx != -1) {
        final existing = _messages[existingIdx];
        _messages[existingIdx] = enrichedMsg.copyWith(
          replyTo: enrichedMsg.replyTo ?? existing.replyTo,
          clientToken: enrichedMsg.clientToken ?? existing.clientToken,
          isPending: false,
        );
      } else {
        _messages.insert(0, enrichedMsg);
        insertedNew = true;
      }
    });

    DbService.instance.upsertCachedMessage(_realChatId, rawMap);

    if (insertedNew && !parsed.isOwn) {
      if (_isAppInForeground) {
        HapticFeedback.lightImpact();
        _scheduleMarkAsRead();
      } else {
        _hasPendingIncomingRead = true;
      }
    }
  }

  Future<String?> _transcribeVoiceForMessage(
    ChatMessage msg,
    String? audioUrl,
  ) {
    if (audioUrl == null || audioUrl.isEmpty) {
      return Future.value('Не удалось получить аудиофайл');
    }
    final existingText = msg.transcription;
    if (existingText != null && existingText.isNotEmpty) {
      return Future.value(existingText);
    }

    final key = '${msg.id}|$audioUrl';
    final inFlight = _inFlightTranscriptions[key];
    if (inFlight != null) return inFlight;

    final future = () async {
      try {
        final text = await uploadService.transcribeVoice(
          audioUrl,
          cancelToken: _screenTranscribeCancelToken,
        );
        await DbService.instance
            .updateMessageTranscription(_realChatId, msg.id, text)
            .catchError((_) {});
        if (mounted) {
          setState(() {
            final idx = _messages.indexWhere((m) => m.id == msg.id);
            if (idx != -1) {
              _messages[idx] = _messages[idx].copyWith(transcription: text);
            }
          });
        }
        return text;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) return '';
        return 'Ошибка распознавания: $e';
      } catch (e) {
        return 'Ошибка распознавания: $e';
      }
    }();

    _inFlightTranscriptions[key] = future;
    future.whenComplete(() => _inFlightTranscriptions.remove(key));
    return future;
  }

  bool _hasUnreadIncomingMessages() {
    if (_hasPendingIncomingRead) return true;
    return _messages.any((m) => !m.isOwn && !m.isRead);
  }

  void _scheduleMarkAsRead({bool immediate = false}) {
    if (_realChatId <= 0 || !_isAppInForeground) return;
    _readDebounceTimer?.cancel();
    if (immediate) {
      _hasPendingIncomingRead = false;
      chatService.markAsRead(_realChatId).catchError((_) {});
      return;
    }
    _readDebounceTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || !_isAppInForeground || _realChatId <= 0) return;
      _hasPendingIncomingRead = false;
      chatService.markAsRead(_realChatId).catchError((_) {});
    });
  }

  void _handleMessageReadEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final rawData = event['data'];
    final data = rawData is Map ? Map<String, dynamic>.from(rawData) : event;
    final rawReaderId = data['reader_id'] ?? event['reader_id'];
    final readerId = rawReaderId is num
        ? rawReaderId.toInt()
        : int.tryParse(rawReaderId?.toString() ?? '');
    if (readerId != null && _myUserId != null && readerId == _myUserId) {
      return;
    }

    final Set<String> readIds = {};
    int? maxReadId;
    final rawIds = data['message_ids'] ?? event['message_ids'];
    if (rawIds is Iterable) {
      for (final rawId in rawIds) {
        final idStr = rawId?.toString() ?? '';
        if (idStr.isEmpty) continue;
        readIds.add(idStr);
        final numId = rawId is num ? rawId.toInt() : int.tryParse(idStr);
        if (numId != null && (maxReadId == null || numId > maxReadId)) {
          maxReadId = numId;
        }
      }
    }
    final fallbackSingle = data['last_read_message_id'] ?? data['message_id'];
    if (readIds.isEmpty && fallbackSingle != null) {
      final idStr = fallbackSingle.toString();
      if (idStr.isNotEmpty) {
        readIds.add(idStr);
        maxReadId = fallbackSingle is num
            ? fallbackSingle.toInt()
            : int.tryParse(idStr);
      }
    }
    if (readIds.isEmpty && maxReadId == null) return;

    final Set<String> markedIds = {};
    setState(() {
      for (int i = 0; i < _messages.length; i++) {
        final m = _messages[i];
        if (m.isRead) continue;
        final numId = int.tryParse(m.id);
        final matchesExplicitId = readIds.contains(m.id);
        final matchesOwnCursor =
            m.isOwn && maxReadId != null && numId != null && numId <= maxReadId;
        if (matchesExplicitId || matchesOwnCursor) {
          _messages[i] = m.copyWith(isRead: true);
          markedIds.add(m.id);
        }
      }
    });
    if (markedIds.isNotEmpty && _realChatId > 0) {
      DbService.instance.markMessagesAsReadInCache(_realChatId, markedIds);
    }
  }

  Future<void> _refreshPinnedMessages() async {
    if (_realChatId <= 0 || !mounted) return;
    try {
      final rawPinned = await chatService.getPinnedMessages(_realChatId);
      if (!mounted) return;
      final freshPinned =
          rawPinned.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
      setState(() {
        _pinnedMessages = freshPinned;
        if (_currentPinnedIndex >= _pinnedMessages.length) {
          _currentPinnedIndex = 0;
        }
      });
    } catch (e) {
      debugPrint('Failed to refresh pinned messages on WS event: $e');
    }
  }

  Future<void> _handleMessageReactionChangedEvent(
      Map<String, dynamic> event) async {
    if (!mounted || _realChatId <= 0) return;
    final rawData = event['data'];
    final data = rawData is Map ? Map<String, dynamic>.from(rawData) : event;
    final rawMsgId = data['message_id'] ?? data['id'] ?? event['message_id'];
    final msgIdStr = rawMsgId?.toString() ?? '';
    if (msgIdStr.isEmpty) return;

    if (data.containsKey('reactions')) {
      final parsedReactions = ChatMessage.parseReactionsMap(data['reactions']);
      final rawActorId = data['user_id'] ?? data['sender_id'];
      final actorId = rawActorId is num
          ? rawActorId.toInt()
          : int.tryParse(rawActorId?.toString() ?? '');
      if (actorId != null && _myUserId != null && actorId == _myUserId) {
        final emoji = data['emoji']?.toString();
        final action = data['action']?.toString().toLowerCase();
        final isRemoved = data['removed'] == true ||
            data['active'] == false ||
            action == 'remove' ||
            action == 'removed';
        if (emoji != null && emoji.isNotEmpty) {
          if (isRemoved) {
            _myReactions[msgIdStr]?.remove(emoji);
          } else {
            _myReactions.putIfAbsent(msgIdStr, () => {}).add(emoji);
          }
          _saveMyReactions();
        }
      }

      setState(() {
        final idx = _messages.indexWhere((m) => m.id == msgIdStr);
        if (idx != -1) {
          _messages[idx] = _messages[idx].copyWith(reactions: parsedReactions);
        }
      });
      await DbService.instance
          .updateMessageReactions(_realChatId, msgIdStr, parsedReactions)
          .catchError((_) {});
      return;
    }

    final msgIdInt = int.tryParse(msgIdStr);
    if (msgIdInt == null) return;
    try {
      final fetched = await chatService.getMessages(
        _realChatId,
        aroundId: msgIdInt,
        limit: 5,
      );
      if (!mounted || fetched == null) return;
      for (final raw in fetched) {
        if (raw['id']?.toString() == msgIdStr) {
          final parsed = ChatMessage.fromJson(raw, _myUserId ?? 0);
          setState(() {
            final idx = _messages.indexWhere((m) => m.id == msgIdStr);
            if (idx != -1) {
              _messages[idx] = _messages[idx].copyWith(reactions: parsed.reactions);
            }
          });
          await DbService.instance
              .updateMessageReactions(_realChatId, msgIdStr, parsed.reactions)
              .catchError((_) {});
          break;
        }
      }
    } catch (_) {}
  }

  void _handleIncomingMessageUpdatedEvent(Map<String, dynamic> event) {
    final rawMap = _extractWsMessageMap(event);
    if (rawMap == null || !mounted) return;
    final parsed = _enrichMessageReactions(
      ChatMessage.fromJson(rawMap, _myUserId ?? 0),
    );
    final idx = _messages.indexWhere((m) => m.id == parsed.id);
    if (idx != -1) {
      setState(() {
        final existing = _messages[idx];
        _messages[idx] = existing.copyWith(
          text: parsed.text,
          isEdited: parsed.isEdited,
          reactions: parsed.reactions.isNotEmpty ? parsed.reactions : existing.reactions,
          isRead: parsed.isRead,
          transcription: parsed.transcription ?? existing.transcription,
        );
      });
    }
    DbService.instance.upsertCachedMessage(_realChatId, rawMap);
  }

  void _handleIncomingMessageDeletedEvent(Map<String, dynamic> event) {
    final data = event['data'];
    final rawId = event['message_id'] ??
        (data is Map ? (data['message_id'] ?? data['id']) : null);
    final msgId = rawId?.toString() ?? '';
    if (msgId.isEmpty || !mounted) return;
    _deletedMessageIds.add(msgId);
    setState(() {
      _messages.removeWhere((m) => m.id == msgId);
      _pinnedMessages.removeWhere((m) => m.id == msgId);
    });
    DbService.instance.deleteCachedMessage(_realChatId, msgId);
  }

  void _handleChatDeletedEvent() {
    if (_hasClosedForDeletedOrInaccessible || !mounted) return;
    _hasClosedForDeletedOrInaccessible = true;
    _pollingTimer?.cancel();
    _notifyTyping(false, sendRemote: false);
    _clearAllTypers();
    if (PushService.currentOpenChatId == _realChatId) {
      PushService.currentOpenChatId = null;
    }
    userEventsService.stopChatRoom();
    if (_realChatId > 0) {
      chatService.removeChatFromCache(_realChatId);
    }
    AppNotifications.show(context, 'Чат удалён');
    _exitChatScreenToChats();
  }

  void _handleChatClearedEvent() {
    if (!mounted) return;
    setState(() {
      _messages.clear();
      _pinnedMessages.clear();
      _currentPinnedIndex = 0;
      _clearAllTypers();
    });
    if (_realChatId > 0) {
      DbService.instance.clearChatMessages(_realChatId);
    }
  }

  void _exitChatScreenToChats() {
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      nav.pushReplacementNamed('/chats');
    }
  }

  int? _latestKnownServerMessageId() {
    int? maxId;
    for (final m in _messages) {
      if (m.isPending || m.id.startsWith('temp_')) continue;
      final parsed = int.tryParse(m.id);
      if (parsed != null && parsed > 0) {
        if (maxId == null || parsed > maxId) {
          maxId = parsed;
        }
      }
    }
    return maxId;
  }

  Future<void> _syncMissedMessagesAfterId({bool markReadIfHasUnread = false}) async {
    if (_realChatId <= 0 || !mounted || _isSyncingMissed) return;
    _isSyncingMissed = true;
    try {
      final lastId = _latestKnownServerMessageId();
      final rawMessages = await chatService.getMessages(
        _realChatId,
        afterId: lastId,
        limit: 100,
      );
      if (!mounted) return;
      if (rawMessages == null || rawMessages.isEmpty) {
        if (markReadIfHasUnread &&
            _isAppInForeground &&
            _hasUnreadIncomingMessages()) {
          _hasPendingIncomingRead = false;
          await chatService.markAsRead(_realChatId);
        }
        return;
      }

      final activeRaw = rawMessages
          .where((m) {
            final msgId = m['id']?.toString() ?? '';
            return m['deleted_at'] == null &&
                !_deletedMessageIds.contains(msgId);
          })
          .map((m) => Map<String, dynamic>.from(m))
          .toList();

      final parsedIncoming =
          activeRaw.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();

      bool hasNewIncomingFromOther = false;
      bool changed = false;

      setState(() {
        for (final rawParsed in parsedIncoming) {
          final enriched = _attachReplyPreviewIfNeeded(
            _enrichMessageReactions(rawParsed),
            extraPool: parsedIncoming,
          );
          if (enriched.isDeleted || _deletedMessageIds.contains(enriched.id)) {
            continue;
          }

          final idxById = enriched.id.isNotEmpty
              ? _messages.indexWhere((m) => m.id == enriched.id)
              : -1;
          final idxByToken = (idxById == -1 &&
                  enriched.clientToken != null &&
                  enriched.clientToken!.isNotEmpty)
              ? _messages.indexWhere((m) => m.clientToken == enriched.clientToken)
              : -1;
          final existingIdx = idxById != -1 ? idxById : idxByToken;

          if (existingIdx != -1) {
            final existing = _messages[existingIdx];
            _messages[existingIdx] = enriched.copyWith(
              replyTo: enriched.replyTo ?? existing.replyTo,
              clientToken: enriched.clientToken ?? existing.clientToken,
              isPending: false,
            );
            changed = true;
          } else {
            _messages.add(enriched);
            _clearTypingForIncomingMessage(enriched);
            changed = true;
            if (!enriched.isOwn) {
              hasNewIncomingFromOther = true;
            }
          }
        }

        if (changed) {
          _messages.sort((a, b) {
            if (a.isPending != b.isPending) return a.isPending ? -1 : 1;
            final aId = int.tryParse(a.id) ?? 0;
            final bId = int.tryParse(b.id) ?? 0;
            return bId.compareTo(aId);
          });
        }
      });

      if (hasNewIncomingFromOther ||
          (markReadIfHasUnread && _hasUnreadIncomingMessages())) {
        if (_isAppInForeground) {
          _hasPendingIncomingRead = false;
          if (hasNewIncomingFromOther) {
            HapticFeedback.lightImpact();
          }
          await chatService.markAsRead(_realChatId);
        } else {
          _hasPendingIncomingRead = true;
        }
      }
    } catch (_) {
    } finally {
      _isSyncingMissed = false;
    }
  }

  void _suppressKeyboardForAttachmentFlow() {
    _focusNode.canRequestFocus = false;
    _focusNode.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
    FocusManager.instance.primaryFocus?.unfocus();
    SystemChannels.textInput
        .invokeMethod<void>('TextInput.hide')
        .catchError((_) {});
  }

  void _focusMessageInput() {
    if (!_focusNode.canRequestFocus) {
      _focusNode.canRequestFocus = true;
    }
    _focusNode.requestFocus();
  }

  bool _guardBotTypingBeforeSend() {
    if (!_isSendingBlockedByBot) return false;
    _showError('$_botTypingName формирует ответ, дождитесь завершения');
    return true;
  }

  void _onSyncCompleted() {
    _reloadMessagesFromCache();
  }

   void _cancelPendingMessage(String tempId) {
     final removed = OfflineService().removeMessageFromQueue(widget.chatId, tempId);
     if (removed) {
       setState(() {
         _messages.removeWhere((m) => m.id == tempId);
       });
       AppNotifications.show(
         context,
         'Отправка отменена',
         duration: const Duration(seconds: 2),
       );
     }
   }

  void _showCancelPendingDialog(ChatMessage msg) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.cancel, color: Colors.red),
          title: const Text('Отменить отправку', style: TextStyle(color: Colors.red)),
          onTap: () {
            Navigator.pop(context);
            _cancelPendingMessage(msg.id);
          },
        ),
      ),
    );
  }

  Future<void> _pinMessage(ChatMessage msg) async {
    final msgId = int.tryParse(msg.id);
    final chatIdToUse = _realChatId > 0 ? _realChatId : (int.tryParse(widget.chatId) ?? 0);
    if (msgId != null && chatIdToUse > 0) {
      try {
        final rawPinned = await chatService.pinMessage(chatIdToUse, msgId);
        setState(() {
          if (rawPinned.isNotEmpty) {
            _pinnedMessages = rawPinned.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
          } else {
            if (!_pinnedMessages.any((m) => m.id == msg.id)) {
              _pinnedMessages.insert(0, msg);
            }
          }
          _currentPinnedIndex = 0;
        });
        if (mounted) {
          AppNotifications.show(context, 'Сообщение закреплено');
        }
      } catch (e) {
        _showError('Не удалось закрепить сообщение: $e');
      }
    }
  }

  Future<void> _unpinMessage(ChatMessage msg) async {
    final msgId = int.tryParse(msg.id);
    final chatIdToUse = _realChatId > 0 ? _realChatId : (int.tryParse(widget.chatId) ?? 0);
    if (msgId != null && chatIdToUse > 0) {
      try {
        final rawPinned = await chatService.unpinMessage(chatIdToUse, msgId);
        setState(() {
          _pinnedMessages.removeWhere((m) => m.id == msg.id);
          if (rawPinned.isNotEmpty) {
            _pinnedMessages = rawPinned.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
          }
          _currentPinnedIndex = 0;
        });
        if (mounted) {
          AppNotifications.show(context, 'Сообщение откреплено');
        }
      } catch (e) {
        _showError('Не удалось открепить сообщение: $e');
      }
    }
  }

  Widget _buildPinnedMessagesBar(ThemeData theme) {
    if (_pinnedMessages.isEmpty) return const SizedBox.shrink();
    if (_currentPinnedIndex >= _pinnedMessages.length) {
      _currentPinnedIndex = 0;
    }
    final msg = _pinnedMessages[_currentPinnedIndex];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.95),
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outline, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.pin_drop, color: theme.colorScheme.primary, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => _scrollToMessage(msg.id),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Закрепленное сообщение ${_pinnedMessages.length > 1 ? "(${_currentPinnedIndex + 1} из ${_pinnedMessages.length})" : ""}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  Text(
                    msg.text.isNotEmpty
                        ? stripMarkdownForPreview(msg.text)
                        : (msg.attachments.any((a) => a.isLocation)
                            ? '📍 Геолокация'
                            : (msg.attachments.isNotEmpty ? 'Вложение' : 'Голосовое сообщение')),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_pinnedMessages.length > 1)
            IconButton(
              icon: const Icon(Icons.navigate_next, size: 20),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () {
                setState(() {
                  _currentPinnedIndex = (_currentPinnedIndex + 1) % _pinnedMessages.length;
                });
              },
            ),
          IconButton(
            icon: const Icon(Icons.close, size: 20),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            onPressed: () => _unpinMessage(msg),
          ),
        ],
      ),
    );
  }

  Future<void> _reloadMessagesFromCache() async {
    final cached = await DbService.instance.getCachedMessages(_realChatId);
    final loadedMessages = <ChatMessage>[];
    if (cached != null) {
      final tempMessages = cached.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
      loadedMessages.addAll(tempMessages.map((msg) {
        if (msg.replyTo == null && msg.replyToId != null) {
          final replyMsg = tempMessages.firstWhere(
            (m) => m.id == msg.replyToId,
            orElse: () => ChatMessage(id: msg.replyToId!, text: 'Сообщение', isOwn: false, time: ''),
          );
          return msg.copyWith(replyTo: replyMsg);
        }
        return msg;
      }).toList());
    }

    final pendingRaw = OfflineService().getPendingMessagesForChat(widget.chatId);
    final List<ChatMessage> pendingMsgs = [];
    for (var pm in pendingRaw) {
      ChatMessage? replyToMsg;
      final replyToIdStr = pm['replyToId']?.toString();
      if (replyToIdStr != null) {
        replyToMsg = loadedMessages.firstWhere(
          (m) => m.id == replyToIdStr,
          orElse: () => ChatMessage(id: replyToIdStr, text: 'Сообщение', isOwn: false, time: ''),
        );
      }
      pendingMsgs.add(ChatMessage(
        id: pm['tempId'] ?? '',
        text: pm['text'] ?? '',
        isOwn: true,
        time: pm['time'] ?? '',
        replyTo: replyToMsg,
        replyToId: replyToIdStr,
        isPending: true,
      ));
    }

    if (mounted) {
      setState(() {
        _messages = [...pendingMsgs, ...loadedMessages];
      });
    }
  }

  void _stopMessagePolling() {
    _pollingTimer?.cancel();
    _pollingTimer = null;
  }

  void _startMessagePolling() {
    if (userEventsService.isChatRoomConnected) {
      _stopMessagePolling();
      return;
    }
    _pollingTimer?.cancel();
    _pollingTimer = Timer.periodic(const Duration(seconds: 8), (timer) async {
      if (!mounted || userEventsService.isChatRoomConnected) {
        _stopMessagePolling();
        return;
      }
      if (_realChatId == 0) return;

      try {
        final rawMessages = await chatService.getMessages(_realChatId, limit: 40);
        if (!mounted || userEventsService.isChatRoomConnected) {
          _stopMessagePolling();
          return;
        }
        final rawPinned = await chatService.getPinnedMessages(_realChatId).catchError((_) => <Map<String, dynamic>>[]);

        bool shouldSetState = false;

        // 1. Fallback Sync Pinned Messages
        final freshPinned = rawPinned.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
        bool pinnedChanged = freshPinned.length != _pinnedMessages.length;
        if (!pinnedChanged) {
          for (int i = 0; i < freshPinned.length; i++) {
            if (freshPinned[i].id != _pinnedMessages[i].id ||
                freshPinned[i].text != _pinnedMessages[i].text ||
                !mapEquals(freshPinned[i].reactions, _pinnedMessages[i].reactions)) {
              pinnedChanged = true;
              break;
            }
          }
        }
        if (pinnedChanged) {
          _pinnedMessages = freshPinned;
          if (_currentPinnedIndex >= _pinnedMessages.length) {
            _currentPinnedIndex = 0;
          }
          shouldSetState = true;
        }

        // 2. Live Sync Messages and Reactions
        if (rawMessages != null && rawMessages.isNotEmpty) {
          for (var rawMsg in rawMessages) {
            final msgId = rawMsg['id']?.toString() ?? '';
            if (msgId.isNotEmpty && (rawMsg['deleted_at'] != null || _deletedMessageIds.contains(msgId))) {
              _deletedMessageIds.add(msgId);
              if (_messages.any((m) => m.id == msgId)) {
                _messages.removeWhere((m) => m.id == msgId);
                _pinnedMessages.removeWhere((m) => m.id == msgId);
                shouldSetState = true;
              }
            }
          }

          final activeRaw = rawMessages
              .where((m) {
                final msgId = m['id']?.toString() ?? '';
                return m['deleted_at'] == null && !_deletedMessageIds.contains(msgId);
              })
              .map((m) => Map<String, dynamic>.from(m as Map))
              .toList();

          final parsedIncoming = activeRaw.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
          final List<ChatMessage> newMessages = [];

          for (final incoming in parsedIncoming) {
            final enriched = _enrichMessageReactions(incoming);
            final existingIndex = _messages.indexWhere((m) => m.id == enriched.id);

            if (existingIndex != -1) {
              final existing = _messages[existingIndex];
              final reactionsChanged = !mapEquals(existing.reactions, enriched.reactions);
              final contentChanged = existing.text != enriched.text ||
                  existing.isEdited != enriched.isEdited ||
                  existing.isRead != enriched.isRead ||
                  existing.transcription != enriched.transcription;

              if (reactionsChanged || contentChanged) {
                _messages[existingIndex] = existing.copyWith(
                  reactions: enriched.reactions,
                  text: enriched.text,
                  isEdited: enriched.isEdited,
                  isRead: enriched.isRead,
                  transcription: enriched.transcription,
                );
                shouldSetState = true;
                if (reactionsChanged) {
                  DbService.instance.updateMessageReactions(_realChatId, enriched.id, enriched.reactions).catchError((_) {});
                }
              }
            } else {
              if (!enriched.isDeleted && !_deletedMessageIds.contains(enriched.id)) {
                if (enriched.replyTo == null && enriched.replyToId != null) {
                  final replyMsg = [..._messages, ...parsedIncoming].firstWhere(
                    (m) => m.id == enriched.replyToId,
                    orElse: () => ChatMessage(id: enriched.replyToId!, text: 'Сообщение', isOwn: false, time: ''),
                  );
                  newMessages.add(enriched.copyWith(replyTo: replyMsg));
                } else {
                  newMessages.add(enriched);
                }
              }
            }
          }

          if (newMessages.isNotEmpty) {
            final hasOtherNewMsg = newMessages.any((m) => !m.isOwn);
            _messages.insertAll(0, newMessages);
            shouldSetState = true;
            await DbService.instance.cacheMessages(_realChatId, activeRaw);

            if (mounted && hasOtherNewMsg) {
              HapticFeedback.lightImpact();
            }
          }
        }

        if (shouldSetState && mounted) {
          setState(() {});
        }
      } catch (e) {
        debugPrint('Polling error: $e');
        final errStr = e.toString().toLowerCase();
        if (errStr.contains('429') || errStr.contains('слишком много запросов')) {
          _pollingTimer?.cancel();
          Future.delayed(const Duration(seconds: 10), () {
            if (mounted) {
              _startMessagePolling();
            }
          });
        }
      }
    });
  }

  Future<void> _loadInitialData() async {
    setState(() => _isLoading = true);
    try {
      if (widget.chatId == 'support') {
        _realChatId = await chatService.getSupportChatId();
      } else if (widget.chatId.startsWith('operator_')) {
        try {
          _realChatId = await chatService.getSupportChatId();
        } catch (_) {
          _realChatId = 0;
        }
      } else {
        _realChatId = int.tryParse(widget.chatId) ?? 0;
      }

      if (_realChatId > 0) {
        PushService.currentOpenChatId = _realChatId;
        PreferencesService.saveLastChatId(_realChatId);
      }

      void extractMyName(dynamic data) {
        if (data is! Map) return;
        final lName = data['last_name']?.toString()?.trim();
        final fullName = data['full_name']?.toString()?.trim();
        final fName = data['first_name']?.toString()?.trim();
        if (lName != null && lName.isNotEmpty) {
          _myLastName = lName;
        } else if (fullName != null && fullName.isNotEmpty) {
          _myLastName = fullName.split(' ').first;
        } else if (fName != null && fName.isNotEmpty) {
          _myLastName = fName;
        } else {
          _myLastName = data['username']?.toString() ?? '';
        }
      }

      // Сначала быстро загружаем ID пользователя из локального кэша для мгновенного восстановления реакций
      try {
        final cachedMe = await OfflineService().getCache('user_me');
        if (cachedMe != null && cachedMe is Map) {
          final rawMyId = cachedMe['id'];
          _myUserId = rawMyId is num ? rawMyId.toInt() : int.tryParse(rawMyId?.toString() ?? '');
          extractMyName(cachedMe);
          if (_myUserId != null) {
            await _loadMyReactions();
          }
        }
      } catch (e) {
        debugPrint('Ошибка загрузки ID пользователя из кэша: $e');
      }

      await _loadChatSettings();

      Map<String, dynamic>? me;
      try {
        me = await authService.getMe();
        if (me != null) {
          extractMyName(me);
        }
      } catch (e) {
        debugPrint('Failed to getMe: $e');
      }
      final rawMyId = me?['id'];
      _myUserId = rawMyId is num ? rawMyId.toInt() : int.tryParse(rawMyId?.toString() ?? '');

      try {
        await _loadMyReactions();
      } catch (e) {
        debugPrint('Failed to load reactions: $e');
      }

      int unreadCountForScroll = 0;
      if (_realChatId > 0) {
        try {
          final cachedChats = await OfflineService().getCache('user_chats');
          if (cachedChats is List) {
            for (var c in cachedChats) {
              final id = c['id'] is num ? (c['id'] as num).toInt() : int.tryParse(c['id']?.toString() ?? '');
              if (id == _realChatId) {
                unreadCountForScroll = (c['unread_count'] as num?)?.toInt() ?? 0;
                break;
              }
            }
          }
        } catch (_) {}

        try {
          await chatService.markAsRead(_realChatId);
        } catch (e) {
          debugPrint('Failed to markAsRead initially: $e');
        }
      }

      Map<String, dynamic> chat = <String, dynamic>{};
      if (_realChatId > 0) {
        try {
          chat = await chatService.getChatById(_realChatId);
        } on ChatAccessException catch (e) {
          if (PushService.currentOpenChatId == _realChatId) {
            PushService.currentOpenChatId = null;
          }
          userEventsService.stopChatRoom();
          if (mounted) {
            _hasClosedForDeletedOrInaccessible = true;
            AppNotifications.show(context, e.message);
            _exitChatScreenToChats();
          }
          return;
        } catch (e) {
          debugPrint('Failed to load chat metadata via GET /chats/$_realChatId: $e');
        }
      }
      _chatDetail = chat;
      _isChatArchived = chat['archived'] == true || chat['archived_at'] != null;
      _isBotActive =
          chat['bot_active'] == null ? true : chat['bot_active'] == true;
      _chatTitle = chat['cabinet_name'] ?? _getChatTypeName(chat['chat_type'] ?? '', chat);
      
      final rawUnread = chat['unread_count'];
      final unreadCount = rawUnread is num ? rawUnread.toInt() : (int.tryParse(rawUnread?.toString() ?? '') ?? 0);

      List<dynamic> rawMessages = [];
      try {
        rawMessages = widget.aroundId != null
            ? await chatService.getMessages(_realChatId, aroundId: widget.aroundId, limit: 100) ?? []
            : await chatService.getMessages(_realChatId, limit: 100) ?? [];
        if (rawMessages.isNotEmpty) {
          final mapped = rawMessages.map((e) => Map<String, dynamic>.from(e)).toList();
          await DbService.instance.cacheMessages(_realChatId, mapped);
        }
      } catch (e) {
        debugPrint('Failed to load messages from server, falling back to cache: $e');
        final cached = await DbService.instance.getCachedMessages(_realChatId);
        if (cached != null) {
          rawMessages = cached;
        } else {
          rethrow;
        }
      }
      final tempMessages = rawMessages
          .map((m) => ChatMessage.fromJson(m, _myUserId ?? 0))
          .where((m) => !m.isDeleted && !_deletedMessageIds.contains(m.id))
          .toList();
      final loadedMessages = tempMessages.map((msg) {
        final enriched = _enrichMessageReactions(msg);
        if (enriched.replyTo == null && enriched.replyToId != null) {
          final replyMsg = tempMessages.firstWhere(
            (m) => m.id == enriched.replyToId,
            orElse: () => ChatMessage(id: enriched.replyToId!, text: 'Сообщение', isOwn: false, time: ''),
          );
          return enriched.copyWith(replyTo: replyMsg);
        }
        return enriched;
      }).toList();

      final pendingRaw = OfflineService().getPendingMessagesForChat(widget.chatId);
      final List<ChatMessage> pendingMsgs = [];
      for (var pm in pendingRaw) {
        ChatMessage? replyToMsg;
        final replyToIdStr = pm['replyToId']?.toString();
        if (replyToIdStr != null) {
          replyToMsg = loadedMessages.firstWhere(
            (m) => m.id == replyToIdStr,
            orElse: () => ChatMessage(id: replyToIdStr, text: 'Сообщение', isOwn: false, time: ''),
          );
        }
        pendingMsgs.add(ChatMessage(
          id: pm['tempId'] ?? '',
          text: pm['text'] ?? '',
          isOwn: true,
          time: pm['time'] ?? '',
          replyTo: replyToMsg,
          replyToId: replyToIdStr,
          isPending: true,
        ));
      }

      _messages = [...pendingMsgs, ...loadedMessages];

      if (widget.aroundId != null) {
        Future.delayed(const Duration(milliseconds: 400), () {
          if (mounted) {
            _scrollToMessage(widget.aroundId.toString());
          }
        });
      }

      try {
        final rawPinned = await chatService.getPinnedMessages(_realChatId);
        _pinnedMessages = rawPinned.map((m) => ChatMessage.fromJson(m, _myUserId ?? 0)).toList();
      } catch (e) {
        debugPrint('Ошибка загрузки закрепленных сообщений: $e');
      }


      if (_realChatId > 0 && !_hasClosedForDeletedOrInaccessible) {
        userEventsService.startChatRoom(_realChatId);
      }

      if (mounted) {
        setState(() => _isLoading = false);
        final countToScroll = unreadCountForScroll > 0 ? unreadCountForScroll : unreadCount;
        if (countToScroll > 0 && countToScroll <= _messages.length) {
          _scrollToUnread(countToScroll - 1);
        }
      }
    } catch (e, stackTrace) {
      debugPrint('Error loading initial data: $e');
      debugPrintStack(stackTrace: stackTrace);
      final errStr = e.toString();
      if (errStr.contains('429') || errStr.contains('Слишком много запросов') || errStr.toLowerCase().contains('too many requests')) {
        _showError('Слишком много запросов к серверу. Подождите немного.');
      } else {
        _showError('Ошибка загрузки: $e');
      }
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (kIsWeb) {
      try {
        BrowserContextMenu.enableContextMenu();
      } catch (_) {}
    }
    WebPasteListener.dispose();
    _messageKeys.clear();
    _pollingTimer?.cancel();
    _readDebounceTimer?.cancel();
    if (!_screenTranscribeCancelToken.isCancelled) {
      _screenTranscribeCancelToken.cancel('ChatScreen disposed');
    }
    _inFlightTranscriptions.clear();
    _clearAllTypers();
    _myTypingIdleTimer?.cancel();
    _notifyTyping(false);
    if (_realChatId > 0 && PushService.currentOpenChatId == _realChatId) {
      PushService.currentOpenChatId = null;
    }
    userEventsService.onBotTyping = null;
    userEventsService.onChatTyping = null;
    userEventsService.onChatRoomEvent = null;
    userEventsService.onChatRoomConnectionChanged = null;
    userEventsService.onChatUpdated = _prevOnChatUpdated;
    userEventsService.stopChatRoom();
    PreferencesService.saveLastChatId(null);
    OfflineService().syncCompletedNotifier.removeListener(_onSyncCompleted);
    _messageController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    _recordTimer?.cancel();
    _audioRecorder.dispose();
    _audioPlayer.dispose();
    super.dispose();
  }

  void _showError(String message) {
    if (mounted) {
      AppNotifications.show(context, message);
    }
  }

   void _enterSelectionMode(String messageId) {
     setState(() {
       _isSelectionMode = true;
       _selectedMessages.add(messageId);
     });
   }

   void _toggleMessageSelection(String messageId) {
     final msg = _messages.firstWhere(
       (m) => m.id == messageId,
       orElse: () => ChatMessage(id: '', isOwn: false, time: ''),
     );
     if (!msg.isOwn) {
       _showError('Нельзя удалять сообщения собеседника');
       return;
     }
     setState(() {
       if (_selectedMessages.contains(messageId)) {
         _selectedMessages.remove(messageId);
         if (_selectedMessages.isEmpty) {
           _isSelectionMode = false;
         }
       } else {
         _selectedMessages.add(messageId);
       }
     });
   }

   void _exitSelectionMode() {
     setState(() {
       _isSelectionMode = false;
       _selectedMessages.clear();
     });
   }

Future<void> _deleteSelectedMessages() async {
      if (_selectedMessages.isEmpty) return;
      final ownSelected = _messages.where((m) => _selectedMessages.contains(m.id) && m.isOwn).toList();
      if (ownSelected.isEmpty) {
        _showError('Нельзя удалять сообщения собеседника');
        _exitSelectionMode();
        return;
      }
      final count = ownSelected.length;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Удалить сообщения'),
          content: Text('Удалить $count сообщени${count == 1 ? "е" : (count > 4 ? "й" : "я")}?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Удалить'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      final idsToDelete = <int>[];
      final stringIdsToDelete = <String>[];
      for (final msg in ownSelected) {
        final msgId = msg.id;
        stringIdsToDelete.add(msgId);
        _deletedMessageIds.add(msgId);
        final msgIdInt = int.tryParse(msgId);
        if (msgIdInt != null) {
          idsToDelete.add(msgIdInt);
        }
        if (msg.isPending) {
          OfflineService().removeMessageFromQueue(widget.chatId, msgId);
        }
      }

      final chatIdToUse = _realChatId > 0 ? _realChatId : (int.tryParse(widget.chatId) ?? 0);

      // Optimistic remove from UI immediately
      if (mounted) {
        setState(() {
          _messages.removeWhere((m) => ownSelected.any((om) => om.id == m.id));
          _pinnedMessages.removeWhere((m) => ownSelected.any((om) => om.id == m.id));
          _exitSelectionMode();
        });
      }

      // Remove from cache
      if (!kIsWeb) {
        try {
          await DbService.instance.deleteCachedMessages(chatIdToUse, stringIdsToDelete);
        } catch (_) {}
      }

      if (idsToDelete.isNotEmpty && chatIdToUse > 0) {
        try {
          await chatService.deleteMessages(chatIdToUse, idsToDelete);
        } catch (e) {
          debugPrint('Error deleting messages: $e');
          for (final id in stringIdsToDelete) {
            _deletedMessageIds.remove(id);
          }
          if (mounted) {
            _showError('Не удалось удалить сообщения: $e');
          }
        }
      }
    }

  Future<void> _launchURL(String urlString) async {
    final trimmed = urlString.trim();
    if (!isAllowedHttpUrl(trimmed)) {
      _showError('Поддерживаются только ссылки http и https');
      return;
    }
    final uri = Uri.parse(trimmed);
    try {
      final success = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!success) {
        final fallbackSuccess = await launchUrl(uri, mode: LaunchMode.platformDefault);
        if (!fallbackSuccess) {
          _showError('Не удалось открыть ссылку: $trimmed');
        }
      }
    } catch (e) {
      try {
        await launchUrl(uri, mode: LaunchMode.platformDefault);
      } catch (ex) {
        _showError('Ошибка при открытии ссылки: $ex');
      }
    }
  }

  Future<void> _openMapLocation(double lat, double lon) async {
    final yandexUri = Uri.parse('https://yandex.ru/maps/?pt=$lon,$lat&z=16&l=map');
    final geoUri = Uri.parse('geo:$lat,$lon?q=$lat,$lon');
    try {
      final launched = await launchUrl(geoUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        final webLaunched = await launchUrl(yandexUri, mode: LaunchMode.externalApplication);
        if (!webLaunched) {
          await launchUrl(yandexUri, mode: LaunchMode.platformDefault);
        }
      }
    } catch (_) {
      try {
        await launchUrl(yandexUri, mode: LaunchMode.externalApplication);
      } catch (e) {
        _showError('Не удалось открыть карту: $e');
      }
    }
  }

  bool _messageMatchesQuery(ChatMessage msg, String query) {
    final q = query.toLowerCase();
    if (q.isEmpty) return false;

    if (msg.text.toLowerCase().contains(q)) return true;

    if (msg.transcription != null && msg.transcription!.toLowerCase().contains(q)) return true;

    for (final att in msg.attachments) {
      if (att.fileName.toLowerCase().contains(q)) return true;
      if (att.fileUrl != null && att.fileUrl!.toLowerCase().contains(q)) return true;
      if (att.isLocation) {
        if ('геолокация'.contains(q) || 'местоположение'.contains(q) || 'карта'.contains(q) || 'локация'.contains(q)) {
          return true;
        }
      }
    }

    final hasLocation = msg.attachments.any((a) => a.isLocation);
    if ((q == 'гео' || q == 'геолокация' || q == 'локация' || q == 'карта' || q == 'место') && hasLocation) return true;

    final cleanPath = msg.attachments.isNotEmpty 
        ? (msg.attachments.first.fileUrl ?? msg.attachments.first.localPath ?? '').toLowerCase().split('?').first
        : '';
    final hasImage = msg.attachments.isNotEmpty && (
        cleanPath.endsWith('.jpg') || cleanPath.endsWith('.jpeg') || cleanPath.endsWith('.png') ||
        cleanPath.endsWith('.gif') || cleanPath.endsWith('.webp') ||
        msg.attachments.first.fileName.toLowerCase().endsWith('.jpg') ||
        msg.attachments.first.fileName.toLowerCase().endsWith('.jpeg') ||
        msg.attachments.first.fileName.toLowerCase().endsWith('.png') ||
        msg.attachments.first.fileName.toLowerCase().endsWith('.gif') ||
        msg.attachments.first.fileName.toLowerCase().endsWith('.webp') ||
        (msg.attachments.first.mimeType?.startsWith('image/') ?? false)
    );

    final hasAudio = (msg.voiceUrl != null || msg.voicePath != null) || (
        msg.attachments.isNotEmpty && (
            cleanPath.endsWith('.mp3') || cleanPath.endsWith('.m4a') || cleanPath.endsWith('.wav') ||
            cleanPath.endsWith('.ogg') || cleanPath.endsWith('.aac') || cleanPath.endsWith('.amr') ||
            cleanPath.endsWith('.flac') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.mp3') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.m4a') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.wav') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.ogg') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.aac') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.amr') ||
            msg.attachments.first.fileName.toLowerCase().endsWith('.flac') ||
            (msg.attachments.first.mimeType?.startsWith('audio/') ?? false)
        )
    );

    final hasFile = msg.attachments.isNotEmpty && !hasImage && !hasAudio && !hasLocation;
    final hasLink = msg.text.contains(RegExp(r'https?://[^\s]+'));

    if ((q == 'фото' || q == 'photo' || q == 'картинка' || q == 'image') && hasImage) return true;
    if ((q == 'голос' || q == 'голосовое' || q == 'voice' || q == 'audio' || q == 'аудио') && hasAudio) return true;
    if ((q == 'файл' || q == 'file' || q == 'документ' || q == 'doc' || q == 'документы') && hasFile) return true;
    if ((q == 'ссылка' || q == 'link' || q == 'ссылки') && hasLink) return true;

    return false;
  }

  Widget _buildMessageTextWithLinks(String text, bool isOwn, ThemeData theme, Color textColor) {
    final double fontSize = _chatSettings['font_size'] != null
        ? (double.tryParse(_chatSettings['font_size'].toString()) ?? PreferencesService.getFontSize())
        : PreferencesService.getFontSize();

    final linkColor = textColor.computeLuminance() > 0.7
        ? Colors.cyanAccent
        : const Color(0xFF054582);

    return MarkdownMessageText(
      text: text,
      textColor: textColor,
      fontSize: fontSize,
      linkColor: linkColor,
      onLinkTap: _launchURL,
    );
  }

  Future<void> _loadMoreMessages() async {
    if (_isLoadingMoreMessages || !_hasMoreMessages) return;
    setState(() {
      _isLoadingMoreMessages = true;
    });

    try {
      int? oldestId;
      for (final m in _messages) {
        final idVal = int.tryParse(m.id);
        if (idVal != null) {
          if (oldestId == null || idVal < oldestId) {
            oldestId = idVal;
          }
        }
      }

      final rawMessages = await chatService.getMessages(_realChatId, beforeId: oldestId, limit: 100) ?? [];
      
      if (rawMessages.isEmpty) {
        setState(() {
          _hasMoreMessages = false;
        });
        return;
      }

      final tempMessages = rawMessages.map((m) {
        final msg = ChatMessage.fromJson(m, _myUserId ?? 0);
        return _enrichMessageReactions(msg);
      }).toList();
      
      setState(() {
        final existingIds = _messages.map((m) => m.id).toSet();
        for (final msg in tempMessages) {
          if (!existingIds.contains(msg.id) && !_deletedMessageIds.contains(msg.id) && !msg.isDeleted) {
            _messages.add(msg);
          }
        }
      });
    } catch (e) {
      debugPrint('Error loading more messages: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingMoreMessages = false;
        });
      }
    }
  }

  Future<void> _sendMessage() async {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }
    if (_guardBotTypingBeforeSend()) return;

    final text = _messageController.text.trim();
    if (text.isEmpty && _editingMessage == null) return;
    _notifyTyping(false, sendRemote: false);
    if (text.length > 4000) {
      _showError('Длина сообщения не должна превышать 4000 символов');
      return;
    }

    if (_editingMessage != null) {
      final msgId = int.tryParse(_editingMessage!.id);
      if (msgId != null) {
        try {
          await chatService.editMessage(_realChatId, msgId, text);
          setState(() {
            final index = _messages.indexWhere((m) => m.id == _editingMessage!.id);
            if (index != -1) {
              _messages[index] = _messages[index].copyWith(text: text, isEdited: true);
            }
            _editingMessage = null;
          });
        } catch (e) {
          _showError('Ошибка изменения: $e');
        }
      }
    } else {
      if (!NetworkService.isOnline) {
        final tempId = 'temp_${DateTime.now().millisecondsSinceEpoch}';
        final timeStr = DateFormat('HH:mm').format(DateTime.now());
        
        final tempMsg = ChatMessage(
          id: tempId,
          text: text,
          isOwn: true,
          time: timeStr,
          isPending: true,
        );
        
        final replyId = _replyTo != null ? int.tryParse(_replyTo!.id) : null;
        OfflineService().addMessageToQueue(widget.chatId, tempId, text, timeStr, replyToId: replyId);
        
        setState(() {
          _messages.insert(0, _replyTo != null ? tempMsg.copyWith(replyTo: _replyTo) : tempMsg);
          _replyTo = null;
        });
        
        _messageController.clear();
        _animateToBottom();
        
        AppNotifications.show(
          context,
          'Нет подключения к интернету. Сообщение будет отправлено автоматически при восстановлении связи.',
          duration: const Duration(seconds: 4),
        );
        return;
      }

      try {
        final replyId = _replyTo != null ? int.tryParse(_replyTo!.id) : null;
        final token = _nextClientToken();
        final res = await chatService.sendTextMessage(
          _realChatId,
          text,
          replyToId: replyId,
          clientToken: token,
        );
        _updateLastMessageInCache(text, timestamp: res['created_at']?.toString());
        final isScrolledUp = _scrollController.hasClients && _scrollController.offset > 150;
        setState(() {
          final newMsg = ChatMessage.fromJson(res, _myUserId ?? 0).copyWith(
            clientToken: res['client_token']?.toString() ?? token,
          );
          _upsertSentMessage(
            _replyTo != null ? newMsg.copyWith(replyTo: _replyTo) : newMsg,
            incrementUnreadIfScrolled: isScrolledUp,
          );
        });
        if (!isScrolledUp) {
          _animateToBottom();
        }
      } catch (e) {
        _showError('Ошибка отправки: $e');
      }
    }
    
    _messageController.clear();
  }
    void _animateToBottom() {
    Future.delayed(const Duration(milliseconds: 100), () {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _scrollToUnread(int index) {
    if (index < 0 || index >= _messages.length) return;
    Future.delayed(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final key = _messageKeys[_messages[index].id];
      if (key?.currentContext != null) {
        Scrollable.ensureVisible(
          key!.currentContext!,
          duration: const Duration(milliseconds: 300),
          alignment: 0.5,
        );
      } else {
        if (_scrollController.hasClients) {
          final targetOffset = index * 120.0;
          _scrollController.animateTo(
            targetOffset.clamp(0.0, _scrollController.position.maxScrollExtent),
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          );
        }
      }
    });
  }

  void _scrollToMessage(String id) {
    final key = _messageKeys[id];
    if (key?.currentContext != null) {
      Scrollable.ensureVisible(
        key!.currentContext!,
        duration: const Duration(milliseconds: 300),
        alignment: 0.5,
      );
      _flashMessage(id);
    } else {
      final index = _messages.indexWhere((m) => m.id == id);
      if (index != -1 && _scrollController.hasClients) {
        final targetOffset = index * 100.0;
        _scrollController.animateTo(
          targetOffset.clamp(0.0, _scrollController.position.maxScrollExtent),
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeInOut,
        );
        Future.delayed(const Duration(milliseconds: 350), () {
          _flashMessage(id);
        });
      } else if (index == -1) {
        final targetMsgId = int.tryParse(id);
        if (targetMsgId != null) {
          _loadMessagesAround(targetMsgId);
        }
      }
    }
  }

  Future<void> _loadMessagesAround(int targetId) async {
    if (!NetworkService.isOnline) {
      _showError('Необходим интернет для загрузки сообщения с сервера');
      return;
    }
    setState(() => _isLoading = true);
    try {
      final raw = await chatService.getMessagesAround(
        _realChatId,
        targetId,
        limit: 30,
      );
      if (raw != null && raw.isNotEmpty) {
        final list = raw.map((m) {
          final msg = ChatMessage.fromJson(m, _myUserId ?? 0);
          return _enrichMessageReactions(msg);
        }).toList();
        
        final hasTarget = list.any((m) => m.id == targetId.toString());
        
        setState(() {
          final mergedMap = {for (var msg in [..._messages, ...list]) msg.id: msg};
          final sortedList = mergedMap.values.toList();
          sortedList.sort((a, b) {
            final aId = int.tryParse(a.id) ?? 0;
            final bId = int.tryParse(b.id) ?? 0;
            return bId.compareTo(aId);
          });
          _messages = sortedList;
          _hasMoreMessages = true;
        });

        if (hasTarget) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _scrollToMessage(targetId.toString());
          });
        } else {
          _showError('Сообщение не найдено на сервере');
        }
      } else {
        _showError('Сообщение не найдено на сервере');
      }
    } catch (e) {
      _showError('Ошибка загрузки истории сообщений: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  void _flashMessage(String id) {
    setState(() {
      _highlightedMessageId = id;
    });
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _highlightedMessageId == id) {
        setState(() {
          _highlightedMessageId = null;
        });
      }
    });
  }

  void _onSearchChanged(String query) {
    setState(() {
      _matchingIndices.clear();
      _currentMatchIndex = 0;
      if (query.isNotEmpty) {
        for (int i = 0; i < _messages.length; i++) {
          if (_messageMatchesQuery(_messages[i], query)) {
            _matchingIndices.add(i);
          }
        }
      }
      if (_matchingIndices.isNotEmpty) {
        _scrollToMatch(0);
      } else {
        _highlightedMessageId = null;
      }
    });
  }

  void _scrollToMatch(int index) {
    if (index >= 0 && index < _matchingIndices.length) {
      _currentMatchIndex = index;
      final msg = _messages[_matchingIndices[index]];
      _scrollToMessage(msg.id);
    }
  }

  void _prevMatch() {
    if (_matchingIndices.isEmpty) return;
    int nextIdx = _currentMatchIndex + 1;
    if (nextIdx >= _matchingIndices.length) {
      nextIdx = 0;
    }
    _scrollToMatch(nextIdx);
  }

  void _nextMatch() {
    if (_matchingIndices.isEmpty) return;
    int prevIdx = _currentMatchIndex - 1;
    if (prevIdx < 0) {
      prevIdx = _matchingIndices.length - 1;
    }
    _scrollToMatch(prevIdx);
  }

  void _startSearch() {
    setState(() {
      _isSearching = true;
    });
    Future.delayed(const Duration(milliseconds: 100), () {
      if (mounted) {
        FocusScope.of(context).requestFocus(_searchFocusNode);
      }
    });
  }

  void _stopSearch() {
    _searchFocusNode.unfocus();
    setState(() {
      _isSearching = false;
      _searchController.clear();
      _matchingIndices.clear();
      _currentMatchIndex = 0;
      _highlightedMessageId = null;
    });
  }

  void _openSharedMedia() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SharedMediaScreen(
          chatId: widget.chatId,
          chatTitle: _chatTitle,
          messages: _messages,
          onSendEdited: (path) => _sendAttachment(path),
          onSendEditedBytes: (bytes, name) => _sendAttachmentBytes(bytes, name),
          onNavigateToMessage: (msgId) {
            Navigator.pop(context);
            _scrollToMessage(msgId);
          },
        ),
      ),
    );
  }

  Future<void> _loadChatSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final hasCustomReal = _realChatId > 0 && (prefs.getBool('chat_has_custom_$_realChatId') ?? false);
      final hasCustomWidget = prefs.getBool('chat_has_custom_${widget.chatId}') ?? false;
      final hasCustom = hasCustomReal || hasCustomWidget;

      Map<String, dynamic> loaded = {};
      if (hasCustom) {
        String? chatStr;
        if (hasCustomReal) {
          chatStr = prefs.getString('chat_settings_$_realChatId');
        }
        chatStr ??= prefs.getString('chat_settings_${widget.chatId}');
        if (chatStr != null && chatStr.isNotEmpty) {
          try {
            loaded = Map<String, dynamic>.from(jsonDecode(chatStr));
          } catch (_) {}
        }
      }

      if (loaded.isEmpty) {
        final globalStr = prefs.getString('chat_settings_global');
        if (globalStr != null && globalStr.isNotEmpty) {
          try {
            loaded = Map<String, dynamic>.from(jsonDecode(globalStr));
          } catch (_) {}
        } else {
          loaded = {
            'theme_preset': PreferencesService.getChatThemePreset(),
            'bubble_radius': PreferencesService.getBubbleRadius(),
            'font_size': PreferencesService.getFontSize(),
            'name_color': PreferencesService.getNameColor(),
            'chat_list_mode': PreferencesService.getChatListMode(),
            'wallpaper_url': '',
          };
        }
      }

      if (mounted) {
        setState(() {
          _chatSettings = loaded;
        });
      }
    } catch (e) {
      debugPrint('Ошибка загрузки настроек чата: $e');
    }
  }

  Future<void> _openChatSettings() async {
    final idToPass = _realChatId > 0 ? '$_realChatId' : widget.chatId;
    await Navigator.pushNamed(
      context,
      '/chat-settings/$idToPass',
    );
    await _loadChatSettings();
  }

  Future<void> _loadMyReactions() async {
    if (_myUserId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'my_reactions_user_$_myUserId';
      final jsonStr = prefs.getString(key);
      if (jsonStr != null) {
        final Map<String, dynamic> decoded = jsonDecode(jsonStr);
        setState(() {
          _myReactions.clear();
          decoded.forEach((msgId, list) {
            if (list is List) {
              _myReactions[msgId] = list.map((e) => e.toString()).toSet();
            }
          });
        });
      }
    } catch (e) {
      debugPrint('Error loading reactions: $e');
    }
  }

  Future<void> _saveMyReactions() async {
    if (_myUserId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = 'my_reactions_user_$_myUserId';
      final Map<String, List<String>> toEncode = {};
      _myReactions.forEach((msgId, set) {
        if (set.isNotEmpty) {
          toEncode[msgId] = set.toList();
        }
      });
      await prefs.setString(key, jsonEncode(toEncode));
    } catch (e) {
      debugPrint('Error saving reactions: $e');
    }
  }

  ChatMessage _enrichMessageReactions(ChatMessage msg) {
    final localReactions = _myReactions[msg.id];
    if (localReactions == null || localReactions.isEmpty) return msg;

    final mergedReactions = Map<String, int>.from(msg.reactions);
    for (final emoji in localReactions) {
      if (!mergedReactions.containsKey(emoji)) {
        mergedReactions[emoji] = 1;
      } else if (mergedReactions[emoji] == 0) {
        mergedReactions[emoji] = 1;
      }
    }
    return msg.copyWith(reactions: mergedReactions);
  }

  Future<void> _toggleReaction(ChatMessage msg, String emoji) async {
    final msgIdInt = int.tryParse(msg.id);
    if (msgIdInt == null) return;
    
    final alreadyReacted = _myReactions[msg.id]?.contains(emoji) ?? false;
    
    try {
      if (alreadyReacted) {
        await chatService.removeReaction(_realChatId, msgIdInt, emoji);
        setState(() {
          _myReactions[msg.id]?.remove(emoji);
          final currentCount = msg.reactions[emoji] ?? 0;
          if (currentCount <= 1) {
            msg.reactions.remove(emoji);
          } else {
            msg.reactions[emoji] = currentCount - 1;
          }
          final idx = _messages.indexWhere((m) => m.id == msg.id);
          if (idx != -1) {
            _messages[idx] = msg.copyWith(reactions: Map<String, int>.from(msg.reactions));
          }
        });
        await _saveMyReactions();
        await DbService.instance.updateMessageReactions(_realChatId, msg.id, msg.reactions).catchError((_) {});
      } else {
        await chatService.addReaction(_realChatId, msgIdInt, emoji);
        setState(() {
          _myReactions.putIfAbsent(msg.id, () => {}).add(emoji);
          final currentCount = msg.reactions[emoji] ?? 0;
          msg.reactions[emoji] = currentCount + 1;
          final idx = _messages.indexWhere((m) => m.id == msg.id);
          if (idx != -1) {
            _messages[idx] = msg.copyWith(reactions: Map<String, int>.from(msg.reactions));
          }
        });
        await _saveMyReactions();
        await DbService.instance.updateMessageReactions(_realChatId, msg.id, msg.reactions).catchError((_) {});
      }
    } catch (e) {
      _showError('Ошибка реакции: $e');
    }
  }

  Future<void> _startRecording() async {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }
    if (_guardBotTypingBeforeSend()) return;
    final hasPermission = await _audioRecorder.hasPermission();
    if (!hasPermission) {
      // In record 6.x, hasPermission() requests permission if needed
      // Show a message that user needs to press again after granting
      if (mounted) {
        AppNotifications.show(
          context,
          'Разрешение на микрофон получено. Зажмите микрофон ещё раз для записи.',
          duration: const Duration(seconds: 2),
        );
      }
      return;
    }
    try {
      String path = '';
      if (kIsWeb) {
        await _audioRecorder.start(
          const RecordConfig(encoder: AudioEncoder.opus),
          path: '',
        );
      } else {
        final dir = await getTemporaryDirectory();
        path = '${dir.path}/audio_${DateTime.now().millisecondsSinceEpoch}.m4a';
        await _audioRecorder.start(const RecordConfig(), path: path);
      }
      HapticFeedback.mediumImpact();
      
      _recordTimer?.cancel();
      _recordDurationSeconds = 0;
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (mounted) {
          setState(() {
            _recordDurationSeconds++;
          });
        } else {
          timer.cancel();
        }
      });

      setState(() {
        _isRecording = true;
        _isRecordLocked = true;
        _currentRecordingPath = path;
      });
    } catch (e) {
      _showError('Не удалось начать запись: $e');
    }
  }

  Future<void> _cancelRecording() async {
    _recordTimer?.cancel();
    try {
      await _audioRecorder.stop();
      if (!kIsWeb && _currentRecordingPath != null && _currentRecordingPath!.isNotEmpty) {
        final file = File(_currentRecordingPath!);
        if (await file.exists()) {
          await file.delete();
        }
      }
    } catch (_) {}
    HapticFeedback.lightImpact();
    setState(() {
      _isRecording = false;
      _isRecordLocked = false;
      _recordDurationSeconds = 0;
      _currentRecordingPath = null;
    });
  }

  String? _inferAttachmentType(ChatAttachment att) {
    return ChatService.inferAttachmentTypeValues(
      attachmentType: att.attachmentType,
      mimeType: att.mimeType,
      fileName: att.fileName,
      fileUrl: att.fileUrl,
      localPath: att.localPath,
      latitude: att.latitude,
      longitude: att.longitude,
      hasAttachmentData: true,
    );
  }

  void _upsertSentMessage(ChatMessage msg, {bool incrementUnreadIfScrolled = false}) {
    final idxById = msg.id.isNotEmpty
        ? _messages.indexWhere((m) => m.id == msg.id)
        : -1;
    final idxByToken = (idxById == -1 &&
            msg.clientToken != null &&
            msg.clientToken!.isNotEmpty)
        ? _messages.indexWhere((m) => m.clientToken == msg.clientToken)
        : -1;
    final existingIndex = idxById != -1 ? idxById : idxByToken;
    if (existingIndex != -1) {
      _messages[existingIndex] = msg;
    } else {
      _messages.insert(0, msg);
      if (incrementUnreadIfScrolled) {
        _unreadMessagesCount++;
      }
    }
    _replyTo = null;
  }

  Future<void> _stopAndSendRecording() async {
    if (_isSendingVoice || !_isRecording) return;
    _recordTimer?.cancel();
    final durationSec = _recordDurationSeconds > 0 ? _recordDurationSeconds : 1;
    setState(() {
      _isSendingVoice = true;
      _isRecording = false;
      _isRecordLocked = false;
      _recordDurationSeconds = 0;
      _currentRecordingPath = null;
    });

    try {
      final path = await _audioRecorder.stop();
      if (path != null) {
        if (!kIsWeb && File(path).existsSync()) {
          final size = File(path).lengthSync();
          if (size > UploadService.maxVoiceSizeBytes) {
            _showError('Файл слишком большой. Максимальный размер голосового сообщения — 25 МБ');
            return;
          }
        }
        setState(() => _isLoading = true);
        final ext = kIsWeb ? 'webm' : 'm4a';
        final mimeType = kIsWeb ? 'audio/webm' : 'audio/m4a';
        final fileName =
            'voice_${durationSec}s_${DateTime.now().millisecondsSinceEpoch}.$ext';
        final url = await uploadService.uploadVoice(path, fileName: fileName);
        final size = !kIsWeb && File(path).existsSync() ? File(path).lengthSync() : 0;
        final atts = [{
          'file_url': url,
          'file_name': fileName,
          'file_size_bytes': size,
          'mime_type': mimeType,
        }];
        final replyId = _replyTo != null ? int.tryParse(_replyTo!.id) : null;
        final token = _nextClientToken();
        final res = await chatService.sendMessageWithAttachments(
          _realChatId,
          '',
          atts,
          replyToId: replyId,
          clientToken: token,
        );
        _updateLastMessageInCache(
          '',
          messageType: 'voice',
          timestamp: res['created_at']?.toString(),
        );
        setState(() {
          final newMsg = ChatMessage.fromJson(res, _myUserId ?? 0).copyWith(
            clientToken: res['client_token']?.toString() ?? token,
          );
          final hasAudioAtt = newMsg.attachments.any(_isAudioAttachment);
          final updatedMsg = newMsg.copyWith(
            voicePath: hasAudioAtt ? null : path,
            replyTo: _replyTo,
            attachments: newMsg.attachments
                .map((a) => _isAudioAttachment(a) ? a.copyWith(localPath: path) : a)
                .toList(),
          );
          _upsertSentMessage(updatedMsg);
        });
        _animateToBottom();
      }
    } catch (e) {
      _showError('Ошибка отправки голоса: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isSendingVoice = false;
        });
      } else {
        _isLoading = false;
        _isSendingVoice = false;
      }
    }
  }

  String _formatRecordDuration(int totalSeconds) {
    final m = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _downloadFile(ChatAttachment att) async {
    // 1. Если файл уже скачан локально - сразу открываем без повторного скачивания
    if (!kIsWeb && att.localPath != null && await File(att.localPath!).exists()) {
      final res = await OpenFile.open(att.localPath!);
      if (res.type != ResultType.done && mounted) {
        _showError('Не удалось открыть файл: ${res.message}');
      }
      return;
    }

    if (!kIsWeb) {
      final existingPath = await FileSaveHelper.getLocalFilePath(att.fileName);
      if (existingPath != null && await File(existingPath).exists()) {
        final res = await OpenFile.open(existingPath);
        if (res.type != ResultType.done && mounted) {
          _showError('Не удалось открыть файл: ${res.message}');
        }
        return;
      }
    }

    if (!mounted) return;
    if (att.fileUrl == null) return;

    final taskKey = 'chat_${att.fileUrl ?? att.fileName}';
    if (DownloadManager.instance.isKeyDownloading(taskKey) ||
        DownloadManager.instance.isKeyQueued(taskKey)) {
      DownloadManager.instance.expand();
      return;
    }

    await DownloadManager.instance.startDownload(
      context: context,
      docId: taskKey.hashCode,
      taskKey: taskKey,
      fileName: att.fileName,
      downloadAction: (cancelToken, onProgress) async {
        try {
          return await uploadService.downloadFile(
            att.fileUrl!,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
        } catch (downloadErr) {
          if (kIsWeb && !downloadErr.toString().contains('cancelled_by_user')) {
            final fullUrl = att.fileUrl!.startsWith('http')
                ? att.fileUrl!
                : '${ApiClient.baseUrl}${att.fileUrl!.startsWith('/') ? '' : '/'}${att.fileUrl!}';
            final navCtx = ControlPanelApp.navigatorKey.currentContext ?? context;
            if (navCtx.mounted) {
              await FileSaveHelper.saveUrl(
                context: navCtx,
                url: fullUrl,
                fileName: att.fileName,
              );
            }
            return const <int>[];
          }
          rethrow;
        }
      },
      onCompleted: (savedPath) async {
        if (!mounted || kIsWeb || savedPath.isEmpty) return;
        setState(() {
          for (int i = 0; i < _messages.length; i++) {
            final msg = _messages[i];
            final attIdx = msg.attachments.indexWhere((a) => a.fileName == att.fileName);
            if (attIdx != -1) {
              final updatedAtts = List<ChatAttachment>.from(msg.attachments);
              updatedAtts[attIdx] = updatedAtts[attIdx].copyWith(localPath: savedPath);
              _messages[i] = msg.copyWith(attachments: updatedAtts);
            }
          }
        });
      },
    );
  }

  String _getMimeType(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.gif')) return 'image/gif';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    if (lower.endsWith('.m4a')) return 'audio/m4a';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.doc')) return 'application/msword';
    if (lower.endsWith('.docx')) {
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    }
    if (lower.endsWith('.xls')) return 'application/vnd.ms-excel';
    if (lower.endsWith('.xlsx')) {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    if (lower.endsWith('.txt')) return 'text/plain';
    if (lower.endsWith('.zip')) return 'application/zip';
    return 'application/octet-stream';
  }

  Future<bool?> _showImageQualityDialog() async {
    return await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
              child: Text(
                'Выберите качество фото',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.compress, color: Colors.blue),
              title: const Text('Сжатое качество'),
              subtitle: const Text('Быстрая отправка, экономия трафика',
                  textAlign: TextAlign.start),
              onTap: () => Navigator.pop(context, true),
            ),
            ListTile(
              leading: const Icon(Icons.image, color: Colors.green),
              title: const Text('Исходное качество'),
              subtitle: const Text('Хорошее качество, оригинальный размер',
                  textAlign: TextAlign.start),
              onTap: () => Navigator.pop(context, false),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Future<void> _sendAttachment(
    String path, {
    bool? compressOverride,
    String text = '',
  }) async {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }
    if (_guardBotTypingBeforeSend()) return;

    if (!kIsWeb) {
      try {
        final f = File(path);
        if (f.existsSync()) {
          final length = f.lengthSync();
          final bool isVid = UploadService.isVideo(path);
          if (isVid && length > UploadService.maxVideoSizeBytes) {
            _showError('Файл слишком большой. Максимальный размер видео — 100 МБ');
            return;
          }
          if (!isVid && length > UploadService.maxFileSizeBytes) {
            _showError('Файл слишком большой. Максимальный размер файла — 30 МБ');
            return;
          }
        }
      } catch (_) {}
    }

    final lowercase = path.toLowerCase();
    final isImage = lowercase.endsWith('.jpg') || lowercase.endsWith('.jpeg') || lowercase.endsWith('.png') || lowercase.endsWith('.webp');

    bool compress = true;
    if (isImage && compressOverride == null) {
      final choice = await _showImageQualityDialog();
      if (choice == null) return;
      compress = choice;
    } else if (compressOverride != null) {
      compress = compressOverride;
    }

    setState(() => _isLoading = true);
    try {
      final url = await uploadService.uploadAttachment(path, compress: compress);
      try {
        final bytes = await File(path).readAsBytes();
        AuthImage.cacheBytes(url, bytes);
      } catch (_) {}

      final fileName = path.split(RegExp(r'[/\\]')).last;
      final size = File(path).lengthSync();
      final atts = [
        {
          'file_url': url,
          'file_name': fileName,
          'file_size_bytes': size,
          'mime_type': _getMimeType(fileName),
        }
      ];
      final replyId = _replyTo != null ? int.tryParse(_replyTo!.id) : null;
      final cleanText = text.trim();
      final token = _nextClientToken();
      final res = await chatService.sendMessageWithAttachments(
        _realChatId,
        cleanText,
        atts,
        replyToId: replyId,
        clientToken: token,
      );
      _updateLastMessageInCache(
        cleanText,
        messageType: ChatService.inferAttachmentType(atts.first) ?? 'file',
        timestamp: res['created_at']?.toString(),
      );
      setState(() {
        final newMsg = ChatMessage.fromJson(res, _myUserId ?? 0).copyWith(
          clientToken: res['client_token']?.toString() ?? token,
        );
        _upsertSentMessage(_replyTo != null ? newMsg.copyWith(replyTo: _replyTo) : newMsg);
        _replyTo = null;
      });
      _animateToBottom();
    } catch (e) {
      _showError('Ошибка отправки файла: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _previewAndSendImage(XFile image) async {
    if (_guardBotTypingBeforeSend()) return;
    _suppressKeyboardForAttachmentFlow();

    final rawBytes = await image.readAsBytes();
    if (!mounted) return;

    final fileName = image.name.isNotEmpty
        ? image.name
        : 'photo_${DateTime.now().millisecondsSinceEpoch}.jpg';

    final result = await Navigator.push<PhotoSendResult>(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoPreviewScreen(
          initialBytes: rawBytes,
          fileName: fileName,
          initialCaption: _messageController.text.trim(),
        ),
      ),
    );

    // Если пользователь нажал «Назад» / отменил предпросмотр — фото НЕ отправляется
    if (result == null || !mounted) {
      _suppressKeyboardForAttachmentFlow();
      return;
    }

    await _sendPhotoPreviewResult(
      result,
      originalPath: kIsWeb ? null : image.path,
    );
  }

  Future<void> _sendPhotoPreviewResult(
    PhotoSendResult result, {
    String? originalPath,
  }) async {
    if (_guardBotTypingBeforeSend()) return;
    if (result.caption.isNotEmpty &&
        _messageController.text.trim() == result.caption) {
      _messageController.clear();
    }

    if (kIsWeb) {
      await _sendAttachmentBytes(
        result.bytes,
        result.fileName,
        text: result.caption,
      );
      return;
    }

    if (!result.isEdited && originalPath != null && originalPath.isNotEmpty) {
      await _sendAttachment(
        originalPath,
        compressOverride: result.compress,
        text: result.caption,
      );
      return;
    }

    final tempDir = await getTemporaryDirectory();
    final tempFile = File(
      '${tempDir.path}/edited_${DateTime.now().millisecondsSinceEpoch}.png',
    );
    await tempFile.writeAsBytes(result.bytes);
    await _sendAttachment(
      tempFile.path,
      compressOverride: result.compress,
      text: result.caption,
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} КБ';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} МБ';
  }

  void _handlePastedAttachment(Uint8List bytes, String fileName, String mimeType) {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }
    if (_guardBotTypingBeforeSend()) return;

    final lowercase = fileName.toLowerCase();
    final isImage = mimeType.startsWith('image/') ||
        lowercase.endsWith('.png') ||
        lowercase.endsWith('.jpg') ||
        lowercase.endsWith('.jpeg') ||
        lowercase.endsWith('.webp') ||
        lowercase.endsWith('.gif');

    final captionController = TextEditingController(text: _messageController.text.trim());

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          actionsPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          title: Row(
            children: [
              Icon(
                isImage ? Icons.image_rounded : Icons.insert_drive_file_rounded,
                color: theme.colorScheme.primary,
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isImage ? 'Отправить изображение' : 'Отправить файл',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isImage)
                  Center(
                    child: Container(
                      constraints: const BoxConstraints(maxHeight: 280, maxWidth: 400),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.3)),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Image.memory(bytes, fit: BoxFit.contain),
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.insert_drive_file, size: 40, color: theme.colorScheme.primary),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                fileName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _formatBytes(bytes.length),
                                style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 14),
                TextField(
                  controller: captionController,
                  autofocus: true,
                  maxLines: 3,
                  minLines: 1,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) {
                    Navigator.pop(ctx);
                    final caption = captionController.text.trim();
                    if (_messageController.text.trim() == caption) {
                      _messageController.clear();
                    }
                    _sendAttachmentBytes(bytes, fileName, mimeType: mimeType, text: caption);
                  },
                  decoration: InputDecoration(
                    hintText: 'Добавить подпись (Enter для отправки)...',
                    hintStyle: TextStyle(fontSize: 13, color: theme.colorScheme.onSurfaceVariant),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.send_rounded, size: 16),
              label: const Text('Отправить'),
              onPressed: () {
                Navigator.pop(ctx);
                final caption = captionController.text.trim();
                if (_messageController.text.trim() == caption) {
                  _messageController.clear();
                }
                _sendAttachmentBytes(bytes, fileName, mimeType: mimeType, text: caption);
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> _sendAttachmentBytes(
    Uint8List bytes,
    String fileName, {
    String? mimeType,
    String? text,
  }) async {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }
    if (_guardBotTypingBeforeSend()) return;

    final bool isVid = UploadService.isVideo(fileName);
    if (isVid && bytes.length > UploadService.maxVideoSizeBytes) {
      _showError('Файл слишком большой. Максимальный размер видео — 100 МБ');
      return;
    }
    if (!isVid && bytes.length > UploadService.maxFileSizeBytes) {
      _showError('Файл слишком большой. Максимальный размер файла — 30 МБ');
      return;
    }

    setState(() => _isLoading = true);
    try {
      final url = await uploadService.uploadAttachmentBytes(bytes, fileName);
      AuthImage.cacheBytes(url, bytes);

      final size = bytes.length;
      final effectiveMime = mimeType ?? _getMimeType(fileName);
      final atts = [
        {
          'file_url': url,
          'file_name': fileName,
          'file_size_bytes': size,
          'mime_type': effectiveMime,
        }
      ];
      final replyId = _replyTo != null ? int.tryParse(_replyTo!.id) : null;
      final messageText = (text != null && text.isNotEmpty) ? text : '';
      int targetChatId = _realChatId > 0 ? _realChatId : (int.tryParse(widget.chatId) ?? 0);
      if (targetChatId == 0 && (widget.chatId == 'support' || widget.chatId.startsWith('operator_'))) {
        try {
          targetChatId = await chatService.getSupportChatId();
          _realChatId = targetChatId;
        } catch (_) {}
      }
      final token = _nextClientToken();
      final res = await chatService.sendMessageWithAttachments(
        targetChatId,
        messageText,
        atts,
        replyToId: replyId,
        clientToken: token,
      );
      _updateLastMessageInCache(
        messageText,
        messageType: ChatService.inferAttachmentType(atts.first) ?? 'file',
        timestamp: res['created_at']?.toString(),
      );
      setState(() {
        final newMsg = ChatMessage.fromJson(res, _myUserId ?? 0).copyWith(
          clientToken: res['client_token']?.toString() ?? token,
        );
        _upsertSentMessage(_replyTo != null ? newMsg.copyWith(replyTo: _replyTo) : newMsg);
        _replyTo = null;
      });
      _animateToBottom();
    } catch (e) {
      _showError('Ошибка отправки файла: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _updateLastMessageInCache(
    String text, {
    String? messageType,
    String? timestamp,
  }) async {
    try {
      final cached = await OfflineService().getCache('user_chats');
      if (cached is List) {
        final list = cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        for (var c in list) {
          final id = c['id'] is num ? (c['id'] as num).toInt() : int.tryParse(c['id']?.toString() ?? '');
          if (id == _realChatId) {
            c['last_message_text'] = text;
            c['last_message_at'] = timestamp ?? DateTime.now().toIso8601String();
            if (messageType != null && messageType.isNotEmpty) {
              c['last_message_type'] = messageType;
            } else {
              c.remove('last_message_type');
            }
            break;
          }
        }
        await OfflineService().saveCache('user_chats', list);
      }
    } catch (_) {}
  }

  Future<void> _pasteImageFromClipboard() async {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }

    final clipboardImage = await MobileClipboardHelper.getClipboardImage();
    if (clipboardImage != null) {
      final bytes = clipboardImage['bytes'] as Uint8List;
      final fileName = clipboardImage['fileName'] as String;
      final mimeType = clipboardImage['mimeType'] as String;
      _handlePastedAttachment(bytes, fileName, mimeType);
      return;
    }

    if (mounted) {
      AppNotifications.show(
        context,
        'В буфере обмена нет изображения. Скопируйте изображение и повторите попытку.',
      );
    }
  }

  void _openFullscreenImage(ChatAttachment att, String heroTag, ChatMessage msg) {
    Navigator.push(
      context,
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, animation, secondaryAnimation) => FullscreenImageViewer(
          imageUrl: att.fileUrl,
          localPath: kIsWeb ? null : att.localPath,
          fileName: att.fileName,
          heroTag: heroTag,
          onDownloadRequest: (url) => uploadService.downloadFile(url),
          onSendEdited: (editedPath) => _sendAttachment(editedPath),
          onSendEditedBytes: (bytes, name) => _sendAttachmentBytes(bytes, name),
          onDelete: msg.isOwn ? () => _deleteSingleMessage(msg) : null,
        ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(opacity: animation, child: child);
        },
      ),
    );
  }

  Future<void> _sendCurrentLocation() async {
    if (_isChatArchived) {
      _showError('Чат перенесен в архив. Отправка сообщений недоступна.');
      return;
    }
    if (_guardBotTypingBeforeSend()) return;
    _suppressKeyboardForAttachmentFlow();

    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        _showError('Служба геолокации отключена на устройстве. Включите GPS.');
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          _showError('Доступ к геолокации отклонен.');
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        _showError('Доступ к геолокации запрещен навсегда. Разрешите в настройках устройства.');
        return;
      }

      setState(() => _isLoading = true);

      // Получаем координаты (с таймаутом на случай слабого GPS-сигнала)
      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 12),
          ),
        );
      } catch (_) {
        position = await Geolocator.getLastKnownPosition();
      }

      if (position == null) {
        _showError('Не удалось определить текущие координаты. Попробуйте позже.');
        return;
      }

      final lat = position.latitude;
      final lon = position.longitude;

      final atts = [
        {
          'latitude': lat,
          'longitude': lon,
        }
      ];

      final replyId = _replyTo != null ? int.tryParse(_replyTo!.id) : null;
      final token = _nextClientToken();
      final res = await chatService.sendMessageWithAttachments(
        _realChatId,
        '',
        atts,
        replyToId: replyId,
        clientToken: token,
      );
      _updateLastMessageInCache(
        '',
        messageType: 'location',
        timestamp: res['created_at']?.toString(),
      );

      setState(() {
        final newMsg = ChatMessage.fromJson(res, _myUserId ?? 0).copyWith(
          clientToken: res['client_token']?.toString() ?? token,
        );
        _upsertSentMessage(_replyTo != null ? newMsg.copyWith(replyTo: _replyTo) : newMsg);
        _replyTo = null;
      });
      _animateToBottom();
    } catch (e) {
      _showError('Ошибка отправки геопозиции: $e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _pickAttachment() async {
    if (_guardBotTypingBeforeSend()) return;
    _suppressKeyboardForAttachmentFlow();

    await showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.image, color: Colors.blue),
              title: const Text('Фото из галереи'),
              onTap: () async {
                Navigator.pop(context);
                _suppressKeyboardForAttachmentFlow();
                final picker = ImagePicker();
                final image = await picker.pickImage(source: ImageSource.gallery);
                if (image != null && mounted) {
                  await _previewAndSendImage(image);
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: Colors.green),
              title: const Text('Сделать фото'),
              onTap: () async {
                Navigator.pop(context);
                _suppressKeyboardForAttachmentFlow();
                final picker = ImagePicker();
                final image = await picker.pickImage(source: ImageSource.camera);
                if (image != null && mounted) {
                  await _previewAndSendImage(image);
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.content_paste_rounded, color: Colors.teal),
              title: const Text('Вставить из буфера'),
              subtitle: const Text('Скопированное изображение', style: TextStyle(fontSize: 12, color: Colors.grey)),
              onTap: () async {
                Navigator.pop(context);
                _suppressKeyboardForAttachmentFlow();
                await _pasteImageFromClipboard();
              },
            ),
            ListTile(
              leading: const Icon(Icons.location_on_rounded, color: Colors.redAccent),
              title: const Text('Геолокация'),
              subtitle: const Text('Отправить текущее местоположение', style: TextStyle(fontSize: 12, color: Colors.grey)),
              onTap: () {
                Navigator.pop(context);
                _sendCurrentLocation();
              },
            ),
            ListTile(
              leading: const Icon(Icons.insert_drive_file, color: Colors.orange),
              title: const Text('Файл'),
              onTap: () async {
                Navigator.pop(context);
                _suppressKeyboardForAttachmentFlow();
                final result = await FilePicker.pickFiles(withData: true);
                if (result != null && result.files.isNotEmpty) {
                  final file = result.files.single;
                  if (file.bytes != null) {
                    _sendAttachmentBytes(file.bytes!, file.name);
                  } else if (file.path != null) {
                    _sendAttachment(file.path!);
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _onMessageAction(ChatMessage msg) async {
    _suppressKeyboardForAttachmentFlow();
    final quickEmojis = ['👍', '❤️', '🔥', '😂', '😮', '😢', '👏', '🎉'];
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Wrap(
          children: [
            if (NetworkService.isOnline)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Реакции',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(sheetContext).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 44,
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        itemCount: quickEmojis.length,
                        itemBuilder: (context, idx) {
                          final emoji = quickEmojis[idx];
                          final isSelected = _myReactions[msg.id]?.contains(emoji) ?? false;
                          
                          return GestureDetector(
                            onTap: () {
                              Navigator.pop(sheetContext);
                              _toggleReaction(msg, emoji);
                            },
                            child: Container(
                              margin: const EdgeInsets.only(right: 12),
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isSelected 
                                    ? Theme.of(sheetContext).colorScheme.primary.withValues(alpha: 0.15) 
                                    : Colors.transparent,
                                shape: BoxShape.circle,
                                border: isSelected 
                                    ? Border.all(color: Theme.of(sheetContext).colorScheme.primary, width: 1.5) 
                                    : null,
                              ),
                              child: Center(
                                child: Text(
                                  emoji,
                                  style: const TextStyle(fontSize: 22),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const Divider(),
                  ],
                ),
              ),
            if (!msg.isPending) ...[
              ListTile(
                leading: const Icon(Icons.reply),
                title: const Text('Ответить'),
                onTap: () {
                  setState(() {
                    _replyTo = msg;
                    _editingMessage = null;
                  });
                  Navigator.pop(sheetContext, 'reply');
                },
              ),
              Builder(
                builder: (context) {
                  final isPinned = _pinnedMessages.any((m) => m.id == msg.id);
                  return ListTile(
                    leading: Icon(isPinned ? Icons.pin_drop_outlined : Icons.pin_drop),
                    title: Text(isPinned ? 'Открепить' : 'Закрепить'),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      if (isPinned) {
                        _unpinMessage(msg);
                      } else {
                        _pinMessage(msg);
                      }
                    },
                  );
                },
              ),
            ],
            if (msg.text.isNotEmpty || (msg.transcription != null && msg.transcription!.isNotEmpty))
              ListTile(
                leading: const Icon(Icons.copy),
                title: const Text('Копировать текст'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  final textToCopy = msg.text.isNotEmpty ? msg.text : (msg.transcription ?? '');
                  Clipboard.setData(ClipboardData(text: textToCopy));
                  AppNotifications.show(
                    context,
                    'Текст скопирован в буфер обмена',
                    duration: const Duration(seconds: 1),
                  );
                },
              ),
            if (!msg.isPending && msg.isOwn && msg.text.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.edit),
                title: const Text('Изменить'),
                onTap: () {
                  setState(() {
                    _editingMessage = msg;
                    _replyTo = null;
                    _messageController.text = msg.text;
                  });
                  Navigator.pop(sheetContext, 'edit');
                },
              ),
            if (!msg.isPending && msg.isOwn)
              ListTile(
                leading: const Icon(Icons.check_circle_outline),
                title: const Text('Выбрать'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _enterSelectionMode(msg.id);
                },
              ),
            if (msg.isPending)
              ListTile(
                leading: const Icon(Icons.cancel, color: Colors.red),
                title: const Text('Отменить отправку', style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _cancelPendingMessage(msg.id);
                },
              )
            else if (msg.isOwn)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: const Text('Удалить', style: TextStyle(color: Colors.red)),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _confirmDeleteSingleMessage(msg);
                },
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'reply' || action == 'edit') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusMessageInput();
        }
      });
    }
  }

  Future<void> _confirmDeleteSingleMessage(ChatMessage msg) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить сообщение?'),
        content: const Text('Вы уверены, что хотите удалить это сообщение? Это действие нельзя отменить.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _deleteSingleMessage(msg);
    }
  }

  Future<void> _deleteSingleMessage(ChatMessage msg) async {
    if (!msg.isOwn) {
      _showError('Нельзя удалять сообщения собеседника');
      return;
    }
    final msgId = int.tryParse(msg.id);
    final chatIdToUse = _realChatId > 0 ? _realChatId : (int.tryParse(widget.chatId) ?? 0);
    debugPrint('🔵 [ChatScreen] _deleteSingleMessage: msg.id="${msg.id}" (parsed=$msgId), chatIdToUse=$chatIdToUse');
    
    _deletedMessageIds.add(msg.id);

    // Optimistic removal from UI
    final backupMsg = msg;
    final backupIndex = _messages.indexOf(msg);
    setState(() {
      _messages.removeWhere((m) => m.id == msg.id);
      _pinnedMessages.removeWhere((m) => m.id == msg.id);
    });

    // Remove from local database cache
    if (!kIsWeb) {
      try {
        await DbService.instance.deleteCachedMessage(chatIdToUse, msg.id);
      } catch (_) {}
    }
    if (msg.isPending) {
      OfflineService().removeMessageFromQueue(widget.chatId, msg.id);
    }

    if (msgId != null && chatIdToUse > 0) {
      try {
        await chatService.deleteMessage(chatIdToUse, msgId);
        debugPrint('🟢 [ChatScreen] Message $msgId deleted successfully');
        if (mounted) {
          AppNotifications.show(
            context,
            'Сообщение удалено',
            duration: const Duration(seconds: 2),
          );
        }
      } catch (e) {
        debugPrint('🔴 [ChatScreen] Error deleting single message: $e');
        _deletedMessageIds.remove(msg.id);
        if (mounted) {
          setState(() {
            if (backupIndex >= 0 && backupIndex <= _messages.length) {
              _messages.insert(backupIndex, backupMsg);
            } else {
              _messages.add(backupMsg);
            }
          });
          _showError('Не удалось удалить сообщение: $e');
        }
      }
    } else {
      debugPrint('⚠️ [ChatScreen] msgId is null or chatIdToUse <= 0, skipping API delete');
    }
  }

  Widget _buildChatWallpaper({
    required String wallpaperUrl,
    required bool isDark,
    required ChatThemePreset activePreset,
  }) {
    if (wallpaperUrl.isEmpty) {
      return TelegramDoodlePattern(
        backgroundColor: isDark
            ? activePreset.backgroundColor
            : activePreset.lightBackgroundColor,
        doodleColor: isDark ? Colors.white : const Color(0xFF334155),
        opacity: isDark ? 0.08 : 0.09,
      );
    }

    if (wallpaperUrl.startsWith('color:#')) {
      final color =
          _parseColor(wallpaperUrl.replaceFirst('color:', '')) ?? Colors.transparent;
      return Container(color: color);
    }

    if (wallpaperUrl.startsWith('data:image')) {
      try {
        final base64Str = wallpaperUrl.split(',').last;
        final bytes = base64Decode(base64Str);
        return Image.memory(bytes, fit: BoxFit.cover);
      } catch (_) {}
    }

    if (!kIsWeb &&
        (wallpaperUrl.startsWith('/') ||
            wallpaperUrl.startsWith('file://') ||
            wallpaperUrl.contains(':\\'))) {
      try {
        final clean = wallpaperUrl.replaceFirst('file://', '');
        final file = File(clean);
        if (file.existsSync()) {
          return Image.file(file, fit: BoxFit.cover);
        }
      } catch (_) {}
    }

    final cached = AuthImage.getCachedBytes(wallpaperUrl);
    if (cached != null) {
      return Image.memory(cached, fit: BoxFit.cover);
    }

    return AuthImage(
      url: wallpaperUrl,
      fit: BoxFit.cover,
    );
  }

  Widget _buildAppBarHeader() {
    final screenWidth = MediaQuery.of(context).size.width;
    final isWebOrDesktop = (kIsWeb && screenWidth > 600) || screenWidth >= 900;

    if (isWebOrDesktop) {
      return _buildAppBarHeaderContent();
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: _buildAppBarHeaderContent(),
      ),
    );
  }

  Widget _buildAppBarHeaderContent() {
    if (_isSelectionMode) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white),
            tooltip: 'Отменить выбор',
            onPressed: _exitSelectionMode,
          ),
          Expanded(
            child: Text(
              '${_selectedMessages.length} выбрано',
              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        IconButton(
          icon: const Icon(Icons.arrow_back_ios, color: Colors.white, size: 18),
          tooltip: 'Назад',
          onPressed: () => Navigator.pop(context),
        ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _openSharedMedia,
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: Colors.white24,
                  child: Text(
                    _chatTitle.isNotEmpty ? _chatTitle[0].toUpperCase() : 'Ч',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        _chatTitle,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        _activeTypers.isNotEmpty
                            ? _typingDisplayText
                            : 'показать материалы',
                        style: const TextStyle(fontSize: 11, color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        IconButton(
          icon: Icon(_isSearching ? Icons.close : Icons.search, color: Colors.white),
          tooltip: _isSearching ? 'Закрыть поиск' : 'Поиск',
          onPressed: () {
            if (_isSearching) {
              _stopSearch();
            } else {
              _startSearch();
            }
          },
        ),
        IconButton(
          icon: const Icon(Icons.settings, color: Colors.white),
          tooltip: 'Настройки чата',
          onPressed: _openChatSettings,
        ),
      ],
    );
  }

  Widget _buildSearchField(ThemeData theme) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              onChanged: _onSearchChanged,
              style: TextStyle(
                color: theme.colorScheme.onSurface,
                fontSize: 14,
              ),
              decoration: InputDecoration(
                hintText: 'Поиск по сообщениям...',
                hintStyle: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 14,
                ),
                prefixIcon: Icon(
                  Icons.search,
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 24,
                ),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.close,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        onPressed: () {
                          _searchController.clear();
                          _onSearchChanged('');
                        },
                      )
                    : null,
                filled: true,
                fillColor: theme.colorScheme.surfaceContainerHighest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: theme.colorScheme.primary,
                    width: 1.5,
                  ),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.base,
                  vertical: AppSpacing.md,
                ),
              ),
            ),
          ),
          if (_matchingIndices.isNotEmpty) ...[
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '${_currentMatchIndex + 1}/${_matchingIndices.length}',
                style: TextStyle(
                  color: theme.colorScheme.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            IconButton(
              icon: Icon(Icons.keyboard_arrow_up, color: theme.colorScheme.onSurfaceVariant, size: 22),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: _prevMatch,
              tooltip: 'Предыдущее совпадение',
            ),
            IconButton(
              icon: Icon(Icons.keyboard_arrow_down, color: theme.colorScheme.onSurfaceVariant, size: 22),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: _nextMatch,
              tooltip: 'Следующее совпадение',
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_isLoading && _messages.isEmpty) {
      return GradientScaffold(
        appBarCustomHeader: _buildAppBarHeader(),
        currentNavIndex: 2,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return PopScope(
      canPop: !_isSearching && !_isSelectionMode && !_showEmojiPicker,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_showEmojiPicker) {
          setState(() => _showEmojiPicker = false);
          return;
        }
        if (_isSearching) {
          _stopSearch();
          return;
        }
        if (_isSelectionMode) {
          _exitSelectionMode();
          return;
        }
      },
      child: GradientScaffold(
        appBarCustomHeader: _buildAppBarHeader(),
        showBottomNavBar: true,
        currentNavIndex: 2,
        body: ResponsiveContainer(
          maxWidth: 600,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth >= 600;
              final messageMaxWidth = isDesktop ? 480.0 : MediaQuery.of(context).size.width * 0.85;
              final horizontalPadding = isDesktop ? 12.0 : 6.0;

              final wallpaperUrl = _chatSettings['wallpaper_url']?.toString() ?? '';
              final presetId = _chatSettings['theme_preset']?.toString() ??
                  PreferencesService.getChatThemePreset();
              final activePreset = ChatThemePreset.getById(presetId);
              final isDark = theme.brightness == Brightness.dark;
              final isCustomImage = wallpaperUrl.isNotEmpty && !wallpaperUrl.startsWith('color:#');

              return Stack(
                children: [
                  Positioned.fill(
                    child: _buildChatWallpaper(
                      wallpaperUrl: wallpaperUrl,
                      isDark: isDark,
                      activePreset: activePreset,
                    ),
                  ),
                  if (isCustomImage && isDark)
                    Positioned.fill(
                      child: Container(color: Colors.black.withValues(alpha: 0.20)),
                    ),
                  Column(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOut,
                        padding: _isSearching
                            ? const EdgeInsets.fromLTRB(AppSpacing.base, AppSpacing.sm, AppSpacing.base, AppSpacing.sm)
                            : EdgeInsets.zero,
                        child: _isSearching
                            ? _buildSearchField(theme)
                            : const SizedBox.shrink(),
                      ),
                      _buildPinnedMessagesBar(theme),
                    _buildServiceRequestBanner(theme),
                    Expanded(
                      child: ListView.builder(
                        // ignore: deprecated_member_use
                        cacheExtent: 250, reverse: true,
                        controller: _scrollController,
                        padding: EdgeInsets.symmetric(horizontal: horizontalPadding, vertical: 6.0),
                        itemCount: _messages.length,
                        itemBuilder: (context, index) {
                          final msg = _messages[index];
                          final key = _messageKeys.putIfAbsent(msg.id, () => GlobalKey());

                           return KeepAliveWrapper(
                             key: ValueKey(msg.id),
                             child: _isSelectionMode
                                 ? KeyedSubtree(
                                     key: key,
                                     child: _buildMessageBubble(msg, theme, messageMaxWidth),
                                   )
                                 : SwipeToReply(
                                     onReply: () {
                                       setState(() {
                                         _replyTo = msg;
                                         _editingMessage = null;
                                       });
                                       WidgetsBinding.instance.addPostFrameCallback((_) {
                                         if (mounted) {
                                           _focusMessageInput();
                                         }
                                       });
                                     },
                                     child: KeyedSubtree(
                                       key: key,
                                       child: _buildMessageBubble(msg, theme, messageMaxWidth),
                                     ),
                                   ),
                           );
                        },
                      ),
                    ),
                    if (_activeTypers.isNotEmpty)
                      BotTypingIndicator(
                        senderName: _botTypingName,
                        textOverride: _typingDisplayText,
                      ),
                     if (_isLoading)
                       const Padding(
                         padding: EdgeInsets.all(8.0),
                         child: Center(child: CircularProgressIndicator()),
                       ),
_buildSelectionActionBar(theme),
                      SafeArea(
                        key: const ValueKey('chat_input_safe_area'),
                        bottom: true,
                        top: false,
                        left: false,
                        right: false,
                        child: _buildInputArea(theme, horizontalPadding),
                      ),
                   ],
                ),
                if (_showScrollToBottom)
                  Positioned(
                    bottom: 76,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GestureDetector(
                        onTap: () {
                          _scrollController.animateTo(
                            0.0,
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut,
                          );
                          setState(() {
                            _unreadMessagesCount = 0;
                          });
                        },
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surface,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.2),
                                blurRadius: 8,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Icon(Icons.keyboard_arrow_down, color: theme.colorScheme.primary, size: 28),
                              if (_unreadMessagesCount > 0)
                                Positioned(
                                  top: 0,
                                  right: 0,
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: const BoxDecoration(
                                      color: Colors.red,
                                      shape: BoxShape.circle,
                                    ),
                                    constraints: const BoxConstraints(
                                      minWidth: 16,
                                      minHeight: 16,
                                    ),
                                    child: Center(
                                      child: Text(
                                        '$_unreadMessagesCount',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 9,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ).animate().scale(duration: const Duration(milliseconds: 150)),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
  }

  Color? _parseColor(String? hexString) {
    if (hexString == null || hexString.isEmpty) return null;
    try {
      final hex = hexString.replaceFirst('#', '');
      return Color(int.parse('FF$hex', radix: 16));
    } catch (_) {
      return null;
    }
  }

  int? _extractAudioDurationSeconds(ChatAttachment att) {
    final match = RegExp(r'[_\-](\d+)s[_\-\.]').firstMatch(att.fileName);
    if (match != null) {
      final s = int.tryParse(match.group(1) ?? '');
      if (s != null && s > 0) return s;
    }
    if (!kIsWeb && att.localPath != null && File(att.localPath!).existsSync()) {
      return null;
    }
    if (att.fileSizeBytes != null && att.fileSizeBytes! > 0) {
      final estimate = (att.fileSizeBytes! / 4000).round();
      if (estimate > 0) return estimate;
    }
    return null;
  }

  bool _isImageAttachment(ChatAttachment att) => _inferAttachmentType(att) == 'image';

  bool _isAudioAttachment(ChatAttachment att) => _inferAttachmentType(att) == 'voice';

  bool _isVideoAttachment(ChatAttachment att) => _inferAttachmentType(att) == 'video';

  Widget _buildTimeRow(ChatMessage msg, Color timeColor, Color textColor) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (msg.isPending) ...[
          Padding(
            padding: const EdgeInsets.only(right: 3),
            child: Text(
              'Ожидает отправки',
              style: TextStyle(
                fontSize: 10,
                color: timeColor,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ] else if (msg.isEdited) ...[
          Padding(
            padding: const EdgeInsets.only(right: 3),
            child: Text(
              'отредактировано',
              style: TextStyle(
                fontSize: 10,
                color: timeColor,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
        Text(
          msg.time,
          style: TextStyle(
            fontSize: 11,
            color: timeColor,
            fontWeight: FontWeight.w400,
          ),
        ),
        if (msg.isOwn) ...[
          const SizedBox(width: 3),
          Icon(
            msg.isPending
                ? Icons.access_time
                : (msg.isRead ? Icons.done_all : Icons.done),
            size: 13,
            color: msg.isPending
                ? timeColor
                : (msg.isRead ? (textColor == Colors.white ? Colors.cyanAccent : Colors.blue) : timeColor),
          ),
        ],
      ],
    );
  }

  Widget _buildFileAttachmentCard(ChatAttachment att, ChatMessage msg, ThemeData theme, Color textColor, Color iconColor, Color timeColor) {
    final isMobile = !kIsWeb;
    final ext = att.fileName.contains('.') ? att.fileName.split('.').last.toUpperCase() : 'FILE';
    final sizeStr = att.fileSizeBytes != null && att.fileSizeBytes! > 0
        ? (att.fileSizeBytes! < 1024 * 1024
            ? '${(att.fileSizeBytes! / 1024).toStringAsFixed(1).replaceAll('.', ',')} KB'
            : '${(att.fileSizeBytes! / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} MB')
        : (att.localPath != null && !kIsWeb && File(att.localPath!).existsSync()
            ? '${(File(att.localPath!).lengthSync() / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} MB'
            : 'Файл');
    final subtitle = '$sizeStr $ext';
    final taskKey = 'chat_${att.fileUrl ?? att.fileName}';

    return ValueListenableBuilder<List<DownloadTask>>(
      valueListenable: DownloadManager.instance.tasksNotifier,
      builder: (context, _, __) {
        final isDownloading = DownloadManager.instance.isKeyDownloading(taskKey);
        final isQueued = DownloadManager.instance.isKeyQueued(taskKey);
        final currentTask = DownloadManager.instance.currentTaskNotifier.value;
        final pct = (isDownloading &&
                currentTask != null &&
                currentTask.taskKey == taskKey &&
                currentTask.progress > 0)
            ? (currentTask.progress * 100).toInt()
            : null;
        final displaySubtitle = isDownloading
            ? (pct != null ? 'Загрузка $pct%...' : 'Загрузка...')
            : isQueued
                ? 'В очереди...'
                : subtitle;

        return GestureDetector(
          onTap: () => (isDownloading || isQueued)
              ? DownloadManager.instance.expand()
              : _downloadFile(att),
          child: ConstrainedBox(
            constraints: isMobile
                ? const BoxConstraints(minWidth: 150, maxWidth: 210)
                : const BoxConstraints(minWidth: 210, maxWidth: 260),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: isMobile ? 1 : 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: isMobile ? 34 : 40,
                    height: isMobile ? 34 : 40,
                    decoration: BoxDecoration(
                      color: msg.isOwn || theme.brightness == Brightness.dark
                          ? Colors.white
                          : theme.colorScheme.primary.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: isDownloading
                        ? Padding(
                            padding: const EdgeInsets.all(9),
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              value: (currentTask?.taskKey == taskKey &&
                                      (currentTask?.progress ?? 0) > 0)
                                  ? currentTask!.progress
                                  : null,
                              valueColor: AlwaysStoppedAnimation<Color>(iconColor),
                            ),
                          )
                        : Icon(
                            isQueued
                                ? Icons.hourglass_top_rounded
                                : Icons.insert_drive_file_rounded,
                            color: iconColor,
                            size: isMobile ? 18 : 22,
                          ),
                  ),
                  SizedBox(width: isMobile ? 7 : 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          att.fileName,
                          style: TextStyle(
                            color: textColor,
                            fontWeight: FontWeight.bold,
                            fontSize: isMobile ? 12 : 13,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Text(
                                displaySubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: textColor.withValues(alpha: 0.75),
                                  fontSize: isMobile ? 10 : 11,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                            ),
                            if (msg.text.trim().isEmpty) ...[
                              const SizedBox(width: 4),
                              _buildTimeRow(msg, timeColor, textColor),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildMessageBubble(ChatMessage msg, ThemeData theme, double maxWidth) {
    final isHighlighted = msg.id == _highlightedMessageId;
    final isSelected = _selectedMessages.contains(msg.id);
    final customOwnColor = _parseColor(_chatSettings['own_bubble_color']);
    final customOtherColor = _parseColor(_chatSettings['other_bubble_color']);
    final customBotColor = _parseColor(_chatSettings['bot_bubble_color']);
    final customBotTextColor = _parseColor(_chatSettings['bot_text_color']);

    final myNameColorHex = _chatSettings['name_color']?.toString() ??
        PreferencesService.getNameColor();
    final myNameColor = ChatNameColor.parse(myNameColorHex);
    late final Color senderNameColor;

    final presetId = _chatSettings['theme_preset']?.toString() ??
        PreferencesService.getChatThemePreset();
    final activePreset = ChatThemePreset.getById(presetId);

    final isDark = theme.brightness == Brightness.dark;
    final isBot = !msg.isOwn && (msg.senderId == null || msg.senderId == 0);
    final isMobileApp = !kIsWeb;

    // В мобильной версии приложения картинки и фото увеличены на 30% относительно прежних 50% (~65% от ширины)
    final double imageMaxWidth = isMobileApp
        ? (maxWidth * 0.65).clamp(180.0, 260.0)
        : maxWidth;
    final double imageMaxHeight = isMobileApp ? 340.0 : 500.0;

    Color rawBubbleColor;
    if (msg.isOwn) {
      rawBubbleColor = msg.isPending
          ? Colors.grey.shade500
          : (customOwnColor ?? activePreset.ownBubbleGradient[0]);
    } else if (isDark) {
      rawBubbleColor = isBot
          ? (customBotColor ?? const Color(0xFF262C3A))
          : (customOtherColor ?? activePreset.otherBubbleColor);
    } else {
      // Светлая тема: оператор и бот ВСЕГДА на светлом пузыре!
      rawBubbleColor = isBot
          ? Colors.white
          : (activePreset.otherBubbleColorLight.computeLuminance() > 0.55
              ? activePreset.otherBubbleColorLight
              : Colors.white);
    }

    final textColor = msg.isOwn
        ? Colors.white
        : (isBot && customBotTextColor != null
            ? customBotTextColor
            : (rawBubbleColor.computeLuminance() > 0.55
                ? Colors.black87
                : Colors.white));
    senderNameColor = ChatNameColor.resolveContrastColor(
      myNameColor,
      rawBubbleColor,
    );
    final timeColor = textColor.withValues(alpha: 0.65);

    final double bubbleRadius = (_chatSettings['bubble_radius'] is num
        ? (_chatSettings['bubble_radius'] as num).toDouble()
        : double.tryParse(_chatSettings['bubble_radius']?.toString() ?? '')) ??
        PreferencesService.getBubbleRadius();
    final double smallRadius = (bubbleRadius * 0.25).clamp(2.0, 6.0);

    final bubbleBorderRadius = BorderRadius.only(
      topLeft: Radius.circular(bubbleRadius),
      topRight: Radius.circular(bubbleRadius),
      bottomLeft: Radius.circular(msg.isOwn ? bubbleRadius : smallRadius),
      bottomRight: Radius.circular(msg.isOwn ? smallRadius : bubbleRadius),
    );

    final Border? bubbleBorder = isSelected
        ? Border.all(color: theme.colorScheme.primary, width: 2.0)
        : (isHighlighted
            ? Border.all(color: msg.isOwn ? Colors.white : theme.colorScheme.primary, width: 2.0)
            : (!isDark && !msg.isOwn
                ? Border.all(color: Colors.black.withValues(alpha: 0.05), width: 0.5)
                : null));

    final List<BoxShadow> bubbleShadows = [
      BoxShadow(
        color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.08),
        blurRadius: 4,
        offset: const Offset(0, 1.5),
      ),
    ];

    Gradient? bubbleGradient;
    Color? bubbleBgColor;

    if (isSelected) {
      bubbleBgColor = msg.isOwn
          ? (customOwnColor ?? activePreset.ownBubbleGradient[0]).withValues(alpha: 0.8)
          : theme.colorScheme.primary.withValues(alpha: 0.4);
    } else if (isHighlighted) {
      bubbleBgColor = rawBubbleColor.withValues(alpha: 0.8);
    } else if (msg.isOwn) {
      if (msg.isPending) {
        bubbleBgColor = Colors.grey.shade600;
      } else if (customOwnColor != null) {
        bubbleBgColor = customOwnColor;
      } else {
        final colors = activePreset.ownBubbleGradient;
        if (colors.length > 1) {
          bubbleGradient = LinearGradient(
            colors: colors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          );
        } else {
          bubbleBgColor = colors[0];
        }
      }
    } else {
      bubbleBgColor = rawBubbleColor;
    }

    final isOnlyImages = msg.attachments.isNotEmpty &&
        msg.attachments.every((a) => _isImageAttachment(a)) &&
        msg.text.trim().isEmpty &&
        msg.replyTo == null &&
        msg.voiceUrl == null &&
        msg.voicePath == null;

    if (isOnlyImages) {
      return RepaintBoundary(
        child: Align(
          alignment: msg.isOwn ? Alignment.centerRight : Alignment.centerLeft,
          child: GestureDetector(
            onTap: () {
              if (_isSelectionMode) {
                _toggleMessageSelection(msg.id);
              } else {
                _onMessageAction(msg);
              }
            },
            onLongPress: () {
              if (msg.isPending) {
                _showCancelPendingDialog(msg);
              } else if (_isSelectionMode) {
                _toggleMessageSelection(msg.id);
              } else {
                _onMessageAction(msg);
              }
            },
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: imageMaxWidth),
              child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  borderRadius: bubbleBorderRadius,
                  boxShadow: bubbleShadows,
                  border: bubbleBorder,
                ),
                child: ClipRRect(
                  borderRadius: bubbleBorderRadius,
                  child: Stack(
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: msg.attachments.map((att) {
                          final heroTag = 'image_${msg.id}_${att.fileName}';
                          return ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: imageMaxWidth,
                              maxHeight: imageMaxHeight,
                            ),
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _openFullscreenImage(att, heroTag, msg),
                                child: Hero(
                                  tag: heroTag,
                                  flightShuttleBuilder: (flightContext, animation, flightDirection, fromHeroContext, toHeroContext) {
                                    if (FullscreenImageViewer.skipHeroAnimation) {
                                      return const SizedBox.shrink();
                                    }
                                    final Hero hero = flightDirection == HeroFlightDirection.push
                                        ? (toHeroContext.widget as Hero)
                                        : (fromHeroContext.widget as Hero);
                                    return AnimatedBuilder(
                                      animation: animation,
                                      builder: (context, child) {
                                        final radius = flightDirection == HeroFlightDirection.push
                                            ? (1.0 - animation.value) * 12.0
                                            : animation.value * 12.0;
                                        return ClipRRect(
                                          borderRadius: BorderRadius.circular(radius),
                                          child: hero.child,
                                        );
                                      },
                                    );
                                  },
                                  child: (!kIsWeb && att.localPath != null && File(att.localPath!).existsSync())
                                      ? Image.file(
                                          File(att.localPath!),
                                          fit: BoxFit.cover,
                                          width: isMobileApp ? imageMaxWidth : null,
                                        )
                                      : IgnorePointer(
                                          ignoring: kIsWeb,
                                          child: AuthImage(
                                            url: att.fileUrl ?? '',
                                            fit: BoxFit.cover,
                                            width: isMobileApp ? imageMaxWidth : null,
                                          ),
                                        ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      Positioned(
                        bottom: 6,
                        right: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.50),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (msg.isEdited)
                                const Padding(
                                  padding: EdgeInsets.only(right: 3),
                                  child: Text(
                                    'отредактировано',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.white,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                ),
                              Text(
                                msg.time,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                              if (msg.isOwn) ...[
                                const SizedBox(width: 3),
                                Icon(
                                  msg.isPending
                                      ? Icons.access_time
                                      : (msg.isRead ? Icons.done_all : Icons.done),
                                  size: 13,
                                  color: Colors.white,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      if (msg.isPending)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      if (isSelected)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: const BoxDecoration(
                              color: Color(0xFF054582),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.check,
                              color: Colors.white,
                              size: 16,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: Align(
        alignment: msg.isOwn ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          onTap: () {
            if (_isSelectionMode) {
              _toggleMessageSelection(msg.id);
            } else {
              _onMessageAction(msg);
            }
          },
          onLongPress: () {
            if (msg.isPending) {
              _showCancelPendingDialog(msg);
            } else if (_isSelectionMode) {
              _toggleMessageSelection(msg.id);
            } else {
              _onMessageAction(msg);
            }
          },
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Container(
              margin: const EdgeInsets.only(bottom: 4),
              padding: msg.text.trim().isEmpty
                  ? const EdgeInsets.symmetric(horizontal: 6, vertical: 5)
                  : const EdgeInsets.fromLTRB(8, 5, 8, 5),
              decoration: BoxDecoration(
                borderRadius: bubbleBorderRadius,
                boxShadow: bubbleShadows,
                border: bubbleBorder,
                gradient: bubbleGradient,
                color: bubbleBgColor,
              ),
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!msg.isOwn)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            msg.displaySenderName,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: senderNameColor,
                            ),
                          ),
                        ),
                        if (msg.replyTo != null)
                          GestureDetector(
                            onTap: () => _scrollToMessage(msg.replyTo!.id),
                            child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: msg.isOwn 
                              ? Colors.white.withValues(alpha: 0.08) 
                              : theme.colorScheme.primary.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(6),
                          border: Border(
                            left: BorderSide(
                              color: msg.isOwn ? Colors.white70 : theme.colorScheme.primary,
                              width: 3,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              msg.replyTo!.isOwn ? 'Вы' : msg.replyTo!.displaySenderName,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 11,
                                color: msg.isOwn ? Colors.white : theme.colorScheme.primary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              msg.replyTo!.text.isNotEmpty
                                  ? stripMarkdownForPreview(msg.replyTo!.text)
                                  : (msg.replyTo!.attachments.any((a) => a.isLocation)
                                      ? '📍 Геолокация'
                                      : 'Вложение'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: msg.isOwn ? Colors.white70 : theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  
                  if (msg.attachments.isNotEmpty)
                    ...msg.attachments.map((att) {
                      final attType = _inferAttachmentType(att);
                      final isImage = attType == 'image';
                      final isAudio = attType == 'voice';
                      final isVideo = attType == 'video';

                      if (isImage) {
                        final heroTag = 'image_${msg.id}_${att.fileName}';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: imageMaxWidth,
                              maxHeight: imageMaxHeight,
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => _openFullscreenImage(att, heroTag, msg),
                                  child: Stack(
                                    children: [
                                      Hero(
                                        tag: heroTag,
                                        flightShuttleBuilder: (flightContext, animation, flightDirection, fromHeroContext, toHeroContext) {
                                          if (FullscreenImageViewer.skipHeroAnimation) {
                                            return const SizedBox.shrink();
                                          }
                                          final Hero hero = flightDirection == HeroFlightDirection.push
                                              ? (toHeroContext.widget as Hero)
                                              : (fromHeroContext.widget as Hero);
                                          return AnimatedBuilder(
                                            animation: animation,
                                            builder: (context, child) {
                                              final radius = flightDirection == HeroFlightDirection.push
                                                  ? (1.0 - animation.value) * 12.0
                                                  : animation.value * 12.0;
                                              return ClipRRect(
                                                borderRadius: BorderRadius.circular(radius),
                                                child: hero.child,
                                              );
                                            },
                                          );
                                        },
                                        child: (!kIsWeb && att.localPath != null && File(att.localPath!).existsSync())
                                            ? Image.file(
                                                File(att.localPath!),
                                                fit: BoxFit.cover,
                                                width: isMobileApp ? imageMaxWidth : null,
                                              )
                                            : IgnorePointer(
                                                ignoring: kIsWeb,
                                                child: AuthImage(
                                                  url: att.fileUrl ?? '',
                                                  fit: BoxFit.cover,
                                                  width: isMobileApp ? imageMaxWidth : null,
                                                ),
                                              ),
                                      ),
                                      Positioned.fill(
                                        child: Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            onTap: () => _openFullscreenImage(att, heroTag, msg),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      } else if (isAudio) {
                        final durationSec = _extractAudioDurationSeconds(att);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: VoiceMessagePlayer(
                            key: ValueKey('voice_${msg.id}_${att.fileUrl ?? att.localPath ?? att.fileName}'),
                            voiceUrl: att.fileUrl,
                            voicePath: att.localPath,
                            isOwn: msg.isOwn,
                            initialDuration: durationSec != null ? Duration(seconds: durationSec) : null,
                            trailingBottom: msg.text.trim().isEmpty ? _buildTimeRow(msg, timeColor, textColor) : null,
                            initialTranscription: msg.transcription,
                            onDownload: () => _downloadFile(att),
                            onGetLocalAudio: () async {
                              if (att.fileUrl == null || kIsWeb) return null;
                              try {
                                final bytes = await uploadService.downloadFile(att.fileUrl!);
                                final dir = await getTemporaryDirectory();
                                final file = File('${dir.path}/temp_${att.fileName}');
                                await file.writeAsBytes(bytes);
                                return file.path;
                              } catch (e) {
                                _showError('Ошибка загрузки аудио: $e');
                                return null;
                              }
                            },
                            onTranscribe: () => _transcribeVoiceForMessage(msg, att.fileUrl),
                          ),
                        );
                      } else if (isVideo) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: ChatVideoBubble(
                            videoUrl: att.fileUrl,
                            localPath: att.localPath,
                            fileName: att.fileName,
                            isOwn: msg.isOwn,
                            onDownload: () => _downloadFile(att),
                          ),
                        );
                      } else if (att.isLocation) {
                        final lat = att.latitude ?? 0.0;
                        final lon = att.longitude ?? 0.0;
                        final coordsText = '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';
                        final fileIconColor = msg.isOwn
                            ? (activePreset.ownBubbleGradient[0])
                            : theme.colorScheme.primary;
                        return InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => _openMapLocation(lat, lon),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 1),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: msg.isOwn || theme.brightness == Brightness.dark
                                            ? Colors.white
                                            : theme.colorScheme.primary.withValues(alpha: 0.12),
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(
                                        Icons.location_on_rounded,
                                        color: fileIconColor,
                                        size: 22,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Геопозиция',
                                          style: TextStyle(
                                            color: textColor,
                                            fontWeight: FontWeight.bold,
                                            fontSize: 13,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          coordsText,
                                          style: TextStyle(
                                            color: textColor.withValues(alpha: 0.75),
                                            fontSize: 11,
                                            fontFamily: 'monospace',
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
                                      decoration: BoxDecoration(
                                        color: msg.isOwn || theme.brightness == Brightness.dark
                                            ? Colors.white.withValues(alpha: 0.18)
                                            : Colors.black.withValues(alpha: 0.06),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.map_outlined,
                                            size: 13,
                                            color: textColor,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Открыть на карте',
                                            style: TextStyle(
                                              color: textColor,
                                              fontWeight: FontWeight.w600,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (msg.text.trim().isEmpty) ...[
                                      const SizedBox(width: 8),
                                      _buildTimeRow(msg, timeColor, textColor),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      } else {
                        final fileIconColor = msg.isOwn
                            ? (activePreset.ownBubbleGradient[0])
                            : theme.colorScheme.primary;
                        return _buildFileAttachmentCard(att, msg, theme, textColor, fileIconColor, timeColor);
                      }
                    }),

                  if ((msg.voiceUrl != null || msg.voicePath != null) &&
                      !msg.attachments.any(_isAudioAttachment))
                    VoiceMessagePlayer(
                      voiceUrl: msg.voiceUrl,
                      voicePath: msg.voicePath,
                      isOwn: msg.isOwn,
                      initialDuration: msg.voiceUrl != null && _extractAudioDurationSeconds(ChatAttachment(fileName: msg.voiceUrl!)) != null
                          ? Duration(seconds: _extractAudioDurationSeconds(ChatAttachment(fileName: msg.voiceUrl!))!)
                          : null,
                      trailingBottom: msg.text.trim().isEmpty ? _buildTimeRow(msg, timeColor, textColor) : null,
                      initialTranscription: msg.transcription,
                      onGetLocalAudio: () async {
                        if (msg.voiceUrl == null || kIsWeb) return null;
                        try {
                          final bytes = await uploadService.downloadFile(msg.voiceUrl!);
                          final dir = await getTemporaryDirectory();
                          final file = File('${dir.path}/temp_voice_${msg.id}.m4a');
                          await file.writeAsBytes(bytes);
                          return file.path;
                        } catch (e) {
                          _showError('Ошибка загрузки аудио: $e');
                          return null;
                        }
                      },
                      onTranscribe: () => _transcribeVoiceForMessage(msg, msg.voiceUrl),
                    ),

                  if (msg.text.isNotEmpty)
                    if (MarkdownMessageText.hasBlockStructure(msg.text))
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildMessageTextWithLinks(msg.text, msg.isOwn, theme, textColor),
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerRight,
                            child: _buildTimeRow(msg, timeColor, textColor),
                          ),
                        ],
                      )
                    else
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        spacing: 8,
                        runSpacing: 2,
                        children: [
                          _buildMessageTextWithLinks(msg.text, msg.isOwn, theme, textColor),
                          _buildTimeRow(msg, timeColor, textColor),
                        ],
                      )
                  else if (!msg.attachments.any((a) => !a.isLocation && !_isImageAttachment(a) && !_isVideoAttachment(a)) &&
                           !msg.attachments.any((a) => a.isLocation) &&
                           msg.voiceUrl == null &&
                           msg.voicePath == null)
                    Align(
                      alignment: Alignment.centerRight,
                      child: _buildTimeRow(msg, timeColor, textColor),
                    ),

                  if (msg.reactions.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 2),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: msg.reactions.entries.map((entry) {
                          final emoji = entry.key;
                          final count = entry.value;
                          final isMyReaction = _myReactions[msg.id]?.contains(emoji) ?? false;
                          
                          return GestureDetector(
                            onTap: () => _toggleReaction(msg, emoji),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: isMyReaction 
                                    ? (msg.isOwn ? Colors.white.withValues(alpha: 0.25) : theme.colorScheme.primary.withValues(alpha: 0.2))
                                    : (msg.isOwn ? Colors.white.withValues(alpha: 0.12) : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5)),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isMyReaction 
                                      ? (msg.isOwn ? Colors.white : theme.colorScheme.primary) 
                                      : Colors.transparent,
                                  width: 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(emoji, style: const TextStyle(fontSize: 13)),
                                  const SizedBox(width: 4),
                                  Text(
                                    '$count',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: textColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    ],
                  ),
                  // Индикатор ожидания для pending-сообщений
                  if (msg.isPending)
                    Positioned(
                      top: 4,
                      right: msg.isOwn ? 4 : null,
                      left: msg.isOwn ? null : 4,
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: timeColor,
                        ),
                      ),
                    ),
                  if (isSelected)
                    Positioned(
                      top: 4,
                      left: msg.isOwn ? null : 4,
                      right: msg.isOwn ? 4 : null,
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: const BoxDecoration(
                          color: Color(0xFF054582),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

   Widget _buildSelectionActionBar(ThemeData theme) {
     if (!_isSelectionMode || _selectedMessages.isEmpty) return const SizedBox.shrink();
     return Container(
       width: double.infinity,
       padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
       decoration: BoxDecoration(
         color: theme.colorScheme.surfaceContainerHighest,
         border: Border(top: BorderSide(color: theme.colorScheme.outline.withValues(alpha: 0.2))),
       ),
       child: Row(
         children: [
           Text(
             '${_selectedMessages.length} выбрано',
             style: TextStyle(
               fontSize: 14,
               fontWeight: FontWeight.w600,
               color: theme.colorScheme.onSurface,
             ),
           ),
const Spacer(),
            TextButton(
              onPressed: _exitSelectionMode,
              child: Text(
                'Отмена',
                style: TextStyle(
                  fontSize: 13,
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              icon: const Icon(Icons.delete, color: Colors.red),
              onPressed: _deleteSelectedMessages,
              tooltip: 'Удалить выбранные',
            ),
         ],
       ),
     );
   }

  Widget _buildInputArea(ThemeData theme, double padding) {
    if (_isChatArchived) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          border: Border(
            top: BorderSide(color: theme.colorScheme.outline.withValues(alpha: 0.15)),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.archive_outlined, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Этот чат перенесен в архив и доступен только для чтения',
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      );
    }

    final presetId = _chatSettings['theme_preset']?.toString() ??
        PreferencesService.getChatThemePreset();
    final activePreset = ChatThemePreset.getById(presetId);
    final customOwnColor = _parseColor(_chatSettings['own_bubble_color']);
    final sendBtnColor = customOwnColor ?? activePreset.ownBubbleGradient[0];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ValueListenableBuilder<bool>(
          key: const ValueKey('chat_offline_banner'),
          valueListenable: NetworkService.isOnlineNotifier,
          builder: (context, isOnline, child) {
            if (isOnline) return const SizedBox.shrink();
            return Container(
              color: Colors.orange.shade100,
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 16),
              child: Row(
                children: [
                  Icon(Icons.wifi_off, size: 14, color: Colors.orange.shade800),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Нет интернета. Сообщения будут отправлены при восстановлении связи.',
                      style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        if (_replyTo != null || _editingMessage != null)
          Container(
            key: const ValueKey('chat_reply_edit_banner'),
            padding: EdgeInsets.symmetric(horizontal: padding, vertical: 8),
            color: theme.colorScheme.surfaceContainerHighest,
            child: Row(
              children: [
                Icon(
                  _editingMessage != null ? Icons.edit : Icons.reply,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _editingMessage != null ? 'Редактирование' : 'В ответ на',
                        style: TextStyle(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        _editingMessage != null
                            ? _editingMessage!.text
                            : (_replyTo != null && _replyTo!.text.isNotEmpty
                                ? stripMarkdownForPreview(_replyTo!.text)
                                : 'Медиа'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    setState(() {
                      _replyTo = null;
                      _editingMessage = null;
                      _messageController.clear();
                    });
                  },
                ),
              ],
            ),
          ),
        Container(
          key: const ValueKey('chat_input_bar'),
          padding: EdgeInsets.symmetric(horizontal: padding, vertical: 8),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            boxShadow: [
              BoxShadow(
                color: theme.colorScheme.primary.withValues(alpha: 0.08),
                blurRadius: 10,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: _isRecording
              ? Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: const BoxDecoration(
                                color: Colors.red,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _formatRecordDuration(_recordDurationSeconds),
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                            ),
                            const SizedBox(width: 16),
                            GestureDetector(
                              onTap: _cancelRecording,
                              child: Text(
                                'ОТМЕНА',
                                style: TextStyle(
                                  color: sendBtnColor,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: sendBtnColor,
                        shape: BoxShape.circle,
                      ),
                      child: IconButton(
                        icon: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 24),
                        onPressed: _isSendingVoice ? null : _stopAndSendRecording,
                      ),
                    ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Container(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            if (kIsWeb)
                              IconButton(
                                icon: Icon(
                                  _showEmojiPicker ? Icons.keyboard_alt_outlined : Icons.sentiment_satisfied_alt_outlined,
                                  color: theme.colorScheme.onSurfaceVariant,
                                  size: 24,
                                ),
                                onPressed: () {
                                  setState(() {
                                    _showEmojiPicker = !_showEmojiPicker;
                                    if (_showEmojiPicker) {
                                      _focusNode.unfocus();
                                    } else {
                                      _focusMessageInput();
                                    }
                                  });
                                },
                              )
                            else
                              const SizedBox(width: 14),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Listener(
                                  onPointerDown: (_) {
                                    if (!_focusNode.canRequestFocus) {
                                      _focusNode.canRequestFocus = true;
                                    }
                                  },
                                  child: TextField(
                                    controller: _messageController,
                                    focusNode: _focusNode,
                                    minLines: 1,
                                    maxLines: 5,
                                    maxLength: 4000,
                                    buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                                    keyboardType: TextInputType.multiline,
                                    onChanged: (val) {
                                      setState(() {});
                                      _notifyTyping(val.trim().isNotEmpty);
                                    },
                                    contentInsertionConfiguration: ContentInsertionConfiguration(
                                      allowedMimeTypes: const <String>[
                                        'image/png',
                                        'image/jpeg',
                                        'image/jpg',
                                        'image/gif',
                                        'image/webp',
                                      ],
                                      onContentInserted: (KeyboardInsertedContent data) async {
                                        if (data.data != null) {
                                          _handlePastedAttachment(
                                            data.data!,
                                            'keyboard_image_${DateTime.now().millisecondsSinceEpoch}.png',
                                            data.mimeType,
                                          );
                                        }
                                      },
                                    ),
                                    contextMenuBuilder: (context, editableTextState) {
                                      final List<ContextMenuButtonItem> buttonItems =
                                          editableTextState.contextMenuButtonItems;
                                      if (kIsWeb) {
                                        return AdaptiveTextSelectionToolbar.buttonItems(
                                          anchors: editableTextState.contextMenuAnchors,
                                          buttonItems: buttonItems,
                                        );
                                      }
                                      return FutureBuilder<Map<String, dynamic>?>(
                                        future: MobileClipboardHelper.getClipboardImage(),
                                        builder: (context, snapshot) {
                                          final imageInfo = snapshot.data;
                                          final items = List<ContextMenuButtonItem>.from(buttonItems);
                                          if (imageInfo != null) {
                                            items.insert(
                                              0,
                                              ContextMenuButtonItem(
                                                label: 'Вставить изображение',
                                                onPressed: () {
                                                  ContextMenuController.removeAny();
                                                  _handlePastedAttachment(
                                                    imageInfo['bytes'] as Uint8List,
                                                    imageInfo['fileName'] as String,
                                                    imageInfo['mimeType'] as String,
                                                  );
                                                },
                                              ),
                                            );
                                          }
                                          return AdaptiveTextSelectionToolbar.buttonItems(
                                            anchors: editableTextState.contextMenuAnchors,
                                            buttonItems: items,
                                          );
                                        },
                                      );
                                    },
                                    decoration: InputDecoration(
                                      hintText: _isSendingBlockedByBot
                                          ? _typingDisplayText
                                          : '',
                                      border: InputBorder.none,
                                      isDense: true,
                                      contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                                    ),
                                    onSubmitted: (_) {
                                      if (!_isSendingBlockedByBot &&
                                          _messageController.text.trim().isNotEmpty) {
                                        _sendMessage();
                                      }
                                    },
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              icon: Icon(
                                Icons.attach_file,
                                color: _isSendingBlockedByBot
                                    ? theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35)
                                    : theme.colorScheme.onSurfaceVariant,
                                size: 24,
                              ),
                              onPressed: _isSendingBlockedByBot ? null : _pickAttachment,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_messageController.text.trim().isNotEmpty || _editingMessage != null)
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: _isSendingBlockedByBot
                              ? sendBtnColor.withValues(alpha: 0.45)
                              : sendBtnColor,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          icon: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 24),
                          onPressed: _isSendingBlockedByBot ? null : _sendMessage,
                        ),
                      )
                    else
                      GestureDetector(
                        onLongPressStart: (_) => _startRecording(),
                        onLongPressEnd: (_) {
                          if (!_isRecordLocked && _isRecording) {
                            HapticFeedback.mediumImpact();
                            setState(() {
                              _isRecordLocked = true;
                            });
                          }
                        },
                        onTap: () {
                          if (_guardBotTypingBeforeSend()) return;
                          AppNotifications.show(
                            context,
                            'Зажмите для записи голоса',
                            duration: const Duration(seconds: 2),
                          );
                        },
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: _isSendingBlockedByBot
                                ? sendBtnColor.withValues(alpha: 0.45)
                                : sendBtnColor,
                            shape: BoxShape.circle,
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.mic,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        if (kIsWeb && _showEmojiPicker)
          SizedBox(
            height: 290,
            child: IosEmojiPicker(
              onEmojiSelected: (emoji) {
                final currentText = _messageController.text;
                final selection = _messageController.selection;
                final start = selection.start >= 0 ? selection.start : currentText.length;
                final end = selection.end >= 0 ? selection.end : currentText.length;
                final newText = currentText.replaceRange(start, end, emoji);
                _messageController.value = TextEditingValue(
                  text: newText,
                  selection: TextSelection.collapsed(offset: start + emoji.length),
                );
                setState(() {});
              },
              onClose: () {
                setState(() => _showEmojiPicker = false);
              },
            ),
          ),
      ],
    );
  }

  Widget _buildServiceRequestBanner(ThemeData theme) {
    if (_chatDetail == null || _chatDetail!['chat_type'] != 'service_request') {
      return const SizedBox.shrink();
    }

    final reqId = _chatDetail!['service_request_id'];
    final reqType = _chatDetail!['service_request_type']?.toString() ?? '';
    final reqStatus = _chatDetail!['service_request_status']?.toString() ?? '';
    final reqDesc = _chatDetail!['service_request_description']?.toString() ?? '';
    
    final statusColor = _mapRequestStatusToColor(reqStatus);
    final statusText = _mapRequestStatusToText(reqStatus);
    final typeText = _mapRequestTypeToText(reqType);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.15)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.assignment, color: theme.colorScheme.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Заявка №$reqId ($typeText)',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: statusColor.withValues(alpha: 0.25)),
                ),
                child: Text(
                  statusText,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          if (reqDesc.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              reqDesc,
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: InkWell(
              onTap: () {
                Navigator.pushNamed(context, '/service-request-detail/$reqId');
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Подробнее о заявке',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    Icon(Icons.navigate_next, size: 14, color: theme.colorScheme.primary),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color _mapRequestStatusToColor(String status) {
    switch (status) {
      case 'open':
        return Colors.orange;
      case 'in_progress':
        return const Color(0xFF054582);
      case 'closed':
        return const Color(0xFF10B981);
      default:
        return Colors.grey;
    }
  }

  String _mapRequestStatusToText(String status) {
    switch (status) {
      case 'open':
        return 'Открыта';
      case 'in_progress':
        return 'В работе';
      case 'closed':
        return 'Закрыта';
      default:
        return status;
    }
  }

  String _getChatTypeName(String type, [Map<String, dynamic>? chat]) {
    switch (type) {
      case 'cabinet':
        return 'Шкаф управления';
      case 'support':
        return 'Общие вопросы';
      case 'notes':
        return 'Заметки';
      case 'project':
        return chat?['project_name']?.toString() ?? 'Проект';
      case 'service_request':
        final reqId = chat?['service_request_id'];
        final reqType = chat?['service_request_type']?.toString() ?? '';
        final typeText = _mapRequestTypeToText(reqType);
        return reqId != null ? 'Заявка №$reqId ($typeText)' : 'Заявка ($typeText)';
      default:
        return 'Чат';
    }
  }

  String _mapRequestTypeToText(String type) {
    switch (type) {
      case 'repair':
        return 'Ремонт';
      case 'diagnostics':
        return 'Диагностика';
      case 'remote_adjustment':
        return 'Наладка удалённо';
      case 'onsite_adjustment':
        return 'Наладка с выездом';
      case 'maintenance':
        return 'Обслуживание';
      case 'inspection':
        return 'Проверка';
      default:
        return type;
    }
  }
}

class SwipeToReply extends StatefulWidget {
  final Widget child;
  final VoidCallback onReply;

  const SwipeToReply({
    super.key,
    required this.child,
    required this.onReply,
  });

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  double _dragOffset = 0.0;
  double _dragStartOffset = 0.0;
  bool _thresholdReached = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
    );
    _controller.addListener(() {
      setState(() {
        _dragOffset = (1.0 - _controller.value) * _dragStartOffset;
      });
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    setState(() {
      _dragOffset += details.primaryDelta!;
      if (_dragOffset > 0) _dragOffset = 0;
      if (_dragOffset < -80.0) {
        _dragOffset = -80.0;
      }

      if (_dragOffset <= -50.0) {
        if (!_thresholdReached) {
          _thresholdReached = true;
          HapticFeedback.lightImpact();
        }
      } else {
        _thresholdReached = false;
      }
    });
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (_thresholdReached) {
      widget.onReply();
    }
    _dragStartOffset = _dragOffset;
    _controller.forward(from: 0.0).then((_) {
      setState(() {
        _dragOffset = 0.0;
        _thresholdReached = false;
      });
    });
  }

  void _onHorizontalDragCancel() {
    _dragStartOffset = _dragOffset;
    _controller.forward(from: 0.0).then((_) {
      setState(() {
        _dragOffset = 0.0;
        _thresholdReached = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 16.0),
              child: AnimatedScale(
                scale: _thresholdReached ? 1.15 : 0.85,
                duration: const Duration(milliseconds: 150),
                child: AnimatedOpacity(
                  opacity: _dragOffset < -15.0 ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 100),
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.reply,
                      color: theme.colorScheme.primary,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Transform.translate(
          offset: Offset(_dragOffset, 0.0),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragUpdate: _onHorizontalDragUpdate,
            onHorizontalDragEnd: _onHorizontalDragEnd,
            onHorizontalDragCancel: _onHorizontalDragCancel,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}
