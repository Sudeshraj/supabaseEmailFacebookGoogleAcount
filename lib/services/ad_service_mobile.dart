import 'dart:async';

import 'package:flutter/foundation.dart';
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
  // KEEP true while testing. Set false only for the production release.
  static const bool useTestAds = true;
  // AdMob > Ad units > Banner (ca-app-pub-XXXXXXXXXXXXXXXX/NNNNNNNNNN)
  static const String _realBannerId = '';
  // Google's official test banner
  static const String _testBannerId = 'ca-app-pub-3940256099942544/6300978111';
  // ------------------------------------------------------------------

  String get bannerId =>
      (kDebugMode || useTestAds) ? _testBannerId : _realBannerId;

  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Call [refresh] after a purchase / restore so banners disappear.
  final ValueNotifier<int> planChanged = ValueNotifier<int>(0);
  void refresh() => planChanged.value++;

  Future<bool>? _ready;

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
        await ConsentForm.loadAndShowConsentFormIfRequired((error) {
          if (error != null) debugPrint('Ads consent: ${error.message}');
        });
        if (!done.isCompleted) done.complete();
      },
      (error) {
        debugPrint('Ads consent: ${error.message}');
        if (!done.isCompleted) done.complete();
      },
    );
    return done.future;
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
