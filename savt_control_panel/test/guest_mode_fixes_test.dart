import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/auth/auth_page.dart';
import 'package:control_panel/main.dart';
import 'package:control_panel/screens/about_us_screen.dart';
import 'package:control_panel/screens/knowledge_screen.dart';
import 'package:control_panel/screens/navigation_container.dart';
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
import 'package:control_panel/widgets/bottom_nav_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.init();

    tokenStorage = TokenStorage();
    apiClient = ApiClient(tokenStorage);

    apiClient.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final path = options.path;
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
                      'description': 'Описание тестовой статьи',
                      'is_favorited': false,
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
                  'description': 'Полный текст статьи для просмотра',
                  'is_favorited': false,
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
                      'question': 'Тестовый вопрос?',
                      'answer': 'Тестовый ответ на вопрос',
                      'is_favorited': false,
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
    await tokenStorage.clearTokens();
    AppNavState.instance.setRouteExcluded(false);
    AppNavState.instance.setTab(0);
  });

  Widget buildTestApp({
    required String initialRoute,
    required Route<dynamic> Function(RouteSettings) onGenerateRoute,
  }) {
    return MaterialApp(
      navigatorKey: ControlPanelApp.navigatorKey,
      navigatorObservers: [AppRouteObserver.instance],
      builder: (context, child) => PersistentAppShell(child: child!),
      initialRoute: initialRoute,
      onGenerateRoute: onGenerateRoute,
    );
  }

  testWidgets(
      'Guest mode hides favorite stars on articles/FAQs and keeps bottom nav on Knowledge when opening/closing details',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tokenStorage.saveGuestToken('guest-token');

    await tester.pumpWidget(
      buildTestApp(
        initialRoute: '/knowledge',
        onGenerateRoute: (settings) {
          switch (settings.name) {
            case '/knowledge':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => MainNavigationContainer(
                  key: MainNavigationContainer.globalKey,
                  initialTab: tokenStorage.isGuestMode ? 0 : 1,
                ),
              );
            default:
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const SizedBox(),
              );
          }
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Verify guest bottom nav starts on Knowledge (index 0: Icons.menu_book selected, Icons.info_outline_rounded unselected)
    expect(find.byType(BottomNavBar), findsOneWidget);
    expect(find.byIcon(Icons.menu_book), findsWidgets);
    expect(find.byIcon(Icons.info_rounded), findsNothing);
    expect(AppNavState.instance.currentIndex, 0);

    // Article card renders without star icons
    expect(find.text('Тестовая статья'), findsOneWidget);
    expect(find.byIcon(Icons.star), findsNothing);
    expect(find.byIcon(Icons.star_border), findsNothing);

    // Open article detail modal
    await tester.tap(find.text('Тестовая статья'));
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Полный текст статьи для просмотра'), findsOneWidget);
    // Still no stars in article detail modal, and bottom nav did not jump to About Us
    expect(find.byIcon(Icons.star), findsNothing);
    expect(find.byIcon(Icons.star_border), findsNothing);
    expect(AppNavState.instance.currentIndex, 0);
    expect(find.byIcon(Icons.info_rounded), findsNothing);

    // Close article detail modal
    expect(tester.getCenter(find.byIcon(Icons.close).last).dy, lessThan(200));
    await tester.tap(find.byIcon(Icons.close).last);
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Полный текст статьи для просмотра'), findsNothing);
    // Bottom nav must stay on Knowledge (index 0), NOT jump to About Us (index 1)
    expect(AppNavState.instance.currentIndex, 0);
    expect(find.byIcon(Icons.info_rounded), findsNothing);

    // Switch to FAQ tab
    await tester.tap(find.text('Частые вопросы'));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Тестовый вопрос?'), findsOneWidget);
    expect(find.byIcon(Icons.star), findsNothing);
    expect(find.byIcon(Icons.star_border), findsNothing);

    // Open FAQ detail modal
    await tester.tap(find.text('Тестовый вопрос?'));
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byType(SelectableText), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SelectableText),
        matching: find.text('Тестовый ответ на вопрос'),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.star), findsNothing);
    expect(find.byIcon(Icons.star_border), findsNothing);
    expect(AppNavState.instance.currentIndex, 0);
    expect(find.byIcon(Icons.info_rounded), findsNothing);

    // Close FAQ detail modal
    expect(tester.getCenter(find.byIcon(Icons.close).last).dy, lessThan(300));
    await tester.tap(find.byIcon(Icons.close).last);
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byType(SelectableText), findsNothing);
    expect(AppNavState.instance.currentIndex, 0);
    expect(find.byIcon(Icons.info_rounded), findsNothing);
  });

  testWidgets('Authenticated mode still shows favorite stars on KnowledgeScreen',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // Simulate non-guest user without calling platform secure_storage write
    expect(tokenStorage.isGuestMode, isFalse);

    await tester.pumpWidget(
      const MaterialApp(
        home: KnowledgeScreen(),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Тестовая статья'), findsOneWidget);
    expect(find.byIcon(Icons.star_border), findsOneWidget);

    // Opening article detail in authenticated mode also shows star icon
    await tester.tap(find.text('Тестовая статья'));
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Полный текст статьи для просмотра'), findsOneWidget);
    expect(find.byIcon(Icons.star_border), findsNWidgets(2));
  });

  testWidgets(
      'AboutUsScreen navigates to /auth on Войти and /register on Регистрация, and AuthPage respects initialLoginMode',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(480, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tokenStorage.saveGuestToken('guest-token');
    final List<String?> pushedRoutes = [];

    // 1. Tap "Регистрация" -> navigates to /register -> AuthPage(initialLoginMode: false)
    await tester.pumpWidget(
      buildTestApp(
        initialRoute: '/about-us',
        onGenerateRoute: (settings) {
          pushedRoutes.add(settings.name);
          switch (settings.name) {
            case '/about-us':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const AboutUsScreen(),
              );
            case '/auth':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const Scaffold(body: Text('login-route')),
              );
            case '/register':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const Scaffold(body: Text('register-route')),
              );
            default:
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const SizedBox(),
              );
          }
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.ensureVisible(find.text('Регистрация'));
    await tester.tap(find.text('Регистрация'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(pushedRoutes.last, '/register');
    expect(find.text('register-route'), findsOneWidget);

    // Unmount before launching second flow cleanly
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    pushedRoutes.clear();

    // 2. Tap "Войти" -> navigates to /auth
    await tester.pumpWidget(
      buildTestApp(
        initialRoute: '/about-us',
        onGenerateRoute: (settings) {
          pushedRoutes.add(settings.name);
          switch (settings.name) {
            case '/about-us':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const AboutUsScreen(),
              );
            case '/auth':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const Scaffold(body: Text('login-route')),
              );
            case '/register':
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const Scaffold(body: Text('register-route')),
              );
            default:
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => const SizedBox(),
              );
          }
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.ensureVisible(find.text('Войти'));
    await tester.tap(find.text('Войти'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(pushedRoutes.last, '/auth');
    expect(find.text('login-route'), findsOneWidget);

    // 3. Verify AuthPage(initialLoginMode: false) opens registration form and (true) opens login form
    // Suppress only Ahem font overflow warnings inside AuthPage phone dropdown when running headless tests
    final originalOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exceptionAsString().contains('RenderFlex overflowed')) {
        return;
      }
      originalOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = originalOnError);

    await tester.pumpWidget(const MaterialApp(home: AuthPage(initialLoginMode: false)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.widget<AnimatedCrossFade>(find.byType(AnimatedCrossFade)).crossFadeState,
      CrossFadeState.showSecond,
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    await tester.pumpWidget(const MaterialApp(home: AuthPage(initialLoginMode: true)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      tester.widget<AnimatedCrossFade>(find.byType(AnimatedCrossFade)).crossFadeState,
      CrossFadeState.showFirst,
    );
  });
}
