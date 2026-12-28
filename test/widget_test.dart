import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:one_day_todo/main.dart';
import 'package:one_day_todo/models/reset_settings.dart';
import 'package:one_day_todo/models/todo_state.dart';
import 'package:one_day_todo/services/monetization_service.dart';
import 'package:one_day_todo/services/storage_service.dart';
import 'package:one_day_todo/widgets/tactile_switch.dart';
import 'package:one_day_todo/widgets/time_gauge_header.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedFakeInAppPurchase extends Fake implements InAppPurchase {
  final StreamController<List<PurchaseDetails>> controller =
      StreamController<List<PurchaseDetails>>.broadcast();
  final Completer<bool> isAvailableCompleter = Completer<bool>();
  int isAvailableCallCount = 0;

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => controller.stream;

  @override
  Future<bool> isAvailable() {
    isAvailableCallCount++;
    return isAvailableCompleter.future;
  }

  Future<void> dispose() async {
    await controller.close();
  }
}

class _FakeBannerAd extends Fake implements BannerAd {
  _FakeBannerAd({
    required this.adUnitId,
    required this.size,
    required this.listener,
    required this.onLoad,
  });

  @override
  final String adUnitId;

  @override
  final AdSize size;

  @override
  final BannerAdListener listener;

  final Future<void> Function(_FakeBannerAd ad) onLoad;
  bool disposed = false;

  @override
  Future<void> load() => onLoad(this);

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  group('TodoState 24時間サイクルと5スロット制御', () {
    test('初回登録で24時間カウントダウンが開始され、全削除で待機状態へ戻る', () {
      final t0 = DateTime(2026, 12, 2, 9, 0, 0);
      var state = TodoState.initial();

      expect(state.isWaiting, isTrue);
      expect(state.remainingAt(t0), const Duration(hours: 24));

      // スロット01へ登録すると startedAt が確定する
      state = state.registerTask(0, '企画書を仕上げる', t0);
      expect(state.isWaiting, isFalse);
      expect(state.startedAt, t0);
      expect(state.slots[0].title, '企画書を仕上げる');

      // 2つ目を追加しても初回開始時刻は維持される
      final t1 = t0.add(const Duration(hours: 2));
      state = state.registerTask(2, 'コードレビューする', t1);
      expect(state.startedAt, t0);
      expect(state.remainingAt(t1), const Duration(hours: 22));

      // 1件だけ削除してもまだタスクが残るため startedAt は維持
      state = state.deleteTask(0);
      expect(state.isWaiting, isFalse);
      expect(state.startedAt, t0);

      // 最後のタスクを削除すると待機状態へ戻る
      state = state.deleteTask(2);
      expect(state.isWaiting, isTrue);
      expect(state.startedAt, isNull);
    });

    test('残り3時間未満で警告状態になり、24時間経過で自動リセットされる', () {
      final t0 = DateTime(2026, 12, 2, 9, 0, 0);
      final state = TodoState.initial().registerTask(1, 'テストを実行する', t0);

      final beforeWarning = t0.add(const Duration(hours: 20, minutes: 59));
      expect(state.isWarningAt(beforeWarning), isFalse);

      final inWarning = t0.add(const Duration(hours: 21, minutes: 1));
      expect(state.isWarningAt(inWarning), isTrue);

      final expired = t0.add(const Duration(hours: 24));
      expect(state.isExpiredAt(expired), isTrue);

      final resetState = state.resetIfExpired(expired);
      expect(resetState.isWaiting, isTrue);
      expect(resetState.hasAnyTask, isFalse);
      expect(resetState.startedAt, isNull);
    });

    test('40文字を超えるタスク名は40文字に切り詰められる', () {
      final t0 = DateTime(2026, 12, 2, 9, 0, 0);
      final longTitle = 'あ' * 50;
      final state = TodoState.initial().registerTask(0, longTitle, t0);

      expect(state.slots[0].title?.length, TodoState.maxTitleLength);
    });

    test('絵文字や結合文字を含む40文字超のタスク名が書記素単位で40文字に切り詰められる', () {
      final t0 = DateTime(2026, 12, 2, 9, 0, 0);
      const emoji = '👨‍👩‍👧‍👦';
      final longEmojiTitle = emoji * 45;
      final state = TodoState.initial().registerTask(0, longEmojiTitle, t0);

      final registeredTitle = state.slots[0].title!;
      expect(registeredTitle.characters.length, TodoState.maxTitleLength);
      expect(registeredTitle, emoji * TodoState.maxTitleLength);

      final fromJsonSlot = TodoSlot.fromJson(<String, dynamic>{
        'title': longEmojiTitle,
        'isCompleted': false,
      });
      expect(fromJsonSlot.title!.characters.length, TodoState.maxTitleLength);
      expect(fromJsonSlot.title, emoji * TodoState.maxTitleLength);
    });

    test('4パターン（{24h, 12h} × {一括, 個別}）で残り時間・警告閾値・期限切れリセットが正しく動作する', () {
      final t0 = DateTime(2026, 12, 2, 9, 0, 0);
      final t1 = t0.add(const Duration(hours: 4));

      // 1) 24h × 一括（警告: 残り3時間未満）
      const batch24 = ResetSettings(
        interval: ResetInterval.hours24,
        unit: ResetUnit.batch,
      );
      var state = TodoState.initial()
          .registerTask(0, 'タスクA', t0)
          .registerTask(1, 'タスクB', t1);
      expect(state.slots[0].createdAt, t0);
      expect(state.slots[1].createdAt, t1);
      expect(
        state.isWarningAt(t0.add(const Duration(hours: 20, minutes: 59)),
            settings: batch24),
        isFalse,
      );
      expect(
        state.isWarningAt(t0.add(const Duration(hours: 21, minutes: 1)),
            settings: batch24),
        isTrue,
      );
      final resetBatch24 = state.resetIfExpired(
        t0.add(const Duration(hours: 24)),
        settings: batch24,
      );
      expect(resetBatch24.hasAnyTask, isFalse);
      expect(resetBatch24.startedAt, isNull);

      // 2) 12h × 一括（警告: 残り1時間30分未満）
      const batch12 = ResetSettings(
        interval: ResetInterval.hours12,
        unit: ResetUnit.batch,
      );
      expect(
        state.remainingAt(t0.add(const Duration(hours: 5)), settings: batch12),
        const Duration(hours: 7),
      );
      expect(
        state.isWarningAt(t0.add(const Duration(hours: 10, minutes: 29)),
            settings: batch12),
        isFalse,
      );
      expect(
        state.isWarningAt(t0.add(const Duration(hours: 10, minutes: 31)),
            settings: batch12),
        isTrue,
      );
      final resetBatch12 = state.resetIfExpired(
        t0.add(const Duration(hours: 12)),
        settings: batch12,
      );
      expect(resetBatch12.hasAnyTask, isFalse);

      // 3) 24h × 個別（警告: 残り3時間未満、期限切れスロットのみ個別消去）
      const ind24 = ResetSettings(
        interval: ResetInterval.hours24,
        unit: ResetUnit.individual,
      );
      final check24 = t0.add(const Duration(hours: 22));
      expect(state.remainingAt(check24, settings: ind24),
          const Duration(hours: 2));
      expect(state.isWarningAt(check24, settings: ind24), isTrue);
      expect(state.isSlotWarningAt(0, check24, settings: ind24), isTrue);
      expect(state.isSlotWarningAt(1, check24, settings: ind24), isFalse);

      final afterSlot0Expired24 = state.resetIfExpired(
        t0.add(const Duration(hours: 24)),
        settings: ind24,
      );
      expect(afterSlot0Expired24.slots[0].isEmpty, isTrue);
      expect(afterSlot0Expired24.slots[1].title, 'タスクB');
      expect(afterSlot0Expired24.startedAt, t1);
      expect(
        afterSlot0Expired24.remainingAt(
          t0.add(const Duration(hours: 24)),
          settings: ind24,
        ),
        const Duration(hours: 4),
      );

      // 4) 12h × 個別（警告: 残り1時間30分未満、期限切れなし時は同一インスタンス返却）
      const ind12 = ResetSettings(
        interval: ResetInterval.hours12,
        unit: ResetUnit.individual,
      );
      final check12BeforeWarn = t0.add(const Duration(hours: 10, minutes: 29));
      final check12InWarn = t0.add(const Duration(hours: 10, minutes: 31));
      expect(state.isWarningAt(check12BeforeWarn, settings: ind12), isFalse);
      expect(state.isWarningAt(check12InWarn, settings: ind12), isTrue);
      expect(state.isSlotWarningAt(0, check12InWarn, settings: ind12), isTrue);
      expect(state.isSlotWarningAt(1, check12InWarn, settings: ind12), isFalse);

      final unchanged = state.resetIfExpired(check12InWarn, settings: ind12);
      expect(identical(unchanged, state), isTrue);

      final afterSlot0Expired12 = state.resetIfExpired(
        t0.add(const Duration(hours: 12)),
        settings: ind12,
      );
      expect(afterSlot0Expired12.slots[0].isEmpty, isTrue);
      expect(afterSlot0Expired12.slots[1].title, 'タスクB');
      expect(afterSlot0Expired12.startedAt, t1);
      expect(
        afterSlot0Expired12.remainingAt(
          t0.add(const Duration(hours: 12)),
          settings: ind12,
        ),
        const Duration(hours: 4),
      );

      // 個別モードで最古タスク削除時も startedAt が残存最古タスクへ同期される
      final afterDeleteInInd = state.deleteTask(0, settings: ind12);
      expect(afterDeleteInInd.startedAt, t1);
    });
  });

  group('MonetizationService 再入ガード', () {
    test('buyRemoveAds と restorePurchases は最初の await 中の再入を防止する', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final fakeIap = _DelayedFakeInAppPurchase();
      final monetization = MonetizationService(
        storageService: storage,
        inAppPurchase: fakeIap,
      );
      addTearDown(() async {
        monetization.dispose();
        await fakeIap.dispose();
      });

      final firstBuy = monetization.buyRemoveAds();
      final secondBuy = monetization.buyRemoveAds();
      final crossRestore = monetization.restorePurchases();

      expect(fakeIap.isAvailableCallCount, 1);

      fakeIap.isAvailableCompleter.complete(false);
      await Future.wait(<Future<void>>[firstBuy, secondBuy, crossRestore]);

      expect(fakeIap.isAvailableCallCount, 1);
    });

    test('ビルドモード・OSごとのバナー広告ユニットID切替と形式検証が正しく動作する', () {
      expect(
        MonetizationService.resolveBannerAdUnitId(
          isReleaseMode: false,
          isIOS: false,
        ),
        MonetizationService.androidTestBannerAdUnitId,
      );
      expect(
        MonetizationService.resolveBannerAdUnitId(
          isReleaseMode: false,
          isIOS: true,
        ),
        MonetizationService.iosTestBannerAdUnitId,
      );
      expect(
        MonetizationService.resolveBannerAdUnitId(
          isReleaseMode: true,
          isIOS: false,
        ),
        MonetizationService.androidReleaseBannerAdUnitId,
      );
      expect(
        MonetizationService.resolveBannerAdUnitId(
          isReleaseMode: true,
          isIOS: true,
        ),
        MonetizationService.iosReleaseBannerAdUnitId,
      );

      expect(
        MonetizationService.isValidAdUnitId(
          MonetizationService.androidTestBannerAdUnitId,
        ),
        isTrue,
      );
      expect(
        MonetizationService.isValidAdUnitId(
          'ca-app-pub-1234567890123456/1234567890',
        ),
        isTrue,
      );
      expect(
        MonetizationService.isValidAdUnitId(
          'ca-app-pub-xxxxxxxxxxxxxxxx/zzzzzzzzzz',
        ),
        isFalse,
      );
      expect(
        MonetizationService.isValidAdUnitId(
          '<ca-app-pub-1234567890123456/1234567890>',
        ),
        isFalse,
      );
    });

    test('IAP初期化の応答待ちにブロックされずMobileAds初期化完了後にバナー読込が実行される', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final fakeIap = _DelayedFakeInAppPurchase();
      final events = <String>[];
      final mobileAdsInitCompleter = Completer<void>();
      final bannerLoadedCompleter = Completer<void>();

      final monetization = MonetizationService(
        storageService: storage,
        inAppPurchase: fakeIap,
        isMobilePlatformOverride: true,
        isReleaseModeOverride: false,
        mobileAdsInitializer: () async {
          events.add('mobile_ads_init_start');
          await mobileAdsInitCompleter.future;
          events.add('mobile_ads_init_done');
        },
        bannerAdFactory: ({
          required String adUnitId,
          required AdSize size,
          required AdRequest request,
          required BannerAdListener listener,
        }) {
          expect(adUnitId, MonetizationService.androidTestBannerAdUnitId);
          expect(size, AdSize.banner);
          return _FakeBannerAd(
            adUnitId: adUnitId,
            size: size,
            listener: listener,
            onLoad: (_FakeBannerAd ad) async {
              events.add('banner_load');
              ad.listener.onAdLoaded?.call(ad);
              bannerLoadedCompleter.complete();
            },
          );
        },
      );
      addTearDown(() async {
        monetization.dispose();
        await fakeIap.dispose();
      });

      // IAP の isAvailable() は未完了のままでも広告SDK初期化が開始されること
      final initFuture = monetization.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(events, <String>['mobile_ads_init_start']);
      expect(monetization.isBannerLoaded, isFalse);

      // MobileAds 初期化完了後に初めて BannerAd.load() が呼ばれること
      mobileAdsInitCompleter.complete();
      await bannerLoadedCompleter.future;
      expect(
        events,
        <String>[
          'mobile_ads_init_start',
          'mobile_ads_init_done',
          'banner_load',
        ],
      );
      expect(monetization.isBannerLoaded, isTrue);
      expect(monetization.bannerAd, isNotNull);

      fakeIap.isAvailableCompleter.complete(false);
      await initFuture;
    });

    test('バナー読込失敗時にエラーを記録して自動リトライし、成功時に復帰する', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final fakeIap = _DelayedFakeInAppPurchase();
      fakeIap.isAvailableCompleter.complete(false);

      int loadAttempts = 0;
      final createdAds = <_FakeBannerAd>[];
      final recoveredCompleter = Completer<void>();

      final monetization = MonetizationService(
        storageService: storage,
        inAppPurchase: fakeIap,
        isMobilePlatformOverride: true,
        isReleaseModeOverride: false,
        bannerRetryDelays: const <Duration>[
          Duration(milliseconds: 20),
          Duration(milliseconds: 20),
        ],
        mobileAdsInitializer: () async {},
        bannerAdFactory: ({
          required String adUnitId,
          required AdSize size,
          required AdRequest request,
          required BannerAdListener listener,
        }) {
          final fakeAd = _FakeBannerAd(
            adUnitId: adUnitId,
            size: size,
            listener: listener,
            onLoad: (_FakeBannerAd ad) async {
              loadAttempts++;
              if (loadAttempts == 1) {
                ad.listener.onAdFailedToLoad?.call(
                  ad,
                  LoadAdError(3, 'com.google.android.gms.ads', 'No fill.', null),
                );
              } else {
                ad.listener.onAdLoaded?.call(ad);
                if (!recoveredCompleter.isCompleted) {
                  recoveredCompleter.complete();
                }
              }
            },
          );
          createdAds.add(fakeAd);
          return fakeAd;
        },
      );
      addTearDown(() async {
        monetization.dispose();
        await fakeIap.dispose();
      });

      await monetization.initialize();
      expect(loadAttempts, 1);
      expect(monetization.isBannerLoaded, isFalse);
      expect(monetization.lastBannerLoadError?.code, 3);
      expect(createdAds.first.disposed, isTrue);

      await recoveredCompleter.future.timeout(const Duration(seconds: 2));
      expect(loadAttempts, 2);
      expect(monetization.isBannerLoaded, isTrue);
      expect(monetization.lastBannerLoadError, isNull);
      expect(monetization.bannerAd, isNotNull);
    });

    test('広告非表示購入済み状態ではMobileAds初期化もバナー読込も実行されない', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'one_day_todo_is_ad_removed_v1': true,
      });
      final storage = StorageService();
      final fakeIap = _DelayedFakeInAppPurchase();
      fakeIap.isAvailableCompleter.complete(false);
      int initCount = 0;
      int loadCount = 0;

      final monetization = MonetizationService(
        storageService: storage,
        inAppPurchase: fakeIap,
        isMobilePlatformOverride: true,
        isReleaseModeOverride: false,
        mobileAdsInitializer: () async {
          initCount++;
        },
        bannerAdFactory: ({
          required String adUnitId,
          required AdSize size,
          required AdRequest request,
          required BannerAdListener listener,
        }) {
          loadCount++;
          return _FakeBannerAd(
            adUnitId: adUnitId,
            size: size,
            listener: listener,
            onLoad: (_) async {},
          );
        },
      );
      addTearDown(() async {
        monetization.dispose();
        await fakeIap.dispose();
      });

      await monetization.initialize();
      expect(monetization.isAdRemoved, isTrue);
      expect(initCount, 0);
      expect(loadCount, 0);
      expect(monetization.bannerAd, isNull);
    });
  });

  group('StorageService ローカル永続化', () {
    test('TodoState・ResetSettings・isAdRemoved が正しく保存・復元される', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final t0 = DateTime(2026, 12, 2, 10, 30, 0);

      final saved = TodoState.initial()
          .registerTask(0, 'ローカル保存テスト', t0)
          .toggleCompleted(0);
      const savedSettings = ResetSettings(
        interval: ResetInterval.hours12,
        unit: ResetUnit.individual,
      );

      await storage.saveTodoState(saved);
      await storage.saveResetSettings(savedSettings);
      await storage.saveIsAdRemoved(true);

      final loadedState = await storage.loadTodoState();
      final loadedSettings = await storage.loadResetSettings();
      final loadedAdRemoved = await storage.loadIsAdRemoved();

      expect(loadedState.startedAt, t0);
      expect(loadedState.slots[0].title, 'ローカル保存テスト');
      expect(loadedState.slots[0].isCompleted, isTrue);
      expect(loadedState.slots[0].createdAt, t0);
      expect(loadedSettings, savedSettings);
      expect(loadedAdRemoved, isTrue);
    });

    test('旧形式JSON（createdAtMsなし・設定未保存）から既存タスクが消失せず後方互換復元される', () async {
      final legacyStart = DateTime(2026, 12, 2, 8, 0, 0);
      final legacyJson = jsonEncode(<String, dynamic>{
        'startedAtMs': legacyStart.millisecondsSinceEpoch,
        'slots': <Map<String, dynamic>>[
          <String, dynamic>{'title': '旧形式タスク1', 'isCompleted': false},
          <String, dynamic>{'title': null, 'isCompleted': false},
          <String, dynamic>{'title': '旧形式タスク3', 'isCompleted': true},
          <String, dynamic>{'title': null, 'isCompleted': false},
          <String, dynamic>{'title': null, 'isCompleted': false},
        ],
      });
      SharedPreferences.setMockInitialValues(<String, Object>{
        'one_day_todo_state_v1': legacyJson,
      });

      final storage = StorageService();
      final loadedState = await storage.loadTodoState();
      final loadedSettings = await storage.loadResetSettings();

      expect(loadedSettings, ResetSettings.defaults);
      expect(loadedState.startedAt, legacyStart);
      expect(loadedState.slots[0].title, '旧形式タスク1');
      expect(loadedState.slots[0].isCompleted, isFalse);
      expect(loadedState.slots[0].createdAt, legacyStart);
      expect(loadedState.slots[1].isEmpty, isTrue);
      expect(loadedState.slots[2].title, '旧形式タスク3');
      expect(loadedState.slots[2].isCompleted, isTrue);
      expect(loadedState.slots[2].createdAt, legacyStart);
    });

    test('設定JSONが破損していてもデフォルト設定（24h・一括）へ安全にフォールバックする', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'one_day_todo_settings_v1': '{broken_json',
      });
      final storage = StorageService();
      final loadedSettings = await storage.loadResetSettings();

      expect(loadedSettings, ResetSettings.defaults);
    });
  });

  group('TodoSwitchboardScreen ウィジェット動作', () {
    testWidgets('待機状態で5スロット・常設設定ボタン・最上部広告枠（開発文言なし）が表示され、登録・完了・削除が動作する', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('待機中（登録で24h開始）'), findsOneWidget);
      expect(find.text('24:00:00'), findsOneWidget);
      expect(find.byKey(const Key('settings_button')), findsOneWidget);
      expect(find.text('設定'), findsOneWidget);
      expect(find.byKey(const Key('top_banner_ad_bay')), findsOneWidget);
      expect(find.text('TEST AD // BANNER SLOT'), findsNothing);
      expect(find.text('＋ タスクを登録'), findsNWidgets(5));
      expect(find.text('01 //'), findsOneWidget);
      expect(find.text('05 //'), findsOneWidget);
      expect(find.text('タップで完了 ／ 長押しで編集・削除'), findsOneWidget);

      // スロット01をタップしてタスク登録
      await tester.tap(find.text('01 //'));
      await tester.pumpAndSettle();
      expect(find.text('登録後はタップで完了・長押しで編集／削除できます'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '牛乳を買う');
      await tester.pump();
      await tester.tap(find.text('スロットに登録'));
      await tester.pumpAndSettle();

      expect(find.text('本日の残り時間'), findsOneWidget);
      expect(find.text('牛乳を買う'), findsOneWidget);
      // 一括モード時はスロット側の残り時間ラベルを表示しない
      expect(find.byKey(const Key('slot_remaining_0')), findsNothing);

      // 登録済みスロットをタップして完了に切り替え
      await tester.tap(find.text('牛乳を買う'));
      await tester.pumpAndSettle();
      expect(find.text('完了'), findsOneWidget);

      // 最後の1件を長押しするとタイマーリセット案内が表示され、削除で待機状態へ戻る
      await tester.longPress(find.text('牛乳を買う'));
      await tester.pumpAndSettle();
      expect(
        find.text('最後のタスクを削除すると24時間タイマーもリセットされます'),
        findsOneWidget,
      );
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();

      expect(find.text('待機中（登録で24h開始）'), findsOneWidget);
      expect(find.text('＋ タスクを登録'), findsNWidgets(5));
    });

    testWidgets('広告非表示購入済みの場合は広告枠のみ非表示になり、設定ボタンとプライバシーポリシー導線は維持される', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'one_day_todo_is_ad_removed_v1': true,
      });
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('top_banner_ad_bay')), findsNothing);
      expect(find.byKey(const Key('settings_button')), findsOneWidget);
      expect(find.text('TEST AD // BANNER SLOT'), findsNothing);
      expect(find.text('＋ タスクを登録'), findsNWidgets(5));

      // 購入済みでも設定シートが開き、リセット設定・購入済み状態・プライバシーポリシーへ到達できる
      await tester.tap(find.byKey(const Key('settings_button')));
      await tester.pumpAndSettle();

      expect(find.text('リセット間隔'), findsOneWidget);
      expect(find.text('リセット単位'), findsOneWidget);
      expect(find.text('購入済み'), findsOneWidget);
      expect(find.text('広告非表示は有効です'), findsOneWidget);
      expect(find.text('プライバシーポリシー'), findsOneWidget);
    });

    testWidgets('事前読み込み状態を渡すと初回フレームから保存タスクと広告非表示が反映される', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'one_day_todo_is_ad_removed_v1': true,
      });
      final storage = StorageService();
      final initialState = TodoState.initial()
          .registerTask(0, '初回フレーム確認タスク', DateTime.now());

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          initialTodoState: initialState,
          initialIsAdRemoved: true,
        ),
      );

      // pumpAndSettle を待たず初回フレームで反映されていること
      expect(find.text('初回フレーム確認タスク'), findsOneWidget);
      expect(find.byKey(const Key('top_banner_ad_bay')), findsNothing);
      expect(find.byKey(const Key('settings_button')), findsOneWidget);
    });

    testWidgets('設定シートで未取得文言とインライン通知およびプライバシーポリシーエラーが表示される', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings_button')));
      await tester.pumpAndSettle();

      expect(find.text('ストア未設定'), findsNothing);
      expect(find.text('取得できませんでした'), findsOneWidget);

      await tester.ensureVisible(find.text('広告非表示を購入する'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('広告非表示を購入する'));
      await tester.pumpAndSettle();

      // ボトムシートは開いたまま、シート内にエラー通知が表示される
      expect(find.text('広告非表示（買い切り）'), findsOneWidget);
      expect(
        find.text('この端末ではストア課金を利用できません。Android実機でお試しください。'),
        findsOneWidget,
      );

      // プライバシーポリシーリンクが表示され、起動失敗時にエラー通知される
      const urlLauncherChannel = MethodChannel('plugins.flutter.io/url_launcher');
      String? requestedUrl;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(urlLauncherChannel, (MethodCall call) async {
        if (call.method == 'launch') {
          final args = call.arguments as Map<Object?, Object?>;
          requestedUrl = args['url'] as String?;
          return false;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(urlLauncherChannel, null);
      });

      expect(find.text('プライバシーポリシー'), findsOneWidget);
      await tester.ensureVisible(find.text('プライバシーポリシー'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('プライバシーポリシー'));
      await tester.pumpAndSettle();

      expect(
        requestedUrl,
        'https://app.notion.com/p/1-Todo-One-Day-Todo-434952e97509802194b1fd6125cc19d1?source=copy_link',
      );
      expect(
        find.text('プライバシーポリシーを開けませんでした。ブラウザ設定や通信環境をご確認ください。'),
        findsWidgets,
      );
    });

    testWidgets('小画面と高いキーボード表示時でも各ボトムシートがオーバーフローしない', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(320, 520);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewInsets();
      });

      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      final initialState = TodoState.initial().registerTask(
        0,
        '編集確認タスク',
        DateTime.now(),
      );

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: initialState,
        ),
      );
      await tester.pumpAndSettle();

      // 登録シート
      await tester.tap(find.text('02 //'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      Navigator.of(tester.element(find.text('タスクを登録'))).pop();
      await tester.pumpAndSettle();

      // 編集シート
      await tester.longPress(find.text('編集確認タスク'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      Navigator.of(tester.element(find.text('タスクを編集'))).pop();
      await tester.pumpAndSettle();

      // 設定シート
      await tester.tap(find.byKey(const Key('settings_button')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('ライフサイクル paused から resumed 復帰時に期限切れタスクが即座にリセットされる', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      final expiredState = TodoState(
        slots: List<TodoSlot>.unmodifiable(<TodoSlot>[
          const TodoSlot(title: '期限切れタスク'),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
        ]),
        startedAt: DateTime.now().subtract(const Duration(hours: 25)),
      );

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: expiredState,
        ),
      );
      await tester.pump();
      expect(find.text('期限切れタスク'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('期限切れタスク'), findsNothing);
      expect(find.text('待機中（登録で24h開始）'), findsOneWidget);
    });

    testWidgets('個別モードでスロット残り時間・警告色が表示され、最古タスク期限切れ時に次の最短タスクへ切り替わる', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      const settings = ResetSettings(
        interval: ResetInterval.hours12,
        unit: ResetUnit.individual,
      );
      final now = DateTime.now();
      // スロット0: 11時間前登録（残り約1時間 -> 1h30m未満のためアンバー警告）
      // スロット1: 2時間前登録（残り約10時間 -> 通常色）
      final state = TodoState.initial()
          .registerTask(0, '最古タスク', now.subtract(const Duration(hours: 11)))
          .registerTask(1, '新しいタスク', now.subtract(const Duration(hours: 2)));

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: state,
          initialResetSettings: settings,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('最短リセットまで'), findsOneWidget);
      final slot0TimerFinder = find.byKey(const Key('slot_remaining_0'));
      final slot1TimerFinder = find.byKey(const Key('slot_remaining_1'));
      expect(slot0TimerFinder, findsOneWidget);
      expect(slot1TimerFinder, findsOneWidget);

      final slot0Text = tester.widget<Text>(slot0TimerFinder);
      final slot1Text = tester.widget<Text>(slot1TimerFinder);
      expect(slot0Text.style?.color, TimeGaugeHeader.amberAccent);
      expect(slot1Text.style?.color, isNot(TimeGaugeHeader.amberAccent));

      // 最古タスクのみ期限切れ（13時間前登録）、2件目は残存（2時間前登録）のケースで復帰チェック
      final partiallyExpired = TodoState.initial()
          .registerTask(0, '期限切れ最古', now.subtract(const Duration(hours: 13)))
          .registerTask(1, '残存タスク', now.subtract(const Duration(hours: 2)));

      await tester.pumpWidget(
        OneDayTodoApp(
          key: const ValueKey<String>('partial_expired_app'),
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: partiallyExpired,
          initialResetSettings: settings,
        ),
      );
      await tester.pump();
      expect(find.text('期限切れ最古'), findsOneWidget);
      expect(find.text('残存タスク'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('期限切れ最古'), findsNothing);
      expect(find.byKey(const Key('slot_remaining_0')), findsNothing);
      expect(find.text('残存タスク'), findsOneWidget);
      expect(find.byKey(const Key('slot_remaining_1')), findsOneWidget);
      expect(find.text('最短リセットまで'), findsOneWidget);
      final survivingSlotText =
          tester.widget<Text>(find.byKey(const Key('slot_remaining_1')));
      expect(survivingSlotText.style?.color, isNot(TimeGaugeHeader.amberAccent));
    });

    testWidgets('稼働中の24h→12h切替で確認ダイアログが表示され、キャンセル時は維持・確定時は消去される（個別→一括でも不自然な即リセットが起きない）', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      final now = DateTime.now();
      final state13hAgo = TodoState.initial().registerTask(
        0,
        '13時間前のタスク',
        now.subtract(const Duration(hours: 13)),
      );

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: state13hAgo,
          initialResetSettings: ResetSettings.defaults,
        ),
      );
      await tester.pumpAndSettle();

      // 設定を開き 12時間 をタップ -> 確認ダイアログが表示される
      await tester.tap(find.byKey(const Key('settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('12時間'));
      await tester.pumpAndSettle();

      expect(find.text('リセット設定の変更'), findsOneWidget);
      expect(
        find.text('設定を変更すると、すでに12時間を経過しているタスク1件がすぐにリセットされます。変更しますか？'),
        findsOneWidget,
      );

      // キャンセルするとタスクと24時間設定が維持される
      await tester.tap(find.text('キャンセル'));
      await tester.pumpAndSettle();
      expect(find.text('リセット設定の変更'), findsNothing);
      expect(find.text('13時間前のタスク'), findsOneWidget);

      // 再度 12時間 をタップし確定するとタスクが消去され、12時間設定が保存される
      await tester.tap(find.text('12時間'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('変更する'));
      await tester.pumpAndSettle();

      // 設定シートを閉じて待機状態（12h）を確認
      Navigator.of(tester.element(find.text('リセット間隔'))).pop();
      await tester.pumpAndSettle();

      expect(find.text('13時間前のタスク'), findsNothing);
      expect(find.text('待機中（登録で12h開始）'), findsOneWidget);
      expect(find.text('12:00:00'), findsOneWidget);
      final savedSettings = await storage.loadResetSettings();
      expect(savedSettings.interval, ResetInterval.hours12);

      // 個別 → 一括 切替：古いタスクが消えた後（残存は2時間前登録）でも不自然な即リセットが起きない
      const ind12 = ResetSettings(
        interval: ResetInterval.hours12,
        unit: ResetUnit.individual,
      );
      final individualWithStaleStartedAt = TodoState(
        slots: List<TodoSlot>.unmodifiable(<TodoSlot>[
          const TodoSlot.empty(),
          TodoSlot(
            title: '2時間前登録タスク',
            createdAt: now.subtract(const Duration(hours: 2)),
          ),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
        ]),
        // 万一 startedAt が古い時刻のままでも synchronizeStartedAt() で保護されることを検証
        startedAt: now.subtract(const Duration(hours: 15)),
      );

      await tester.pumpWidget(
        OneDayTodoApp(
          key: const ValueKey<String>('ind_to_batch_app'),
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: individualWithStaleStartedAt,
          initialResetSettings: ind12,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('一括（1件目基準）'));
      await tester.pumpAndSettle();

      // 確認ダイアログは出ず即時切替され、残存タスクが維持される
      expect(find.text('リセット設定の変更'), findsNothing);
      Navigator.of(tester.element(find.text('リセット間隔'))).pop();
      await tester.pumpAndSettle();

      expect(find.text('2時間前登録タスク'), findsOneWidget);
      expect(find.text('12hの残り時間'), findsOneWidget);
      expect(find.byKey(const Key('slot_remaining_1')), findsNothing);
    });

    testWidgets('小型画面・文字サイズ拡大・最大40文字×5件完了でもオーバーフローせず完了バッジが重ならない', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      final now = DateTime.now();
      var state = TodoState.initial();
      final fullLengthTitle = 'あ' * TodoState.maxTitleLength;
      for (int i = 0; i < TodoState.slotCount; i++) {
        state = state.registerTask(i, fullLengthTitle, now).toggleCompleted(i);
      }

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: state,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('完了'), findsNWidgets(TodoState.slotCount));

      // タスク名テキストの右端が完了バッジの左端と重ならないことを検証
      final titleRect = tester.getRect(find.text(fullLengthTitle).first);
      final badgeRect = tester.getRect(find.text('完了').first);
      expect(titleRect.right, lessThanOrEqualTo(badgeRect.left));
    });

    testWidgets('個別モードで5スロット全登録＋残り時間表示・320px幅・文字拡大2.0倍でもオーバーフローしない', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      const settings = ResetSettings(
        interval: ResetInterval.hours12,
        unit: ResetUnit.individual,
      );
      final now = DateTime.now();
      var state = TodoState.initial();
      final fullLengthTitle = 'あ' * TodoState.maxTitleLength;
      for (int i = 0; i < TodoState.slotCount; i++) {
        state = state
            .registerTask(i, fullLengthTitle, now.subtract(Duration(hours: i)))
            .toggleCompleted(i);
      }

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: state,
          initialResetSettings: settings,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      for (int i = 0; i < TodoState.slotCount; i++) {
        expect(find.byKey(Key('slot_remaining_$i')), findsOneWidget);
      }
      final titleRect = tester.getRect(find.text(fullLengthTitle).first);
      final badgeRect = tester.getRect(find.text('完了').first);
      expect(titleRect.right, lessThanOrEqualTo(badgeRect.left));
    });

    testWidgets('スロット削除後に「元に戻す」で最後の1件削除時を含め状態・経過時間・永続化が完全復元される', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      // 5時間前に登録・完了済みの最後の1件を用意
      final startedAt = DateTime.now().subtract(const Duration(hours: 5));
      final initialState = TodoState.initial()
          .registerTask(0, '最後のタスク', startedAt)
          .toggleCompleted(0);
      await storage.saveTodoState(initialState);

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: initialState,
        ),
      );
      await tester.pumpAndSettle();

      // 完了タスクの文字視認性（高コントラスト色＋控えめな取り消し線）も確認
      final completedTextStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('最後のタスク'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(completedTextStyle.color, TactileSwitch.completedTitleColor);
      expect(completedTextStyle.decoration, TextDecoration.lineThrough);
      expect(
        completedTextStyle.decorationColor!.a,
        lessThan(completedTextStyle.color!.a),
      );

      // 長押し → 削除（最後の1件のため待機状態・タイマーリセットへ遷移）
      await tester.longPress(find.text('最後のタスク'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();

      expect(find.text('最後のタスク'), findsNothing);
      expect(find.text('待機中（登録で24h開始）'), findsOneWidget);
      expect(find.text('24:00:00'), findsOneWidget);
      expect(find.text('スロットを削除しました'), findsOneWidget);
      expect(find.text('元に戻す'), findsOneWidget);

      final savedAfterDelete = await storage.loadTodoState();
      expect(savedAfterDelete.hasAnyTask, isFalse);
      expect(savedAfterDelete.startedAt, isNull);

      // 「元に戻す」をタップすると、タスク・完了状態・startedAt/createdAt ごと復元・保存される
      await tester.tap(find.text('元に戻す'));
      await tester.pumpAndSettle();

      expect(find.text('最後のタスク'), findsOneWidget);
      expect(find.text('完了'), findsOneWidget);
      expect(find.text('本日の残り時間'), findsOneWidget);
      expect(find.text('24:00:00'), findsNothing);

      final restoredSaved = await storage.loadTodoState();
      expect(
        restoredSaved.startedAt?.millisecondsSinceEpoch,
        startedAt.millisecondsSinceEpoch,
      );
      expect(restoredSaved.slots[0].title, '最後のタスク');
      expect(restoredSaved.slots[0].isCompleted, isTrue);
      expect(
        restoredSaved.slots[0].createdAt?.millisecondsSinceEpoch,
        startedAt.millisecondsSinceEpoch,
      );
    });

    testWidgets('Undo待機中に別タスク登録・編集・設定変更・自動リセットが発生するとスナップショット破棄＆SnackBarが閉じる', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      final now = DateTime.now();
      final state = TodoState.initial()
          .registerTask(0, 'タスクA', now.subtract(const Duration(hours: 1)))
          .registerTask(1, 'タスクB', now.subtract(const Duration(hours: 2)));

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: state,
        ),
      );
      await tester.pumpAndSettle();

      // 1) 削除後に別スロットへ新規登録 → SnackBar が閉じる
      await tester.longPress(find.text('タスクA'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();
      expect(find.text('スロットを削除しました'), findsOneWidget);

      await tester.tap(find.text('03 //'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'タスクC');
      await tester.pump();
      await tester.tap(find.text('スロットに登録'));
      await tester.pumpAndSettle();

      expect(find.text('スロットを削除しました'), findsNothing);
      expect(find.text('元に戻す'), findsNothing);
      expect(find.text('タスクC'), findsOneWidget);

      // 2) 削除後に別タスクを編集 → SnackBar が閉じる
      await tester.longPress(find.text('タスクC'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();
      expect(find.text('スロットを削除しました'), findsOneWidget);

      await tester.longPress(find.text('タスクB'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'タスクB改');
      await tester.pump();
      await tester.tap(find.text('変更を保存'));
      await tester.pumpAndSettle();

      expect(find.text('スロットを削除しました'), findsNothing);
      expect(find.text('タスクB改'), findsOneWidget);

      // 3) 削除後に設定変更 → SnackBar が閉じる
      await tester.longPress(find.text('タスクB改'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();
      expect(find.text('スロットを削除しました'), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('12時間'));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.text('リセット間隔'))).pop();
      await tester.pumpAndSettle();

      expect(find.text('スロットを削除しました'), findsNothing);

      // 4) 自動リセット発生時 → SnackBar が閉じる
      final nearExpiry = DateTime.now().subtract(
        const Duration(hours: 23, minutes: 59, seconds: 58),
      );
      final autoResetState = TodoState(
        slots: List<TodoSlot>.unmodifiable(<TodoSlot>[
          TodoSlot(
            title: '期限切れ対象',
            createdAt: nearExpiry,
          ),
          TodoSlot(
            title: '先に消すタスク',
            createdAt: DateTime.now().subtract(const Duration(hours: 1)),
          ),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
        ]),
        startedAt: nearExpiry,
      );

      await tester.pumpWidget(
        OneDayTodoApp(
          key: const ValueKey<String>('undo_auto_reset_app'),
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: autoResetState,
          initialResetSettings: ResetSettings.defaults,
        ),
      );
      await tester.pump();

      await tester.longPress(find.text('先に消すタスク'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();
      expect(find.text('スロットを削除しました'), findsOneWidget);

      // 実時間経過後に1秒タイマー経由で自動リセットが発火し、SnackBarも閉じる
      final waitUntilExpiry =
          nearExpiry.add(const Duration(hours: 24)).difference(DateTime.now()) +
              const Duration(milliseconds: 150);
      if (!waitUntilExpiry.isNegative) {
        await tester.runAsync(() => Future<void>.delayed(waitUntilExpiry));
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('期限切れ対象'), findsNothing);
      expect(find.text('スロットを削除しました'), findsNothing);
      expect(find.text('元に戻す'), findsNothing);
    });

    testWidgets('新規登録シート外タップで下書きがスロット別に保持され、登録完了・空白閉じ・自動リセットでクリアされる（編集シートは対象外）', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      await tester.pumpWidget(
        OneDayTodoApp(
          storageService: storage,
          monetizationService: monetization,
        ),
      );
      await tester.pumpAndSettle();

      // スロット01で入力途中でシート外タップにより閉じる
      await tester.tap(find.text('01 //'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '書きかけタスク01');
      await tester.pump();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 別スロット02を開くと空のまま
      await tester.tap(find.text('02 //'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty,
      );
      // 空白のみ入力して閉じると保持されない
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.text('02 //'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 同じスロット01を再度開くと下書きが復元されている
      await tester.tap(find.text('01 //'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '書きかけタスク01',
      );

      // そのまま登録完了するとタスク登録され下書きはクリアされる
      await tester.tap(find.text('スロットに登録'));
      await tester.pumpAndSettle();
      expect(find.text('書きかけタスク01'), findsOneWidget);

      // 既存タスクの編集シートは下書き保持の対象外（シート外タップで破棄）
      await tester.longPress(find.text('書きかけタスク01'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '編集途中の破棄文字');
      await tester.pump();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('書きかけタスク01'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '書きかけタスク01',
      );

      // スロット01を削除後、再度空きスロット01を開いても旧下書きは残っていない
      await tester.tap(find.text('このスロットを削除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('01 //'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 自動リセット発生時に空きスロットの下書きもクリアされる
      final expiringState = TodoState(
        slots: List<TodoSlot>.unmodifiable(<TodoSlot>[
          TodoSlot(
            title: '期限切れ直前',
            createdAt: DateTime.now().subtract(const Duration(hours: 25)),
          ),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
          const TodoSlot.empty(),
        ]),
        startedAt: DateTime.now().subtract(const Duration(hours: 25)),
      );
      await tester.pumpWidget(
        OneDayTodoApp(
          key: const ValueKey<String>('draft_reset_app'),
          storageService: storage,
          monetizationService: monetization,
          initialTodoState: expiringState,
        ),
      );
      await tester.pump();

      await tester.tap(find.text('02 //'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'リセットで消える下書き');
      await tester.pump();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // ライフサイクル復帰で自動リセット発火
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('期限切れ直前'), findsNothing);
      await tester.tap(find.text('02 //'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty,
      );
    });

    testWidgets('タブレット縦画面（800x1280）と横画面（1280x800）で中央最大幅配置・オーバーフローなし・5スロット同時表示される', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = StorageService();
      final monetization = MonetizationService(storageService: storage);
      addTearDown(monetization.dispose);

      const settings = ResetSettings(
        interval: ResetInterval.hours24,
        unit: ResetUnit.individual,
      );
      final now = DateTime.now();
      var state = TodoState.initial();
      for (int i = 0; i < TodoState.slotCount; i++) {
        state = state.registerTask(
          i,
          'タブレット確認タスク${i + 1}：1画面完結レイアウトの検証用タイトル',
          now.subtract(Duration(hours: i)),
        );
        if (i.isEven) {
          state = state.toggleCompleted(i);
        }
      }

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final Size viewport in const <Size>[
        Size(800, 1280),
        Size(1280, 800),
      ]) {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          OneDayTodoApp(
            key: ValueKey<String>('tablet_${viewport.width}x${viewport.height}'),
            storageService: storage,
            monetizationService: monetization,
            initialTodoState: state,
            initialResetSettings: settings,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(TactileSwitch), findsNWidgets(TodoState.slotCount));
        expect(find.byType(TimeGaugeHeader), findsOneWidget);

        // メイン領域が最大幅560dp以下で中央配置されていること
        final mainRect =
            tester.getRect(find.byKey(const Key('main_content_container')));
        expect(mainRect.width, lessThanOrEqualTo(560.0));
        expect(mainRect.center.dx, closeTo(viewport.width / 2, 1.0));

        // ヘッダーおよび全5スロットがスクロールなしで画面内に完全に収まっていること
        final headerRect = tester.getRect(find.byType(TimeGaugeHeader));
        expect(headerRect.top, greaterThanOrEqualTo(0));
        expect(headerRect.bottom, lessThan(viewport.height));

        for (int i = 0; i < TodoState.slotCount; i++) {
          final slotRect = tester.getRect(find.byType(TactileSwitch).at(i));
          expect(slotRect.top, greaterThanOrEqualTo(headerRect.bottom - 0.1));
          expect(slotRect.bottom, lessThanOrEqualTo(viewport.height));
          expect(slotRect.height, greaterThan(0));
        }
      }
    });
  });
}
