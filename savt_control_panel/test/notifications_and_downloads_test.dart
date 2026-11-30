import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/main.dart';
import 'package:control_panel/screens/chat_screen.dart';
import 'package:control_panel/screens/knowledge_screen.dart';
import 'package:control_panel/screens/my_documents_screen.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/auth_service.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/chat_service.dart';
import 'package:control_panel/services/download_manager.dart';
import 'package:control_panel/services/favorites_service.dart';
import 'package:control_panel/services/knowledge_service.dart';
import 'package:control_panel/services/preferences_service.dart';
import 'package:control_panel/services/reclamations_service.dart';
import 'package:control_panel/services/service_request_service.dart';
import 'package:control_panel/services/token_storage.dart';
import 'package:control_panel/services/upload_service.dart';
import 'package:control_panel/services/user_events_service.dart';
import 'package:control_panel/utils/app_notifications.dart';
import 'package:control_panel/widgets/document_action_button.dart';
import 'package:control_panel/widgets/kb_attachment_tile.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempTestDir;
  Completer<void>? pendingDownloadCompleter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.init();
    tempTestDir = Directory.systemTemp.createTempSync('savt_dl_test_');
    pendingDownloadCompleter = null;

    DownloadManager.instance.tasksNotifier.value = [];
    DownloadManager.instance.currentTaskNotifier.value = null;
    DownloadManager.instance.isMinimizedNotifier.value = false;

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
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
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempTestDir.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.savt.savt_control_panel/downloads'),
      (call) async => '${tempTestDir.path}/${call.arguments['fileName']}',
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('open_file'),
      (call) async => {'type': 0, 'message': 'done'},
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
        final playerId =
            (call.arguments is Map) ? call.arguments['playerId']?.toString() : null;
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
        if (call.method == 'hasPermission') return false;
        if (call.method == 'isRecording') return false;
        return null;
      },
    );

    tokenStorage = TokenStorage();
    apiClient = ApiClient(tokenStorage);
    apiClient.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final path = options.uri.path;
          if (path == '/auth/me') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'id': 77, 'username': 'tester', 'full_name': 'Тест'},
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
                      'title': 'Статья с документом',
                      'description': 'Описание статьи',
                      'is_favorited': false,
                      'tags': [],
                      'attachment_count': 1,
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
                  'title': 'Статья с документом',
                  'description': 'Текст статьи',
                  'is_favorited': false,
                  'attachments': [
                    {
                      'id': 55,
                      'title': 'Инструкция',
                      'file_url': '/kb/articles/1/attachments/55/download',
                    },
                  ],
                },
              ),
            );
          }
          if (path == '/kb/articles/1/attachments/55/download' ||
              path == '/contract.pdf' ||
              path == '/documents/301/download') {
            if (pendingDownloadCompleter != null) {
              await pendingDownloadCompleter!.future;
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
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: <int>[1, 2, 3, 4],
              ),
            );
          }
          if (path == '/faq/entries') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'items': []},
              ),
            );
          }
          if (path == '/chats/106') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'id': 106, 'chat_type': 'support', 'cabinet_name': 'Чат'},
              ),
            );
          }
          if (path == '/chats/106/messages') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'id': 501,
                    'chat_id': 106,
                    'sender_id': 88,
                    'text': '',
                    'created_at': '2026-11-30T10:00:00Z',
                    'attachments': [
                      {
                        'id': 77,
                        'file_url': 'http://127.0.0.1:1/contract.pdf',
                        'file_name': 'contract.pdf',
                        'file_size_bytes': 2048,
                        'mime_type': 'application/pdf',
                      },
                    ],
                  },
                ],
              ),
            );
          }
          if (path == '/chats/106/pinned' ||
              path == '/chats/106/reactions/my') {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: []),
            );
          }
          if (path == '/chats/106/settings' || path == '/chats/settings/global') {
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: {}),
            );
          }
          if (path == '/documents') {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'items': [
                    {
                      'id': 301,
                      'title': 'Паспорт изделия',
                      'file_url': '/documents/301/download',
                      'file_type': 'pdf',
                      'has_access': true,
                      'cabinet_id': 1,
                      'cabinet_name': 'ШУ-1',
                    },
                  ],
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
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in const [
      'plugins.it_nomads.com/flutter_secure_storage',
      'plugins.flutter.io/path_provider',
      'com.savt.savt_control_panel/downloads',
      'open_file',
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
      'com.llfbandit.record/messages',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(ch), null);
    }
    messenger.setMockStreamHandler(
      const EventChannel('xyz.luan/audioplayers.global/events'),
      null,
    );
    DownloadManager.instance.tasksNotifier.value = [];
    DownloadManager.instance.currentTaskNotifier.value = null;
    if (tempTestDir.existsSync()) {
      tempTestDir.deleteSync(recursive: true);
    }
    await tokenStorage.clearTokens();
  });

  testWidgets(
      'AppNotifications renders uniform blue banner and dismisses left/right/down but NOT up',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Future<void> triggerBanner(String msg) async {
      final ctx = tester.element(find.byType(Scaffold));
      AppNotifications.show(ctx, msg);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    await tester.pumpWidget(
      MaterialApp(
        themeMode: ThemeMode.dark,
        darkTheme: ThemeData.dark(),
        home: const Scaffold(body: Center(child: Text('Body'))),
      ),
    );

    // 1. Uniform blue color even in dark theme + upward swipe does NOT dismiss
    await triggerBanner('Тестовая плажка');
    final containerFinder = find
        .ancestor(
          of: find.text('Тестовая плажка'),
          matching: find.byType(Container),
        )
        .first;
    final box = tester.widget<Container>(containerFinder).decoration as BoxDecoration;
    expect(box.color, AppNotifications.bannerColor);

    await tester.drag(find.text('Тестовая плажка'), const Offset(0, -140));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Тестовая плажка'), findsOneWidget);

    // 2. Downward swipe dismisses
    await tester.drag(find.text('Тестовая плажка'), const Offset(0, 120));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Тестовая плажка'), findsNothing);

    // 3. Left swipe dismisses
    await triggerBanner('Свайп влево');
    expect(find.text('Свайп влево'), findsOneWidget);
    await tester.drag(find.text('Свайп влево'), const Offset(-200, 0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Свайп влево'), findsNothing);

    // 4. Right swipe dismisses and does not surface stale queued banners
    await triggerBanner('Первая плажка');
    await triggerBanner('Вторая плажка');
    expect(find.text('Вторая плажка'), findsOneWidget);
    await tester.drag(find.text('Вторая плажка'), const Offset(200, 0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Вторая плажка'), findsNothing);
    expect(find.text('Первая плажка'), findsNothing);
  });

  testWidgets(
      'DownloadManager cancelAll shows blue swipeable "Все скачивания отменены" banner',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    pendingDownloadCompleter = Completer<void>();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        builder: (context, child) => DownloadOverlayWrapper(child: child!),
        home: const Scaffold(body: Center(child: Text('Projects'))),
      ),
    );
    await tester.pump();

    unawaited(
      DownloadManager.instance.startDownload(
        context: tester.element(find.text('Projects')),
        docId: 99,
        fileName: 'doc_cancel.pdf',
        downloadAction: (cancelToken, onProgress) async {
          await pendingDownloadCompleter!.future;
          return <int>[1, 2, 3];
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    DownloadManager.instance.cancelAll();
    pendingDownloadCompleter!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Все скачивания отменены'), findsOneWidget);
    final containerFinder = find
        .ancestor(
          of: find.text('Все скачивания отменены'),
          matching: find.byType(Container),
        )
        .first;
    final box = tester.widget<Container>(containerFinder).decoration as BoxDecoration;
    expect(box.color, AppNotifications.bannerColor);

    await tester.drag(find.text('Все скачивания отменены'), const Offset(200, 0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Все скачивания отменены'), findsNothing);
  });

  testWidgets(
      'KnowledgeScreen downloads attachments via DownloadManager with only ONE blue notification',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        builder: (context, child) => DownloadOverlayWrapper(child: child!),
        home: const KnowledgeScreen(),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.text('Статья с документом'));
    for (int i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(KbAttachmentTile), findsOneWidget);
    expect(find.byType(DocumentActionButton), findsOneWidget);
    expect(find.text('Скачать'), findsOneWidget);

    await tester.ensureVisible(find.text('Скачать'));
    await tester.pump();
    await tester.tap(find.text('Скачать'));
    await tester.pump();
    // Uses DownloadManager instead of legacy AlertDialog('Загрузка файла')
    expect(find.text('Загрузка файла'), findsNothing);

    for (int i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Файл "Инструкция.pdf" успешно скачан'), findsOneWidget);

    // Close article sheet so the floating notification at bottom is unobstructed for swipe
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump(const Duration(milliseconds: 300));

    // Swiping away leaves NO second queued toast!
    await tester.drag(
      find.text('Файл "Инструкция.pdf" успешно скачан'),
      const Offset(0, 120),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AppSwipeableNotificationBanner), findsNothing);
  });

  testWidgets(
      'ChatScreen starts file download via DownloadManager instead of legacy dialog',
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

    pendingDownloadCompleter = Completer<void>();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        builder: (context, child) => DownloadOverlayWrapper(child: child!),
        home: const ChatScreen(chatId: '106'),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('contract.pdf'), findsOneWidget);
    await tester.tap(find.text('contract.pdf'));
    for (int i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    // Uses DownloadManager queue instead of old AlertDialog('Загрузка файла')
    expect(find.text('Загрузка файла'), findsNothing);
    expect(
      DownloadManager.instance.isKeyActive('chat_http://127.0.0.1:1/contract.pdf'),
      isTrue,
    );
    DownloadManager.instance.cancelAll();
    pendingDownloadCompleter!.complete();
    await tester.pump();
  });

  testWidgets(
      'DownloadOverlayWidget minimizes to mini window, allows background taps, expands back, and updates queue',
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

    pendingDownloadCompleter = Completer<void>();
    int backgroundTaps = 0;

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        builder: (context, child) => DownloadOverlayWrapper(child: child!),
        home: Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => backgroundTaps++,
              child: const Text('Background Action'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    unawaited(
      DownloadManager.instance.startDownload(
        context: tester.element(find.text('Background Action')),
        docId: 101,
        fileName: 'first_file.pdf',
        downloadAction: (cancelToken, onProgress) async {
          await pendingDownloadCompleter!.future;
          return <int>[1, 2, 3];
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DownloadExpandedModalWidget), findsOneWidget);
    expect(find.byType(DownloadMiniWindowWidget), findsNothing);
    expect(find.text('Загрузка файлов'), findsOneWidget);

    // Tap minimize arrow button
    await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DownloadExpandedModalWidget), findsNothing);
    expect(find.byType(DownloadMiniWindowWidget), findsOneWidget);

    // Underlying UI must remain clickable when minimized
    await tester.tap(find.text('Background Action'));
    await tester.pump();
    expect(backgroundTaps, 1);

    // Queue a second file while minimized -> mini window updates queue count
    unawaited(
      DownloadManager.instance.startDownload(
        context: tester.element(find.text('Background Action')),
        docId: 102,
        fileName: 'second_file.pdf',
        downloadAction: (cancelToken, onProgress) async {
          await pendingDownloadCompleter!.future;
          return <int>[1, 2, 3];
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('+1 в очереди'), findsOneWidget);

    // Expand back to modal
    await tester.tap(find.byIcon(Icons.open_in_full_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DownloadExpandedModalWidget), findsOneWidget);
    expect(find.byType(DownloadMiniWindowWidget), findsNothing);
    expect(find.text('Всего в очереди: 2'), findsOneWidget);

    // Tapping darkened backdrop also minimizes again
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadMiniWindowWidget), findsOneWidget);
    expect(find.byType(DownloadExpandedModalWidget), findsNothing);

    // Expand again, then swipe down on header to minimize
    await tester.tap(find.byIcon(Icons.open_in_full_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadExpandedModalWidget), findsOneWidget);

    await tester.drag(find.text('Загрузка файлов'), const Offset(0, 100));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadMiniWindowWidget), findsOneWidget);
    expect(find.byType(DownloadExpandedModalWidget), findsNothing);

    // Expand again, then simulate Android Back button / gesture -> minimizes instead of popping
    await tester.tap(find.byIcon(Icons.open_in_full_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadExpandedModalWidget), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadMiniWindowWidget), findsOneWidget);
    expect(find.byType(DownloadExpandedModalWidget), findsNothing);
    expect(find.text('Background Action'), findsOneWidget);

    DownloadManager.instance.cancelAll();
    pendingDownloadCompleter!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets(
      'MyDocumentsScreen downloads via DownloadManager, minimizes, and allows free navigation with active mini window',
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

    pendingDownloadCompleter = Completer<void>();

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        builder: (context, child) => DownloadOverlayWrapper(child: child!),
        home: const MyDocumentsScreen(),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Паспорт изделия'), findsOneWidget);
    expect(find.byType(DocumentActionButton), findsOneWidget);

    await tester.tap(find.text('Скачать'));
    for (int i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Загрузка файла'), findsNothing);
    expect(find.byType(DownloadExpandedModalWidget), findsOneWidget);

    // Minimize modal
    await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadMiniWindowWidget), findsOneWidget);

    // Navigate to another route while download stays minimized
    unawaited(
      Navigator.of(tester.element(find.byType(MyDocumentsScreen))).push(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Center(child: Text('Second Page'))),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('Second Page'), findsOneWidget);
    expect(find.byType(DownloadMiniWindowWidget), findsOneWidget);
    expect(find.text('Паспорт изделия.pdf'), findsOneWidget);

    // Expand from Second Page to inspect download list
    await tester.tap(find.byIcon(Icons.open_in_full_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(DownloadExpandedModalWidget), findsOneWidget);
    expect(find.text('Загрузка файлов'), findsOneWidget);

    DownloadManager.instance.cancelAll();
    pendingDownloadCompleter!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });
}
