import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// WEB version (Google AdSense). Same public API as ad_service_mobile.dart.
///   customer : no active Customer Pro
///   owner    : Bronze (free) plan
/// If the plan cannot be checked, NO ad is shown.
enum AdAudience { customer, owner }

class AdService {
  AdService._();
  static final AdService instance = AdService._();

  // ------------------------------------------------------------------
  // From AdSense. While either one is empty, the web shows no ads.
  static const String clientId = 'ca-pub-3359756080855119'; // ca-pub-XXXXXXXXXXXXXXXX
  static const String slotId = '9082395353'; // display ad unit, digits only
  // ------------------------------------------------------------------

  bool get supported => clientId.isNotEmpty && slotId.isNotEmpty;

  final ValueNotifier<int> planChanged = ValueNotifier<int>(0);
  void refresh() => planChanged.value++;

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

  // AdSense shows its own consent message (Privacy & messaging).
  Future<bool> privacyOptionsRequired() async => false;

  Future<void> showPrivacyOptions() async {}
}
