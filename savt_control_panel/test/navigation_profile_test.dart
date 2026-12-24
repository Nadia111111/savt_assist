import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:control_panel/main.dart';
import 'package:control_panel/screens/navigation_container.dart';
import 'package:control_panel/widgets/bottom_nav_bar.dart';
import 'package:control_panel/services/preferences_service.dart';
import 'package:control_panel/services/token_storage.dart';
import 'package:control_panel/services/api_client.dart';
import 'package:control_panel/services/auth_service.dart';
import 'package:control_panel/services/cabinet_service.dart';
import 'package:control_panel/services/chat_service.dart';
import 'package:control_panel/services/upload_service.dart';
import 'package:control_panel/services/knowledge_service.dart';
import 'package:control_panel/services/favorites_service.dart';
import 'package:control_panel/services/service_request_service.dart';
import 'package:control_panel/services/reclamations_service.dart';
import 'package:control_panel/services/user_events_service.dart';
import 'package:control_panel/screens/favorites_screen.dart';
import 'package:control_panel/screens/my_requests_screen.dart';
import 'package:control_panel/widgets/gradient_scaffold.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PreferencesService.init();

    tokenStorage = TokenStorage();
    apiClient = ApiClient(tokenStorage);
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

  testWidgets('Tap profile nav button switches to ProfileScreen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        navigatorObservers: [AppRouteObserver.instance],
        builder: (context, child) => PersistentAppShell(child: child!),
        initialRoute: '/home',
        onGenerateInitialRoutes: (initialRoute) {
          return [
            MaterialPageRoute(
              settings: const RouteSettings(name: '/home'),
              builder: (_) => MainNavigationContainer(
                key: MainNavigationContainer.globalKey,
                initialTab: 0,
              ),
            ),
          ];
        },
        onGenerateRoute: (settings) {
          return MaterialPageRoute(
            settings: settings,
            builder: (_) => const SizedBox(),
          );
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Verify initial tab is ShuListScreen or at least bottom nav exists
    expect(find.byType(BottomNavBar), findsOneWidget);
    expect(find.byIcon(Icons.person_outline), findsOneWidget);

    // Tap Profile button (Icons.person_outline)
    await tester.tap(find.byIcon(Icons.person_outline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Check if ProfileScreen or "Профиль" title is shown
    expect(find.text('Профиль'), findsWidgets);

    // Drain the 8-second getMe() timeout timer so flutter_test doesn't complain about pending timers
    await tester.pump(const Duration(seconds: 9));
    // Dispose the widget tree to cancel periodic timers
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('Tap profile nav button from Favorites pops to ProfileScreen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        navigatorObservers: [AppRouteObserver.instance],
        builder: (context, child) => PersistentAppShell(child: child!),
        initialRoute: '/home',
        onGenerateInitialRoutes: (initialRoute) {
          return [
            MaterialPageRoute(
              settings: const RouteSettings(name: '/home'),
              builder: (_) => MainNavigationContainer(
                key: MainNavigationContainer.globalKey,
                initialTab: 0,
              ),
            ),
          ];
        },
        routes: {
          '/favorites': (_) => const FavoritesScreen(),
          '/my-requests': (_) => const MyRequestsScreen(),
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Push favorites screen
    ControlPanelApp.navigatorKey.currentState!.pushNamed('/favorites');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Избранное'), findsWidgets);

    // Profile tab is selected because Favorites has currentNavIndex: 3, so icon is Icons.person
    expect(find.byIcon(Icons.person), findsOneWidget);

    // Tap Profile button (Icons.person)
    await tester.tap(find.byIcon(Icons.person));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Verify Profile screen is shown and Favorites is popped
    expect(find.text('Профиль'), findsWidgets);
    expect(find.text('Избранное'), findsNothing);

    // Drain timer
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('Tap profile nav button from MyRequests pops to ProfileScreen', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        navigatorObservers: [AppRouteObserver.instance],
        builder: (context, child) => PersistentAppShell(child: child!),
        initialRoute: '/home',
        onGenerateInitialRoutes: (initialRoute) {
          return [
            MaterialPageRoute(
              settings: const RouteSettings(name: '/home'),
              builder: (_) => MainNavigationContainer(
                key: MainNavigationContainer.globalKey,
                initialTab: 0,
              ),
            ),
          ];
        },
        routes: {
          '/favorites': (_) => const FavoritesScreen(),
          '/my-requests': (_) => const MyRequestsScreen(),
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Push my requests screen
    ControlPanelApp.navigatorKey.currentState!.pushNamed('/my-requests');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Мои заявки'), findsWidgets);

    // My Requests has currentNavIndex: 0, so profile icon is unselected Icons.person_outline
    expect(find.byIcon(Icons.person_outline), findsOneWidget);

    // Tap Profile button (Icons.person_outline)
    await tester.tap(find.byIcon(Icons.person_outline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Verify Profile screen is shown and MyRequests is popped
    expect(find.text('Профиль'), findsWidgets);
    expect(find.text('Мои заявки'), findsNothing);

    // Drain timer
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('Tap Projects nav button from QR scanner pops back on first tap', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: ControlPanelApp.navigatorKey,
        navigatorObservers: [AppRouteObserver.instance],
        builder: (context, child) => PersistentAppShell(child: child!),
        initialRoute: '/home',
        onGenerateInitialRoutes: (initialRoute) {
          return [
            MaterialPageRoute(
              settings: const RouteSettings(name: '/home'),
              builder: (_) => MainNavigationContainer(
                key: MainNavigationContainer.globalKey,
                initialTab: 0,
              ),
            ),
          ];
        },
        routes: {
          '/qr-scanner': (_) => const GradientScaffold(
                isScannerActive: true,
                appBarTitle: 'Добавить проект',
                body: Center(child: Text('Экран сканера QR')),
              ),
        },
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Нажимаем на центральную кнопку камеры / QR-сканера
    await tester.tap(find.byIcon(Icons.qr_code_scanner));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Экран сканера QR'), findsOneWidget);
    expect(AppNavState.instance.isScannerActive, isTrue);
    expect(find.byIcon(Icons.dashboard_outlined), findsOneWidget);

    // Первый тап по иконке вкладки "Мои объекты" (индекс 0) должен сразу закрыть сканер
    await tester.tap(find.byIcon(Icons.dashboard_outlined));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Экран сканера QR'), findsNothing);
    expect(AppNavState.instance.isScannerActive, isFalse);
    expect(MainNavigationContainer.globalKey.currentState?.currentIndex, equals(0));
    expect(find.text('Мои объекты'), findsWidgets);

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('BottomNavBar stays fixed and adjusts child viewInsets when keyboard opens', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = FakeViewPadding.zero;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewInsets();
    });

    AppNavState.instance.setRouteExcluded(false);
    AppNavState.instance.setVisible(true);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => PersistentAppShell(child: child!),
        home: const GradientScaffold(
          currentNavIndex: 2,
          appBarTitle: 'Чат',
          body: SizedBox.expand(
            key: ValueKey('chat_body'),
            child: Center(child: Text('Контент чата')),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(BottomNavBar), findsOneWidget);
    final closedTopY = tester.getTopLeft(find.byType(BottomNavBar)).dy;
    final closedBodyBottomY =
        tester.getBottomLeft(find.byKey(const ValueKey('chat_body'))).dy;
    expect(closedTopY, equals(800.0 - BottomNavBar.barHeight));
    expect(closedBodyBottomY, equals(closedTopY));

    // Имитируем открытие клавиатуры на 300px
    tester.view.viewInsets = const FakeViewPadding(bottom: 300.0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Панель навигации осталась видимой на той же фиксированной позиции Y
    expect(find.byType(BottomNavBar), findsOneWidget);
    final openTopY = tester.getTopLeft(find.byType(BottomNavBar)).dy;
    final openBodyBottomY =
        tester.getBottomLeft(find.byKey(const ValueKey('chat_body'))).dy;
    expect(openTopY, equals(closedTopY));

    // Тело чата сжалось ровно до верхней границы клавиатуры (800 - 300 = 500) без зазора
    expect(openBodyBottomY, equals(500.0));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('BottomNavBar keeps height with 3-button Android viewPadding when viewInsets opens',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewPadding = const FakeViewPadding(bottom: 48.0);
    tester.view.padding = const FakeViewPadding(bottom: 48.0);
    tester.view.viewInsets = FakeViewPadding.zero;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewPadding();
      tester.view.resetPadding();
      tester.view.resetViewInsets();
    });

    AppNavState.instance.setRouteExcluded(false);
    AppNavState.instance.setVisible(true);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => PersistentAppShell(child: child!),
        home: const GradientScaffold(
          currentNavIndex: 2,
          appBarTitle: 'Чат',
          body: SizedBox.expand(
            key: ValueKey('chat_body_3btn'),
            child: Center(child: Text('Контент')),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final closedRect = tester.getRect(find.byType(BottomNavBar));
    expect(closedRect.top, equals(800.0 - BottomNavBar.barHeight - 48.0));
    expect(closedRect.height, equals(BottomNavBar.barHeight + 48.0));

    // На 3-кнопочном Android при открытии клавиатуры / системном пикере padding.bottom падает до 0,
    // но viewPadding.bottom сохраняется = 48. Панель не должна прыгать.
    tester.view.padding = FakeViewPadding.zero;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300.0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final openRect = tester.getRect(find.byType(BottomNavBar));
    expect(openRect.top, equals(closedRect.top));
    expect(openRect.height, equals(closedRect.height));
    expect(
      tester.getBottomLeft(find.byKey(const ValueKey('chat_body_3btn'))).dy,
      equals(500.0),
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
