import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models/reset_settings.dart';
import 'models/todo_state.dart';
import 'services/monetization_service.dart';
import 'services/storage_service.dart';
import 'widgets/tactile_switch.dart';
import 'widgets/time_gauge_header.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarContrastEnforced: false,
      systemStatusBarContrastEnforced: false,
    ),
  );
  final storageService = StorageService();
  TodoState initialTodoState = TodoState.initial();
  ResetSettings initialResetSettings = ResetSettings.defaults;
  bool initialIsAdRemoved = false;
  try {
    final now = DateTime.now();
    initialResetSettings = await storageService.loadResetSettings();
    final loadedTodoState = await storageService.loadTodoState();
    initialTodoState = loadedTodoState.resetIfExpired(
      now,
      settings: initialResetSettings,
    );
    if (!identical(initialTodoState, loadedTodoState)) {
      await storageService.saveTodoState(initialTodoState);
    }
    initialIsAdRemoved = await storageService.loadIsAdRemoved();
  } catch (_) {
    // 初回起動やストレージ取得時の予期せぬ例外でも必ずUI起動へ進める。
  }

  runApp(
    OneDayTodoApp(
      storageService: storageService,
      initialTodoState: initialTodoState,
      initialResetSettings: initialResetSettings,
      initialIsAdRemoved: initialIsAdRemoved,
    ),
  );
}

class OneDayTodoApp extends StatelessWidget {
  const OneDayTodoApp({
    super.key,
    this.storageService,
    this.monetizationService,
    this.initialTodoState,
    this.initialResetSettings,
    this.initialIsAdRemoved = false,
  });

  static const List<String> _jpFontFallback = <String>[
    'Noto Sans CJK JP',
    'Noto Sans JP',
    'Hiragino Sans',
    'sans-serif',
  ];

  final StorageService? storageService;
  final MonetizationService? monetizationService;
  final TodoState? initialTodoState;
  final ResetSettings? initialResetSettings;
  final bool initialIsAdRemoved;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '1日だけのTodo',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ja', 'JP'),
      builder: (BuildContext context, Widget? child) {
        final mediaQuery = MediaQuery.of(context);
        final clampedScaler = mediaQuery.textScaler.clamp(
          minScaleFactor: 0.85,
          maxScaleFactor: 1.15,
        );
        return MediaQuery(
          data: mediaQuery.copyWith(textScaler: clampedScaler),
          child: child ?? const SizedBox.shrink(),
        );
      },
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF060709),
        colorScheme: const ColorScheme.dark(
          surface: Color(0xFF11141A),
          primary: TimeGaugeHeader.cyanAccent,
          secondary: TimeGaugeHeader.amberAccent,
        ),
        textTheme: ThemeData.dark().textTheme.apply(
              fontFamilyFallback: _jpFontFallback,
              bodyColor: const Color(0xFFF3F6FA),
              displayColor: const Color(0xFFF3F6FA),
            ),
      ),
      home: TodoSwitchboardScreen(
        storageService: storageService,
        monetizationService: monetizationService,
        initialTodoState: initialTodoState,
        initialResetSettings: initialResetSettings,
        initialIsAdRemoved: initialIsAdRemoved,
      ),
    );
  }
}

class TodoSwitchboardScreen extends StatefulWidget {
  const TodoSwitchboardScreen({
    super.key,
    this.storageService,
    this.monetizationService,
    this.initialTodoState,
    this.initialResetSettings,
    this.initialIsAdRemoved = false,
  });

  final StorageService? storageService;
  final MonetizationService? monetizationService;
  final TodoState? initialTodoState;
  final ResetSettings? initialResetSettings;
  final bool initialIsAdRemoved;

  @override
  State<TodoSwitchboardScreen> createState() => _TodoSwitchboardScreenState();
}

class _TodoSwitchboardScreenState extends State<TodoSwitchboardScreen>
    with WidgetsBindingObserver {
  static const double _wideLayoutBreakpoint = 600;
  static const double _mainContentMaxWidth = 560;
  static const Duration _undoSnackBarDuration = Duration(seconds: 5);

  late final StorageService _storageService;
  late final MonetizationService _monetizationService;
  late final bool _ownsMonetizationService;

  StreamSubscription<MonetizationNotice>? _noticeSubscription;
  Timer? _tickTimer;

  late TodoState _todoState;
  late ResetSettings _resetSettings;
  DateTime _now = DateTime.now();
  bool _isModalSheetOpen = false;
  bool _isSettingsSheetOpen = false;
  TodoState? _undoSnapshot;
  int _undoGeneration = 0;
  final Map<int, String> _draftTitles = <int, String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _todoState = widget.initialTodoState ?? TodoState.initial();
    _resetSettings = widget.initialResetSettings ?? ResetSettings.defaults;
    _storageService = widget.storageService ?? StorageService();
    _ownsMonetizationService = widget.monetizationService == null;
    _monetizationService = widget.monetizationService ??
        MonetizationService(
          storageService: _storageService,
          initialIsAdRemoved: widget.initialIsAdRemoved,
        );

    _noticeSubscription = _monetizationService.notices.listen(_showNotice);
    _initializeApp();
    _startTickTimer();
  }

  void _startTickTimer() {
    _tickTimer?.cancel();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _handleTick();
    });
  }

  void _stopTickTimer() {
    _tickTimer?.cancel();
    _tickTimer = null;
  }

  Future<void> _initializeApp() async {
    ResetSettings effectiveSettings = _resetSettings;
    if (widget.initialResetSettings == null) {
      effectiveSettings = await _storageService.loadResetSettings();
    }

    if (widget.initialTodoState == null) {
      final loadedState = await _storageService.loadTodoState();
      final now = DateTime.now();
      final checkedState = loadedState.resetIfExpired(
        now,
        settings: effectiveSettings,
      );

      if (!identical(checkedState, loadedState)) {
        await _storageService.saveTodoState(checkedState);
      }

      if (mounted) {
        setState(() {
          _now = now;
          _resetSettings = effectiveSettings;
          _todoState = checkedState;
        });
      }
    } else if (widget.initialResetSettings == null &&
        effectiveSettings != _resetSettings &&
        mounted) {
      setState(() {
        _resetSettings = effectiveSettings;
      });
    }

    await _monetizationService.initialize();
  }

  void _handleTick() {
    if (!mounted) {
      return;
    }
    final now = DateTime.now();
    final checkedState = _todoState.resetIfExpired(
      now,
      settings: _resetSettings,
    );
    final didReset = !identical(checkedState, _todoState);
    final didUndoSnapshotExpire = _undoSnapshot != null &&
        _undoSnapshot!.isExpiredAt(now, settings: _resetSettings);

    if (didReset || didUndoSnapshotExpire) {
      _clearPendingUndo();
    }
    if (didReset) {
      _draftTitles.clear();
    }

    setState(() {
      _now = now;
      if (didReset) {
        _todoState = checkedState;
      }
    });

    if (didReset) {
      unawaited(_storageService.saveTodoState(checkedState));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
        _stopTickTimer();
        break;
      case AppLifecycleState.resumed:
        _handleTick();
        _startTickTimer();
        unawaited(_monetizationService.retryBannerAdIfNeeded());
        break;
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _applyState(TodoState nextState) async {
    setState(() {
      _now = DateTime.now();
      _todoState = nextState;
    });
    await _storageService.saveTodoState(nextState);
  }

  void _clearPendingUndo({bool hideSnackBar = true}) {
    if (_undoSnapshot == null) {
      return;
    }
    _undoSnapshot = null;
    _undoGeneration++;
    if (hideSnackBar && mounted) {
      ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    }
  }

  void _showDeleteUndoSnackBar(TodoState snapshot) {
    if (!mounted) {
      return;
    }
    _undoSnapshot = snapshot;
    final generation = ++_undoGeneration;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final isWide = MediaQuery.sizeOf(context).width >= _wideLayoutBreakpoint;
    final controller = messenger.showSnackBar(
      SnackBar(
        duration: _undoSnackBarDuration,
        behavior: SnackBarBehavior.floating,
        width: isWide ? _mainContentMaxWidth - 32 : null,
        backgroundColor: const Color(0xFF151A22),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: TimeGaugeHeader.cyanAccent.withValues(alpha: 0.38),
          ),
        ),
        content: const Text(
          'スロットを削除しました',
          style: TextStyle(
            color: Color(0xFFF3F6FA),
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: OneDayTodoApp._jpFontFallback,
          ),
        ),
        action: SnackBarAction(
          label: '元に戻す',
          textColor: TimeGaugeHeader.cyanAccent,
          onPressed: () {
            unawaited(_restoreUndoSnapshot(generation));
          },
        ),
      ),
    );
    unawaited(
      controller.closed.then((_) {
        if (_undoGeneration == generation) {
          _undoSnapshot = null;
        }
      }),
    );
  }

  Future<void> _restoreUndoSnapshot(int generation) async {
    if (!mounted || _undoSnapshot == null || _undoGeneration != generation) {
      return;
    }
    final snapshot = _undoSnapshot!;
    _undoSnapshot = null;
    _undoGeneration++;

    final now = DateTime.now();
    final restored = snapshot.resetIfExpired(
      now,
      settings: _resetSettings,
    );
    for (int i = 0; i < TodoState.slotCount; i++) {
      if (restored.slots[i].isOccupied) {
        _draftTitles.remove(i);
      }
    }
    setState(() {
      _now = now;
      _todoState = restored;
    });
    await _storageService.saveTodoState(restored);
  }

  void _showNotice(MonetizationNotice notice) {
    if (!mounted) {
      return;
    }
    // 設定シート表示中のエラー／キャンセル／未発見通知はシート内インライン表示に委ねる。
    if (_isSettingsSheetOpen && !_monetizationService.isAdRemoved) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor:
            notice.isError ? const Color(0xFF281717) : const Color(0xFF151A22),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: notice.isError
                ? const Color(0xFFFF6B6B).withValues(alpha: 0.5)
                : TimeGaugeHeader.cyanAccent.withValues(alpha: 0.35),
          ),
        ),
        content: Text(
          notice.message,
          style: const TextStyle(
            color: Color(0xFFF3F6FA),
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: OneDayTodoApp._jpFontFallback,
          ),
        ),
      ),
    );
  }

  Future<void> _openCreateTaskSheet(int index) async {
    if (_isModalSheetOpen) {
      return;
    }
    _isModalSheetOpen = true;
    try {
      final slotCode = (index + 1).toString().padLeft(2, '0');
      final initialDraft = _draftTitles[index] ?? '';
      final isWide = MediaQuery.sizeOf(context).width >= _wideLayoutBreakpoint;
      final result = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        constraints: isWide
            ? const BoxConstraints(maxWidth: _mainContentMaxWidth)
            : null,
        builder: (BuildContext context) {
          return _TaskInputBottomSheet(
            slotCode: slotCode,
            initialTitle: initialDraft,
            accentColor: _currentAccentColor,
            resetHours: _resetSettings.hours,
            onDraftChanged: (String text) {
              if (text.trim().isEmpty) {
                _draftTitles.remove(index);
              } else {
                _draftTitles[index] = text;
              }
            },
          );
        },
      );

      if (!mounted) {
        return;
      }
      if (result == null) {
        if (_draftTitles[index]?.trim().isEmpty ?? false) {
          _draftTitles.remove(index);
        }
        return;
      }

      _clearPendingUndo();
      _draftTitles.remove(index);
      final now = DateTime.now();
      final activeBase = _todoState.resetIfExpired(
        now,
        settings: _resetSettings,
      );
      if (!identical(activeBase, _todoState)) {
        _draftTitles.clear();
      }
      final updated = activeBase.registerTask(index, result, now);
      await _applyState(updated);
    } finally {
      _isModalSheetOpen = false;
    }
  }

  Future<void> _openEditTaskSheet(int index) async {
    if (_isModalSheetOpen) {
      return;
    }
    final slot = _todoState.slots[index];
    if (slot.isEmpty) {
      return;
    }

    _isModalSheetOpen = true;
    try {
      final slotCode = (index + 1).toString().padLeft(2, '0');
      final isLastTask = _todoState.occupiedCount <= 1;
      final isWide = MediaQuery.sizeOf(context).width >= _wideLayoutBreakpoint;
      final action = await showModalBottomSheet<_EditSheetResult>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        constraints: isWide
            ? const BoxConstraints(maxWidth: _mainContentMaxWidth)
            : null,
        builder: (BuildContext context) {
          return _TaskEditBottomSheet(
            slotCode: slotCode,
            initialTitle: slot.title ?? '',
            accentColor: _currentAccentColor,
            isLastTask: isLastTask,
            resetHours: _resetSettings.hours,
          );
        },
      );

      if (action == null || !mounted) {
        return;
      }

      final now = DateTime.now();
      final activeBase = _todoState.resetIfExpired(
        now,
        settings: _resetSettings,
      );
      final didExpire = !identical(activeBase, _todoState);
      if (didExpire) {
        _draftTitles.clear();
      }

      if (action.delete) {
        _clearPendingUndo();
        if (activeBase.slots[index].isOccupied) {
          final snapshot = activeBase;
          final deleted = activeBase.deleteTask(
            index,
            settings: _resetSettings,
          );
          await _applyState(deleted);
          _showDeleteUndoSnackBar(snapshot);
        } else if (didExpire) {
          await _applyState(activeBase);
        }
      } else if (action.updatedTitle != null) {
        _clearPendingUndo();
        await _applyState(
          activeBase.updateTask(
            index,
            action.updatedTitle!,
            settings: _resetSettings,
          ),
        );
      }
    } finally {
      _isModalSheetOpen = false;
    }
  }

  Future<bool> _handleChangeSettings(ResetSettings nextSettings) async {
    if (nextSettings == _resetSettings) {
      return false;
    }
    final now = DateTime.now();
    final currentBase = _todoState.resetIfExpired(
      now,
      settings: _resetSettings,
    );
    final syncedBase = _resetSettings.isIndividual && nextSettings.isBatch
        ? currentBase.synchronizeStartedAt()
        : currentBase;
    final nextState = syncedBase.resetIfExpired(
      now,
      settings: nextSettings,
    );
    final willExpireCount = currentBase.occupiedCount - nextState.occupiedCount;

    if (willExpireCount > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            backgroundColor: const Color(0xFF11141A),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: Color(0xFF2B323E)),
            ),
            title: const Text(
              'リセット設定の変更',
              style: TextStyle(
                color: Color(0xFFF3F6FA),
                fontSize: 16,
                fontWeight: FontWeight.w700,
                fontFamilyFallback: OneDayTodoApp._jpFontFallback,
              ),
            ),
            content: Text(
              '設定を変更すると、すでに${nextSettings.hours}時間を経過しているタスク$willExpireCount件がすぐにリセットされます。変更しますか？',
              style: const TextStyle(
                color: Color(0xFFB7C2D1),
                fontSize: 13.5,
                height: 1.5,
                fontFamilyFallback: OneDayTodoApp._jpFontFallback,
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF8C96A6),
                ),
                child: const Text(
                  'キャンセル',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                  ),
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: TimeGaugeHeader.amberAccent,
                  foregroundColor: const Color(0xFF060709),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: const Text(
                  '変更する',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                  ),
                ),
              ),
            ],
          );
        },
      );
      if (confirmed != true || !mounted) {
        return false;
      }
    }

    _clearPendingUndo();
    final previousState = _todoState;
    setState(() {
      _now = now;
      _resetSettings = nextSettings;
      _todoState = nextState;
    });
    await _storageService.saveResetSettings(nextSettings);
    if (!identical(nextState, previousState)) {
      await _storageService.saveTodoState(nextState);
    }
    return true;
  }

  Future<void> _openSettingsSheet() async {
    if (_isModalSheetOpen) {
      return;
    }
    _isModalSheetOpen = true;
    _isSettingsSheetOpen = true;
    unawaited(_monetizationService.refreshProductDetailsIfNeeded());
    try {
      final isWide = MediaQuery.sizeOf(context).width >= _wideLayoutBreakpoint;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        constraints: isWide
            ? const BoxConstraints(maxWidth: _mainContentMaxWidth)
            : null,
        builder: (BuildContext context) {
          return _SettingsBottomSheet(
            monetizationService: _monetizationService,
            initialSettings: _resetSettings,
            onSelectSettings: _handleChangeSettings,
          );
        },
      );
    } finally {
      _isSettingsSheetOpen = false;
      _isModalSheetOpen = false;
    }
  }

  Color get _currentAccentColor {
    return _todoState.isWarningAt(_now, settings: _resetSettings)
        ? TimeGaugeHeader.amberAccent
        : TimeGaugeHeader.cyanAccent;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tickTimer?.cancel();
    _noticeSubscription?.cancel();
    if (_ownsMonetizationService) {
      _monetizationService.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = _todoState.remainingAt(_now, settings: _resetSettings);
    final progress = _todoState.progressAt(_now, settings: _resetSettings);
    final isWaiting = _todoState.isWaiting;
    final isWarning = _todoState.isWarningAt(_now, settings: _resetSettings);
    final accentColor = _currentAccentColor;

    return Scaffold(
      backgroundColor: const Color(0xFF060709),
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints viewportConstraints) {
            final isWideLayout =
                viewportConstraints.maxWidth >= _wideLayoutBreakpoint;
            final isCompactHeight = viewportConstraints.maxHeight < 640;
            final double slotGap = viewportConstraints.maxHeight < 520
                ? 6
                : (isCompactHeight ? 8 : 10);
            final EdgeInsets slotsPadding = isCompactHeight
                ? const EdgeInsets.fromLTRB(16, 2, 16, 4)
                : const EdgeInsets.fromLTRB(16, 4, 16, 8);
            final EdgeInsets hintPadding = isCompactHeight
                ? const EdgeInsets.fromLTRB(16, 0, 16, 6)
                : const EdgeInsets.fromLTRB(16, 0, 16, 10);

            return ListenableBuilder(
              listenable: _monetizationService,
              builder: (BuildContext context, _) {
                final isAdRemoved = _monetizationService.isAdRemoved;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // 最上部バナー広告枠（広告非表示購入後は完全に閉じてスイッチ領域へ開放）
                    if (!isAdRemoved)
                      _TopBannerAdBay(
                        key: const Key('top_banner_ad_bay'),
                        bannerAd: _monetizationService.bannerAd,
                        isLoaded: _monetizationService.isBannerLoaded,
                      ),
                    // メイン領域（タブレット・横長画面では最大幅を設定して中央配置）
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          key: const Key('main_content_container'),
                          constraints: BoxConstraints(
                            maxWidth: isWideLayout
                                ? _mainContentMaxWidth
                                : double.infinity,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              // 上部ヘッダー（残り時間・設定ボタン・発光バー・計器目盛り）
                              TimeGaugeHeader(
                                remaining: remaining,
                                progress: progress,
                                isWaiting: isWaiting,
                                isWarning: isWarning,
                                settings: _resetSettings,
                                isCompact: isCompactHeight,
                                onTapSettings: _openSettingsSheet,
                              ),
                              // 固定5スロット均等配置（スクロールなし）
                              Expanded(
                                child: Padding(
                                  padding: slotsPadding,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: List<Widget>.generate(
                                      TodoState.slotCount * 2 - 1,
                                      (int itemIndex) {
                                        if (itemIndex.isOdd) {
                                          return SizedBox(height: slotGap);
                                        }
                                        final slotIndex = itemIndex ~/ 2;
                                        final slot = _todoState.slots[slotIndex];
                                        final Duration? slotRemaining =
                                            _resetSettings.isIndividual &&
                                                    slot.isOccupied
                                                ? _todoState.remainingForSlotAt(
                                                    slotIndex,
                                                    _now,
                                                    settings: _resetSettings,
                                                  )
                                                : null;
                                        final bool isSlotWarning =
                                            _resetSettings.isIndividual &&
                                                slot.isOccupied &&
                                                _todoState.isSlotWarningAt(
                                                  slotIndex,
                                                  _now,
                                                  settings: _resetSettings,
                                                );
                                        final Color slotAccentColor =
                                            _resetSettings.isIndividual &&
                                                    slot.isOccupied
                                                ? (isSlotWarning
                                                    ? TimeGaugeHeader.amberAccent
                                                    : TimeGaugeHeader.cyanAccent)
                                                : accentColor;
                                        return Expanded(
                                          child: TactileSwitch(
                                            index: slotIndex,
                                            slot: slot,
                                            accentColor: slotAccentColor,
                                            remaining: slotRemaining,
                                            maxDuration:
                                                _resetSettings.cycleDuration,
                                            isRemainingWarning: isSlotWarning,
                                            onTapEmpty: () =>
                                                _openCreateTaskSheet(slotIndex),
                                            onToggle: () {
                                              _clearPendingUndo();
                                              final checked =
                                                  _todoState.resetIfExpired(
                                                DateTime.now(),
                                                settings: _resetSettings,
                                              );
                                              if (!identical(
                                                checked,
                                                _todoState,
                                              )) {
                                                _draftTitles.clear();
                                              }
                                              unawaited(
                                                _applyState(
                                                  checked
                                                      .toggleCompleted(slotIndex),
                                                ),
                                              );
                                            },
                                            onLongPress: () =>
                                                _openEditTaskSheet(slotIndex),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ),
                              // 1画面完結の操作ヒント（固定高さでレイアウト揺れを防ぐ）
                              Padding(
                                padding: hintPadding,
                                child: Center(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      'タップで完了 ／ 長押しで編集・削除',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: TextStyle(
                                        color: const Color(0xFF4E5868),
                                        fontSize: isCompactHeight ? 10.5 : 11,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 0.5,
                                        fontFamilyFallback:
                                            OneDayTodoApp._jpFontFallback,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// 画面最上部のバナー広告枠（高さ56pxのハードウェアベイ風）。
class _TopBannerAdBay extends StatelessWidget {
  const _TopBannerAdBay({
    super.key,
    required this.bannerAd,
    required this.isLoaded,
  });

  final BannerAd? bannerAd;
  final bool isLoaded;

  @override
  Widget build(BuildContext context) {
    final ad = bannerAd;
    return Container(
      height: 56,
      width: double.infinity,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: Color(0xFF090B0E),
        border: Border(
          bottom: BorderSide(
            color: Color(0xFF181D25),
            width: 1,
          ),
        ),
      ),
      child: ad != null && isLoaded
          ? SizedBox(
              width: ad.size.width.toDouble(),
              height: ad.size.height.toDouble(),
              child: AdWidget(
                key: ObjectKey(ad),
                ad: ad,
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// 空きスロットタップ時に表示するタスク登録ボトムシート。
class _TaskInputBottomSheet extends StatefulWidget {
  const _TaskInputBottomSheet({
    required this.slotCode,
    this.initialTitle = '',
    required this.accentColor,
    required this.resetHours,
    this.onDraftChanged,
  });

  final String slotCode;
  final String initialTitle;
  final Color accentColor;
  final int resetHours;
  final ValueChanged<String>? onDraftChanged;

  @override
  State<_TaskInputBottomSheet> createState() => _TaskInputBottomSheetState();
}

class _TaskInputBottomSheetState extends State<_TaskInputBottomSheet> {
  late final TextEditingController _controller;
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
  }

  void _submit() {
    if (_isClosing) {
      return;
    }
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _isClosing = true;
    Navigator.of(context).pop(trimmed);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: _HardwareSheetContainer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  'SLOT ${widget.slotCode} //',
                  style: TextStyle(
                    color: widget.accentColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.0,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  'タスクを登録',
                  style: TextStyle(
                    color: Color(0xFFF3F6FA),
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLength: TodoState.maxTitleLength,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              onChanged: (String value) {
                widget.onDraftChanged?.call(value);
                setState(() {});
              },
              style: const TextStyle(
                color: Color(0xFFF3F6FA),
                fontSize: 16,
                fontWeight: FontWeight.w600,
                fontFamilyFallback: OneDayTodoApp._jpFontFallback,
              ),
              cursorColor: widget.accentColor,
              decoration: _hardwareInputDecoration(
                hintText: widget.resetHours == 24
                    ? '今日やり切ることを入力（最大40文字）'
                    : '${widget.resetHours}時間以内にやり切ることを入力（最大40文字）',
                accentColor: widget.accentColor,
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 48,
              child: FilledButton(
                onPressed: _controller.text.trim().isEmpty ? null : _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: widget.accentColor,
                  foregroundColor: const Color(0xFF060709),
                  disabledBackgroundColor: const Color(0xFF1D222B),
                  disabledForegroundColor: const Color(0xFF525B69),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const Text(
                  'スロットに登録',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              '登録後はタップで完了・長押しで編集／削除できます',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(0xFF6B7585),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                fontFamilyFallback: OneDayTodoApp._jpFontFallback,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EditSheetResult {
  const _EditSheetResult({
    this.updatedTitle,
    this.delete = false,
  });

  final String? updatedTitle;
  final bool delete;
}

/// 登録済みスロット長押し時に表示する編集・削除ボトムシート。
class _TaskEditBottomSheet extends StatefulWidget {
  const _TaskEditBottomSheet({
    required this.slotCode,
    required this.initialTitle,
    required this.accentColor,
    required this.isLastTask,
    required this.resetHours,
  });

  final String slotCode;
  final String initialTitle;
  final Color accentColor;
  final bool isLastTask;
  final int resetHours;

  @override
  State<_TaskEditBottomSheet> createState() => _TaskEditBottomSheetState();
}

class _TaskEditBottomSheetState extends State<_TaskEditBottomSheet> {
  late final TextEditingController _controller;
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
  }

  void _save() {
    if (_isClosing) {
      return;
    }
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _isClosing = true;
    Navigator.of(context).pop(_EditSheetResult(updatedTitle: trimmed));
  }

  void _delete() {
    if (_isClosing) {
      return;
    }
    _isClosing = true;
    HapticFeedback.mediumImpact();
    Navigator.of(context).pop(const _EditSheetResult(delete: true));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: _HardwareSheetContainer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  'SLOT ${widget.slotCode} //',
                  style: TextStyle(
                    color: widget.accentColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.0,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  'タスクを編集',
                  style: TextStyle(
                    color: Color(0xFFF3F6FA),
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLength: TodoState.maxTitleLength,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              onChanged: (_) => setState(() {}),
              style: const TextStyle(
                color: Color(0xFFF3F6FA),
                fontSize: 16,
                fontWeight: FontWeight.w600,
                fontFamilyFallback: OneDayTodoApp._jpFontFallback,
              ),
              cursorColor: widget.accentColor,
              decoration: _hardwareInputDecoration(
                hintText: 'タスク内容を入力（最大40文字）',
                accentColor: widget.accentColor,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: OutlinedButton(
                      onPressed: _delete,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFFF7A7A),
                        side: const BorderSide(color: Color(0xFF4B2529)),
                        backgroundColor: const Color(0xFF1D1214),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'このスロットを削除',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: FilledButton(
                      onPressed: _controller.text.trim().isEmpty ? null : _save,
                      style: FilledButton.styleFrom(
                        backgroundColor: widget.accentColor,
                        foregroundColor: const Color(0xFF060709),
                        disabledBackgroundColor: const Color(0xFF1D222B),
                        disabledForegroundColor: const Color(0xFF525B69),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '変更を保存',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (widget.isLastTask) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                '最後のタスクを削除すると${widget.resetHours}時間タイマーもリセットされます',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFF8C96A6),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// リセット設定・買い切り広告非表示・プライバシーポリシーをまとめた設定ボトムシート。
class _SettingsBottomSheet extends StatefulWidget {
  const _SettingsBottomSheet({
    required this.monetizationService,
    required this.initialSettings,
    required this.onSelectSettings,
  });

  final MonetizationService monetizationService;
  final ResetSettings initialSettings;
  final Future<bool> Function(ResetSettings nextSettings) onSelectSettings;

  @override
  State<_SettingsBottomSheet> createState() => _SettingsBottomSheetState();
}

class _SettingsBottomSheetState extends State<_SettingsBottomSheet> {
  static final Uri _privacyPolicyUri = Uri.parse(
    'https://app.notion.com/p/1-Todo-One-Day-Todo-434952e97509802194b1fd6125cc19d1?source=copy_link',
  );

  StreamSubscription<MonetizationNotice>? _noticeSubscription;
  MonetizationNotice? _inlineNotice;
  late ResetSettings _currentSettings;
  late final bool _wasAdRemovedOnOpen;
  bool _didAutoPop = false;
  bool _isOpeningPrivacyPolicy = false;
  bool _isUpdatingSettings = false;

  @override
  void initState() {
    super.initState();
    _currentSettings = widget.initialSettings;
    _wasAdRemovedOnOpen = widget.monetizationService.isAdRemoved;
    widget.monetizationService.addListener(_handleServiceChanged);
    _noticeSubscription =
        widget.monetizationService.notices.listen(_handleNotice);
  }

  void _handleServiceChanged() {
    if (!mounted) {
      return;
    }
    if (!_wasAdRemovedOnOpen &&
        widget.monetizationService.isAdRemoved &&
        !_didAutoPop) {
      _didAutoPop = true;
      Navigator.of(context).pop();
    }
  }

  void _handleNotice(MonetizationNotice notice) {
    if (!mounted) {
      return;
    }
    if (widget.monetizationService.isAdRemoved) {
      return;
    }
    setState(() {
      _inlineNotice = notice;
    });
  }

  Future<void> _selectSettings(ResetSettings nextSettings) async {
    if (_isUpdatingSettings || nextSettings == _currentSettings) {
      return;
    }
    _isUpdatingSettings = true;
    try {
      HapticFeedback.selectionClick();
      final applied = await widget.onSelectSettings(nextSettings);
      if (applied && mounted) {
        setState(() {
          _currentSettings = nextSettings;
        });
      }
    } finally {
      _isUpdatingSettings = false;
    }
  }

  String get _resetRuleSummary {
    final hours = _currentSettings.hours;
    if (_currentSettings.isIndividual) {
      return '各タスクの登録から$hours時間後にスロット単位でリセットされます（上部は最短期限を表示）';
    }
    return '1件目のタスク登録から$hours時間後に全タスクが一括リセットされます';
  }

  Future<void> _openPrivacyPolicy() async {
    if (_isOpeningPrivacyPolicy) {
      return;
    }
    _isOpeningPrivacyPolicy = true;
    try {
      HapticFeedback.selectionClick();
      final launched = await launchUrl(
        _privacyPolicyUri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        _showPrivacyPolicyError();
      }
    } catch (_) {
      if (mounted) {
        _showPrivacyPolicyError();
      }
    } finally {
      _isOpeningPrivacyPolicy = false;
    }
  }

  void _showPrivacyPolicyError() {
    const message = 'プライバシーポリシーを開けませんでした。ブラウザ設定や通信環境をご確認ください。';
    setState(() {
      _inlineNotice = const MonetizationNotice(
        message: message,
        isError: true,
      );
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF281717),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: const Color(0xFFFF6B6B).withValues(alpha: 0.5),
          ),
        ),
        content: const Text(
          message,
          style: TextStyle(
            color: Color(0xFFF3F6FA),
            fontSize: 13,
            fontWeight: FontWeight.w600,
            fontFamilyFallback: OneDayTodoApp._jpFontFallback,
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.monetizationService.removeListener(_handleServiceChanged);
    _noticeSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final monetizationService = widget.monetizationService;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ListenableBuilder(
        listenable: monetizationService,
        builder: (BuildContext context, _) {
          final isPending = monetizationService.isPurchasePending;
          final isAdRemoved = monetizationService.isAdRemoved;
          final product = monetizationService.removeAdsProduct;
          final inlineNotice = _inlineNotice;

          return _HardwareSheetContainer(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Row(
                  children: <Widget>[
                    Text(
                      'OPTION //',
                      style: TextStyle(
                        color: TimeGaugeHeader.cyanAccent,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                        fontFamily: 'monospace',
                      ),
                    ),
                    SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '設定',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Color(0xFFF3F6FA),
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                // リセット仕様（間隔・単位）セクション
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B0D10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFF1F2530)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      const Text(
                        'リセット間隔',
                        style: TextStyle(
                          color: Color(0xFF8C96A6),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _HardwareOptionSegment<ResetInterval>(
                        selectedValue: _currentSettings.interval,
                        options: const <_SegmentOption<ResetInterval>>[
                          _SegmentOption<ResetInterval>(
                            value: ResetInterval.hours24,
                            label: '24時間',
                          ),
                          _SegmentOption<ResetInterval>(
                            value: ResetInterval.hours12,
                            label: '12時間',
                          ),
                        ],
                        onSelected: (ResetInterval interval) {
                          unawaited(
                            _selectSettings(
                              _currentSettings.copyWith(interval: interval),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'リセット単位',
                        style: TextStyle(
                          color: Color(0xFF8C96A6),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _HardwareOptionSegment<ResetUnit>(
                        selectedValue: _currentSettings.unit,
                        options: const <_SegmentOption<ResetUnit>>[
                          _SegmentOption<ResetUnit>(
                            value: ResetUnit.batch,
                            label: '一括（1件目基準）',
                          ),
                          _SegmentOption<ResetUnit>(
                            value: ResetUnit.individual,
                            label: '個別（タスクごと）',
                          ),
                        ],
                        onSelected: (ResetUnit unit) {
                          unawaited(
                            _selectSettings(
                              _currentSettings.copyWith(unit: unit),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _resetRuleSummary,
                        style: const TextStyle(
                          color: Color(0xFF7B8594),
                          fontSize: 11.5,
                          height: 1.45,
                          fontWeight: FontWeight.w600,
                          fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                // 広告非表示（買い切り）セクション
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0B0D10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFF1F2530)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Text(
                        '広告非表示（買い切り）',
                        style: TextStyle(
                          color: Color(0xFFF3F6FA),
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        '一度の購入でバナー広告を永久に非表示にし、5つの物理スイッチパネルを画面いっぱいに広げて使えます。',
                        style: TextStyle(
                          color: Color(0xFFB7C2D1),
                          fontSize: 12.5,
                          height: 1.5,
                          fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          const Text(
                            'アイテム価格',
                            style: TextStyle(
                              color: Color(0xFF7B8594),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                            ),
                          ),
                          Text(
                            isAdRemoved
                                ? '購入済み'
                                : monetizationService.displayPrice,
                            style: TextStyle(
                              color: product != null || isAdRemoved
                                  ? TimeGaugeHeader.cyanAccent
                                  : const Color(0xFF8C96A6),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              fontFamily: 'monospace',
                              fontFeatures: const <FontFeature>[
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (inlineNotice != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: inlineNotice.isError
                          ? const Color(0xFF281717)
                          : const Color(0xFF151A22),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: inlineNotice.isError
                            ? const Color(0xFFFF6B6B).withValues(alpha: 0.5)
                            : TimeGaugeHeader.cyanAccent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      inlineNotice.message,
                      style: const TextStyle(
                        color: Color(0xFFF3F6FA),
                        fontSize: 12.5,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                        fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  height: 46,
                  child: FilledButton(
                    onPressed: (isPending || isAdRemoved)
                        ? null
                        : () async {
                            HapticFeedback.mediumImpact();
                            if (_inlineNotice != null) {
                              setState(() {
                                _inlineNotice = null;
                              });
                            }
                            await monetizationService.buyRemoveAds();
                          },
                    style: FilledButton.styleFrom(
                      backgroundColor: TimeGaugeHeader.cyanAccent,
                      foregroundColor: const Color(0xFF060709),
                      disabledBackgroundColor: const Color(0xFF1D222B),
                      disabledForegroundColor: const Color(0xFF6B7483),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: isPending
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Color(0xFF00E5FF),
                            ),
                          )
                        : Text(
                            isAdRemoved ? '広告非表示は有効です' : '広告非表示を購入する',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                            ),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 42,
                  child: OutlinedButton(
                    onPressed: (isPending || isAdRemoved)
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            if (_inlineNotice != null) {
                              setState(() {
                                _inlineNotice = null;
                              });
                            }
                            await monetizationService.restorePurchases();
                          },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFC6D0DE),
                      side: const BorderSide(color: Color(0xFF2B323E)),
                      backgroundColor: const Color(0xFF151922),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      '購入履歴を復元（リストア）',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: TextButton.icon(
                    onPressed: _openPrivacyPolicy,
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFF8C96A6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 36),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(
                      Icons.open_in_new_rounded,
                      size: 14,
                    ),
                    label: const Text(
                      'プライバシーポリシー',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.underline,
                        decorationColor: Color(0xFF8C96A6),
                        fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SegmentOption<T> {
  const _SegmentOption({
    required this.value,
    required this.label,
  });

  final T value;
  final String label;
}

class _HardwareOptionSegment<T> extends StatelessWidget {
  const _HardwareOptionSegment({
    required this.selectedValue,
    required this.options,
    required this.onSelected,
  });

  final T selectedValue;
  final List<_SegmentOption<T>> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFF07090C),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF1E242E)),
      ),
      child: Row(
        children: options.map((_SegmentOption<T> option) {
          final isSelected = option.value == selectedValue;
          return Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onSelected(option.value),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOut,
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: isSelected
                      ? TimeGaugeHeader.cyanAccent.withValues(alpha: 0.16)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isSelected
                        ? TimeGaugeHeader.cyanAccent.withValues(alpha: 0.72)
                        : Colors.transparent,
                    width: 1,
                  ),
                ),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      option.label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: isSelected
                            ? TimeGaugeHeader.cyanAccent
                            : const Color(0xFF8C96A6),
                        fontSize: 12.5,
                        fontWeight:
                            isSelected ? FontWeight.w800 : FontWeight.w600,
                        fontFamilyFallback: OneDayTodoApp._jpFontFallback,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _HardwareSheetContainer extends StatelessWidget {
  const _HardwareSheetContainer({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF11141A),
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        border: Border(
          top: BorderSide(color: Color(0xFF2B323E), width: 1),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF2E3542),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

InputDecoration _hardwareInputDecoration({
  required String hintText,
  required Color accentColor,
}) {
  return InputDecoration(
    hintText: hintText,
    hintStyle: const TextStyle(
      color: Color(0xFF545E6E),
      fontSize: 14,
      fontWeight: FontWeight.w500,
      fontFamilyFallback: OneDayTodoApp._jpFontFallback,
    ),
    counterStyle: const TextStyle(
      color: Color(0xFF6B7585),
      fontSize: 11.5,
      fontFamily: 'monospace',
      fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
    ),
    filled: true,
    fillColor: const Color(0xFF0A0C10),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: Color(0xFF252B36)),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: accentColor, width: 1.5),
    ),
  );
}
