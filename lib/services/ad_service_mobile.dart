import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_application_1/config/environment_manager.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Who is looking at the screen. Barbers never see ads.
enum AdAudience { customer, owner }

/// Ads for FREE users only (Android app only).
///   customer : no active Customer Pro
///   owner    : Bronze (free) plan
/// If the plan cannot be checked, NO ad is shown.
class AdService {
  AdService._();
  static final AdService instance = AdService._();

  // ------------------------------------------------------------------
  // .env file එකේ USE_TEST_ADS වලින් control වෙනවා.
  // Debug / profile build වල හැමවිටම test ads.
  static bool get useTestAds => EnvironmentManager().useTestAds;
  static bool get _useReal => kReleaseMode && !useTestAds;

  static String get _bannerId => _useReal
      ? 'ca-app-pub-3359756080855119/7460739222' // ඔයාගේ ID
      : 'ca-app-pub-3940256099942544/6300978111'; // test
  static String get _interstitialId => _useReal
      ? 'ca-app-pub-3359756080855119/8271946373' // ඔයාගේ ID
      : 'ca-app-pub-3940256099942544/1033173712'; // test
  // ------------------------------------------------------------------

  String get bannerId => _bannerId;

  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Call [refresh] after purchase / restore / login / logout.
  final ValueNotifier<int> planChanged = ValueNotifier<int>(0);
  void refresh() {
    _interstitial?.dispose();
    _interstitial = null;
    planChanged.value++;
  }

  Future<bool>? _ready;
  InterstitialAd? _interstitial;
  bool _loadingInterstitial = false;

  Future<bool> isFreeUser(AdAudience audience) async {
    final client = Supabase.instance.client;
    final uid = client.auth.currentUser?.id;
    if (uid == null) return false;
    try {
      if (audience == AdAudience.customer) {
        final res = await client.rpc('get_my_customer_pro');
        return res is Map && res['success'] == true && res['is_pro'] != true;
      }
      final res = await client.rpc(
        'get_owner_salon_usage',
        params: {'p_owner_id': uid},
      );
      return res is Map && res['plan_name'] == 'bronze';
    } catch (e) {
      debugPrint('Ads: plan check failed: $e');
      return false;
    }
  }

  /// Consent (Google UMP) first, then the SDK. Runs once.
  Future<bool> ensureReady() async {
    if (!supported) return false;
    final ok = await (_ready ??= _init());
    if (!ok) _ready = null; // try again next time (e.g. was offline)
    return ok;
  }

  Future<bool> _init() async {
    try {
      await _gatherConsent();
      if (!await ConsentInformation.instance.canRequestAds()) return false;
      await MobileAds.instance.updateRequestConfiguration(
        RequestConfiguration(maxAdContentRating: MaxAdContentRating.pg),
      );
      await MobileAds.instance.initialize();
      return true;
    } catch (e) {
      debugPrint('Ads: init failed: $e');
      return false;
    }
  }

  Future<void> _gatherConsent() {
    final done = Completer<void>();
    ConsentInformation.instance.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () async {
        try {
          await ConsentForm.loadAndShowConsentFormIfRequired((error) {
            if (error != null) debugPrint('Ads consent: ${error.message}');
          });
        } catch (e) {
          debugPrint('Ads consent: $e');
        } finally {
          if (!done.isCompleted) done.complete();
        }
      },
      (error) {
        debugPrint('Ads consent: ${error.message}');
        if (!done.isCompleted) done.complete();
      },
    );
    return done.future;
  }

  /// Preload early, e.g. in initState of the screen.
  Future<void> loadInterstitial(AdAudience audience) async {
    if (!supported || _interstitial != null || _loadingInterstitial) return;
    _loadingInterstitial = true;
    try {
      if (!await isFreeUser(audience) || !await ensureReady()) {
        _loadingInterstitial = false;
        return;
      }
      await InterstitialAd.load(
        adUnitId: _interstitialId,
        request: const AdRequest(),
        adLoadCallback: InterstitialAdLoadCallback(
          onAdLoaded: (ad) {
            _interstitial = ad;
            _loadingInterstitial = false;
          },
          onAdFailedToLoad: (e) {
            debugPrint('Interstitial: $e');
            _loadingInterstitial = false;
          },
        ),
      );
    } catch (e) {
      debugPrint('Interstitial: $e');
      _loadingInterstitial = false;
    }
  }

  /// Call at a natural break (e.g. after a booking is done).
  Future<void> showInterstitial(AdAudience audience) async {
    final ad = _interstitial;
    if (ad == null) {
      unawaited(loadInterstitial(audience));
      return;
    }
    if (!await isFreeUser(audience)) return;
    if (!identical(_interstitial, ad)) return;
    _interstitial = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        unawaited(loadInterstitial(audience));
      },
      onAdFailedToShowFullScreenContent: (ad, e) {
        ad.dispose();
        unawaited(loadInterstitial(audience));
      },
    );
    await ad.show();
  }

  /// Settings screen: show an "Ad privacy" tile only when this is true.
  Future<bool> privacyOptionsRequired() async {
    if (!supported) return false;
    final status = await ConsentInformation.instance
        .getPrivacyOptionsRequirementStatus();
    return status == PrivacyOptionsRequirementStatus.required;
  }

  Future<void> showPrivacyOptions() =>
      ConsentForm.showPrivacyOptionsForm((error) {
        if (error != null) debugPrint('Ads consent: ${error.message}');
      });
}
