import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

const String _kSiteUrl = 'https://www.beautibooker.com';

Future<void> openLegalPageImpl(String path) async {
  try {
    final uri = Uri.parse('$_kSiteUrl$path');
    final ok = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
    if (!ok) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  } catch (e) {
    debugPrint('Error opening legal page $path: $e');
  }
}