import 'package:web/web.dart' as web;

Future<void> openLegalPageImpl(String path) async {
  final staticPath = path.endsWith('.html') ? path : '$path.html';
  web.window.location.assign(staticPath);
}