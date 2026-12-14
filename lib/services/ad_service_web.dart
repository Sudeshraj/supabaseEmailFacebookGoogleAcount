/// Web stand-in for ad_service_mobile.dart: no ads in the browser.
/// Keep the public API the same as the mobile version.
enum AdAudience { customer, owner }

class AdService {
  AdService._();
  static final AdService instance = AdService._();

  bool get supported => false;

  void refresh() {}

  Future<bool> privacyOptionsRequired() async => false;

  Future<void> showPrivacyOptions() async {}
}
