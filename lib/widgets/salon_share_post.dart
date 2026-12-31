import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Preview of a "post" (cover, logo, services) which is shared as one picture.
class SalonShareDialog extends StatefulWidget {
  final Map<String, dynamic> salon;

  /// category tree: [{display_name, services: [{name, variants: [{price}]}]}]
  final List<Map<String, dynamic>> menu;
  final double rating;
  final int reviews;
  final String link;
  final String Function(dynamic price) formatPrice;

  const SalonShareDialog({
    super.key,
    required this.salon,
    required this.menu,
    required this.rating,
    required this.reviews,
    required this.link,
    required this.formatPrice,
  });

  @override
  State<SalonShareDialog> createState() => _SalonShareDialogState();
}

class _SalonShareDialogState extends State<SalonShareDialog> {
  static const _pink = Color(0xFFFF6B8B);

  /// Beautibooker logo, packed inside the app (see pubspec.yaml > assets)
  static const _brandLogoAsset = 'assets/images/logo.png';

  final GlobalKey _postKey = GlobalKey();
  ImageProvider? _cover;
  ImageProvider? _logo;
  ImageProvider? _brand;
  bool _ready = false;
  bool _busy = false;

  /// made before any tap: browsers only allow sharing right after a tap
  XFile? _file;

  // phones (app or browser) have a share dialog which accepts pictures
  bool get _isPhone =>
      !kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadImages());
  }

  // pictures must be fully loaded before the post is captured
  Future<void> _loadImages() async {
    final cover = await _load(widget.salon['cover_url']);
    final logo = await _load(widget.salon['logo_url']);
    final brand = await _loadProvider(const AssetImage(_brandLogoAsset));
    if (!mounted) return;
    setState(() {
      _cover = cover;
      _logo = logo;
      _brand = brand;
      _ready = true;
    });
    // let the preview paint, then turn it into the picture
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    try {
      final file = await _capture();
      if (mounted) setState(() => _file = file);
    } catch (e) {
      debugPrint('Error creating post: $e');
      _message('Could not create the post picture');
    }
  }

  Future<ImageProvider?> _load(dynamic url) async {
    final value = url?.toString() ?? '';
    if (value.isEmpty) return null;
    return _loadProvider(NetworkImage(value));
  }

  Future<ImageProvider?> _loadProvider(ImageProvider provider) async {
    if (!mounted) return null;
    var failed = false;
    await precacheImage(
      provider,
      context,
      onError: (error, _) {
        failed = true;
        debugPrint('Post image not loaded: $error');
      },
    );
    return failed ? null : provider;
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// the post preview as a PNG file
  Future<XFile> _capture() async {
    final boundary =
        _postKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    // a long menu makes a tall picture: lower the resolution to stay safe
    final image = await boundary.toImage(
      pixelRatio: math.min(3, 4096 / boundary.size.height),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return XFile.fromData(
      data!.buffer.asUint8List(),
      mimeType: 'image/png',
      name: 'beautibooker.png',
    );
  }

  Future<void> _copyLink() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.link));
      _message('Link copied');
    } catch (_) {
      _message(widget.link);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      debugPrint('Error sharing post: $e');
      _message('Could not share the post');
    }
    if (mounted) setState(() => _busy = false);
  }

  /// system share dialog with the picture (phones)
  Future<void> _sharePicture() async {
    final file = _file!;
    final box = context.findRenderObject() as RenderBox?;
    final origin = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;

    // apps drop the text of a shared picture: keep the link ready to paste.
    // Not awaited, so the browser still treats the share as part of the tap
    unawaited(
      Clipboard.setData(ClipboardData(text: widget.link)).catchError((_) {}),
    );

    try {
      // picture only: some apps fail when text and a picture come together
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [file],
          fileNameOverrides: const ['beautibooker.png'],
          sharePositionOrigin: origin,
          downloadFallbackEnabled: false,
        ),
      );
      debugPrint('Share post: ${result.status} ${result.raw}');
    } catch (e) {
      debugPrint('Share post failed: $e');
      await file.saveTo('beautibooker.png');
      _message(
        'This browser cannot share pictures. It was downloaded and the link copied',
      );
    }
  }

  // computer browsers: download the picture
  Future<void> _savePicture() async {
    await _file!.saveTo('beautibooker.png');
    _message('Picture downloaded');
  }

  // A computer web page cannot attach a picture to WhatsApp / Facebook:
  // download it, copy the link and open the site
  Future<void> _shareOnWeb(Uri site) async {
    await _file!.saveTo('beautibooker.png');
    await _copyLink();
    _message('Picture downloaded and link copied. Attach the picture, paste');
    await launchUrl(site, mode: LaunchMode.externalApplication);
  }

  Widget _option(
    IconData icon,
    String label,
    Color color,
    Future<void> Function() action,
  ) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: _file != null && !_busy ? () => _run(action) : null,
      child: SizedBox(
        width: 72,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: color,
                child: Icon(icon, color: Colors.white, size: 20),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Map<String, dynamic>> get _services => [
    for (final category in widget.menu)
      for (final service in category['services'] as List)
        service as Map<String, dynamic>,
  ];

  // ==================== POST DESIGN ====================
  static const _plum = Color(0xFF3B1F4A);
  static const _rose = Color(0xFFD6336C);
  static const _gold = Color(0xFFC9972B);
  static const _cream = Color(0xFFFFF8F3);
  static const _grey = Color(0xFF7A6E80);

  /// every category with all of its services
  List<Widget> _buildMenu() {
    final rows = <Widget>[];
    for (final category in widget.menu) {
      final services = (category['services'] as List)
          .cast<Map<String, dynamic>>()
          .toList();
      if (services.isEmpty) continue;

      rows.add(
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFF3D9E3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(width: 4, height: 14, color: _gold),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      (category['display_name']?.toString() ?? '')
                          .toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.4,
                        color: _rose,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              for (final service in services) _buildServiceRow(service),
            ],
          ),
        ),
      );
    }
    return rows;
  }

  /// one variant: a single line. Several variants: name, then each price
  Widget _buildServiceRow(Map<String, dynamic> service) {
    final name = service['name']?.toString() ?? '';
    final variants = (service['variants'] as List)
        .cast<Map<String, dynamic>>();

    if (variants.length <= 1) {
      final only = variants.isEmpty ? null : variants.first;
      return _buildLine(
        name,
        only == null ? '' : _variantText(only),
        only?['price'],
        const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: _plum,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            name,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: _plum,
            ),
          ),
          for (final variant in variants)
            Padding(
              padding: const EdgeInsets.only(left: 10),
              child: _buildLine(
                _variantText(variant),
                '',
                variant['price'],
                const TextStyle(fontSize: 12, color: _grey),
              ),
            ),
        ],
      ),
    );
  }

  /// "Short hair • Female • Adult • 30 min"
  String _variantText(Map<String, dynamic> variant) {
    final duration = variant['duration'] as int?;
    return [
      variant['name'],
      variant['gender'],
      variant['age'],
      if (duration != null && duration > 0) '$duration min',
    ].map((v) => v?.toString() ?? '').where((v) => v.isNotEmpty).join(' • ');
  }

  Widget _buildLine(String title, String subtitle, dynamic price, TextStyle s) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title.isEmpty ? 'Standard' : title, style: s),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 11, color: _grey),
                  ),
              ],
            ),
          ),
          if (price != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFFFDEBF1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                widget.formatPrice(price),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: _rose,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPost() {
    final total = _services.length;
    final name = widget.salon['name']?.toString() ?? '';
    final place = [widget.salon['address'], widget.salon['city']]
        .map((v) => v?.toString() ?? '')
        .firstWhere((v) => v.isNotEmpty, orElse: () => '');

    return Container(
      width: 360,
      color: _cream,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 150,
            child: Stack(
              children: [
                Container(
                  height: 108,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(colors: [_plum, _rose]),
                    image: _cover == null
                        ? null
                        : DecorationImage(image: _cover!, fit: BoxFit.cover),
                  ),
                ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(color: _gold, width: 3),
                      image: _logo == null
                          ? null
                          : DecorationImage(image: _logo!, fit: BoxFit.cover),
                    ),
                    child: _logo == null
                        ? const Icon(Icons.content_cut, color: _rose, size: 32)
                        : null,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              children: [
                Text(
                  name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 23,
                    height: 1.2,
                    fontWeight: FontWeight.w900,
                    color: _plum,
                  ),
                ),
                if (widget.reviews > 0)
                  Text(
                    '★ ${widget.rating.toStringAsFixed(1)}  •  ${widget.reviews} reviews',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: _gold,
                    ),
                  ),
                if (place.isNotEmpty)
                  Text(
                    place,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _grey),
                  ),
                if (total > 0) ...[
                  const SizedBox(height: 12),
                  const Text(
                    '✦  SERVICE MENU  ✦',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                      color: _plum,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ..._buildMenu(),
                ],
              ],
            ),
          ),
          // footer in the app's pink with the Beautibooker logo
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
            color: _pink,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_brand != null) ...[
                  // round logo: the picture fills the circle, corners cut off
                  Container(
                    width: 40,
                    height: 40,
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                    child: ClipOval(
                      child: Image(image: _brand!, fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Book online on Beautibooker',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      'www.beautibooker.com',
                      style: TextStyle(fontSize: 12, color: Colors.white),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: _ready
                      ? FittedBox(
                          fit: BoxFit.scaleDown,
                          child: RepaintBoundary(
                            key: _postKey,
                            // same picture on every phone font size
                            child: MediaQuery(
                              data: MediaQuery.of(
                                context,
                              ).copyWith(textScaler: TextScaler.noScaling),
                              child: _buildPost(),
                            ),
                          ),
                        )
                      : const Padding(
                          padding: EdgeInsets.all(48),
                          child: CircularProgressIndicator(),
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  _option(
                    Icons.facebook,
                    'Facebook',
                    const Color(0xFF1877F2),
                    _isPhone
                        ? _sharePicture
                        : () =>
                              _shareOnWeb(Uri.https('www.facebook.com', '/')),
                  ),
                  _option(
                    Icons.chat,
                    'WhatsApp',
                    const Color(0xFF25D366),
                    _isPhone
                        ? _sharePicture
                        : () => _shareOnWeb(
                            Uri.https('wa.me', '/', {'text': widget.link}),
                          ),
                  ),
                  _option(Icons.link, 'Copy link', Colors.grey, _copyLink),
                  if (!_isPhone)
                    _option(
                      Icons.download,
                      'Save image',
                      Colors.purple,
                      _savePicture,
                    ),
                  _option(Icons.more_horiz, 'More', _pink, _sharePicture),
                ],
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}