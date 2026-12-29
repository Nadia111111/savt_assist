// lib/screens/chats_screen.dart
import 'dart:async';
import 'package:flutter/material.dart';
import '../theme/app_spacing.dart';
import '../theme/app_colors.dart';
import '../services/offline_service.dart';
import '../widgets/gradient_scaffold.dart';
import '../widgets/animated_card.dart';
import '../widgets/skeletons.dart';
import '../widgets/responsive_layout.dart';
import '../services/preferences_service.dart';
import '../services/chat_service.dart';
import '../services/user_events_service.dart';
import '../utils/app_notifications.dart';
import '../main.dart';

class ChatsScreen extends StatefulWidget {
  final bool isTab;
  const ChatsScreen({super.key, this.isTab = false});

  @override
  State<ChatsScreen> createState() => ChatsScreenState();
}

class ChatsScreenState extends State<ChatsScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  String _searchQuery = '';
  bool _isSearchExpanded = false;
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();

  bool _isSelectionMode = false;
  final Set<int> _selectedChatIds = {};

  void _exitSelectionMode() {
    setState(() {
      _isSelectionMode = false;
      _selectedChatIds.clear();
    });
  }

  void resetState() {
    print('🔵 [ChatsScreen] resetState called');
    if (mounted) {
      setState(() {
        _isSearchExpanded = false;
        _searchQuery = '';
        _isSelectionMode = false;
        _selectedChatIds.clear();
      });
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    }
  }

  List<Map<String, dynamic>> _chats = [];
  bool _isLoading = true;
  String _error = '';
  late TabController _tabController;
  int? _myUserId;
  final Map<int, Map<String, ChatTypingEvent>> _typingByChatId = {};
  final Map<String, Timer> _typingTimers = {};
  void Function(Map<String, dynamic> data)? _prevOnChatUpdated;
  StreamSubscription<int>? _chatReadSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _chatReadSubscription = ChatService.onChatReadStream.listen(_handleChatMarkedRead);
    PreferencesService.chatListModeNotifier.addListener(_onListModeChanged);
    _tabController = TabController(length: 6, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) {
        if (_isSelectionMode) {
          _exitSelectionMode();
        }
        loadChats();
      }
    });
    _initChatsEvents();
    loadChats();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _clearAllTyping();
      userEventsService.stopChats();
    } else if (state == AppLifecycleState.resumed) {
      _resumeChatsEvents();
    }
  }

  Future<void> _resumeChatsEvents() async {
    try {
      final token = await tokenStorage.getAccessToken();
      if (token == null || token.isEmpty || !mounted) return;
      await userEventsService.startChats();
      await _syncChatsSilently();
    } catch (_) {}
  }

  void _clearTypingForChat(int chatId, {bool notify = true}) {
    final prefix = '$chatId:';
    final keys = _typingTimers.keys.where((k) => k.startsWith(prefix)).toList();
    for (final k in keys) {
      _typingTimers.remove(k)?.cancel();
    }
    if (!_typingByChatId.containsKey(chatId)) return;
    if (notify && mounted) {
      setState(() => _typingByChatId.remove(chatId));
    } else {
      _typingByChatId.remove(chatId);
    }
  }

  void _applyChatUpdatedPatch(int chatId, Map<String, dynamic> data) {
    final idx = _chats.indexWhere((c) {
      final cId = c['id'] is num
          ? (c['id'] as num).toInt()
          : int.tryParse(c['id']?.toString() ?? '');
      return cId == chatId;
    });
    if (idx == -1) return;

    final updated = Map<String, dynamic>.from(_chats[idx]);
    for (final key in const [
      'last_message_text',
      'last_message',
      'last_message_type',
      'last_message_at',
      'unread_count',
      'is_pinned',
      'isPinned',
      'pinned',
      'archived_at',
      'bot_active',
      'operator_requested',
      'service_request_status',
      'service_request_id',
      'cabinet_name',
      'project_name',
    ]) {
      if (data.containsKey(key)) {
        updated[key] = data[key];
      }
    }
    if (data.containsKey('last_message_text') && data['last_message_text'] == null) {
      updated['last_message'] = null;
      updated['last_message_type'] = null;
      if (!data.containsKey('last_message_at')) {
        updated['last_message_at'] = null;
      }
    }
    if (mounted) {
      setState(() {
        _chats[idx] = updated;
      });
    }
  }

  Future<void> _syncChatsSilently() async {
    try {
      final token = await tokenStorage.getAccessToken();
      if (token == null || token.isEmpty || !mounted) return;
      final tabIndex = _tabController.index;
      final chats = await chatService.getChats(
        chatType: _getChatTypeForTab(tabIndex),
        archived: tabIndex == 5,
      );
      if (mounted) {
        setState(() {
          _chats = chats;
          _error = '';
        });
      }
    } catch (_) {}
  }

  void _handleChatListDeleted(int chatId) {
    _clearTypingForChat(chatId, notify: false);
    chatService.removeChatFromCache(chatId);
    if (!mounted) return;
    setState(() {
      _selectedChatIds.remove(chatId);
      if (_selectedChatIds.isEmpty) {
        _isSelectionMode = false;
      }
      _typingByChatId.remove(chatId);
      _chats.removeWhere((c) {
        final cId = c['id'] is num
            ? (c['id'] as num).toInt()
            : int.tryParse(c['id']?.toString() ?? '');
        return cId == chatId;
      });
    });
  }

  void _handleChatMarkedRead(int readChatId) {
    if (!mounted) return;
    final idx = _chats.indexWhere((c) {
      final cId = c['id'] is num
          ? (c['id'] as num).toInt()
          : int.tryParse(c['id']?.toString() ?? '');
      return cId == readChatId;
    });
    if (idx == -1) return;
    final prevUnread = (_chats[idx]['unread_count'] as num?)?.toInt() ?? 0;
    if (prevUnread == 0) return;

    setState(() {
      final updated = Map<String, dynamic>.from(_chats[idx]);
      updated['unread_count'] = 0;
      _chats[idx] = updated;
    });
    final totalUnread = _chats.fold<int>(
      0,
      (sum, c) => sum + ((c['unread_count'] as num?)?.toInt() ?? 0),
    );
    OfflineService().updateUnreadChatCount(totalUnread);
  }

  Future<void> _initChatsEvents() async {
    userEventsService.onChatListTyping = _handleChatListTyping;
    userEventsService.onChatListDeleted = _handleChatListDeleted;
    userEventsService.onChatsConnected = _syncChatsSilently;
    userEventsService.onChatsDisconnected = _clearAllTyping;
    _prevOnChatUpdated = userEventsService.onChatUpdated;
    userEventsService.onChatUpdated = (data) {
      _prevOnChatUpdated?.call(data);
      if (!mounted) return;
      final rawId = data['chat_id'] ?? data['id'];
      final updatedId = rawId is num
          ? rawId.toInt()
          : int.tryParse(rawId?.toString() ?? '');
      if (updatedId != null) {
        _clearTypingForChat(updatedId);
        _applyChatUpdatedPatch(updatedId, data);
      }
      _syncChatsSilently();
    };

    try {
      final token = await tokenStorage.getAccessToken();
      if (token == null || token.isEmpty || !mounted) return;
      try {
        final me = await authService.getMe();
        final rawMyId = me['id'];
        _myUserId = rawMyId is num
            ? rawMyId.toInt()
            : int.tryParse(rawMyId?.toString() ?? '');
      } catch (_) {}
      if (!mounted) return;
      await userEventsService.startChats();
    } catch (_) {}
  }

  void _clearAllTyping() {
    for (final timer in _typingTimers.values) {
      timer.cancel();
    }
    _typingTimers.clear();
    if (mounted && _typingByChatId.isNotEmpty) {
      setState(() => _typingByChatId.clear());
    } else {
      _typingByChatId.clear();
    }
  }

  void _handleChatListTyping(ChatTypingEvent event) {
    if (!mounted) return;
    if (event.userId != null && _myUserId != null && event.userId == _myUserId) {
      return;
    }
    final timerKey = '${event.chatId}:${event.senderKey}';
    _typingTimers.remove(timerKey)?.cancel();
    if (event.active) {
      setState(() {
        _typingByChatId.putIfAbsent(event.chatId, () => <String, ChatTypingEvent>{})[event.senderKey] = event;
      });
      _typingTimers[timerKey] = Timer(const Duration(seconds: 8), () {
        _typingTimers.remove(timerKey);
        if (!mounted) return;
        final chatMap = _typingByChatId[event.chatId];
        if (chatMap != null && chatMap.containsKey(event.senderKey)) {
          setState(() {
            chatMap.remove(event.senderKey);
            if (chatMap.isEmpty) {
              _typingByChatId.remove(event.chatId);
            }
          });
        }
      });
    } else {
      final chatMap = _typingByChatId[event.chatId];
      if (chatMap != null && chatMap.containsKey(event.senderKey)) {
        setState(() {
          chatMap.remove(event.senderKey);
          if (chatMap.isEmpty) {
            _typingByChatId.remove(event.chatId);
          }
        });
      }
    }
  }

  String? _getChatTypeForTab(int tabIndex) {
    switch (tabIndex) {
      case 1:
        return 'cabinet';
      case 2:
        return 'service_request';
      case 3:
        return 'support';
      case 4:
        return 'notes';
      default:
        return null;
    }
  }

   Future<void> loadChats() async {
     print('🔵 [ChatsScreen] loadChats called, mounted=$mounted, isLoading=$_isLoading');
     setState(() {
       _isLoading = true;
       _error = '';
     });
     try {
       final token = await tokenStorage.getAccessToken();
       if (token == null || token.isEmpty) {
         if (mounted) {
           setState(() {
             _chats = [];
             _isLoading = false;
           });
         }
         return;
       }
       final tabIndex = _tabController.index;
       final chatType = _getChatTypeForTab(tabIndex);
       final isArchived = tabIndex == 5;
       final chats = await chatService.getChats(chatType: chatType, archived: isArchived);
       print('🔵 [ChatsScreen] loadChats got ${chats.length} chats');
       if (mounted) {
         setState(() {
           _chats = chats;
           _error = '';
           _isLoading = false;
         });
       }
     } catch (e) {
       print('🔴 [ChatsScreen] loadChats error: $e');
       final tabIndex = _tabController.index;
       final cached = await chatService.getCachedChatsFallback(
         chatType: _getChatTypeForTab(tabIndex),
         archived: tabIndex == 5,
       );
       if (mounted) {
         setState(() {
           if (cached.isNotEmpty) {
             _chats = cached;
             _error = '';
           } else {
             _error = e.toString().replaceFirst('Exception: ', '');
           }
           _isLoading = false;
         });
         if (cached.isNotEmpty) {
           AppNotifications.show(
             context,
             'Сервер временно недоступен (ошибка 500). Показаны сохранённые чаты.',
           );
         }
       }
     }
   }

  Future<void> _onRefresh() async {
    try {
      final tabIndex = _tabController.index;
      final chatType = _getChatTypeForTab(tabIndex);
      final isArchived = tabIndex == 5;
      final chats = await chatService.getChats(chatType: chatType, archived: isArchived);
      setState(() {
        _chats = chats;
        _error = '';
      });
    } catch (e) {
      if (mounted) {
        final cleanMsg = e.toString().replaceFirst('Exception: ', '');
        AppNotifications.show(
          context,
          cleanMsg,
          duration: const Duration(seconds: 4),
        );
      }
    }
  }

  bool _anyChatUnpinned(Iterable<int> chatIds) {
    return chatIds.any((id) {
      final c = _chats.firstWhere(
        (chat) {
          final cId = chat['id'] is num
              ? (chat['id'] as num).toInt()
              : int.tryParse(chat['id']?.toString() ?? '');
          return cId == id;
        },
        orElse: () => <String, dynamic>{},
      );
      final isPinned = c['is_pinned'] == true ||
          c['isPinned'] == true ||
          c['pinned'] == true;
      return !isPinned;
    });
  }

  Future<void> _togglePinSelectedChats() async {
    final selectedIds = List<int>.from(_selectedChatIds);
    if (selectedIds.isEmpty) return;

    final bool shouldPin = _anyChatUnpinned(selectedIds);

    setState(() {
      _chats = _chats.map((c) {
        final cId = c['id'] is num
            ? (c['id'] as num).toInt()
            : int.tryParse(c['id']?.toString() ?? '');
        if (cId != null && selectedIds.contains(cId)) {
          final updated = Map<String, dynamic>.from(c);
          updated['is_pinned'] = shouldPin;
          updated['pinned'] = shouldPin;
          return updated;
        }
        return c;
      }).toList();
      _exitSelectionMode();
    });

    bool hasError = false;
    for (final id in selectedIds) {
      try {
        if (shouldPin) {
          await chatService.pinChat(id);
        } else {
          await chatService.unpinChat(id);
        }
        await chatService.updateLocalChatPinned(id, shouldPin);
      } catch (e) {
        hasError = true;
      }
    }

    if (mounted) {
      if (hasError) {
        AppNotifications.show(
          context,
          'Не удалось изменить закрепление для некоторых чатов',
        );
      } else {
        AppNotifications.show(
          context,
          shouldPin ? 'Чат(ы) закреплены' : 'Чат(ы) откреплены',
        );
      }
    }
  }

  Future<void> _deleteSelectedChats() async {
    final toDelete = List<int>.from(_selectedChatIds);
    if (toDelete.isEmpty) return;

    final deletable = toDelete.where((id) {
      final c = _chats.firstWhere(
        (chat) {
          final cId = chat['id'] is num
              ? (chat['id'] as num).toInt()
              : int.tryParse(chat['id']?.toString() ?? '');
          return cId == id;
        },
        orElse: () => <String, dynamic>{},
      );
      return c['chat_type'] != 'support';
    }).toList();

    if (deletable.isEmpty) {
      AppNotifications.show(context, 'Чат техподдержки нельзя удалить');
      _exitSelectionMode();
      return;
    }

    final hasSupport = deletable.length < toDelete.length;
    final message = deletable.length == 1
        ? 'Вы уверены, что хотите удалить выбранный чат? Все сообщения будут безвозвратно удалены.'
        : 'Выбрано ${deletable.length} чат(ов). Вы уверены, что хотите удалить их из списка? Все сообщения будут безвозвратно удалены.${hasSupport ? '\n(Чат техподдержки не может быть удален)' : ''}';

    final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Удалить чаты?'),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child:
                    const Text('Удалить', style: TextStyle(color: Colors.red)),
              ),
            ],
          ),
        ) ??
        false;

    if (confirm != true) return;

    _exitSelectionMode();

    bool hasError = false;
    for (final id in deletable) {
      try {
        await chatService.deleteChat(id);
      } catch (e) {
        hasError = true;
      }
    }

    await loadChats();

    if (!mounted) return;
    if (hasError) {
      AppNotifications.show(context, 'Не удалось удалить некоторые чаты');
    } else {
      AppNotifications.show(context, 'Чат(ы) успешно удалены');
    }
  }

  List<Map<String, dynamic>> get _filteredChats {
    List<Map<String, dynamic>> list = _chats;
    if (_searchQuery.isNotEmpty) {
      final query = _searchQuery.toLowerCase();
      list = list.where((chat) {
        final chatType = chat['chat_type']?.toString() ?? '';
        final name = (chat['cabinet_name'] ?? chat['project_name'] ?? chatType)
            .toString()
            .toLowerCase();
        final lastMsg = _getLastMessagePreview(chat).toLowerCase();
        return name.contains(query) || lastMsg.contains(query);
      }).toList();
    }

    final pinned = <Map<String, dynamic>>[];
    final unpinned = <Map<String, dynamic>>[];
    for (final c in list) {
      final isPinned = c['is_pinned'] == true ||
          c['isPinned'] == true ||
          c['pinned'] == true;
      if (isPinned) {
        pinned.add(c);
      } else {
        unpinned.add(c);
      }
    }
    return [...pinned, ...unpinned];
  }

  void _onListModeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _chatReadSubscription?.cancel();
    for (final timer in _typingTimers.values) {
      timer.cancel();
    }
    _typingTimers.clear();
    userEventsService.onChatListTyping = null;
    userEventsService.onChatListDeleted = null;
    userEventsService.onChatsConnected = null;
    userEventsService.onChatsDisconnected = null;
    userEventsService.onChatUpdated = _prevOnChatUpdated;
    userEventsService.stopChats();
    PreferencesService.chatListModeNotifier.removeListener(_onListModeChanged);
    _searchFocusNode.dispose();
    _tabController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final unreadTotal = _chats.fold<int>(
        0, (sum, c) => sum + ((c['unread_count'] as num?)?.toInt() ?? 0));
    print('🔵 [ChatsScreen] unreadTotal=$unreadTotal');
    OfflineService().updateUnreadChatCount(unreadTotal);

    return GradientScaffold(
      isTab: widget.isTab,
      showBottomNavBar: true,
      currentNavIndex: 2,
      appBarTitle: _isSelectionMode
          ? 'Выбрано: ${_selectedChatIds.length}'
          : 'Чаты',
      showBackButton: false,
      appBarLeading: _isSelectionMode
          ? IconButton(
              icon: const Icon(Icons.close, color: Colors.white),
              onPressed: _exitSelectionMode,
            )
          : null,
      appBarAction: _isSelectionMode
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_selectedChatIds.isNotEmpty) ...[
                  IconButton(
                    icon: Icon(
                      _anyChatUnpinned(_selectedChatIds)
                          ? Icons.push_pin
                          : Icons.push_pin_outlined,
                      color: Colors.white,
                    ),
                    tooltip: 'Закрепить/открепить',
                    onPressed: _togglePinSelectedChats,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.white),
                    tooltip: 'Удалить выбранные',
                    onPressed: _deleteSelectedChats,
                  ),
                ],
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(_isSearchExpanded ? Icons.close : Icons.search,
                      color: Colors.white),
                  onPressed: () {
                    setState(() {
                      _isSearchExpanded = !_isSearchExpanded;
                      if (!_isSearchExpanded) _searchQuery = '';
                    });
                    if (_isSearchExpanded) {
                      Future.delayed(const Duration(milliseconds: 100), () {
                        if (mounted) {
                          FocusScope.of(this.context).requestFocus(_searchFocusNode);
                        }
                      });
                    } else {
                      FocusScope.of(context).unfocus();
                    }
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.tune_rounded, color: Colors.white),
                  tooltip: 'Настройки чатов',
                  onPressed: () =>
                      Navigator.pushNamed(context, '/chat-settings'),
                ),
              ],
            ),
      body: ResponsiveContainer(
        maxWidth: 600,
        child: Column(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
             padding: _isSearchExpanded
                 ? const EdgeInsets.fromLTRB(AppSpacing.base, AppSpacing.md, AppSpacing.base, AppSpacing.sm)
                 : EdgeInsets.zero,
            child: _isSearchExpanded
                ? _buildSearchField()
                : const SizedBox.shrink(),
          ),
          TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelColor: theme.colorScheme.primary,
            unselectedLabelColor: theme.colorScheme.onSurfaceVariant,
            indicatorColor: theme.colorScheme.primary,
            dividerColor: theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
            indicatorSize: TabBarIndicatorSize.tab,
            labelStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.normal, fontSize: 13),
            tabs: const [
              Tab(text: 'Все'),
              Tab(text: 'Шкафы'),
              Tab(text: 'Заявки'),
              Tab(text: 'Поддержка'),
              Tab(text: 'Заметки'),
              Tab(text: 'Архив'),
            ],
          ),
           Expanded(
              child: _isLoading
                  ? const SkeletonList()
                  : _error.isNotEmpty
                      ? RefreshIndicator(
                          onRefresh: loadChats,
                          color: const Color(0xFF0a7ac2),
                          child: SingleChildScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.all(AppSpacing.xl),
                            child: Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const SizedBox(height: 60),
                                  Container(
                                    width: 72,
                                    height: 72,
                                    decoration: BoxDecoration(
                                      color: AppColors.error.withValues(alpha: 0.12),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const Icon(
                                      Icons.cloud_off_rounded,
                                      size: 38,
                                      color: AppColors.error,
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.base),
                                  Text(
                                    'Ошибка загрузки чатов',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: theme.colorScheme.onSurface,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: AppSpacing.sm),
                                  Text(
                                    _error,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.lg),
                                  ElevatedButton.icon(
                                    onPressed: loadChats,
                                    icon: const Icon(Icons.refresh),
                                    label: const Text('Повторить попытку'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _onRefresh,
                          color: const Color(0xFF0a7ac2),
                          child: _filteredChats.isEmpty
                              ? ListView(
                                  physics: const AlwaysScrollableScrollPhysics(),
                                  children: [
                                    SizedBox(
                                      height: MediaQuery.of(context).size.height * 0.6,
                                      child: _buildEmptyState(),
                                    ),
                                  ],
                                )
                              : ListView.builder(
                                  cacheExtent: 250, controller: _scrollController,
                                  physics: const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.base, vertical: AppSpacing.sm),
                                  itemCount: _filteredChats.length,
                                  itemBuilder: (context, index) =>
                                      _buildChatCard(_filteredChats[index], index),
                                ),
                        ),
           ),
        ],
      ),
      ),
    );
  }

  Widget _buildSearchField() {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: TextField(
        focusNode: _searchFocusNode,
        onChanged: (value) => setState(() => _searchQuery = value),
        decoration: InputDecoration(
          hintText: 'Поиск по чатам...',
          hintStyle: TextStyle(
              color: theme.colorScheme.onSurfaceVariant, fontSize: 14),
          prefixIcon: Icon(Icons.search,
              color: theme.colorScheme.onSurfaceVariant, size: 24),
          filled: true,
          fillColor: theme.colorScheme.surfaceContainerHighest,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide:
                BorderSide(color: theme.colorScheme.primary, width: 1.5),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: AppSpacing.base, vertical: AppSpacing.md),
        ),
      ),
    );
  }

  String _getLastMessagePreview(Map<String, dynamic> chat) {
    return ChatService.formatLastMessagePreview(chat);
  }

  Widget _buildChatCard(Map<String, dynamic> chat, int index) {
    final theme = Theme.of(context);
    final bool isThreeLine = PreferencesService.getChatListMode() == 'three_line';
    final int? chatId = chat['id'] is num
        ? (chat['id'] as num).toInt()
        : int.tryParse(chat['id']?.toString() ?? '');
    final bool isSelected = chatId != null && _selectedChatIds.contains(chatId);
    final int unreadCount = (chat['unread_count'] as num?)?.toInt() ?? 0;
    final bool hasUnread = unreadCount > 0;
    final chatType = chat['chat_type'] as String? ?? '';
    final name = chat['cabinet_name'] ?? _getChatTypeName(chatType, chat);
    final lastMessage = _getLastMessagePreview(chat);
    final activeTypersMap = chatId != null ? _typingByChatId[chatId] : null;
    final bool isTyping = activeTypersMap != null && activeTypersMap.isNotEmpty;
    final String typingSummary = isTyping
        ? ChatTypingEvent.formatTypingSummary(activeTypersMap.values)
        : '';
    final lastTime = _formatTime(chat['last_message_at']);
    final bool isPinned = chat['is_pinned'] == true ||
        chat['isPinned'] == true ||
        chat['pinned'] == true;

    return AnimatedCard(
      index: index,
      backgroundColor:
          isSelected ? theme.colorScheme.primary.withValues(alpha: 0.08) : null,
      onLongPress: () {
        if (_isSelectionMode || chatId == null) return;
        setState(() {
          _isSelectionMode = true;
          _selectedChatIds.add(chatId);
        });
      },
      onTap: () async {
        if (_isSelectionMode) {
          if (chatId == null) return;
          setState(() {
            if (isSelected) {
              _selectedChatIds.remove(chatId);
              if (_selectedChatIds.isEmpty) {
                _isSelectionMode = false;
              }
            } else {
              _selectedChatIds.add(chatId);
            }
          });
          return;
        }
        setState(() {
          chat['unread_count'] = 0;
        });
        await Navigator.pushNamed(context, '/chat/${chat['id']}');
        await _syncChatsSilently(); // Синхронизируем список чатов без мигания скелетона
      },
      child: Row(
        children: [
          if (_isSelectionMode) ...[
            Checkbox(
              value: isSelected,
              activeColor: theme.colorScheme.primary,
              onChanged: (_) {
                if (chatId == null) return;
                setState(() {
                  if (isSelected) {
                    _selectedChatIds.remove(chatId);
                    if (_selectedChatIds.isEmpty) {
                      _isSelectionMode = false;
                    }
                  } else {
                    _selectedChatIds.add(chatId);
                  }
                });
              },
            ),
            const SizedBox(width: 8),
          ],
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      colors: _getChatGradient(chatType),
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                        color: _getChatGradient(chatType)[0].withValues(alpha: 0.4),
                        blurRadius: 12,
                        offset: const Offset(0, 4))
                  ],
                ),
                child: Icon(_getChatIcon(chatType), color: Colors.white, size: 24),
              ),
              gapW12,
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight:
                                        hasUnread ? FontWeight.w700 : FontWeight.w600,
                                    color: theme.colorScheme.onSurface),
                              ),
                            ),
                            if (!_isSelectionMode && isPinned) ...[
                              const SizedBox(width: 6),
                              Transform.rotate(
                                angle: 0.4,
                                child: Icon(
                                  Icons.push_pin,
                                  size: 16,
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Text(lastTime,
                          style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: hasUnread
                                  ? FontWeight.w600
                                  : FontWeight.normal)),
                    ],
                  ),
                   const SizedBox(height: AppSpacing.xs),
                   Text(
                     isTyping ? typingSummary : lastMessage,
                     style: TextStyle(
                         fontSize: 13,
                         height: 1.25,
                         color: isTyping
                             ? theme.colorScheme.primary
                             : (hasUnread
                                 ? theme.colorScheme.onSurface
                                 : theme.colorScheme.onSurfaceVariant),
                         fontStyle: isTyping
                             ? FontStyle.italic
                             : FontStyle.normal,
                         fontWeight: isTyping
                             ? FontWeight.w600
                             : (hasUnread ? FontWeight.w500 : FontWeight.normal)),
                     maxLines: isThreeLine ? 2 : 1,
                     overflow: TextOverflow.ellipsis,
                   ),
                 ],
               ),
             ),
             if (hasUnread)
               Container(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                        colors: [AppColors.primary, AppColors.primaryLight]),
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: [
                      BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.4),
                          blurRadius: 8,
                          offset: const Offset(0, 2))
                    ],
                  ),
                child: Text('$unreadCount',
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700)),
              ),
          ],
        ),
      );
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

  IconData _getChatIcon(String type) {
    switch (type) {
      case 'cabinet':
        return Icons.devices_other;
      case 'support':
        return Icons.support_agent;
      case 'notes':
        return Icons.note_alt;
      case 'project':
        return Icons.folder;
      case 'service_request':
        return Icons.assignment;
      default:
        return Icons.chat;
    }
  }

  List<Color> _getChatGradient(String type) {
    switch (type) {
      case 'cabinet':
        return [const Color(0xFF7C3AED), const Color(0xFFA78BFA)];
      case 'support':
        return [const Color(0xFF054582), const Color(0xFF0a7ac2)];
      case 'notes':
        return [const Color(0xFF059669), const Color(0xFF34D399)];
      case 'project':
        return [const Color(0xFFD97706), const Color(0xFFFBBF24)];
      case 'service_request':
        return [const Color(0xFFEA580C), const Color(0xFFFDBA74)];
      default:
        return [const Color(0xFF054582), const Color(0xFF0a7ac2)];
    }
  }

  String _formatTime(String? isoTime) {
    if (isoTime == null) return '';
    try {
      String dateStr = isoTime;
      if (!dateStr.contains('Z') && !RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(dateStr)) {
        dateStr = dateStr.replaceAll(' ', 'T');
        if (!dateStr.endsWith('Z')) {
          dateStr += 'Z';
        }
      }
      final date = DateTime.parse(dateStr).toLocal();
      final now = DateTime.now();
      if (date.day == now.day && date.month == now.month && date.year == now.year) {
        return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
      } else if (date.month == now.month && date.year == now.year && now.day - date.day == 1) {
        return 'Вчера';
      } else {
        return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}';
      }
    } catch (_) {
      return '';
    }
  }

   Widget _buildEmptyState() {
     final theme = Theme.of(context);
     return Center(
       child: Column(
         mainAxisAlignment: MainAxisAlignment.center,
         children: [
           Icon(Icons.chat_bubble_outline,
               size: 64, color: theme.colorScheme.outline),
           const SizedBox(height: 16),
           Text('Нет чатов',
               style: theme.textTheme.bodyMedium
                   ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
         ],
       ),
     );
   }
}
