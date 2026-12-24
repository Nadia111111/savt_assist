// lib/screens/main_navigation_container.dart
import 'package:flutter/material.dart';
import '../widgets/bottom_nav_bar.dart';
import '../main.dart';
import 'shu_list_screen.dart';
import 'knowledge_screen.dart';
import 'chats_screen.dart';
import 'profile_screen.dart';
import 'about_us_screen.dart';

class MainNavigationContainer extends StatefulWidget {
  final int initialTab;
  const MainNavigationContainer({super.key, this.initialTab = 0});

  static final GlobalKey<MainNavigationContainerState> globalKey =
      GlobalKey<MainNavigationContainerState>();

  @override
  State<MainNavigationContainer> createState() =>
      MainNavigationContainerState();
}

class MainNavigationContainerState extends State<MainNavigationContainer>
    with WidgetsBindingObserver {
  late int _currentIndex;
  int get currentIndex => _currentIndex;
  late final PageController _pageController;
  final bool _isPageAnimating = false;

  final GlobalKey<ShuListScreenState> _shuListKey =
      GlobalKey<ShuListScreenState>();
  final GlobalKey<KnowledgeScreenState> _knowledgeKey =
      GlobalKey<KnowledgeScreenState>();
  final GlobalKey<ChatsScreenState> _chatsKey = GlobalKey<ChatsScreenState>();
  final GlobalKey<ProfileScreenState> _profileKey =
      GlobalKey<ProfileScreenState>();
  final GlobalKey<AboutUsScreenState> _aboutUsKey =
      GlobalKey<AboutUsScreenState>();

  bool get _isGuestMode => tokenStorage.isGuestMode;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final maxTab = _isGuestMode ? 1 : 3;
    _currentIndex = widget.initialTab.clamp(0, maxTab);
    _pageController = PageController(initialPage: _currentIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        AppNavState.instance.setTab(_currentIndex);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _chatsKey.currentState?.loadChats();
    }
  }

  @override
  void didUpdateWidget(covariant MainNavigationContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      setTab(widget.initialTab);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  void setTab(int index) {
    if (!mounted || _isPageAnimating) return;

    // Всегда синхронизируем состояние глобальной нижней панели
    AppNavState.instance.setTab(index);

    // Если нажимаем на уже активную вкладку - скроллим наверх
    if (_currentIndex == index) {
      if (_isGuestMode) {
        if (index == 0) _knowledgeKey.currentState?.resetState();
        if (index == 1) _aboutUsKey.currentState?.resetState();
      } else {
        switch (index) {
          case 0:
            _shuListKey.currentState?.scrollToTop();
            break;
          case 1:
            _knowledgeKey.currentState?.resetState();
            break;
          case 2:
            _chatsKey.currentState?.resetState();
            break;
          case 3:
            _profileKey.currentState?.resetState();
            break;
        }
      }
      return;
    }

    if (_pageController.hasClients) {
      _pageController.jumpToPage(index);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(index);
        }
      });
    }
    setState(() {
      _currentIndex = index;
    });
  }

  void refreshChatsList() {
    _chatsKey.currentState?.loadChats();
  }

  void refreshShuList() {
    _shuListKey.currentState?.refreshCabinets();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: Colors.transparent,
      body: PageView(
        controller: _pageController,
        physics: const NeverScrollableScrollPhysics(),
        onPageChanged: (index) {
          if (!_isPageAnimating) {
            setState(() {
              _currentIndex = index;
            });
            AppNavState.instance.setTab(index);
          }
        },
        children: _buildPages(),
      ),
    );
  }

  List<Widget> _buildPages() {
    if (_isGuestMode) {
      return [
        KnowledgeScreen(key: _knowledgeKey, isTab: true),
        AboutUsScreen(key: _aboutUsKey, isTab: true),
      ];
    } else {
      return [
        ShuListScreen(key: _shuListKey, isTab: true),
        KnowledgeScreen(key: _knowledgeKey, isTab: true),
        ChatsScreen(key: _chatsKey, isTab: true),
        ProfileScreen(key: _profileKey, isTab: true),
      ];
    }
  }
}
