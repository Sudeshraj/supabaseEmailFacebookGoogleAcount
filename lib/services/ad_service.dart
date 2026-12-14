// Ads exist in the Android app only. The web build never loads
// google_mobile_ads. Screens keep importing THIS file.
export 'ad_service_mobile.dart'
    if (dart.library.js_interop) 'ad_service_web.dart';
