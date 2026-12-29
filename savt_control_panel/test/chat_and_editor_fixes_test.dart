import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/main.dart';
import 'package:control_panel/screens/chat_screen.dart';
import 'package:control_panel/screens/chats_screen.dart';
import 'package:control_panel/screens/favorites_screen.dart';
import 'package:control_panel/screens/image_editor_screen.dart';
import 'package:control_panel/screens/knowledge_screen.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/auth_service.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/chat_service.dart';
import 'package:control_panel/services/favorites_service.dart';
import 'package:control_panel/services/knowledge_service.dart';
import 'package:control_panel/services/preferences_service.dart';
import 'package:control_panel/services/reclamations_service.dart';
import 'package:control_panel/services/service_request_service.dart';
import 'package:control_panel/services/token_storage.dart';
import 'package:control_panel/services/upload_service.dart';
import 'package:control_panel/services/user_events_service.dart';
import 'package:control_panel/widgets/voice_message_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final valid1x1Png = Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ]);

  int messageFetchCountForChat101 = 0;

  String? activeRecordingPath;
  int sendVoicePostCount = 0;
  late File tempSampleVoiceFile;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.init();
    messageFetchCountForChat101 = 0;
    activeRecordingPath = null;
    sendVoicePostCount = 0;
    tempSampleVoiceFile = File('${Directory.systemTemp.path}/test_sample_voice_101.m4a')
      ..writeAsBytesSync(const [1, 2, 3, 4, 5, 6]);

    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        if (call.method == 'read') {
          final key = call.arguments?['key']?.toString();
          if (key == 'access_token' || key == 'refresh_token') {
            return 'test-token';
          }
        }
        return null;
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      (call) async => null,
    );
    messenger.setMockStreamHandler(
      const EventChannel('xyz.luan/audioplayers.global/events'),
      MockStreamHandler.inline(onListen: (_, __) {}),
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        final playerId = (call.arguments is Map) ? call.arguments['playerId']?.toString() : null;
        if (call.method == 'create' && playerId != null) {
          messenger.setMockStreamHandler(
            EventChannel('xyz.luan/audioplayers/events/$playerId'),
            MockStreamHandler.inline(onListen: (_, __) {}),
          );
        }
        return 1;
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async {
        if (call.method == 'create' && call.arguments is Map) {
          final recorderId = call.arguments['recorderId']?.toString();
          if (recorderId != null) {
            messenger.setMockStreamHandler(
              EventChannel('com.llfbandit.record/events/$recorderId'),
              MockStreamHandler.inline(onListen: (_, __) {}),
            );
          }
          return null;
        }
        if (call.method == 'hasPermission') return true;
        if (call.method == 'start') {
          activeRecordingPath = call.arguments?['path']?.toString();
          if (activeRecordingPath != null) {
            File(activeRecordingPath!).writeAsBytesSync(const [1, 2, 3, 4, 5, 6]);
          }
          return null;
        }
        if (call.method == 'stop') {
          final path = activeRecordingPath;
          activeRecordingPath = null;
          return path;
        }
        if (call.method == 'isRecording') return activeRecordingPath != null;
        if (call.method == 'isPaused') return false;
        return null;
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );

    tokenStorage = TokenStorage();
    apiClient = ApiClient(tokenStorage);

    apiClient.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final path = options.uri.path;
          final entityType = options.uri.queryParameters['entity_type'];
          if (path == '/auth/me') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'id': 77, 'username': 'tester', 'full_name': 'Тест Тестов'},
              ),
            );
          }
          if (path == '/kb/categories' || path == '/faq/categories') {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: []),
            );
          }
          if (path == '/kb/articles') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'items': [
                    {
                      'id': 1,
                      'title': 'Тестовая статья',
                      'description': 'Описание статьи',
                      'is_favorited': true,
                      'tags': [],
                      'attachment_count': 0,
                    },
                  ],
                },
              ),
            );
          }
          if (path == '/kb/articles/1') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'id': 1,
                  'title': 'Тестовая статья',
                  'description': 'Подробное содержание статьи',
                  'is_favorited': true,
                  'attachments': [],
                },
              ),
            );
          }
          if (path == '/faq/entries') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'items': [
                    {
                      'id': 10,
                      'question': 'Частый вопрос?',
                      'answer': 'Ответ на частый вопрос',
                      'is_favorited': true,
                    },
                  ],
                },
              ),
            );
          }
          if (path == '/faq/entries/10') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'id': 10,
                  'question': 'Частый вопрос?',
                  'answer': 'Ответ на частый вопрос',
                  'is_favorited': true,
                },
              ),
            );
          }
          if (path == '/favorites' && entityType == 'kb_article') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'items': [
                    {
                      'entity_id': 1,
                      'title': 'Тестовая статья',
                      'description': 'Описание статьи',
                    },
                  ],
                },
              ),
            );
          }
          if (path == '/favorites' && entityType == 'faq_entry') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'items': [
                    {
                      'entity_id': 10,
                      'question': 'Частый вопрос?',
                      'answer': 'Ответ на частый вопрос',
                    },
                  ],
                },
              ),
            );
          }
          if (path == '/chats') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 101,
                    'chat_type': 'support',
                    'cabinet_name': 'Голосовой чат',
                    'last_message_text': null,
                    'last_message_at': '2026-11-30T10:00:00Z',
                    'unread_count': 0,
                  },
                  {
                    'id': 102,
                    'chat_type': 'cabinet',
                    'cabinet_name': 'Чат с геопозицией',
                    'last_message_text': '',
                    'last_message_at': '2026-11-30T10:01:00Z',
                    'unread_count': 0,
                  },
                  {
                    'id': 103,
                    'chat_type': 'cabinet',
                    'cabinet_name': 'Чат с файлом',
                    'last_message_text': null,
                    'last_message_at': '2026-11-30T10:02:00Z',
                    'unread_count': 0,
                  },
                  {
                    'id': 104,
                    'chat_type': 'cabinet',
                    'cabinet_name': 'Чат с фото',
                    'last_message_text': null,
                    'last_message_at': '2026-11-30T10:03:00Z',
                    'unread_count': 0,
                  },
                ],
              ),
            );
          }
          if (path == '/chats/101/messages') {
            if (options.method.toUpperCase() == 'POST') {
              sendVoicePostCount++;
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 201,
                  data: {
                    'id': 1002 + sendVoicePostCount,
                    'chat_id': 101,
                    'sender_id': 77,
                    'text': '',
                    'created_at': '2026-11-30T10:05:00Z',
                    'attachments': options.data is Map ? options.data['attachments'] ?? [] : [],
                  },
                ),
              );
            }
            messageFetchCountForChat101++;
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 1001,
                    'chat_id': 101,
                    'sender_id': 77,
                    'text': '',
                    'voice_url': 'http://127.0.0.1:1/voice_3s.m4a',
                    'created_at': '2026-11-30T10:00:00Z',
                    'attachments': [
                      {
                        'id': 1,
                        'file_url': 'http://127.0.0.1:1/voice_3s.m4a',
                        'local_path': tempSampleVoiceFile.path,
                        'file_name': 'voice_3s.m4a',
                        'mime_type': 'audio/m4a',
                        'duration_seconds': 3,
                      },
                    ],
                  },
                ],
              ),
            );
          }
          if (path == '/chats/102/messages') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 1002,
                    'chat_id': 102,
                    'sender_id': 77,
                    'text': '',
                    'created_at': '2026-11-30T10:01:00Z',
                    'attachments': [
                      {
                        'id': 2,
                        'latitude': 55.7558,
                        'longitude': 37.6173,
                      },
                    ],
                  },
                ],
              ),
            );
          }
          if (path == '/chats/103/messages') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 1003,
                    'chat_id': 103,
                    'sender_id': 77,
                    'text': '',
                    'created_at': '2026-11-30T10:02:00Z',
                    'attachments': [
                      {
                        'id': 3,
                        'file_url': 'https://example.com/manual.pdf',
                        'file_name': 'manual.pdf',
                        'mime_type': 'application/pdf',
                      },
                    ],
                  },
                ],
              ),
            );
          }
          if (path == '/chats/104/messages') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 1004,
                    'chat_id': 104,
                    'sender_id': 77,
                    'text': '',
                    'created_at': '2026-11-30T10:03:00Z',
                    'attachments': [
                      {
                        'id': 4,
                        'file_url': 'https://example.com/photo.jpg',
                        'file_name': 'photo.jpg',
                        'mime_type': 'image/jpeg',
                      },
                    ],
                  },
                ],
              ),
            );
          }
          if (path == '/chats/105') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'id': 105, 'chat_type': 'support', 'cabinet_name': 'Тест голоса'},
              ),
            );
          }
          if (path == '/chats/105/pinned' || path == '/chats/105/reactions/my') {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: []),
            );
          }
          if (path == '/chats/105/settings' || path == '/chats/settings/global') {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: {}),
            );
          }
          if (path == '/chats/105/messages') {
            if (options.method.toUpperCase() == 'POST') {
              sendVoicePostCount++;
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 201,
                  data: {
                    'id': 2001 + sendVoicePostCount,
                    'chat_id': 105,
                    'sender_id': 77,
                    'text': '',
                    'voice_url': 'http://127.0.0.1:1/voice_new.m4a',
                    'created_at': '2026-11-30T10:05:00Z',
                    'attachments': options.data is Map ? options.data['attachments'] ?? [] : [],
                  },
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: []),
            );
          }
          if (options.responseType == ResponseType.stream) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: ResponseBody.fromBytes(const [1, 2, 3, 4], 200),
              ),
            );
          }
          if (path.contains('/upload')) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'file_url': 'http://127.0.0.1:1/voice_new.m4a',
                  'url': 'http://127.0.0.1:1/voice_new.m4a',
                },
              ),
            );
          }
          return handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: {}),
          );
        },
      ),
    );

    authService = AuthService(apiClient, tokenStorage);
    cabinetService = CabinetService(apiClient);
    chatService = ChatService(apiClient);
    uploadService = UploadService(apiClient);
    knowledgeService = KnowledgeService(apiClient);
    favoritesService = FavoritesService(apiClient);
    serviceRequestService = ServiceRequestService(apiClient);
    reclamationsService = ReclamationsService(apiClient);
    userEventsService = UserEventsService(apiClient, tokenStorage);
  });

  tearDown(() async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      null,
    );
    messenger.setMockStreamHandler(
      const EventChannel('xyz.luan/audioplayers.global/events'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (tempSampleVoiceFile.existsSync()) {
      tempSampleVoiceFile.deleteSync();
    }
    await tokenStorage.clearTokens();
  });

  testWidgets('KnowledgeScreen opens article and FAQ bottom sheets at equal 0.75 height',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: KnowledgeScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Тестовая статья'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final articleContainer = find
        .ancestor(
          of: find.text('Подробное содержание статьи'),
          matching: find.byType(Container),
        )
        .evaluate()
        .where((el) => tester.getSize(find.byWidget(el.widget)).height == 600.0)
        .toList();
    expect(articleContainer, isNotEmpty);

    // Close article sheet
    Navigator.of(tester.element(find.text('Подробное содержание статьи'))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    // Switch to FAQ tab
    await tester.tap(find.text('Частые вопросы'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('Частый вопрос?'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final faqContainer = find
        .ancestor(
          of: find.text('Ответ на частый вопрос'),
          matching: find.byType(Container),
        )
        .evaluate()
        .where((el) => tester.getSize(find.byWidget(el.widget)).height == 600.0)
        .toList();
    expect(faqContainer, isNotEmpty);
  });

  testWidgets('FavoritesScreen opens article and FAQ bottom sheets at equal 0.75 height',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: FavoritesScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Тестовая статья').first);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final articleSheets = find
        .ancestor(
          of: find.text('Подробное содержание статьи').last,
          matching: find.byType(Container),
        )
        .evaluate()
        .where((el) => tester.getSize(find.byWidget(el.widget)).height == 600.0)
        .toList();
    expect(articleSheets, isNotEmpty);

    Navigator.of(tester.element(find.text('Подробное содержание статьи').last)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('Вопросы').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('Частый вопрос?').first);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    final faqSheets = find
        .ancestor(
          of: find.text('Ответ на частый вопрос').last,
          matching: find.byType(Container),
        )
        .evaluate()
        .where((el) => tester.getSize(find.byWidget(el.widget)).height == 600.0)
        .toList();
    expect(faqSheets, isNotEmpty);
  });

  testWidgets('ImageEditorScreen color palette clears bottom system navigation padding',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(400, 800),
          padding: EdgeInsets.only(bottom: 48),
        ),
        child: MaterialApp(
          home: ImageEditorScreen(imageBytes: valid1x1Png),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final paletteRect = tester.getRect(find.byType(ListView));
    expect(paletteRect.bottom, lessThanOrEqualTo(800.0 - 48.0));
  });

  test('ChatService classifies voice, location, file, video, image and enriches getChats',
      () async {
    expect(
      ChatService.formatLastMessagePreview({
        'last_message_text': null,
        'last_message_at': '2026-11-30T10:00:00Z',
        'last_message_type': 'voice',
      }),
      '🎤 Голосовое сообщение',
    );
    expect(
      ChatService.formatLastMessagePreview({
        'last_message_text': '',
        'last_message_at': '2026-11-30T10:00:00Z',
        'last_message_type': 'location',
      }),
      '📍 Геолокация',
    );
    expect(
      ChatService.formatLastMessagePreview({
        'last_message_text': '',
        'last_message_at': '2026-11-30T10:00:00Z',
        'last_message_type': 'file',
      }),
      '📎 Файл',
    );
    expect(
      ChatService.formatLastMessagePreview({
        'last_message_text': '',
        'last_message_at': '2026-11-30T10:00:00Z',
        'last_message_type': 'video',
      }),
      '🎥 Видеозапись',
    );
    expect(
      ChatService.formatLastMessagePreview({
        'last_message_text': '',
        'last_message_at': '2026-11-30T10:00:00Z',
        'last_message_type': 'image',
      }),
      '📷 Фотография',
    );
    expect(
      ChatService.formatLastMessagePreview({
        'last_message_text': '',
        'last_message_at': '2026-11-30T10:00:00Z',
      }),
      '📎 Вложение',
    );

    final chats = await chatService.getChats();
    expect(chats.length, 4);
    expect(chats[0]['last_message_type'], 'voice');
    expect(chats[1]['last_message_type'], 'location');
    expect(chats[2]['last_message_type'], 'file');
    expect(chats[3]['last_message_type'], 'image');
    expect(messageFetchCountForChat101, 1);

    // Second call with unchanged last_message_at reuses cache without re-fetching /messages
    final cachedChats = await chatService.getChats();
    expect(cachedChats[0]['last_message_type'], 'voice');
    expect(messageFetchCountForChat101, 1);
  });

  testWidgets('ChatsScreen renders voice, location, file and photo labels accurately',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: ChatsScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('🎤 Голосовое сообщение'), findsOneWidget);
    expect(find.text('📍 Геолокация'), findsOneWidget);
    expect(find.text('📎 Файл'), findsOneWidget);
    expect(find.text('📷 Фотография'), findsOneWidget);
  });

  testWidgets('ChatScreen sends voice once and renders only one VoiceMessagePlayer',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: ChatScreen(chatId: '105')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(VoiceMessagePlayer), findsNothing);

    // Start recording via long press on mic button and verify rapid double-tap send sends only 1 voice message
    await tester.longPress(find.byIcon(Icons.mic));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final sendVoiceBtn = find.byIcon(Icons.arrow_upward_rounded);
    expect(sendVoiceBtn, findsOneWidget);

    await tester.tap(sendVoiceBtn);
    await tester.tap(sendVoiceBtn, warnIfMissed: false);
    for (int i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(sendVoicePostCount, 1);
    expect(find.byType(VoiceMessagePlayer), findsOneWidget);
  });

  testWidgets('ChatScreen message action sheet suppresses keyboard on reaction/pin and keeps focus on Reply',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: ChatScreen(chatId: '102')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final msgFinder = find.text('Открыть на карте');
    expect(msgFinder, findsOneWidget);

    EditableText inputEditable() =>
        tester.widget<EditableText>(find.byType(EditableText).first);

    // 1. Открываем меню действий и ставим реакцию — клавиатура не должна открываться
    await tester.longPress(msgFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Ответить'), findsOneWidget);
    await tester.tap(find.text('👍'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(inputEditable().focusNode.hasFocus, isFalse);

    // 2. Открываем меню действий и нажимаем «Ответить» — поле ввода получает и удерживает фокус
    await tester.longPress(msgFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Ответить'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('В ответ на'), findsOneWidget);
    expect(inputEditable().focusNode.hasFocus, isTrue);

    // 3. Свайп влево по сообщению тоже удерживает фокус на поле ввода
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.drag(msgFinder, const Offset(-100, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('В ответ на'), findsOneWidget);
    expect(inputEditable().focusNode.hasFocus, isTrue);
  });

  test('ChatService.getChatById and getMessages(afterId) behave per backend sync spec', () async {
    int? capturedAfterId;
    apiClient.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/chats/901') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'id': 901, 'chat_type': 'cabinet', 'cabinet_name': 'ШУ-901'},
              ),
            );
          }
          if (options.path == '/chats/903') {
            return handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response(requestOptions: options, statusCode: 403),
              ),
            );
          }
          if (options.path == '/chats/904') {
            return handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response(requestOptions: options, statusCode: 404),
              ),
            );
          }
          if (options.path == '/chats/901/messages') {
            final rawAfter = options.queryParameters['after_id'];
            capturedAfterId = rawAfter is num ? rawAfter.toInt() : int.tryParse('$rawAfter');
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 5002,
                    'chat_id': 901,
                    'sender_id': 2,
                    'sender_name': 'Ася',
                    'sender_role': 'bot',
                    'text': 'Пропущенное сообщение',
                    'created_at': '2026-12-28T10:02:00Z',
                  },
                ],
              ),
            );
          }
          handler.next(options);
        },
      ),
    );

    final chat = await chatService.getChatById(901);
    expect(chat['id'], 901);
    expect(chat['cabinet_name'], 'ШУ-901');

    await expectLater(
      () => chatService.getChatById(903),
      throwsA(isA<ChatAccessException>().having((e) => e.statusCode, 'statusCode', 403)),
    );
    await expectLater(
      () => chatService.getChatById(904),
      throwsA(isA<ChatAccessException>().having((e) => e.statusCode, 'statusCode', 404)),
    );

    final missed = await chatService.getMessages(901, afterId: 5000, limit: 100);
    expect(capturedAfterId, 5000);
    expect(missed, isNotNull);
    expect(missed!.single['id'], 5002);
  });

  testWidgets('ChatScreen inserts WS message.created without REST refetch, deduplicates, and handles chat.cleared',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: ChatScreen(chatId: '101')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final initialFetchCount = messageFetchCountForChat101;
    expect(initialFetchCount, 1);

    userEventsService.onChatRoomEvent?.call(101, {
      'type': 'message.created',
      'chat_id': 101,
      'data': {
        'id': 3001,
        'chat_id': 101,
        'sender_id': 2,
        'sender_name': 'Оператор',
        'sender_role': 'operator',
        'client_token': 'tok-ws-1',
        'text': 'Мгновенное WS-сообщение',
        'created_at': '2026-12-28T10:10:00Z',
        'attachments': [],
      },
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Мгновенное WS-сообщение'), findsOneWidget);
    // Не должно быть повторного полного GET /messages при обычном message.created
    expect(messageFetchCountForChat101, initialFetchCount);

    // Дубликат по client_token не создаёт вторую запись
    userEventsService.onChatRoomEvent?.call(101, {
      'type': 'message.created',
      'chat_id': 101,
      'data': {
        'id': 3001,
        'chat_id': 101,
        'sender_id': 2,
        'sender_name': 'Оператор',
        'sender_role': 'operator',
        'client_token': 'tok-ws-1',
        'text': 'Мгновенное WS-сообщение',
        'created_at': '2026-12-28T10:10:00Z',
        'attachments': [],
      },
    });
    await tester.pump();
    expect(find.text('Мгновенное WS-сообщение'), findsOneWidget);

    // chat.cleared очищает сообщения в UI
    userEventsService.onChatRoomEvent?.call(101, {
      'type': 'chat.cleared',
      'chat_id': 101,
      'data': {'id': 101},
    });
    await tester.pump();
    expect(find.text('Мгновенное WS-сообщение'), findsNothing);
  });

  testWidgets('ChatScreen handles message.read, debounced read for incoming message, and pinned WS refresh',
      (WidgetTester tester) async {
    int readCalls105 = 0;
    int pinnedCalls105 = 0;
    int messagesCalls105 = 0;

    apiClient.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/chats/105/read' &&
              options.method.toUpperCase() == 'POST') {
            readCalls105++;
            return handler.resolve(
              Response(requestOptions: options, statusCode: 204),
            );
          }
          if (options.path == '/chats/105/pinned') {
            pinnedCalls105++;
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: pinnedCalls105 <= 1
                    ? []
                    : [
                        {
                          'id': 4001,
                          'chat_id': 105,
                          'sender_id': 77,
                          'sender_name': 'Я',
                          'text': 'Закреплено через WS',
                          'created_at': '2026-12-29T10:00:00Z',
                        }
                      ],
              ),
            );
          }
          if (options.path == '/chats/105/messages') {
            messagesCalls105++;
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 4002,
                    'chat_id': 105,
                    'sender_id': 77,
                    'sender_name': 'Я',
                    'text': 'Моё сообщение 2',
                    'is_read': false,
                    'created_at': '2026-12-29T10:02:00Z',
                  },
                  {
                    'id': 4001,
                    'chat_id': 105,
                    'sender_id': 77,
                    'sender_name': 'Я',
                    'text': 'Моё сообщение 1',
                    'is_read': false,
                    'created_at': '2026-12-29T10:01:00Z',
                  },
                ],
              ),
            );
          }
          handler.next(options);
        },
      ),
    );

    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const MaterialApp(home: ChatScreen(chatId: '105')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Начальные 2 собственных сообщения отображаются с одинарной галочкой (Icons.done)
    expect(find.byIcon(Icons.done), findsNWidgets(2));
    expect(find.byIcon(Icons.done_all), findsNothing);
    final initialReadCalls = readCalls105;
    final initialPinnedCalls = pinnedCalls105;
    final initialMessagesCalls = messagesCalls105;

    // 1. WS message.read от reader_id == currentUser.id (77) игнорируется
    userEventsService.onChatRoomEvent?.call(105, {
      'type': 'message.read',
      'chat_id': 105,
      'data': {
        'message_ids': [4001],
        'reader_id': 77,
      },
    });
    await tester.pump();
    expect(find.byIcon(Icons.done_all), findsNothing);

    // 2. WS message.read от оператора (reader_id == 1) мгновенно обновляет галочки без GET /messages
    userEventsService.onChatRoomEvent?.call(105, {
      'type': 'message.read',
      'chat_id': 105,
      'data': {
        'message_ids': [4002],
        'reader_id': 1,
      },
    });
    await tester.pump();
    expect(find.byIcon(Icons.done_all), findsNWidgets(2));
    expect(messagesCalls105, initialMessagesCalls);

    // 3. Входящие message.created на активном экране отмечают прочитанным с debounce (один POST /read)
    userEventsService.onChatRoomEvent?.call(105, {
      'type': 'message.created',
      'chat_id': 105,
      'data': {
        'id': 4003,
        'chat_id': 105,
        'sender_id': 1,
        'sender_name': 'Оператор',
        'sender_role': 'operator',
        'text': 'Первое входящее',
        'created_at': '2026-12-29T10:03:00Z',
        'attachments': [],
      },
    });
    userEventsService.onChatRoomEvent?.call(105, {
      'type': 'message.created',
      'chat_id': 105,
      'data': {
        'id': 4004,
        'chat_id': 105,
        'sender_id': 1,
        'sender_name': 'Оператор',
        'sender_role': 'operator',
        'text': 'Второе входящее',
        'created_at': '2026-12-29T10:03:05Z',
        'attachments': [],
      },
    });
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    expect(readCalls105, initialReadCalls + 1);

    // 4. message.pinned вызывает одиночный GET /pinned
    userEventsService.onChatRoomEvent?.call(105, {
      'type': 'message.pinned',
      'chat_id': 105,
      'data': {'message_id': 4001},
    });
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(pinnedCalls105, initialPinnedCalls + 1);
    expect(find.textContaining('Закреплено через WS'), findsOneWidget);
  });

  test('UploadService sets extended send/receive timeouts for attachment, voice, and transcribe', () async {
    Duration? attachmentSendTimeout;
    Duration? attachmentReceiveTimeout;
    Duration? voiceSendTimeout;
    Duration? voiceReceiveTimeout;
    Duration? transcribeSendTimeout;
    Duration? transcribeReceiveTimeout;

    apiClient.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/upload/attachment') {
            attachmentSendTimeout = options.sendTimeout;
            attachmentReceiveTimeout = options.receiveTimeout;
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'url': '/static/files/test.bin?md5=1&expires=999'},
              ),
            );
          }
          if (options.path == '/upload/voice') {
            voiceSendTimeout = options.sendTimeout;
            voiceReceiveTimeout = options.receiveTimeout;
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'url': '/static/voices/test.m4a?md5=1&expires=999'},
              ),
            );
          }
          if (options.path == '/upload/transcribe') {
            transcribeSendTimeout = options.sendTimeout;
            transcribeReceiveTimeout = options.receiveTimeout;
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'text': 'Расшифрованный текст'},
              ),
            );
          }
          handler.next(options);
        },
      ),
    );

    final urlAtt = await uploadService.uploadAttachmentBytes(
      Uint8List.fromList([1, 2, 3, 4]),
      'doc.pdf',
    );
    expect(urlAtt, contains('/static/files/test.bin'));
    expect(attachmentSendTimeout?.inSeconds, greaterThanOrEqualTo(90));
    expect(attachmentReceiveTimeout?.inSeconds, greaterThanOrEqualTo(90));

    final urlVoice = await uploadService.uploadVoice(tempSampleVoiceFile.path);
    expect(urlVoice, contains('/static/voices/test.m4a'));
    expect(voiceSendTimeout?.inSeconds, greaterThanOrEqualTo(45));
    expect(voiceReceiveTimeout?.inSeconds, greaterThanOrEqualTo(45));

    voiceSendTimeout = null;
    voiceReceiveTimeout = null;
    final urlVoiceWebBytes = await uploadService.uploadVoiceBytes(
      Uint8List.fromList([1, 2, 3, 4]),
      fileName: 'voice_3s.webm',
    );
    expect(urlVoiceWebBytes, contains('/static/voices/test.m4a'));
    expect(voiceSendTimeout?.inSeconds, greaterThanOrEqualTo(45));
    expect(voiceReceiveTimeout?.inSeconds, greaterThanOrEqualTo(45));

    final text = await uploadService.transcribeVoice(urlVoice);
    expect(text, 'Расшифрованный текст');
    expect(transcribeSendTimeout?.inSeconds, greaterThanOrEqualTo(60));
    expect(transcribeReceiveTimeout?.inSeconds, greaterThanOrEqualTo(60));
  });
}
