import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import 'storage_service.dart';

/// 課金・復元処理の結果をUIへ通知するためのメッセージモデル。
@immutable
class MonetizationNotice {
  const MonetizationNotice({
    required this.message,
    this.isError = false,
  });

  final String message;
  final bool isError;
}

/// バナー広告（Google Mobile Ads）と買い切り広告非表示課金（In-App Purchase）を制御するサービス。
class MonetizationService extends ChangeNotifier {
  MonetizationService({
    required this._storageService,
    InAppPurchase? inAppPurchase,
    bool initialIsAdRemoved = false,
    @visibleForTesting this._isMobilePlatformOverride,
    @visibleForTesting this._isReleaseModeOverride,
    @visibleForTesting this._mobileAdsInitializer,
    @visibleForTesting this._bannerAdFactory,
    @visibleForTesting List<Duration>? bannerRetryDelays,
  })  : _inAppPurchaseOverride = inAppPurchase,
        _isAdRemoved = initialIsAdRemoved,
        _bannerRetryDelays = bannerRetryDelays ?? _defaultBannerRetryDelays;

  /// Google Play Console 等で登録する買い切り課金アイテムID。
  static const String removeAdsProductId = 'remove_ads_lifetime';

  /// Google 公式テスト用バナー広告ユニットID（Debug / Profile ビルドで使用）。
  static const String androidTestBannerAdUnitId =
      'ca-app-pub-3940256099942542/6300978111';
  static const String iosTestBannerAdUnitId =
      'ca-app-pub-3940256099942542/2934735716';

  /// 本番用バナー広告ユニットID（Release ビルドで使用）。
  /// 本番リリース前に AdMob 管理画面で発行した本番用バナー広告ユニットIDへ差し替えてください。
  static const String androidReleaseBannerAdUnitId =
      'ca-app-pub-5267160093414926/6025079065';
  static const String iosReleaseBannerAdUnitId =
    'ca-app-pub-xxxxxxxxxxxxxxxx/zzzzzzzzzz';


  static final RegExp _validAdUnitIdPattern = RegExp(
    r'^ca-app-pub-\d+/\d+$',
  );

  static const List<Duration> _defaultBannerRetryDelays = <Duration>[
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
  ];

  final StorageService _storageService;
  final InAppPurchase? _inAppPurchaseOverride;
  final bool? _isMobilePlatformOverride;
  final bool? _isReleaseModeOverride;
  final Future<void> Function()? _mobileAdsInitializer;
  final BannerAd Function({
    required String adUnitId,
    required AdSize size,
    required AdRequest request,
    required BannerAdListener listener,
  })? _bannerAdFactory;
  final List<Duration> _bannerRetryDelays;

  final StreamController<MonetizationNotice> _noticeController =
      StreamController<MonetizationNotice>.broadcast();

  StreamSubscription<List<PurchaseDetails>>? _purchaseSubscription;
  Future<void>? _mobileAdsInitFuture;
  Timer? _bannerRetryTimer;
  BannerAd? _bannerAd;
  LoadAdError? _lastBannerLoadError;

  bool _isInitialized = false;
  bool _isDisposed = false;
  bool _isAdRemoved;
  bool _isMobileAdsInitialized = false;
  bool _isBannerLoaded = false;
  bool _isBannerLoading = false;
  int _bannerRetryAttempt = 0;
  bool _isStoreAvailable = false;
  bool _isQueryingProduct = false;
  bool _isPurchasePending = false;
  bool _isRestoring = false;
  bool _isBillingActionInFlight = false;
  ProductDetails? _removeAdsProduct;

  Stream<MonetizationNotice> get notices => _noticeController.stream;

  bool get isAdRemoved => _isAdRemoved;
  bool get isBannerLoaded => _isBannerLoaded;
  BannerAd? get bannerAd => _isAdRemoved ? null : _bannerAd;
  LoadAdError? get lastBannerLoadError => _lastBannerLoadError;
  bool get isStoreAvailable => _isStoreAvailable;
  bool get isQueryingProduct => _isQueryingProduct;
  bool get isPurchasePending => _isPurchasePending;
  ProductDetails? get removeAdsProduct => _removeAdsProduct;

  /// ストアから価格を取得できている場合はその表示価格を返す。
  String get displayPrice {
    final product = _removeAdsProduct;
    if (product != null) {
      return product.price;
    }
    if (_isQueryingProduct) {
      return '価格を取得中…';
    }
    return '取得できませんでした';
  }

  bool get _isMobilePlatform =>
      _isMobilePlatformOverride ??
      (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  bool get _isReleaseBuild => _isReleaseModeOverride ?? kReleaseMode;

  /// ビルドモード（Release / Debug・Profile）およびOSに応じたバナー広告ユニットIDを返す。
  static String resolveBannerAdUnitId({
    required bool isReleaseMode,
    required bool isIOS,
  }) {
    if (isReleaseMode) {
      return isIOS ? iosReleaseBannerAdUnitId : androidReleaseBannerAdUnitId;
    }
    return isIOS ? iosTestBannerAdUnitId : androidTestBannerAdUnitId;
  }

  /// 広告ユニットIDが AdMob の正規形式（`ca-app-pub-数字/数字`）かを検証する。
  static bool isValidAdUnitId(String adUnitId) {
    return _validAdUnitIdPattern.hasMatch(adUnitId);
  }

  String get activeBannerAdUnitId => resolveBannerAdUnitId(
        isReleaseMode: _isReleaseBuild,
        isIOS: !kIsWeb && Platform.isIOS,
      );

  InAppPurchase get _iap => _inAppPurchaseOverride ?? InAppPurchase.instance;

  /// 永続化された広告非表示フラグの復元、課金ストリーム購読、バナー広告読み込みを行う。
  Future<void> initialize() async {
    if (_isInitialized || _isDisposed) {
      return;
    }
    _isInitialized = true;

    try {
      _isAdRemoved = await _storageService.loadIsAdRemoved();
    } catch (_) {
      // 復元失敗時は初期値を維持して継続する。
    }
    _safeNotify();

    // ストア課金の初期化と広告SDK初期化・読込は独立しているため並列実行し、
    // Playストア応答遅延等でバナー広告の初回表示がブロックされないようにする。
    final initTasks = <Future<void>>[
      _initializePurchases(),
      if (!_isAdRemoved) _initializeAndLoadBannerAd(),
    ];
    await Future.wait<void>(initTasks);
  }

  Future<void> _initializePurchases() async {
    if (!_isMobilePlatform && _inAppPurchaseOverride == null) {
      _isStoreAvailable = false;
      _safeNotify();
      return;
    }

    try {
      _purchaseSubscription = _iap.purchaseStream.listen(
        _handlePurchaseUpdates,
        onError: (Object error) {
          _isPurchasePending = false;
          _isRestoring = false;
          _safeNotify();
          _emitNotice(
            '課金ストリームでエラーが発生しました。時間をおいて再度お試しください。',
            isError: true,
          );
        },
      );

      _isStoreAvailable = await _iap.isAvailable();
      if (_isStoreAvailable) {
        await _queryProductDetails();
      }
    } catch (_) {
      _isStoreAvailable = false;
    }
    _safeNotify();
  }

  Future<void> _queryProductDetails() async {
    if (_isQueryingProduct || _isDisposed) {
      return;
    }
    _isQueryingProduct = true;
    _safeNotify();
    try {
      final response = await _iap.queryProductDetails(<String>{
        removeAdsProductId,
      });
      if (response.error == null && response.productDetails.isNotEmpty) {
        _removeAdsProduct = response.productDetails.first;
      } else {
        _removeAdsProduct = null;
      }
    } catch (_) {
      _removeAdsProduct = null;
    } finally {
      _isQueryingProduct = false;
      _safeNotify();
    }
  }

  /// オフライン復帰後などに商品価格が未取得であれば再取得を試みる。
  Future<void> refreshProductDetailsIfNeeded() async {
    if (_isDisposed ||
        _isAdRemoved ||
        _removeAdsProduct != null ||
        _isQueryingProduct) {
      return;
    }
    if (!_isMobilePlatform && _inAppPurchaseOverride == null) {
      return;
    }

    try {
      _isStoreAvailable = await _iap.isAvailable();
      if (_isStoreAvailable) {
        await _queryProductDetails();
      } else {
        _safeNotify();
      }
    } catch (_) {
      _isStoreAvailable = false;
      _safeNotify();
    }
  }

  /// アプリ復帰時などに未読み込みのバナー広告があれば再取得を試みる。
  Future<void> retryBannerAdIfNeeded() async {
    if (_isDisposed ||
        _isAdRemoved ||
        !_isMobilePlatform ||
        _isBannerLoaded ||
        _isBannerLoading) {
      return;
    }
    _cancelBannerRetryTimer();
    _bannerRetryAttempt = 0;
    await _initializeAndLoadBannerAd();
  }

  Future<void> _ensureMobileAdsInitialized() async {
    if (_isMobileAdsInitialized) {
      return;
    }
    final existing = _mobileAdsInitFuture;
    if (existing != null) {
      await existing;
      return;
    }

    final future = _runMobileAdsInitialize();
    _mobileAdsInitFuture = future;
    try {
      await future;
      _isMobileAdsInitialized = true;
    } catch (_) {
      if (identical(_mobileAdsInitFuture, future)) {
        _mobileAdsInitFuture = null;
      }
      rethrow;
    }
  }

  Future<void> _runMobileAdsInitialize() async {
    final override = _mobileAdsInitializer;
    if (override != null) {
      await override();
      return;
    }
    await MobileAds.instance.initialize();
  }

  Future<void> _initializeAndLoadBannerAd() async {
    if (!_isMobilePlatform || _isAdRemoved || _isDisposed) {
      return;
    }

    try {
      await _ensureMobileAdsInitialized();
      if (_isAdRemoved || _isDisposed) {
        return;
      }
      await _loadBannerAd();
    } catch (error) {
      // 広告SDK初期化に失敗してもTodo本体は影響なく利用可能とし、バックオフ付きで再試行する。
      debugPrint('[MonetizationService] MobileAds initialize failed: $error');
      _scheduleBannerRetry();
    }
  }

  Future<void> _loadBannerAd() async {
    if (_isAdRemoved || _isDisposed || _isBannerLoading) {
      return;
    }

    final adUnitId = activeBannerAdUnitId;
    if (!isValidAdUnitId(adUnitId)) {
      debugPrint(
        '[MonetizationService] Invalid banner adUnitId ("$adUnitId"). '
        'Replace the placeholder with your production AdMob ad unit ID before release.',
      );
      return;
    }

    _cancelBannerRetryTimer();
    _disposeBannerAd();
    _isBannerLoading = true;

    final listener = BannerAdListener(
      onAdLoaded: (Ad loadedAd) {
        _isBannerLoading = false;
        _cancelBannerRetryTimer();
        _bannerRetryAttempt = 0;
        _lastBannerLoadError = null;
        if (_isAdRemoved || _isDisposed) {
          loadedAd.dispose();
          return;
        }
        _bannerAd = loadedAd as BannerAd;
        _isBannerLoaded = true;
        _safeNotify();
      },
      onAdFailedToLoad: (Ad failedAd, LoadAdError error) {
        _isBannerLoading = false;
        _lastBannerLoadError = error;
        debugPrint(
          '[MonetizationService] BannerAd failed to load '
          '(adUnitId=$adUnitId, code=${error.code}, domain=${error.domain}, '
          'message=${error.message})',
        );
        failedAd.dispose();
        if (identical(_bannerAd, failedAd)) {
          _bannerAd = null;
        }
        _isBannerLoaded = false;
        _safeNotify();
        _scheduleBannerRetry();
      },
    );

    final ad = _bannerAdFactory != null
        ? _bannerAdFactory(
            adUnitId: adUnitId,
            size: AdSize.banner,
            request: const AdRequest(),
            listener: listener,
          )
        : BannerAd(
            adUnitId: adUnitId,
            size: AdSize.banner,
            request: const AdRequest(),
            listener: listener,
          );

    _bannerAd = ad;
    try {
      await ad.load();
    } catch (error) {
      debugPrint('[MonetizationService] BannerAd.load() threw: $error');
      _isBannerLoading = false;
      _isBannerLoaded = false;
      if (identical(_bannerAd, ad)) {
        _bannerAd = null;
      }
      try {
        await ad.dispose();
      } catch (_) {}
      _safeNotify();
      _scheduleBannerRetry();
    }
  }

  void _scheduleBannerRetry() {
    if (_isAdRemoved ||
        _isDisposed ||
        !_isMobilePlatform ||
        _isBannerLoaded ||
        _isBannerLoading) {
      return;
    }
    if (_bannerRetryAttempt >= _bannerRetryDelays.length) {
      return;
    }
    final delay = _bannerRetryDelays[_bannerRetryAttempt++];
    _cancelBannerRetryTimer();
    _bannerRetryTimer = Timer(delay, () {
      _bannerRetryTimer = null;
      if (_isAdRemoved || _isDisposed || _isBannerLoaded || _isBannerLoading) {
        return;
      }
      unawaited(_initializeAndLoadBannerAd());
    });
  }

  void _cancelBannerRetryTimer() {
    _bannerRetryTimer?.cancel();
    _bannerRetryTimer = null;
  }

  /// 買い切りアイテム（広告非表示）の購入フローを開始する。
  Future<void> buyRemoveAds() async {
    if (_isDisposed || _isBillingActionInFlight || _isPurchasePending) {
      return;
    }
    _isBillingActionInFlight = true;
    try {
      if (_isAdRemoved) {
        _emitNotice('すでに広告は非表示になっています。');
        return;
      }

      if (!_isMobilePlatform && _inAppPurchaseOverride == null) {
        _emitNotice(
          'この端末ではストア課金を利用できません。Android実機でお試しください。',
          isError: true,
        );
        return;
      }

      _isStoreAvailable = await _iap.isAvailable();
      if (!_isStoreAvailable) {
        _safeNotify();
        _emitNotice(
          'Google Playストアに接続できませんでした。ネットワーク接続やアカウント設定をご確認ください。',
          isError: true,
        );
        return;
      }

      if (_removeAdsProduct == null) {
        await _queryProductDetails();
      }

      final product = _removeAdsProduct;
      if (product == null) {
        _emitNotice(
          '現在ストアから購入情報を取得できませんでした。通信環境をご確認のうえ、時間をおいて再度お試しください。',
          isError: true,
        );
        return;
      }

      _isPurchasePending = true;
      _safeNotify();

      final purchaseParam = PurchaseParam(productDetails: product);
      final started = await _iap.buyNonConsumable(purchaseParam: purchaseParam);
      if (!started) {
        _isPurchasePending = false;
        _safeNotify();
        _emitNotice(
          '購入画面を開けませんでした。時間をおいて再度お試しください。',
          isError: true,
        );
      }
    } catch (_) {
      _isPurchasePending = false;
      _safeNotify();
      _emitNotice(
        '購入処理の開始に失敗しました。ストア設定または通信環境をご確認ください。',
        isError: true,
      );
    } finally {
      _isBillingActionInFlight = false;
    }
  }

  /// 過去の購入履歴を復元（リストア）する。
  Future<void> restorePurchases() async {
    if (_isDisposed || _isBillingActionInFlight || _isPurchasePending) {
      return;
    }
    _isBillingActionInFlight = true;
    try {
      if (_isAdRemoved) {
        _emitNotice('すでに広告非表示は有効です。');
        return;
      }

      if (!_isMobilePlatform && _inAppPurchaseOverride == null) {
        _emitNotice(
          'この端末では購入復元を利用できません。Android実機でお試しください。',
          isError: true,
        );
        return;
      }

      _isStoreAvailable = await _iap.isAvailable();
      if (!_isStoreAvailable) {
        _safeNotify();
        _emitNotice(
          'ストアに接続できないため購入を復元できませんでした。通信環境をご確認ください。',
          isError: true,
        );
        return;
      }

      _isRestoring = true;
      _isPurchasePending = true;
      _safeNotify();

      await _iap.restorePurchases();

      // restorePurchases() は対象アイテムがない場合に purchaseStream へ何も流さないことがあるため、
      // 一定時間後に保留表示を解除して案内を返す。
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (_isDisposed || !_isRestoring) {
          return;
        }
        _isRestoring = false;
        _isPurchasePending = false;
        _safeNotify();
        if (!_isAdRemoved) {
          _emitNotice(
            '購入履歴の確認を完了しました。復元対象のアイテムが見つからない場合は、購入時のアカウントをご確認ください。',
          );
        }
      });
    } catch (_) {
      _isRestoring = false;
      _isPurchasePending = false;
      _safeNotify();
      _emitNotice(
        '購入の復元処理中にエラーが発生しました。時間をおいて再度お試しください。',
        isError: true,
      );
    } finally {
      _isBillingActionInFlight = false;
    }
  }

  Future<void> _handlePurchaseUpdates(
    List<PurchaseDetails> purchaseDetailsList,
  ) async {
    for (final purchase in purchaseDetailsList) {
      switch (purchase.status) {
        case PurchaseStatus.pending:
          _isPurchasePending = true;
          _safeNotify();
          break;
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          if (purchase.productID == removeAdsProductId) {
            await _unlockAdRemoval();
            _emitNotice(
              purchase.status == PurchaseStatus.restored
                  ? '購入履歴を復元し、広告を非表示にしました。'
                  : 'ご購入ありがとうございます。広告を非表示にしました。',
            );
          }
          _isPurchasePending = false;
          _isRestoring = false;
          _safeNotify();
          break;
        case PurchaseStatus.error:
          _isPurchasePending = false;
          _isRestoring = false;
          _safeNotify();
          final errorDetail = purchase.error?.message;
          _emitNotice(
            errorDetail != null && errorDetail.isNotEmpty
                ? '購入処理に失敗しました（$errorDetail）'
                : '購入処理中にエラーが発生しました。時間をおいて再度お試しください。',
            isError: true,
          );
          break;
        case PurchaseStatus.canceled:
          _isPurchasePending = false;
          _isRestoring = false;
          _safeNotify();
          _emitNotice('購入手続きをキャンセルしました。');
          break;
      }

      if (purchase.pendingCompletePurchase) {
        try {
          await _iap.completePurchase(purchase);
        } catch (_) {
          // 完了通知エラーは次回ストリームで再処理されるため安全に継続する。
        }
      }
    }
  }

  Future<void> _unlockAdRemoval() async {
    _isAdRemoved = true;
    _cancelBannerRetryTimer();
    _disposeBannerAd();
    await _storageService.saveIsAdRemoved(true);
    _safeNotify();
  }

  void _disposeBannerAd() {
    _bannerAd?.dispose();
    _bannerAd = null;
    _isBannerLoaded = false;
    _isBannerLoading = false;
  }

  void _emitNotice(String message, {bool isError = false}) {
    if (_isDisposed || _noticeController.isClosed) {
      return;
    }
    _noticeController.add(
      MonetizationNotice(message: message, isError: isError),
    );
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cancelBannerRetryTimer();
    _purchaseSubscription?.cancel();
    _disposeBannerAd();
    _noticeController.close();
    super.dispose();
  }
}
