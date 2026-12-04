import 'package:flutter/widgets.dart';
import 'legal_links_mobile.dart'
    if (dart.library.js_interop) 'legal_links_web.dart';

/// path = '/privacy' or '/terms'
/// Web   : same tab -> web/privacy.html, web/terms.html
/// Mobile: https://www.beautibooker.com/privacy in an in-app browser
Future<void> openLegalPage(BuildContext context, String path) =>
    openLegalPageImpl(path);