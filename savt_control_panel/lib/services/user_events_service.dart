// lib/services/user_events_service.dart
import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'api_client.dart';
import 'token_storage.dart';
import 'db_service.dart';

enum TicketStatus {
  success,
  forbidden, // HTTP 403: права отозваны -> прекратить переподключение
  error,     // Ошибка сети или сервера -> повторить попытку
}

class TicketResponse {
  final TicketStatus status;
  final String? ticket;
  final String? error;

  const TicketResponse.success(this.ticket)
      : status = TicketStatus.success,
        error = null;
  const TicketResponse.forbidden([this.error])
      : status = TicketStatus.forbidden,
        ticket = null;
  const TicketResponse.error([this.error])
      : status = TicketStatus.error,
        ticket = null;

  bool get isSuccess =>
      status == TicketStatus.success && ticket != null && ticket!.isNotEmpty;
  bool get isForbidden => status == TicketStatus.forbidden;
}

class ChatTypingEvent {
  final int chatId;
  final bool active;
  final int? userId;
  final String senderName;
  final String senderRole;

  const ChatTypingEvent({
    required this.chatId,
    required this.active,
    this.userId,
    required this.senderName,
    required this.senderRole,
  });

  bool get isBot => senderRole == 'bot';
  String get senderKey => isBot ? 'bot' : 'user_${userId ?? senderName}';
  String get actionVerb => 'печатает...';
  String get displayText => '$senderName печатает...';

  /// Форматирует подпись для одного или нескольких печатающих участников.
  static String formatTypingSummary(Iterable<ChatTypingEvent> activeTypers) {
    final list = activeTypers.toList();
    if (list.isEmpty) return '';
    if (list.length == 1) {
      return '${list.first.senderName} печатает...';
    }
    return '${list.first.senderName} и ещё ${list.length - 1} печатают...';
  }

  static ChatTypingEvent? tryParse(
    Map<String, dynamic> event, {
    int? fallbackChatId,
  }) {
    final type = event['type']?.toString();
    if (type != 'chat.typing' && type != 'bot.typing') return null;
    final rawChatId = event['chat_id'];
    final parsedChatId = rawChatId is num
        ? rawChatId.toInt()
        : int.tryParse(rawChatId?.toString() ?? '') ?? fallbackChatId;
    if (parsedChatId == null || parsedChatId <= 0) return null;

    final data = event['data'];
    final bool active = data is Map &&
        (data['active'] == true ||
            data['active']?.toString().toLowerCase() == 'true');
    final rawUserId = data is Map ? data['user_id'] : null;
    final int? userId = rawUserId is num
        ? rawUserId.toInt()
        : int.tryParse(rawUserId?.toString() ?? '');
    final rawRole = data is Map ? data['sender_role']?.toString().trim() : null;
    final String senderRole = type == 'bot.typing'
        ? 'bot'
        : ((rawRole != null && rawRole.isNotEmpty) ? rawRole : 'operator');
    final rawName = data is Map ? data['sender_name']?.toString().trim() : null;
    final String defaultName = senderRole == 'bot' ? 'Ася' : 'Оператор';
    final senderName =
        (rawName != null && rawName.isNotEmpty) ? rawName : defaultName;

    return ChatTypingEvent(
      chatId: parsedChatId,
      active: active,
      userId: userId,
      senderName: senderName,
      senderRole: senderRole,
    );
  }
}

class BotTypingEvent {
  final int chatId;
  final bool active;
  final String senderName;

  const BotTypingEvent({
    required this.chatId,
    required this.active,
    required this.senderName,
  });

  static BotTypingEvent? tryParse(
    Map<String, dynamic> event, {
    int? fallbackChatId,
  }) {
    if (event['type']?.toString() != 'bot.typing') return null;
    final rawChatId = event['chat_id'];
    final parsedChatId = rawChatId is num
        ? rawChatId.toInt()
        : int.tryParse(rawChatId?.toString() ?? '') ?? fallbackChatId;
    if (parsedChatId == null || parsedChatId <= 0) return null;

    final data = event['data'];
    final bool active = data is Map &&
        (data['active'] == true ||
            data['active']?.toString().toLowerCase() == 'true');
    final rawName = data is Map ? data['sender_name']?.toString().trim() : null;
    final senderName =
        (rawName != null && rawName.isNotEmpty) ? rawName : 'Ася';

    return BotTypingEvent(
      chatId: parsedChatId,
      active: active,
      senderName: senderName,
    );
  }
}

class UserEventsService {
  final ApiClient _apiClient;
  final TokenStorage _tokenStorage;

  WebSocketChannel? _channel;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  bool _isIntentionallyClosed = false;
  bool _isAccessRevoked = false;
  bool get isAccessRevoked => _isAccessRevoked;

  void Function()? onCabinetCreated;
  void Function()? onAccessRevoked;

  WebSocketChannel? _telemetryChannel;
  Timer? _telemetryReconnectTimer;
  Timer? _telemetryPingTimer;
  bool _isTelemetryIntentionallyClosed = false;
  bool _isTelemetryAccessRevoked = false;
  bool get isTelemetryAccessRevoked => _isTelemetryAccessRevoked;
  int? _telemetryCabinetId;

  void Function(int cabinetId)? onTelemetryCreated;
  void Function(int cabinetId)? onTelemetryAccessRevoked;

  UserEventsService(this._apiClient, this._tokenStorage);

  /// Запрос тикета для подключения к сокету/SSE.
  /// При статусе 403 возвращает TicketResponse.forbidden, сигнализируя об отзыве прав.
  Future<TicketResponse> fetchTicket({String endpoint = '/user-events/ticket'}) async {
    try {
      final response = await _apiClient.dio.post(endpoint);
      final data = response.data;
      if (data is Map<String, dynamic>) {
        final ticket = data['ticket']?.toString();
        if (ticket != null && ticket.isNotEmpty) {
          return TicketResponse.success(ticket);
        }
      }
      return const TicketResponse.error('Получен пустой билет');
    } on DioException catch (e) {
      final statusCode = e.response?.statusCode;
      debugPrint('❌ [UserEvents] Ошибка получения билета ($statusCode): ${e.message}');
      if (statusCode == 403) {
        return TicketResponse.forbidden(
            e.response?.data?.toString() ?? 'Доступ запрещен (403)');
      }
      return TicketResponse.error(e.message ?? 'Ошибка сети');
    } catch (e) {
      debugPrint('❌ [UserEvents] Неизвестная ошибка получения билета: $e');
      return TicketResponse.error(e.toString());
    }
  }

  Future<void> start() async {
    await stop();
    _isIntentionallyClosed = false;
    _isAccessRevoked = false;
    await _connect();
  }

  Future<void> stop() async {
    _isIntentionallyClosed = true;
    _pingTimer?.cancel();
    _pingTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _channel?.sink.close();
    _channel = null;
  }

  void _resetPingTimer() {
    _pingTimer?.cancel();
    _pingTimer = Timer(const Duration(seconds: 25), () {
      if (_channel != null) {
        debugPrint('⏱️ [UserEvents] Нет ping 25с, переподключение');
        _channel?.sink.close();
        _channel = null;
        _scheduleReconnect();
      }
    });
  }

  Future<void> _connect() async {
    if (_isIntentionallyClosed || _isAccessRevoked) return;

    final token = await _tokenStorage.getAccessToken();
    if (token == null || token.isEmpty) {
      debugPrint('⚠️ [UserEvents] Нет access token, пропуск подключения к сокету');
      return;
    }

    final ticketRes = await fetchTicket();
    if (ticketRes.isForbidden) {
      debugPrint('🚫 [UserEvents] 403 при получении билета. Права отозваны: прекращаем переподключение.');
      _isAccessRevoked = true;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      onAccessRevoked?.call();
      return;
    }

    if (!ticketRes.isSuccess) {
      debugPrint('⚠️ [UserEvents] Билет не получен (${ticketRes.error}), планируем переподключение');
      _scheduleReconnect();
      return;
    }

    final ticket = ticketRes.ticket!;
    try {
      final wsUrl = '${ApiClient.baseUrl}/user-events/cabinets'
          .replaceFirst('https://', 'wss://')
          .replaceFirst('http://', 'ws://');
      final channel = WebSocketChannel.connect(
          Uri.parse(wsUrl).replace(queryParameters: {'ticket': ticket}));
      _channel = channel;
      _resetPingTimer();

      channel.stream.listen(
        (raw) {
          _resetPingTimer();
          try {
            final event = jsonDecode(raw as String) as Map<String, dynamic>;
            final type = event['type']?.toString();
            if (type == 'ping') {
              debugPrint('🏓 [UserEvents] ping');
              return;
            }
            if (type == 'connected') {
              debugPrint('✅ [UserEvents] connected');
              return;
            }
            if (type == 'cabinet.created') {
              debugPrint('🆕 [UserEvents] cabinet.created: ${event['cabinet_id']}');
              DbService.instance.clearCabinetCache().catchError((_) {});
              onCabinetCreated?.call();
            }
          } on Exception catch (e) {
            debugPrint('❌ [UserEvents] parse error: $e');
          }
        },
        onError: (error) {
          debugPrint('❌ [UserEvents] stream error: $error');
          if (!_isIntentionallyClosed && !_isAccessRevoked) {
            _handleDisconnection(channel);
          }
        },
        onDone: () {
          final closeCode = channel.closeCode;
          final closeReason = channel.closeReason;
          debugPrint('ℹ️ [UserEvents] stream closed: code=$closeCode, reason=$closeReason');
          if (!_isIntentionallyClosed && !_isAccessRevoked) {
            _handleDisconnection(channel);
          }
        },
      );
    } on Exception catch (e) {
      debugPrint('❌ [UserEvents] connect error: $e');
      if (!_isIntentionallyClosed && !_isAccessRevoked) {
        _scheduleReconnect();
      }
    }
  }

  void _handleDisconnection(WebSocketChannel channel) async {
    final closeCode = channel.closeCode;
    debugPrint('ℹ️ [UserEvents] Обработка разрыва соединения сокета (closeCode=$closeCode)');

    // При отзыве прав сокет закроется кодом 4401 или 4403.
    // Клиент должен запросить новый билет, а если тот вернёт 403, перестать переподключаться.
    if (closeCode == 4401 || closeCode == 4403) {
      debugPrint('⚠️ [UserEvents] Сокет закрыт кодом $closeCode (отзыв прав / недействительный билет). Запрашиваем новый билет...');
      final ticketRes = await fetchTicket();
      if (ticketRes.isForbidden) {
        debugPrint('🚫 [UserEvents] Запрос нового билета вернул 403 (Forbidden). Прекращаем переподключение.');
        _isAccessRevoked = true;
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        onAccessRevoked?.call();
        return;
      }
      if (ticketRes.isSuccess) {
        debugPrint('🔄 [UserEvents] Новый билет успешно получен, переподключаемся...');
        _connect();
        return;
      }
      _scheduleReconnect();
      return;
    }

    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_isAccessRevoked || _isIntentionallyClosed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      _connect();
    });
  }

  // === ЧАТЫ WS (/user-events/chats) ===

  WebSocketChannel? _chatsChannel;
  Timer? _chatsReconnectTimer;
  Timer? _chatsPingTimer;
  bool _isChatsIntentionallyClosed = false;
  bool _isChatsAccessRevoked = false;
  bool get isChatsAccessRevoked => _isChatsAccessRevoked;

  void Function(Map<String, dynamic> data)? onChatUpdated;
  void Function(int chatId)? onChatListDeleted;
  void Function(ChatTypingEvent event)? onChatListTyping;
  void Function()? onChatsConnected;
  void Function()? onChatsDisconnected;

  // === КОНКРЕТНЫЙ ЧАТ WS (/user-events/chats/{chat_id}) ===

  WebSocketChannel? _chatRoomChannel;
  Timer? _chatRoomReconnectTimer;
  Timer? _chatRoomPingTimer;
  bool _isChatRoomIntentionallyClosed = false;
  bool _isChatRoomAccessRevoked = false;
  bool _isChatRoomConnected = false;
  int? _activeChatRoomId;

  bool get isChatRoomConnected => _isChatRoomConnected;

  void Function(BotTypingEvent event)? onBotTyping;
  void Function(ChatTypingEvent event)? onChatTyping;
  void Function(int chatId, Map<String, dynamic> event)? onChatRoomEvent;
  void Function(int chatId, bool isConnected)? onChatRoomConnectionChanged;

  Future<void> startChats() async {
    await stopChats();
    _isChatsIntentionallyClosed = false;
    _isChatsAccessRevoked = false;
    await _connectChats();
  }

  Future<void> stopChats() async {
    _isChatsIntentionallyClosed = true;
    _chatsPingTimer?.cancel();
    _chatsPingTimer = null;
    _chatsReconnectTimer?.cancel();
    _chatsReconnectTimer = null;
    await _chatsChannel?.sink.close();
    _chatsChannel = null;
    onChatsDisconnected?.call();
  }

  void _resetChatsPingTimer() {
    _chatsPingTimer?.cancel();
    _chatsPingTimer = Timer(const Duration(seconds: 25), () {
      if (_chatsChannel != null) {
        debugPrint('⏱️ [UserEvents:chats] Нет ping 25с, переподключение');
        _chatsChannel?.sink.close();
        _chatsChannel = null;
        _scheduleChatsReconnect();
      }
    });
  }

  Future<void> _connectChats({String? existingTicket}) async {
    if (_isChatsIntentionallyClosed || _isChatsAccessRevoked) return;

    final token = await _tokenStorage.getAccessToken();
    if (token == null || token.isEmpty) {
      debugPrint('⚠️ [UserEvents:chats] Нет access token, пропуск подключения к сокету чатов');
      return;
    }

    String? ticket = existingTicket;
    if (ticket == null || ticket.isEmpty) {
      final ticketRes = await fetchTicket();
      if (ticketRes.isForbidden) {
        debugPrint('🚫 [UserEvents:chats] 403 при получении билета. Прекращаем переподключение.');
        _isChatsAccessRevoked = true;
        _chatsReconnectTimer?.cancel();
        _chatsReconnectTimer = null;
        return;
      }

      if (!ticketRes.isSuccess) {
        debugPrint('⚠️ [UserEvents:chats] Билет не получен (${ticketRes.error}), планируем переподключение');
        _scheduleChatsReconnect();
        return;
      }
      ticket = ticketRes.ticket!;
    }

    try {
      final wsUrl = '${ApiClient.baseUrl}/user-events/chats'
          .replaceFirst('https://', 'wss://')
          .replaceFirst('http://', 'ws://');
      final channel = WebSocketChannel.connect(
          Uri.parse(wsUrl).replace(queryParameters: {'ticket': ticket}));
      _chatsChannel = channel;
      _resetChatsPingTimer();

      channel.stream.listen(
        (raw) {
          _resetChatsPingTimer();
          try {
            final event = jsonDecode(raw as String) as Map<String, dynamic>;
            final type = event['type']?.toString();
            if (type == 'ping') {
              debugPrint('🏓 [UserEvents:chats] ping');
              return;
            }
            if (type == 'connected') {
              debugPrint('✅ [UserEvents:chats] connected');
              onChatsConnected?.call();
              return;
            }
            if (type == 'chat.typing') {
              final parsed = ChatTypingEvent.tryParse(event);
              if (parsed != null) {
                onChatListTyping?.call(parsed);
              }
              return;
            }
            if (type == 'bot.typing') {
              // Игнорируем дубликат bot.typing в пользу единого события chat.typing
              return;
            }
            if (type == 'chat.deleted') {
              final deletedId = _extractEventChatId(event);
              if (deletedId != null) {
                onChatListDeleted?.call(deletedId);
              }
              return;
            }
            if (type == 'chat.updated' || type == 'chat_updated') {
              debugPrint('🔄 [UserEvents:chats] chat.updated: ${event['data']}');
              final data = event['data'];
              if (data is Map<String, dynamic>) {
                onChatUpdated?.call(data);
              } else {
                onChatUpdated?.call(event);
              }
            }
          } on Exception catch (e) {
            debugPrint('❌ [UserEvents:chats] parse error: $e');
          }
        },
        onError: (error) {
          debugPrint('❌ [UserEvents:chats] stream error: $error');
          if (!_isChatsIntentionallyClosed && !_isChatsAccessRevoked) {
            _handleChatsDisconnection(channel);
          }
        },
        onDone: () {
          final closeCode = channel.closeCode;
          final closeReason = channel.closeReason;
          debugPrint('ℹ️ [UserEvents:chats] stream closed: code=$closeCode, reason=$closeReason');
          if (!_isChatsIntentionallyClosed && !_isChatsAccessRevoked) {
            _handleChatsDisconnection(channel);
          }
        },
      );
    } on Exception catch (e) {
      debugPrint('❌ [UserEvents:chats] connect error: $e');
      if (!_isChatsIntentionallyClosed && !_isChatsAccessRevoked) {
        _scheduleChatsReconnect();
      }
    }
  }

  void _handleChatsDisconnection(WebSocketChannel channel) async {
    if (_chatsChannel != null && _chatsChannel != channel) return;
    _chatsChannel = null;
    _chatsPingTimer?.cancel();
    _chatsPingTimer = null;
    onChatsDisconnected?.call();
    final closeCode = channel.closeCode;
    debugPrint('ℹ️ [UserEvents:chats] Обработка разрыва соединения (closeCode=$closeCode)');
    if (closeCode == 4401 || closeCode == 4403) {
      debugPrint('⚠️ [UserEvents:chats] Сокет закрыт кодом $closeCode. Запрашиваем новый билет...');
      final ticketRes = await fetchTicket();
      if (ticketRes.isForbidden) {
        debugPrint('🚫 [UserEvents:chats] 403 Forbidden. Прекращаем переподключение.');
        _isChatsAccessRevoked = true;
        _chatsReconnectTimer?.cancel();
        _chatsReconnectTimer = null;
        return;
      }
      if (ticketRes.isSuccess) {
        debugPrint('🔄 [UserEvents:chats] Новый билет получен, переподключаемся...');
        _connectChats(existingTicket: ticketRes.ticket);
        return;
      }
      _scheduleChatsReconnect();
      return;
    }

    _scheduleChatsReconnect();
  }

  void _scheduleChatsReconnect({String? existingTicket}) {
    if (_isChatsAccessRevoked || _isChatsIntentionallyClosed) return;
    _chatsReconnectTimer?.cancel();
    _chatsReconnectTimer = Timer(const Duration(seconds: 5), () {
      _connectChats(existingTicket: existingTicket);
    });
  }

  // === ПОДКЛЮЧЕНИЕ К СОБЫТИЯМ ОТКРЫТОГО ЧАТА (/user-events/chats/{chat_id}) ===

  Future<void> startChatRoom(int chatId) async {
    await stopChatRoom();
    if (chatId <= 0) return;
    _isChatRoomIntentionallyClosed = false;
    _isChatRoomAccessRevoked = false;
    _activeChatRoomId = chatId;
    await _connectChatRoom(chatId);
  }

  static int? _extractEventChatId(
    Map<String, dynamic> event, {
    int? fallbackChatId,
  }) {
    final data = event['data'];
    final rawId = event['chat_id'] ??
        (data is Map ? (data['chat_id'] ?? data['id']) : null);
    final parsed = rawId is num
        ? rawId.toInt()
        : int.tryParse(rawId?.toString() ?? '');
    if (parsed != null && parsed > 0) return parsed;
    return fallbackChatId;
  }

  /// Отправляет фрейм `{"type": "typing", "active": active}` в открытый сокет чата.
  /// Возвращает `true`, если фрейм поставлен в очередь отправки.
  bool sendChatTypingFrame(int chatId, {required bool active}) {
    final ch = _chatRoomChannel;
    if (ch == null || _activeChatRoomId != chatId || _isChatRoomIntentionallyClosed) {
      return false;
    }
    try {
      ch.sink.add(jsonEncode({'type': 'typing', 'active': active}));
      return true;
    } catch (_) {
      return false;
    }
  }

  void _emitRoomTypingReset(int chatId) {
    onBotTyping?.call(
      BotTypingEvent(chatId: chatId, active: false, senderName: 'Ася'),
    );
    onChatTyping?.call(
      ChatTypingEvent(
        chatId: chatId,
        active: false,
        senderName: 'Ася',
        senderRole: 'bot',
      ),
    );
    onChatTyping?.call(
      ChatTypingEvent(
        chatId: chatId,
        active: false,
        senderName: 'Оператор',
        senderRole: 'operator',
      ),
    );
  }

  Future<void> stopChatRoom() async {
    final prevChatId = _activeChatRoomId;
    final wasConnected = _isChatRoomConnected;
    _isChatRoomIntentionallyClosed = true;
    _isChatRoomConnected = false;
    _activeChatRoomId = null;
    _chatRoomPingTimer?.cancel();
    _chatRoomPingTimer = null;
    _chatRoomReconnectTimer?.cancel();
    _chatRoomReconnectTimer = null;
    await _chatRoomChannel?.sink.close();
    _chatRoomChannel = null;
    if (prevChatId != null && prevChatId > 0) {
      _emitRoomTypingReset(prevChatId);
      if (wasConnected) {
        onChatRoomConnectionChanged?.call(prevChatId, false);
      }
    }
  }

  void _resetChatRoomPingTimer(int chatId) {
    _chatRoomPingTimer?.cancel();
    _chatRoomPingTimer = Timer(const Duration(seconds: 25), () {
      if (_chatRoomChannel != null) {
        debugPrint('⏱️ [UserEvents:chatRoom] Нет ping 25с, переподключение');
        final ch = _chatRoomChannel;
        _chatRoomChannel = null;
        _isChatRoomConnected = false;
        ch?.sink.close();
        _emitRoomTypingReset(chatId);
        onChatRoomConnectionChanged?.call(chatId, false);
        _scheduleChatRoomReconnect();
      }
    });
  }

  Future<void> _connectChatRoom(int chatId, {String? existingTicket}) async {
    if (_isChatRoomIntentionallyClosed ||
        _isChatRoomAccessRevoked ||
        _activeChatRoomId != chatId) {
      return;
    }

    final token = await _tokenStorage.getAccessToken();
    if (token == null || token.isEmpty) {
      return;
    }

    String? ticket = existingTicket;
    if (ticket == null || ticket.isEmpty) {
      final ticketRes = await fetchTicket();
      if (ticketRes.isForbidden) {
        _isChatRoomAccessRevoked = true;
        _isChatRoomConnected = false;
        _chatRoomReconnectTimer?.cancel();
        _chatRoomReconnectTimer = null;
        _emitRoomTypingReset(chatId);
        onChatRoomConnectionChanged?.call(chatId, false);
        return;
      }
      if (!ticketRes.isSuccess) {
        _isChatRoomConnected = false;
        onChatRoomConnectionChanged?.call(chatId, false);
        _scheduleChatRoomReconnect();
        return;
      }
      ticket = ticketRes.ticket!;
    }

    if (_isChatRoomIntentionallyClosed || _activeChatRoomId != chatId) return;

    try {
      final wsUrl = '${ApiClient.baseUrl}/user-events/chats/$chatId'
          .replaceFirst('https://', 'wss://')
          .replaceFirst('http://', 'ws://');
      final channel = WebSocketChannel.connect(
          Uri.parse(wsUrl).replace(queryParameters: {'ticket': ticket}));
      _chatRoomChannel = channel;
      _resetChatRoomPingTimer(chatId);

      channel.stream.listen(
        (raw) {
          _resetChatRoomPingTimer(chatId);
          try {
            final event = jsonDecode(raw as String) as Map<String, dynamic>;
            final type = event['type']?.toString();
            if (type == 'ping') return;
            if (type == 'connected') {
              debugPrint('✅ [UserEvents:chatRoom] connected chat=$chatId');
              _isChatRoomConnected = true;
              onChatRoomConnectionChanged?.call(chatId, true);
              onChatRoomEvent?.call(chatId, event);
              return;
            }
            if (type == 'chat.typing') {
              final chatTyping =
                  ChatTypingEvent.tryParse(event, fallbackChatId: chatId);
              if (chatTyping != null) {
                onChatTyping?.call(chatTyping);
              }
              return;
            }
            if (type == 'bot.typing') {
              // Игнорируем устаревший bot.typing, чтобы не дублировать chat.typing
              return;
            }
            onChatRoomEvent?.call(chatId, event);
          } on Exception catch (e) {
            debugPrint('❌ [UserEvents:chatRoom] parse error: $e');
          }
        },
        onError: (error) {
          debugPrint('❌ [UserEvents:chatRoom] stream error: $error');
          if (!_isChatRoomIntentionallyClosed && !_isChatRoomAccessRevoked) {
            _handleChatRoomDisconnection(channel, chatId);
          }
        },
        onDone: () {
          debugPrint(
              'ℹ️ [UserEvents:chatRoom] stream closed: code=${channel.closeCode}');
          if (!_isChatRoomIntentionallyClosed && !_isChatRoomAccessRevoked) {
            _handleChatRoomDisconnection(channel, chatId);
          }
        },
      );
    } on Exception catch (e) {
      debugPrint('❌ [UserEvents:chatRoom] connect error: $e');
      _isChatRoomConnected = false;
      onChatRoomConnectionChanged?.call(chatId, false);
      _emitRoomTypingReset(chatId);
      if (!_isChatRoomIntentionallyClosed && !_isChatRoomAccessRevoked) {
        _scheduleChatRoomReconnect();
      }
    }
  }

  void _handleChatRoomDisconnection(WebSocketChannel channel, int chatId) async {
    if (_chatRoomChannel != null && _chatRoomChannel != channel) return;
    _chatRoomChannel = null;
    _isChatRoomConnected = false;
    onChatRoomConnectionChanged?.call(chatId, false);
    _chatRoomPingTimer?.cancel();
    _chatRoomPingTimer = null;
    // При разрыве WebSocket сбрасываем локальные индикаторы typing
    _emitRoomTypingReset(chatId);

    final closeCode = channel.closeCode;
    if (closeCode == 4401 || closeCode == 4403) {
      final ticketRes = await fetchTicket();
      if (ticketRes.isForbidden) {
        _isChatRoomAccessRevoked = true;
        _chatRoomReconnectTimer?.cancel();
        _chatRoomReconnectTimer = null;
        return;
      }
      if (ticketRes.isSuccess) {
        _connectChatRoom(chatId, existingTicket: ticketRes.ticket);
        return;
      }
    }
    _scheduleChatRoomReconnect();
  }

  void _scheduleChatRoomReconnect() {
    if (_isChatRoomAccessRevoked || _isChatRoomIntentionallyClosed) return;
    _chatRoomReconnectTimer?.cancel();
    _chatRoomReconnectTimer = Timer(const Duration(seconds: 5), () {
      final chatId = _activeChatRoomId;
      if (chatId != null &&
          !_isChatRoomIntentionallyClosed &&
          !_isChatRoomAccessRevoked) {
        _connectChatRoom(chatId);
      }
    });
  }

  // === ТЕЛЕМЕТРИЯ ШКАФА ===

  Future<void> startTelemetry(int cabinetId) async {
    await stopTelemetry();
    _isTelemetryIntentionallyClosed = false;
    _isTelemetryAccessRevoked = false;
    _telemetryCabinetId = cabinetId;
    await _connectTelemetry(cabinetId);
  }

  Future<void> stopTelemetry() async {
    _isTelemetryIntentionallyClosed = true;
    _telemetryCabinetId = null;
    _telemetryPingTimer?.cancel();
    _telemetryPingTimer = null;
    _telemetryReconnectTimer?.cancel();
    _telemetryReconnectTimer = null;
    await _telemetryChannel?.sink.close();
    _telemetryChannel = null;
  }

  void _resetTelemetryPingTimer() {
    _telemetryPingTimer?.cancel();
    _telemetryPingTimer = Timer(const Duration(seconds: 25), () {
      if (_telemetryChannel != null) {
        debugPrint('⏱️ [UserEvents] Нет telemetry ping 25с, переподключение');
        _telemetryChannel?.sink.close();
        _telemetryChannel = null;
        _scheduleTelemetryReconnect();
      }
    });
  }

  Future<void> _connectTelemetry(int cabinetId) async {
    if (_isTelemetryIntentionallyClosed || _isTelemetryAccessRevoked) return;

    final token = await _tokenStorage.getAccessToken();
    if (token == null || token.isEmpty) {
      debugPrint('⚠️ [UserEvents] Нет access token, пропуск телеметрии WS');
      return;
    }

    final ticketRes = await fetchTicket();
    if (ticketRes.isForbidden) {
      debugPrint('🚫 [UserEvents] 403 Forbidden при запросе билета телеметрии (шкаф $cabinetId). Прекращаем переподключение.');
      _isTelemetryAccessRevoked = true;
      _telemetryReconnectTimer?.cancel();
      _telemetryReconnectTimer = null;
      onTelemetryAccessRevoked?.call(cabinetId);
      return;
    }

    if (!ticketRes.isSuccess) {
      debugPrint('⚠️ [UserEvents] Билет телеметрии не получен (${ticketRes.error}), планируем повтор');
      _scheduleTelemetryReconnect();
      return;
    }

    final ticket = ticketRes.ticket!;
    try {
      final wsUrl = '${ApiClient.baseUrl}/user-events/cabinets/$cabinetId/telemetry'
          .replaceFirst('https://', 'wss://')
          .replaceFirst('http://', 'ws://');
      final channel = WebSocketChannel.connect(
          Uri.parse(wsUrl).replace(queryParameters: {'ticket': ticket}));
      _telemetryChannel = channel;
      _resetTelemetryPingTimer();

      channel.stream.listen(
        (raw) {
          _resetTelemetryPingTimer();
          try {
            final event = jsonDecode(raw as String) as Map<String, dynamic>;
            final type = event['type']?.toString();
            if (type == 'ping') {
              debugPrint('🏓 [UserEvents] telemetry ping');
              return;
            }
            if (type == 'connected') {
              debugPrint('✅ [UserEvents] telemetry connected');
              return;
            }
            if (type == 'telemetry.created') {
              debugPrint('🆕 [UserEvents] telemetry.created: ${event['cabinet_id']}');
              onTelemetryCreated?.call(cabinetId);
            }
          } on Exception catch (e) {
            debugPrint('❌ [UserEvents] telemetry parse error: $e');
          }
        },
        onError: (error) {
          debugPrint('❌ [UserEvents] telemetry stream error: $error');
          if (!_isTelemetryIntentionallyClosed && !_isTelemetryAccessRevoked) {
            _handleTelemetryDisconnection(channel, cabinetId);
          }
        },
        onDone: () {
          final closeCode = channel.closeCode;
          final closeReason = channel.closeReason;
          debugPrint('ℹ️ [UserEvents] telemetry stream closed: code=$closeCode, reason=$closeReason');
          if (!_isTelemetryIntentionallyClosed && !_isTelemetryAccessRevoked) {
            _handleTelemetryDisconnection(channel, cabinetId);
          }
        },
      );
    } on Exception catch (e) {
      debugPrint('❌ [UserEvents] telemetry connect error: $e');
      if (!_isTelemetryIntentionallyClosed && !_isTelemetryAccessRevoked) {
        _scheduleTelemetryReconnect();
      }
    }
  }

  void _handleTelemetryDisconnection(WebSocketChannel channel, int cabinetId) async {
    final closeCode = channel.closeCode;
    debugPrint('ℹ️ [UserEvents] Обработка разрыва телеметрии (closeCode=$closeCode, шкаф $cabinetId)');

    // При отзыве прав сокет закроется кодом 4401 или 4403.
    // Клиент должен запросить новый билет, а если тот вернёт 403, перестать переподключаться.
    if (closeCode == 4401 || closeCode == 4403) {
      debugPrint('⚠️ [UserEvents] Сокет телеметрии закрыт кодом $closeCode (шкаф $cabinetId). Запрашиваем новый билет...');
      final ticketRes = await fetchTicket();
      if (ticketRes.isForbidden) {
        debugPrint('🚫 [UserEvents] Запрос нового билета вернул 403. Отзыв прав на шкаф $cabinetId: прекращаем переподключение.');
        _isTelemetryAccessRevoked = true;
        _telemetryReconnectTimer?.cancel();
        _telemetryReconnectTimer = null;
        onTelemetryAccessRevoked?.call(cabinetId);
        return;
      }
      if (ticketRes.isSuccess) {
        debugPrint('🔄 [UserEvents] Новый билет получен, переподключаем телеметрию...');
        _connectTelemetry(cabinetId);
        return;
      }
      _scheduleTelemetryReconnect();
      return;
    }

    _scheduleTelemetryReconnect();
  }

  void _scheduleTelemetryReconnect() {
    if (_isTelemetryAccessRevoked || _isTelemetryIntentionallyClosed) return;
    _telemetryReconnectTimer?.cancel();
    _telemetryReconnectTimer = Timer(const Duration(seconds: 5), () {
      if (_telemetryCabinetId != null &&
          !_isTelemetryIntentionallyClosed &&
          !_isTelemetryAccessRevoked) {
        _connectTelemetry(_telemetryCabinetId!);
      }
    });
  }

  // === SSE (Server-Sent Events) Поддержка ===

  /// Создание контроллера SSE потока с автоматическим переподключением:
  /// SSE при переподключении получит 401. Клиент запрашивает новый билет,
  /// а если тот вернёт 403, прекращает переподключаться.
  SseSubscription connectSse({
    required String path,
    String ticketEndpoint = '/user-events/ticket',
    required void Function(Map<String, dynamic> event) onEvent,
    void Function()? onRevoked,
    void Function(dynamic error)? onError,
  }) {
    final subscription = SseSubscription(
      apiClient: _apiClient,
      path: path,
      ticketEndpoint: ticketEndpoint,
      fetchTicketFn: (ep) => fetchTicket(endpoint: ep),
      onEvent: onEvent,
      onRevoked: onRevoked,
      onError: onError,
    );
    subscription.start();
    return subscription;
  }
}

/// Управляемый SSE подписчик, соблюдающий контракт переподключения и отзыва прав
class SseSubscription {
  final ApiClient apiClient;
  final String path;
  final String ticketEndpoint;
  final Future<TicketResponse> Function(String endpoint) fetchTicketFn;
  final void Function(Map<String, dynamic> event) onEvent;
  final void Function()? onRevoked;
  final void Function(dynamic error)? onError;

  bool _isClosed = false;
  bool _isRevoked = false;
  Timer? _reconnectTimer;
  CancelToken? _cancelToken;
  StreamSubscription? _streamSub;

  SseSubscription({
    required this.apiClient,
    required this.path,
    required this.ticketEndpoint,
    required this.fetchTicketFn,
    required this.onEvent,
    this.onRevoked,
    this.onError,
  });

  bool get isClosed => _isClosed;
  bool get isRevoked => _isRevoked;

  void start() {
    _isClosed = false;
    _isRevoked = false;
    _connect();
  }

  void stop() {
    _isClosed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _cancelToken?.cancel();
    _cancelToken = null;
    _streamSub?.cancel();
    _streamSub = null;
  }

  Future<void> _connect({String? existingTicket}) async {
    if (_isClosed || _isRevoked) return;

    String? currentTicket = existingTicket;
    if (currentTicket == null) {
      final ticketRes = await fetchTicketFn(ticketEndpoint);
      if (ticketRes.isForbidden) {
        debugPrint('🚫 [SSE] Билет вернул 403 (Forbidden). Прекращаем переподключение.');
        _isRevoked = true;
        _reconnectTimer?.cancel();
        onRevoked?.call();
        return;
      }
      if (!ticketRes.isSuccess) {
        debugPrint('⚠️ [SSE] Не удалось получить билет: ${ticketRes.error}. Повтор...');
        _scheduleReconnect();
        return;
      }
      currentTicket = ticketRes.ticket!;
    }

    _cancelToken = CancelToken();
    try {
      final response = await apiClient.dio.get<ResponseBody>(
        path,
        queryParameters: {'ticket': currentTicket},
        cancelToken: _cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            'Accept': 'text/event-stream',
            'Cache-Control': 'no-cache',
          },
        ),
      );

      final stream = response.data?.stream;
      if (stream == null) {
        _scheduleReconnect();
        return;
      }

      StringBuffer buffer = StringBuffer();
      _streamSub = stream
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (line.isEmpty) {
            // Конец события в SSE
            final dataStr = buffer.toString().trim();
            buffer.clear();
            if (dataStr.isNotEmpty) {
              try {
                final json = jsonDecode(dataStr) as Map<String, dynamic>;
                onEvent(json);
              } catch (_) {}
            }
          } else if (line.startsWith('data:')) {
            buffer.writeln(line.substring(5).trim());
          }
        },
        onError: (err) {
          debugPrint('❌ [SSE] Ошибка потока: $err');
          onError?.call(err);
          _handleDisconnection();
        },
        onDone: () {
          debugPrint('ℹ️ [SSE] Поток завершился');
          _handleDisconnection();
        },
        cancelOnError: true,
      );
    } on DioException catch (e) {
      final statusCode = e.response?.statusCode;
      debugPrint('❌ [SSE] Ошибка соединения ($statusCode): ${e.message}');
      if (statusCode == 401) {
        // SSE при переподключении получит 401. Клиент должен запросить новый билет,
        // а если тот вернёт 403, перестать переподключаться.
        debugPrint('⚠️ [SSE] Получен 401 при подключении. Запрашиваем свежий билет...');
        final freshRes = await fetchTicketFn(ticketEndpoint);
        if (freshRes.isForbidden) {
          debugPrint('🚫 [SSE] Свежий билет вернул 403. Прекращаем переподключение.');
          _isRevoked = true;
          _reconnectTimer?.cancel();
          onRevoked?.call();
          return;
        }
        if (freshRes.isSuccess) {
          _connect(existingTicket: freshRes.ticket);
          return;
        }
      }
      _scheduleReconnect();
    } catch (e) {
      debugPrint('❌ [SSE] Непредвиденная ошибка: $e');
      _scheduleReconnect();
    }
  }

  void _handleDisconnection() async {
    if (_isClosed || _isRevoked) return;
    // При разрыве запрашиваем новый билет, проверяя статус 403
    final freshRes = await fetchTicketFn(ticketEndpoint);
    if (freshRes.isForbidden) {
      debugPrint('🚫 [SSE] Новый билет вернул 403 (права отозваны). Прекращаем переподключение.');
      _isRevoked = true;
      _reconnectTimer?.cancel();
      onRevoked?.call();
      return;
    }
    _scheduleReconnect(existingTicket: freshRes.ticket);
  }

  void _scheduleReconnect({String? existingTicket}) {
    if (_isClosed || _isRevoked) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 5), () {
      _connect(existingTicket: existingTicket);
    });
  }
}
