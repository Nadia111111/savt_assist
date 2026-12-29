// lib/services/chat_service.dart - ПОЛНЫЙ КОД
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:sqflite/sqflite.dart';
import '../utils/markdown_preview.dart';
import 'api_client.dart';
import 'db_service.dart';
import 'offline_service.dart'; // Для кэширования через OfflineService

class ChatAccessException implements Exception {
  final int statusCode;
  final String message;

  const ChatAccessException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class ChatService {
  final ApiClient _apiClient;
  final OfflineService _offlineService = OfflineService();
  static final Map<int, DateTime> _recentlyMarkedReadChatIds = {};
  static final StreamController<int> _chatReadController =
      StreamController<int>.broadcast();
  static Stream<int> get onChatReadStream => _chatReadController.stream;
  static final Map<int, Map<String, String>> _lastMessageMetaMemory = {};
  static const String _lastMessageMetaCacheKey = 'chat_last_message_meta_v1';

  ChatService(this._apiClient);

  static String? inferAttachmentTypeValues({
    String? attachmentType,
    String? mimeType,
    String? fileName,
    String? fileUrl,
    String? localPath,
    Object? latitude,
    Object? longitude,
    bool hasAttachmentData = false,
  }) {
    final attType = (attachmentType ?? '').toLowerCase();
    final mime = (mimeType ?? '').toLowerCase();
    final name = (fileName ?? '').toLowerCase();
    final path = ((fileUrl?.isNotEmpty == true ? fileUrl : localPath) ?? '')
        .toLowerCase()
        .split('?')
        .first;

    final hasCoords = latitude != null && longitude != null;
    if (attType.contains('location') || attType.contains('geo') || hasCoords) {
      return 'location';
    }

    bool matchesExt(List<String> exts) =>
        exts.any((ext) => name.endsWith(ext) || path.endsWith(ext));

    if (attType.contains('voice') ||
        attType.contains('audio') ||
        mime.startsWith('audio/') ||
        matchesExt(const ['.m4a', '.mp3', '.wav', '.ogg', '.aac', '.amr', '.flac', '.opus'])) {
      return 'voice';
    }
    if (attType.contains('video') ||
        mime.startsWith('video/') ||
        matchesExt(const ['.mp4', '.mov', '.avi', '.mkv', '.webm', '.3gp', '.flv', '.m4v'])) {
      return 'video';
    }
    if (attType.contains('image') ||
        attType.contains('photo') ||
        mime.startsWith('image/') ||
        matchesExt(const ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic', '.heif'])) {
      return 'image';
    }
    if (hasAttachmentData ||
        attType.isNotEmpty ||
        mime.isNotEmpty ||
        name.isNotEmpty ||
        path.isNotEmpty) {
      return 'file';
    }
    return null;
  }

  static String? inferAttachmentType(Map<String, dynamic> att) {
    return inferAttachmentTypeValues(
      attachmentType: (att['attachment_type'] ?? att['type'])?.toString(),
      mimeType: att['mime_type']?.toString(),
      fileName: att['file_name']?.toString(),
      fileUrl: att['file_url']?.toString(),
      localPath: att['local_path']?.toString(),
      latitude: att['latitude'],
      longitude: att['longitude'],
      hasAttachmentData: att.isNotEmpty,
    );
  }

  static String? inferMessageAttachmentType(Map<String, dynamic> msg) {
    final directType = (msg['last_message_type'] ??
            msg['last_message_attachment_type'] ??
            msg['last_attachment_type'] ??
            msg['message_type'] ??
            msg['type'] ??
            '')
        .toString()
        .toLowerCase();
    if (directType.isNotEmpty) {
      if (directType.contains('location') || directType.contains('geo')) return 'location';
      if (directType.contains('voice') || directType.contains('audio')) return 'voice';
      if (directType.contains('video')) return 'video';
      if (directType.contains('image') || directType.contains('photo')) return 'image';
      if (directType.contains('file') ||
          directType.contains('doc') ||
          directType.contains('attachment')) {
        return 'file';
      }
    }

    final voiceUrl = msg['voice_url']?.toString();
    if (voiceUrl != null && voiceUrl.isNotEmpty) {
      return 'voice';
    }

    final attachments = msg['attachments'];
    if (attachments is List && attachments.isNotEmpty) {
      String? fallbackType;
      for (final item in attachments) {
        if (item is Map) {
          final inferred = inferAttachmentType(Map<String, dynamic>.from(item));
          if (inferred != null && inferred != 'file') {
            return inferred;
          }
          fallbackType ??= inferred;
        }
      }
      return fallbackType ?? 'file';
    }

    final nestedLast = msg['last_message'];
    if (nestedLast is Map) {
      return inferMessageAttachmentType(Map<String, dynamic>.from(nestedLast));
    }
    return null;
  }

  static String formatLastMessagePreview(Map<String, dynamic> chat) {
    final text = chat['last_message_text']?.toString().trim();
    if (text != null && text.isNotEmpty) {
      return stripMarkdownForPreview(text);
    }
    if (chat['last_message_at'] != null) {
      final type = inferMessageAttachmentType(chat) ?? '';
      switch (type) {
        case 'voice':
          return '🎤 Голосовое сообщение';
        case 'location':
          return '📍 Геолокация';
        case 'video':
          return '🎥 Видеозапись';
        case 'image':
          return '📷 Фотография';
        case 'file':
          return '📎 Файл';
        default:
          return '📎 Вложение';
      }
    }
    return 'Нет сообщений';
  }

  static List<Map<String, dynamic>> _extractMessagesList(dynamic data) {
    Iterable? rawList;
    if (data is List) {
      rawList = data;
    } else if (data is Map) {
      final list = data['items'] ?? data['data'] ?? data['messages'];
      if (list is List) {
        rawList = list;
      }
    }
    if (rawList == null) return [];
    return rawList
        .where((e) => e is Map && e['deleted_at'] == null)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  static Map<String, dynamic>? _pickNewestMessage(List<Map<String, dynamic>> messages) {
    if (messages.isEmpty) return null;
    if (messages.length == 1) return messages.first;
    var best = messages.first;
    var bestTime = DateTime.tryParse(best['created_at']?.toString() ?? '')?.toUtc();
    for (final m in messages.skip(1)) {
      final dt = DateTime.tryParse(m['created_at']?.toString() ?? '')?.toUtc();
      if (dt != null && (bestTime == null || dt.isAfter(bestTime))) {
        best = m;
        bestTime = dt;
      }
    }
    return best;
  }

  static bool _isSameTimestamp(String? a, String? b) {
    if (a == null || b == null) return false;
    final normA = a.trim();
    final normB = b.trim();
    if (normA.isEmpty || normB.isEmpty) return false;
    if (normA == normB) return true;
    final dtA = DateTime.tryParse(normA);
    final dtB = DateTime.tryParse(normB);
    if (dtA == null || dtB == null) return false;
    return dtA.toUtc().difference(dtB.toUtc()).abs().inSeconds <= 2;
  }

  Future<void> rememberChatLastMessageType(
    int chatId, {
    String? createdAt,
    String? type,
    String? text,
  }) async {
    if (chatId <= 0) return;
    if ((type == null || type.isEmpty) && (text == null || text.isEmpty)) return;
    _lastMessageMetaMemory[chatId] = {
      if (createdAt != null && createdAt.isNotEmpty) 'at': createdAt,
      if (type != null && type.isNotEmpty) 'type': type,
      if (text != null && text.isNotEmpty) 'text': text,
    };
    try {
      final encoded = _lastMessageMetaMemory.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      await _offlineService.saveCache(_lastMessageMetaCacheKey, encoded);
    } catch (_) {}
  }

  Future<void> _hydrateLastMessageMetaMemory() async {
    if (_lastMessageMetaMemory.isNotEmpty) return;
    try {
      final cached = await _offlineService.getCache(_lastMessageMetaCacheKey);
      if (cached is Map) {
        for (final entry in cached.entries) {
          final id = int.tryParse(entry.key.toString());
          if (id != null && entry.value is Map) {
            _lastMessageMetaMemory[id] = Map<String, String>.from(
              (entry.value as Map).map(
                (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
              ),
            );
          }
        }
      }
    } catch (_) {}
  }

  void _rememberFromMessageMap(
    int chatId,
    Map<String, dynamic> msg, {
    List<Map<String, dynamic>>? fallbackAttachments,
  }) {
    final createdAt = msg['created_at']?.toString();
    final text = msg['text']?.toString().trim();
    var inferred = inferMessageAttachmentType(msg);
    if (inferred == null && fallbackAttachments != null && fallbackAttachments.isNotEmpty) {
      inferred = inferMessageAttachmentType({'attachments': fallbackAttachments});
    }
    if (inferred != null || (text != null && text.isNotEmpty)) {
      rememberChatLastMessageType(
        chatId,
        createdAt: createdAt,
        type: inferred,
        text: text,
      );
    }
  }

  Future<void> _resolveMissingLastMessageTypes(List<Map<String, dynamic>> chats) async {
    await _hydrateLastMessageMetaMemory();
    final unresolved = <Map<String, dynamic>>[];

    for (final c in chats) {
      final lastText = c['last_message_text']?.toString().trim();
      final lastAt = c['last_message_at']?.toString();
      if (lastAt == null || (lastText != null && lastText.isNotEmpty)) {
        continue;
      }

      final id = c['id'] is num
          ? (c['id'] as num).toInt()
          : int.tryParse(c['id']?.toString() ?? '');
      if (id == null) continue;

      final existingType = inferMessageAttachmentType(c);
      if (existingType != null) {
        c['last_message_type'] = existingType;
        await rememberChatLastMessageType(id, createdAt: lastAt, type: existingType);
        continue;
      }

      final mem = _lastMessageMetaMemory[id];
      if (mem != null && _isSameTimestamp(mem['at'], lastAt)) {
        final cachedType = mem['type'];
        final cachedText = mem['text'];
        if (cachedType != null && cachedType.isNotEmpty) {
          c['last_message_type'] = cachedType;
          continue;
        }
        if (cachedText != null && cachedText.isNotEmpty) {
          c['last_message_text'] = cachedText;
          continue;
        }
      }

      if (!kIsWeb) {
        try {
          final cachedMsgs = await DbService.instance.getCachedMessages(id);
          if (cachedMsgs != null && cachedMsgs.isNotEmpty) {
            final newestCached = _pickNewestMessage(cachedMsgs);
            if (newestCached != null &&
                _isSameTimestamp(newestCached['created_at']?.toString(), lastAt)) {
              final inferred = inferMessageAttachmentType(newestCached);
              if (inferred != null) {
                c['last_message_type'] = inferred;
                await rememberChatLastMessageType(id, createdAt: lastAt, type: inferred);
                continue;
              }
            }
          }
        } catch (_) {}
      }

      unresolved.add(c);
    }

    const batchSize = 5;
    for (var i = 0; i < unresolved.length; i += batchSize) {
      final batch = unresolved.skip(i).take(batchSize).toList();
      await Future.wait(batch.map((c) async {
        final id = c['id'] is num
            ? (c['id'] as num).toInt()
            : int.tryParse(c['id']?.toString() ?? '');
        if (id == null) return;
        try {
          final res = await _apiClient.dio.get(
            '/chats/$id/messages',
            queryParameters: {'limit': 1},
          );
          final msgs = _extractMessagesList(res.data);
          final newest = _pickNewestMessage(msgs);
          if (newest == null) return;

          final inferred = inferMessageAttachmentType(newest);
          final msgText = newest['text']?.toString().trim();
          final createdAt = newest['created_at']?.toString() ?? c['last_message_at']?.toString();

          if (inferred != null) {
            c['last_message_type'] = inferred;
          }
          if ((msgText != null && msgText.isNotEmpty) &&
              (c['last_message_text']?.toString().trim().isEmpty ?? true)) {
            c['last_message_text'] = msgText;
          }
          await rememberChatLastMessageType(
            id,
            createdAt: createdAt,
            type: inferred,
            text: msgText,
          );
        } catch (_) {}
      }));
    }
  }

  Future<List<Map<String, dynamic>>> getChats({
    String? chatType,
    bool? archived,
  }) async {
    try {
      final query = <String, dynamic>{};
      if (chatType != null && chatType.isNotEmpty) query['chat_type'] = chatType;
      // Отправляем archived только если true, так как по умолчанию на бэкенде false
      if (archived == true) query['archived'] = true;

      print('🔵 [ChatService] GET /chats chatType=$chatType archived=$archived query=$query');

      Response response;
      try {
        response = await _apiClient.dio.get(
          '/chats',
          queryParameters: query.isEmpty ? null : query,
        );
      } on DioException catch (dioErr) {
        // Если 500 при наличии query-параметров, пробуем чистый GET /chats без параметров
        if (dioErr.response?.statusCode == 500 && query.isNotEmpty) {
          print('⚠️ [ChatService] /chats с параметрами вернул 500, пробуем без параметров...');
          try {
            response = await _apiClient.dio.get('/chats');
          } catch (_) {
            // Проверяем роль: оператор ли это
            bool isOperator = false;
            try {
              final authMe = await OfflineService().getCache('user_me');
              final role = authMe is Map ? authMe['role']?.toString() : null;
              isOperator = role == 'operator' || role == 'admin';
            } catch (_) {}

            if (isOperator) {
              try {
                response = await _apiClient.dio.get(
                  '/operator/chats',
                  queryParameters: query.isEmpty ? null : query,
                );
              } catch (_) {
                throw dioErr;
              }
            } else {
              throw dioErr;
            }
          }
        } else if (dioErr.response?.statusCode == 500 ||
                   dioErr.response?.statusCode == 404) {
          // Проверяем роль: для обычного пользователя НИКОГДА не дергаем /operator/chats,
          // чтобы сервер не возвращал 403 "Недостаточно прав"
          bool isOperator = false;
          try {
            final authMe = await OfflineService().getCache('user_me');
            final role = authMe is Map ? authMe['role']?.toString() : null;
            isOperator = role == 'operator' || role == 'admin';
          } catch (_) {}

          if (isOperator) {
            try {
              print('⚠️ [ChatService] пользователь оператор, пробуем fallback /operator/chats...');
              response = await _apiClient.dio.get(
                '/operator/chats',
                queryParameters: query.isEmpty ? null : query,
              );
            } catch (_) {
              throw dioErr;
            }
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      final data = response.data;
      print('🟢 [ChatService] GET /chats response type=${data.runtimeType}');

      List<Map<String, dynamic>> result = [];
      if (data is List) {
        result = data.map((e) {
          if (e is Map) return Map<String, dynamic>.from(e);
          return <String, dynamic>{};
        }).toList();
      } else if (data is Map) {
        final list = data['items'] ?? data['data'] ?? data['chats'];
        if (list is List) {
          result = list.map((e) {
            if (e is Map) return Map<String, dynamic>.from(e);
            return <String, dynamic>{};
          }).toList();
        }
      }

      // Если параметры не передавались на сервер или запрос был fallback-ом, фильтруем локально
      if (chatType != null && chatType.isNotEmpty) {
        result = result.where((c) => c['chat_type'] == chatType).toList();
      }
      if (archived == true) {
        result = result
            .where((c) => c['archived_at'] != null || c['is_archived'] == true)
            .toList();
      }

      // Проверяем недавно прочитанные чаты, чтобы предотвратить задержку репликации сервера
      final now = DateTime.now();
      _recentlyMarkedReadChatIds.removeWhere((_, time) => now.difference(time).inMinutes > 2);
      for (var c in result) {
        final id = c['id'] is num ? (c['id'] as num).toInt() : int.tryParse(c['id']?.toString() ?? '');
        if (id != null && _recentlyMarkedReadChatIds.containsKey(id)) {
          c['unread_count'] = 0;
        }
      }

      print('🔵 [ChatService] getChats result count=${result.length}');
      await _resolveMissingLastMessageTypes(result);
      // Кэшируем список чатов
      await _cacheChats(result);
      final totalUnread = result.fold<int>(0, (sum, c) => sum + ((c['unread_count'] as num?)?.toInt() ?? 0));
      _offlineService.updateUnreadChatCount(totalUnread);
      return result;
    } on DioException catch (e) {
      // Возвращаем кэш при ошибке сервера или сети
      final cached = await getCachedChatsFallback(chatType: chatType, archived: archived);
      if (cached.isNotEmpty) {
        print('🟡 [ChatService] Используем кэш чатов (${cached.length} чатов) из-за ошибки сети/сервера: ${e.response?.statusCode}');
        return cached;
      }
      throw _handleError(e);
    } catch (e) {
      final cached = await getCachedChatsFallback(chatType: chatType, archived: archived);
      if (cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  /// Кэшировать список чатов
  Future<void> _cacheChats(List<Map<String, dynamic>> chats) async {
    try {
      await _offlineService.saveCache('user_chats', chats);

      if (kIsWeb) return;

      // Также кэшируем каждый чат по chatId в SQLite
      final db = await DbService.instance.database;
      final batch = db.batch();
      for (var chat in chats) {
        final chatId = chat['id']?.toString() ?? '';
        if (chatId.isNotEmpty) {
          batch.insert(
            'messages',
            {
              'message_id': 'chat_meta_$chatId',
              'chat_id': int.tryParse(chatId) ?? 0,
              'data': jsonEncode(chat),
              'created_at': DateTime.now().toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }
      await batch.commit(noResult: true);
    } catch (e) {
      print('Ошибка кэширования чатов: $e');
    }
  }

  /// Получить кэшированный список чатов
  Future<List<Map<String, dynamic>>?> _getCachedChats() async {
    try {
      final cached = await _offlineService.getCache('user_chats');
      if (cached != null && cached is List && cached.isNotEmpty) {
        return cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (_) {}

    try {
      final db = await DbService.instance.database;
      final rows = await db.query(
        'messages',
        where: "message_id LIKE 'chat_meta_%'",
        orderBy: 'created_at DESC',
      );
      if (rows.isNotEmpty) {
        final list = <Map<String, dynamic>>[];
        for (final r in rows) {
          try {
            final dataStr = r['data'] as String?;
            if (dataStr != null) {
              final parsed = jsonDecode(dataStr);
              if (parsed is Map) {
                list.add(Map<String, dynamic>.from(parsed));
              }
            }
          } catch (_) {}
        }
        if (list.isNotEmpty) return list;
      }
    } catch (_) {}

    return null;
  }

  /// Получить кэшированный список чатов с локальной фильтрацией
  Future<List<Map<String, dynamic>>> getCachedChatsFallback({
    String? chatType,
    bool? archived,
  }) async {
    final cached = await _getCachedChats();
    if (cached == null || cached.isEmpty) return [];
    var result = List<Map<String, dynamic>>.from(cached);
    if (chatType != null && chatType.isNotEmpty) {
      result = result.where((c) => c['chat_type'] == chatType).toList();
    }
    if (archived == true) {
      result = result
          .where((c) => c['archived_at'] != null || c['is_archived'] == true)
          .toList();
    }
    return result;
  }

  /// Локально обновить статус закрепа в кэше
  Future<void> updateLocalChatPinned(int chatId, bool isPinned) async {
    try {
      final cached = await _getCachedChats();
      if (cached != null && cached.isNotEmpty) {
        final updated = cached.map((c) {
          final cId = c['id'] is num ? c['id'].toInt() : int.tryParse(c['id']?.toString() ?? '');
          if (cId == chatId) {
            final m = Map<String, dynamic>.from(c);
            m['is_pinned'] = isPinned;
            m['pinned'] = isPinned;
            return m;
          }
          return c;
        }).toList();
        await _offlineService.saveCache('user_chats', updated);
      }

      final db = await DbService.instance.database;
      final rows = await db.query(
        'messages',
        where: 'message_id = ?',
        whereArgs: ['chat_meta_$chatId'],
      );
      if (rows.isNotEmpty) {
        final dataStr = rows.first['data'] as String?;
        if (dataStr != null) {
          final data = jsonDecode(dataStr);
          if (data is Map) {
            final m = Map<String, dynamic>.from(data);
            m['is_pinned'] = isPinned;
            m['pinned'] = isPinned;
            await db.update(
              'messages',
              {'data': jsonEncode(m)},
              where: 'message_id = ?',
              whereArgs: ['chat_meta_$chatId'],
            );
          }
        }
      }
    } catch (e) {
      print('Ошибка локального обновления закрепа: $e');
    }
  }

  Future<Map<String, dynamic>> getCabinetChat(int cabinetId) async {
    try {
      final response = await _apiClient.dio.get('/cabinets/$cabinetId/chat');
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  /// Получить метаданные конкретного чата (`GET /chats/{chat_id}`) для прямого перехода из пуша/диплинка.
  /// При 403 или 404 бросает [ChatAccessException].
  Future<Map<String, dynamic>> getChatById(int chatId) async {
    try {
      final response = await _apiClient.dio.get('/chats/$chatId');
      final raw = response.data;
      if (raw is! Map) {
        throw Exception('Некорректный формат ответа чата');
      }
      final chat = Map<String, dynamic>.from(raw);
      await _resolveMissingLastMessageTypes([chat]);
      await _upsertChatMetaInCache(chat);
      return chat;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 403 || status == 404) {
        throw ChatAccessException(status!, 'Чат недоступен или удалён');
      }
      if (e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        final cached = await _getCachedChatMetaById(chatId);
        if (cached != null) return cached;
      }
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>?> _getCachedChatMetaById(int chatId) async {
    try {
      final cached = await _getCachedChats();
      if (cached != null) {
        for (final c in cached) {
          final id = c['id'] is num
              ? (c['id'] as num).toInt()
              : int.tryParse(c['id']?.toString() ?? '');
          if (id == chatId) return c;
        }
      }
      if (!kIsWeb) {
        final db = await DbService.instance.database;
        final rows = await db.query(
          'messages',
          where: 'message_id = ?',
          whereArgs: ['chat_meta_$chatId'],
        );
        if (rows.isNotEmpty) {
          final dataStr = rows.first['data'] as String?;
          if (dataStr != null) {
            final parsed = jsonDecode(dataStr);
            if (parsed is Map) return Map<String, dynamic>.from(parsed);
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _upsertChatMetaInCache(Map<String, dynamic> chat) async {
    try {
      final chatId = chat['id'] is num
          ? (chat['id'] as num).toInt()
          : int.tryParse(chat['id']?.toString() ?? '');
      if (chatId == null || chatId <= 0) return;

      final cached = await _getCachedChats() ?? <Map<String, dynamic>>[];
      final updated = List<Map<String, dynamic>>.from(cached);
      final idx = updated.indexWhere((c) {
        final id = c['id'] is num
            ? (c['id'] as num).toInt()
            : int.tryParse(c['id']?.toString() ?? '');
        return id == chatId;
      });
      if (idx != -1) {
        updated[idx] = chat;
      } else {
        updated.insert(0, chat);
      }
      await _offlineService.saveCache('user_chats', updated);

      if (!kIsWeb) {
        final db = await DbService.instance.database;
        await db.insert(
          'messages',
          {
            'message_id': 'chat_meta_$chatId',
            'chat_id': chatId,
            'data': jsonEncode(chat),
            'created_at': DateTime.now().toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    } catch (_) {}
  }

  /// Удалить чат из локального кэша (при событии `chat.deleted`).
  Future<void> removeChatFromCache(int chatId) async {
    try {
      final cached = await _getCachedChats();
      if (cached != null && cached.isNotEmpty) {
        final updated = cached.where((c) {
          final id = c['id'] is num
              ? (c['id'] as num).toInt()
              : int.tryParse(c['id']?.toString() ?? '');
          return id != chatId;
        }).toList();
        await _offlineService.saveCache('user_chats', updated);
      }
      await DbService.instance.deleteChatCache(chatId);
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>?> getMessages(
    int chatId, {
    int? beforeId,
    int? aroundId,
    int? afterId,
    int limit = 30,
  }) async {
    try {
      final query = <String, dynamic>{'limit': limit};
      if (beforeId != null) query['before_id'] = beforeId;
      if (aroundId != null) query['around_id'] = aroundId;
      if (afterId != null) query['after_id'] = afterId;

      final response = await _apiClient.dio.get(
        '/chats/$chatId/messages',
        queryParameters: query,
      );

      if (response.statusCode == 204) return null;
      if (response.data == null) return null;

      final messages = _extractMessagesList(response.data);
      if (afterId != null) {
        final newest = _pickNewestMessage(messages);
        if (newest != null) {
          _rememberFromMessageMap(chatId, newest);
        }
        for (final m in messages) {
          await DbService.instance.upsertCachedMessage(chatId, m);
        }
      } else if (beforeId == null && aroundId == null) {
        final newest = _pickNewestMessage(messages);
        if (newest != null) {
          _rememberFromMessageMap(chatId, newest);
        }
        // Кэшируем только первую страницу
        await DbService.instance.cacheMessages(chatId, messages);
      }
      return messages;
    } catch (e) {
      if (e is DioException) {
        if (e.response?.statusCode == 204) return null;
        if (e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout) {
          if (beforeId == null && afterId == null && aroundId == null) {
            return await DbService.instance.getCachedMessages(chatId);
          }
        }
        throw _handleError(e);
      }
      throw Exception('Ошибка формата: $e');
    }
  }

  Future<List<Map<String, dynamic>>?> getMessagesAround(
    int chatId,
    int messageId, {
    int limit = 30,
  }) async {
    return getMessages(chatId, aroundId: messageId, limit: limit);
  }

  Future<Map<String, dynamic>> sendTextMessage(
    int chatId,
    String text, {
    int? replyToId,
    String? clientToken,
  }) async {
    try {
      final data = <String, dynamic>{'text': text};
      if (replyToId != null) {
        data['reply_to_message_id'] = replyToId;
      }
      if (clientToken != null && clientToken.isNotEmpty) {
        data['client_token'] = clientToken;
      }
      final response = await _apiClient.dio.post(
        '/chats/$chatId/messages',
        data: data,
      );
      if (response.data is Map) {
        _rememberFromMessageMap(
          chatId,
          Map<String, dynamic>.from(response.data as Map),
        );
      }
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> sendMessageWithAttachments(
    int chatId,
    String? text,
    List<Map<String, dynamic>> attachments, {
    int? replyToId,
    String? clientToken,
  }) async {
    try {
      final data = <String, dynamic>{};
      if (text != null && text.isNotEmpty) data['text'] = text;
      if (attachments.isNotEmpty) data['attachments'] = attachments;
      if (replyToId != null) data['reply_to_message_id'] = replyToId;
      if (clientToken != null && clientToken.isNotEmpty) {
        data['client_token'] = clientToken;
      }

      final response = await _apiClient.dio.post(
        '/chats/$chatId/messages',
        data: data,
      );
      if (response.data is Map) {
        _rememberFromMessageMap(
          chatId,
          Map<String, dynamic>.from(response.data as Map),
          fallbackAttachments: attachments,
        );
      }
      return response.data;
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> markAsRead(int chatId) async {
    _recentlyMarkedReadChatIds[chatId] = DateTime.now();
    await _updateLocalChatUnreadCount(chatId, 0);

    try {
      print('🔵 [ChatService] markAsRead chatId=$chatId');
      await _apiClient.dio.post('/chats/$chatId/read');
      _chatReadController.add(chatId);
      print('🟢 [ChatService] markAsRead success chatId=$chatId');
    } on DioException catch (e) {
      print('🔴 [ChatService] markAsRead error chatId=$chatId: $e');
      throw _handleError(e);
    }
  }

  Future<void> _updateLocalChatUnreadCount(int chatId, int unreadCount) async {
    try {
      final cached = await _offlineService.getCache('user_chats');
      if (cached is List) {
        final list = cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        bool found = false;
        int totalUnread = 0;
        for (var c in list) {
          final id = c['id'] is num ? (c['id'] as num).toInt() : int.tryParse(c['id']?.toString() ?? '');
          if (id == chatId) {
            c['unread_count'] = unreadCount;
            found = true;
          }
          totalUnread += (c['unread_count'] as num?)?.toInt() ?? 0;
        }
        if (found) {
          await _offlineService.saveCache('user_chats', list);
          _offlineService.updateUnreadChatCount(totalUnread);
        }
      }

      if (!kIsWeb) {
        final db = await DbService.instance.database;
        final rows = await db.query(
          'messages',
          where: 'message_id = ?',
          whereArgs: ['chat_meta_$chatId'],
        );
        if (rows.isNotEmpty) {
          final dataStr = rows.first['data'] as String?;
          if (dataStr != null) {
            final parsed = Map<String, dynamic>.from(jsonDecode(dataStr));
            parsed['unread_count'] = unreadCount;
            await db.update(
              'messages',
              {'data': jsonEncode(parsed)},
              where: 'message_id = ?',
              whereArgs: ['chat_meta_$chatId'],
            );
          }
        }
      }
    } catch (e) {
      debugPrint('Error updating local chat unread count: $e');
    }
  }

  Future<void> addReaction(int chatId, int messageId, String emoji) async {
    try {
      await _apiClient.dio
          .post('/chats/$chatId/messages/$messageId/reactions/$emoji');
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> removeReaction(int chatId, int messageId, String emoji) async {
    try {
      await _apiClient.dio
          .delete('/chats/$chatId/messages/$messageId/reactions/$emoji');
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> editMessage(int chatId, int messageId, String newText) async {
    try {
      await _apiClient.dio.patch(
        '/chats/$chatId/messages/$messageId',
        data: {'text': newText},
      );
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> deleteMessage(int chatId, int messageId) async {
    print('🔵 [ChatService] deleteMessage chatId=$chatId, messageId=$messageId');
    if (!kIsWeb) {
      try {
        await DbService.instance.deleteCachedMessage(chatId, messageId.toString());
      } catch (_) {}
    }
    try {
      if (chatId > 0) {
        try {
          final res = await _apiClient.dio.delete('/chats/$chatId/messages/$messageId');
          if (res.statusCode != null && res.statusCode! >= 200 && res.statusCode! < 300) {
            print('🟢 [ChatService] deleteMessage /chats/$chatId/messages/$messageId success (${res.statusCode})');
            return;
          }
        } on DioException catch (e) {
          if (e.response?.statusCode != 404 && e.response?.statusCode != 405) {
            rethrow;
          }
        }

        // Fallback: try bulk delete endpoint with single ID
        try {
          final res = await _apiClient.dio.delete(
            '/chats/$chatId/messages',
            data: {'message_ids': [messageId]},
          );
          if (res.statusCode != null && res.statusCode! >= 200 && res.statusCode! < 300) {
            print('🟢 [ChatService] bulk delete /chats/$chatId/messages success (${res.statusCode})');
            return;
          }
        } on DioException catch (e) {
          if (e.response?.statusCode != 404 && e.response?.statusCode != 405) {
            rethrow;
          }
        }
      }
      // Fallback endpoint if /chats/$chatId/... is not used
      await _apiClient.dio.delete('/messages/$messageId');
      print('🟢 [ChatService] deleteMessage fallback /messages/$messageId completed');
    } on DioException catch (e) {
      print('🔴 [ChatService] deleteMessage error: $e');
      throw _handleError(e);
    }
  }

  Future<void> deleteMessages(int chatId, List<int> messageIds) async {
    if (messageIds.isEmpty) return;
    print('🔵 [ChatService] deleteMessages chatId=$chatId, count=${messageIds.length}');
    if (!kIsWeb) {
      try {
        await DbService.instance.deleteCachedMessages(
            chatId, messageIds.map((id) => id.toString()).toList());
      } catch (_) {}
    }
    try {
      if (chatId > 0) {
        try {
          final res = await _apiClient.dio.delete(
            '/chats/$chatId/messages',
            data: {'message_ids': messageIds},
          );
          if (res.statusCode != null && res.statusCode! >= 200 && res.statusCode! < 300) {
            print('🟢 [ChatService] deleteMessages bulk success (${res.statusCode})');
            return;
          }
        } on DioException catch (e) {
          if (e.response?.statusCode != 404 && e.response?.statusCode != 405) {
            rethrow;
          }
        }

        // Fallback: delete one by one via /chats/$chatId/messages/$id
        for (final id in messageIds) {
          try {
            await _apiClient.dio.delete('/chats/$chatId/messages/$id');
          } catch (_) {}
        }
        return;
      }
      // Fallback: delete one by one
      for (final id in messageIds) {
        try {
          await _apiClient.dio.delete('/messages/$id');
        } catch (_) {}
      }
    } on DioException catch (e) {
      print('🔴 [ChatService] deleteMessages error: $e');
      throw _handleError(e);
    }
  }

  Future<List<Map<String, dynamic>>> getPinnedMessages(int chatId) async {
    try {
      final response = await _apiClient.dio.get('/chats/$chatId/pinned');
      final data = response.data;
      if (data is List) {
        return data.map((e) => Map<String, dynamic>.from(e)).toList();
      }
      return [];
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<List<Map<String, dynamic>>> pinMessage(
      int chatId, int messageId) async {
    try {
      Response response =
          await _apiClient.dio.put('/chats/$chatId/pin/$messageId');
      if (response.statusCode == 404 || response.statusCode == 405) {
        response = await _apiClient.dio.put('/operator/chats/$chatId/pin/$messageId');
      }
      final data = response.data;
      if (data is List) {
        return data.map((e) => Map<String, dynamic>.from(e)).toList();
      }
      return [];
    } on DioException catch (e) {
      if (e.response?.statusCode == 404 || e.response?.statusCode == 405) {
        try {
          final response = await _apiClient.dio.put('/operator/chats/$chatId/pin/$messageId');
          final data = response.data;
          if (data is List) {
            return data.map((e) => Map<String, dynamic>.from(e)).toList();
          }
          return [];
        } catch (_) {}
      }
      throw _handleError(e);
    }
  }

  Future<List<Map<String, dynamic>>> unpinMessage(
      int chatId, int messageId) async {
    try {
      Response response =
          await _apiClient.dio.delete('/chats/$chatId/pin/$messageId');
      if (response.statusCode == 404 || response.statusCode == 405) {
        response = await _apiClient.dio.delete('/operator/chats/$chatId/pin/$messageId');
      }
      final data = response.data;
      if (data is List) {
        return data.map((e) => Map<String, dynamic>.from(e)).toList();
      }
      return [];
    } on DioException catch (e) {
      if (e.response?.statusCode == 404 || e.response?.statusCode == 405) {
        try {
          final response = await _apiClient.dio.delete('/operator/chats/$chatId/pin/$messageId');
          final data = response.data;
          if (data is List) {
            return data.map((e) => Map<String, dynamic>.from(e)).toList();
          }
          return [];
        } catch (_) {}
      }
      throw _handleError(e);
    }
  }

  Future<List<Map<String, dynamic>>> unpinAllMessages(int chatId) async {
    try {
      final response = await _apiClient.dio.delete('/chats/$chatId/pin');
      final data = response.data;
      if (data is List) {
        return data.map((e) => Map<String, dynamic>.from(e)).toList();
      }
      return [];
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> getGlobalChatSettings() async {
    try {
      final response = await _apiClient.dio.get('/chats/settings');
      return Map<String, dynamic>.from(response.data);
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> updateGlobalChatSettings(
      Map<String, dynamic> settings) async {
    try {
      final response =
          await _apiClient.dio.patch('/chats/settings', data: settings);
      return Map<String, dynamic>.from(response.data);
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> getChatSettings(int chatId) async {
    try {
      final response = await _apiClient.dio.get('/chats/$chatId/settings');
      return Map<String, dynamic>.from(response.data);
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> updateChatSettings(
      int chatId, Map<String, dynamic> settings) async {
    try {
      final response =
          await _apiClient.dio.patch('/chats/$chatId/settings', data: settings);
      return Map<String, dynamic>.from(response.data);
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> deleteChatSettings(int chatId) async {
    try {
      await _apiClient.dio.delete('/chats/$chatId/settings');
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> getGlobalSettings() async {
    return getGlobalChatSettings();
  }

  Future<Map<String, dynamic>> updateGlobalSettings(
      Map<String, dynamic> settings) async {
    return updateGlobalChatSettings(settings);
  }

  Future<void> resetChatSettings(int chatId) async {
    return deleteChatSettings(chatId);
  }

  Future<Map<String, dynamic>> updateChatWallpaper(
      int chatId, String? wallpaperUrl) async {
    try {
      final response = await _apiClient.dio.patch(
        '/chats/$chatId/wallpaper',
        data: {'wallpaper_url': wallpaperUrl},
      );
      return Map<String, dynamic>.from(response.data);
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<int> getSupportChatId() async {
    final chats = await getChats();
    final supportChat = chats.firstWhere(
      (chat) => chat['chat_type'] == 'support',
      orElse: () => throw Exception('Чат поддержки не найден'),
    );
    final rawId = supportChat['id'];
    if (rawId is num) return rawId.toInt();
    return int.tryParse(rawId?.toString() ?? '') ?? 0;
  }

  /// Закрепить чат в своем списке
  /// PUT /chats/{chat_id}/pin-chat -> 204
  Future<void> pinChat(int chatId) async {
    try {
      await _apiClient.dio.put('/chats/$chatId/pin-chat');
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  /// Открепить чат в своем списке
  /// DELETE /chats/{chat_id}/pin-chat -> 204
  Future<void> unpinChat(int chatId) async {
    try {
      try {
        await _apiClient.dio.delete('/chats/$chatId/pin-chat');
      } on DioException catch (e) {
        if (e.response?.statusCode == 404 || e.response?.statusCode == 405) {
          await _apiClient.dio.delete('/chats/$chatId/unpin-chat');
        } else {
          rethrow;
        }
      }
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<void> deleteChat(int chatId) async {
    try {
      await _apiClient.dio.delete('/chats/$chatId');
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  Future<Map<String, dynamic>> getChatAttachments(
    int chatId, {
    String? type,
    int page = 1,
    int size = 20,
  }) async {
    try {
      final query = <String, dynamic>{
        'page': page,
        'size': size,
      };
      if (type != null) {
        query['type'] = type;
      }
      final response = await _apiClient.dio.get(
        '/chats/$chatId/attachments',
        queryParameters: query,
      );
      final data = response.data;
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      if (data is List) {
        return {
          'items':
              data.map((e) => Map<String, dynamic>.from(e as Map)).toList(),
          'total': data.length,
          'page': page,
          'size': size,
          'pages': 1,
        };
      }
      return {
        'items': [],
        'total': 0,
        'page': page,
        'size': size,
        'pages': 0,
      };
    } on DioException catch (e) {
      throw _handleError(e);
    }
  }

  /// Сообщает серверу, что пользователь печатает (или прекратил печатать).
  Future<void> sendTyping(int chatId, {required bool active}) async {
    try {
      await _apiClient.dio.post(
        '/chats/$chatId/typing',
        data: {'active': active},
      );
    } catch (_) {}
  }

  String _handleError(DioException e) {
    if (e.response?.statusCode == 500) {
      String detail = '';
      if (e.response?.data != null) {
        if (e.response!.data is Map && e.response!.data['detail'] != null) {
          detail = ': ${e.response!.data['detail']}';
        } else if (e.response!.data is String) {
          final s = (e.response!.data as String).trim();
          if (s.isNotEmpty && !s.contains('<html') && s.length < 200) {
            detail = ': $s';
          }
        }
      }
      return 'Внутренняя ошибка сервера (500)$detail. На стороне сервера произошел сбой при получении чатов. Попробуйте обновить позже.';
    }
    if (e.response?.statusCode == 403) {
      final path = e.requestOptions.path;
      final serverDetail = (e.response?.data is Map && e.response?.data['detail'] != null)
          ? e.response!.data['detail'].toString()
          : '';
      final prefix = serverDetail.isNotEmpty ? '$serverDetail: ' : '';

      if (path.contains('/pin/')) {
        return '$prefixна сервере закреплять сообщения в этом чате разрешено только операторам.';
      }
      if (path.contains('/pin-chat')) {
        return '$prefixу вас нет прав для закрепления этого чата на сервере.';
      }
      if (path.contains('/messages') && e.requestOptions.method == 'DELETE') {
        return '$prefixна сервере разрешено удалять только свои сообщения.';
      }
      if (path.contains('/operator/')) {
        return '$prefixраздел или действие предназначены только для операторов SAVT.';
      }
      return serverDetail.isNotEmpty ? serverDetail : 'Недостаточно прав (403). Действие не разрешено для вашей учетной записи.';
    }
    if (e.response?.statusCode == 413) {
      return 'Файл слишком большой';
    }
    if (e.response?.statusCode == 429) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      if (detail is String && detail.isNotEmpty) return detail;
      return 'Суточный лимит загрузок исчерпан (500 МБ). Попробуйте позже';
    }
    if (e.response?.statusCode == 422) {
      return 'Проверьте введённые данные';
    }
    if (e.response?.statusCode == 502 ||
        e.response?.statusCode == 503 ||
        e.response?.statusCode == 504) {
      final detail = e.response?.data is Map ? e.response?.data['detail'] : null;
      if (detail is String && detail.isNotEmpty) return detail;
      return 'Сервис временно недоступен, попробуйте ещё раз через минуту';
    }
    if (e.response?.data is Map && e.response?.data['detail'] != null) {
      final detail = e.response!.data['detail'];
      if (detail is String && detail.isNotEmpty) return detail;
      if (detail is List) {
        return 'Проверьте введённые данные';
      }
      return detail.toString();
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout) {
      return 'Таймаут соединения. Проверьте подключение к серверу.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Ошибка подключения. Проверьте интернет-соединение.';
    }
    if (e.response?.statusCode == 401) {
      return 'Сессия истекла. Войдите заново.';
    }
    if (e.response?.statusCode == 404) {
      return 'Чат или сообщение не найдены (404).';
    }
    return 'Ошибка загрузки данных: ${e.message}';
  }
}
