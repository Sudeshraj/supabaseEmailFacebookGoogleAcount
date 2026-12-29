import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

/// Facebook / YouTube / TikTok links of a business.
///
/// Only https links of these three platforms are accepted. The database has
/// the same rule (is_safe_social_url), so a changed app can not save others.
enum SocialPlatform {
  facebook(
    label: 'Facebook',
    column: 'facebook_url',
    example: 'facebook.com/yourpage',
    color: Color(0xFF1877F2),
    icon: Icons.facebook,
    hosts: {
      'facebook.com',
      'www.facebook.com',
      'm.facebook.com',
      'web.facebook.com',
      'fb.com',
      'www.fb.com',
      'fb.watch',
    },
    queryKeys: {'id', 'v', 'story_fbid'},
    blocked: {
      'l.php',
      'sharer',
      'sharer.php',
      'share.php',
      'dialog',
      'plugins',
      'login',
      'login.php',
      'logout.php',
      'recover',
      'flx',
      'tr',
    },
  ),
  youtube(
    label: 'YouTube',
    column: 'youtube_url',
    example: 'youtube.com/@yourchannel',
    color: Color(0xFFFF0000),
    icon: Icons.smart_display,
    hosts: {'youtube.com', 'www.youtube.com', 'm.youtube.com', 'youtu.be'},
    queryKeys: {'v', 'list'},
    blocked: {'redirect', 'attribution_link', 'signin', 'logout'},
  ),
  tiktok(
    label: 'TikTok',
    column: 'tiktok_url',
    example: 'tiktok.com/@yourname',
    color: Color(0xFF010101),
    icon: Icons.music_note,
    hosts: {
      'tiktok.com',
      'www.tiktok.com',
      'm.tiktok.com',
      'vm.tiktok.com',
      'vt.tiktok.com',
    },
    queryKeys: {},
    blocked: {'link', 'login', 'logout', 'redirect', 'passport'},
  );

  const SocialPlatform({
    required this.label,
    required this.column,
    required this.example,
    required this.color,
    required this.icon,
    required this.hosts,
    required this.queryKeys,
    required this.blocked,
  });

  final String label;
  final String column;
  final String example;
  final Color color;
  final IconData icon;
  final Set<String> hosts;
  final Set<String> queryKeys;
  final Set<String> blocked;
}

const int kMaxSocialUrlLength = 300;

/// The clean link to save (https, known host, no tracking parameters), or
/// null when the text is not a safe link of this platform.
String? normalizeSocialUrl(SocialPlatform platform, String input) {
  var text = input.trim();
  if (text.isEmpty || text.length > 1000) return null;
  // spaces, control characters and back slashes are used to disguise links
  if (RegExp(r'[\s\x00-\x1F\x7F\\]').hasMatch(text)) return null;

  if (!text.contains('://')) text = 'https://$text';
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  // "facebook.com@evil.example" and custom ports are never needed
  if (uri.userInfo.isNotEmpty) return null;
  if (uri.hasPort && uri.port != 443 && uri.port != 80) return null;

  final host = uri.host.toLowerCase();
  if (!platform.hosts.contains(host)) return null;

  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return null; // the home page is not "your page"
  // pages of the platform that forward to other sites
  if (platform.blocked.contains(segments.first.toLowerCase())) return null;

  final path = uri.path.replaceAll(RegExp(r'/{2,}'), '/');
  // the same characters the database accepts
  if (!RegExp(r'^/([A-Za-z0-9._~@/-]|%[89A-F][0-9A-F])+$').hasMatch(path)) {
    return null;
  }

  // keep only the parameters that identify the page or video
  final query = <String>[
    for (final e in uri.queryParameters.entries)
      if (platform.queryKeys.contains(e.key) &&
          RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(e.value))
        '${e.key}=${e.value}',
  ];
  final first = segments.first.toLowerCase();
  if ((first == 'profile.php' && !query.any((q) => q.startsWith('id='))) ||
      (first == 'watch' && query.isEmpty) ||
      (first == 'playlist' && query.isEmpty)) {
    return null;
  }

  final url =
      'https://$host$path${query.isEmpty ? '' : '?${query.join('&')}'}';
  return url.length > kMaxSocialUrlLength ? null : url;
}

/// Opens the link in the platform's app when it is installed, otherwise in
/// the browser. The link is checked again before it is opened.
Future<bool> openSocialUrl(SocialPlatform platform, String url) async {
  final safe = normalizeSocialUrl(platform, url);
  if (safe == null) return false;
  try {
    return await launchUrl(
      Uri.parse(safe),
      mode: LaunchMode.externalApplication,
    );
  } catch (e) {
    debugPrint('❌ Could not open ${platform.label}: $e');
    return false;
  }
}

Future<void> _openOrWarn(
  BuildContext context,
  SocialPlatform platform,
  String url,
) async {
  final ok = await openSocialUrl(platform, url);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not open ${platform.label}')),
    );
  }
}

/// The three text fields' values, used by the create and edit screens.
class SocialLinksController {
  final Map<SocialPlatform, TextEditingController> fields = {
    for (final p in SocialPlatform.values) p: TextEditingController(),
  };

  String text(SocialPlatform p) => fields[p]!.text.trim();

  String? errorFor(SocialPlatform p) {
    if (text(p).isEmpty || normalizeSocialUrl(p, text(p)) != null) return null;
    return 'Paste a ${p.label} link, e.g. ${p.example}';
  }

  bool get isValid => SocialPlatform.values.every((p) => errorFor(p) == null);

  bool get isNotEmpty => SocialPlatform.values.any((p) => text(p).isNotEmpty);

  /// Values for the salons table (null removes a link).
  Map<String, String?> toColumns() => {
    for (final p in SocialPlatform.values)
      p.column: normalizeSocialUrl(p, text(p)),
  };

  void load(Map<String, dynamic> row) {
    for (final p in SocialPlatform.values) {
      fields[p]!.text = row[p.column]?.toString() ?? '';
    }
  }

  String get snapshot => SocialPlatform.values.map(text).join('|');

  String get summary {
    final names = [
      for (final p in SocialPlatform.values)
        if (text(p).isNotEmpty) p.label,
    ];
    return names.isEmpty ? 'Not set' : names.join(', ');
  }

  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
  }
}

/// "Social Links" card for the Basic tab: paste, test and remove.
class SocialLinksFields extends StatelessWidget {
  const SocialLinksFields({
    super.key,
    required this.controller,
    required this.onChanged,
  });

  final SocialLinksController controller;
  final VoidCallback onChanged;

  Future<void> _paste(SocialPlatform p) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    var text = data?.text?.trim() ?? '';
    if (text.isEmpty) return;
    // "Check my page https://..." -> take the link out of a shared message
    final link = RegExp(r'https?://\S+').firstMatch(text);
    if (link != null) text = link.group(0)!;
    controller.fields[p]!.text = normalizeSocialUrl(p, text) ?? text;
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;

    return Card(
      color: dark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Social Links',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: dark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Optional. Customers can open your pages from your profile.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            for (final p in SocialPlatform.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _field(context, p),
              ),
          ],
        ),
      ),
    );
  }

  Widget _field(BuildContext context, SocialPlatform p) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final value = controller.text(p);
    final url = value.isEmpty ? null : normalizeSocialUrl(p, value);
    // TikTok's black is not visible on a dark background
    final color = dark && p == SocialPlatform.tiktok ? Colors.white : p.color;

    return TextField(
      controller: controller.fields[p],
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      inputFormatters: [LengthLimitingTextInputFormatter(1000)],
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        labelText: '${p.label} link',
        hintText: p.example,
        errorText: controller.errorFor(p),
        errorMaxLines: 2,
        prefixIcon: Icon(p.icon, color: color),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (url != null)
              IconButton(
                tooltip: 'Open to check',
                icon: const Icon(Icons.open_in_new, size: 20),
                onPressed: () => _openOrWarn(context, p, url),
              ),
            if (value.isEmpty)
              IconButton(
                tooltip: 'Paste',
                icon: const Icon(Icons.content_paste, size: 20),
                onPressed: () => _paste(p),
              )
            else
              IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.close, size: 20),
                onPressed: () {
                  controller.fields[p]!.clear();
                  onChanged();
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Buttons that open the business's pages. Shows nothing without links.
///
/// Give [links] (a salons row) or only [salonId] to let it load them:
///   SocialLinksBar(salonId: salon['id'] as int)
class SocialLinksBar extends StatefulWidget {
  const SocialLinksBar({
    super.key,
    this.salonId,
    this.links,
    this.title,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
  }) : assert(salonId != null || links != null);

  final int? salonId;
  final Map<String, dynamic>? links;

  /// Heading above the buttons (only shown when there are links)
  final String? title;
  final EdgeInsetsGeometry padding;

  @override
  State<SocialLinksBar> createState() => _SocialLinksBarState();
}

class _SocialLinksBarState extends State<SocialLinksBar> {
  Map<String, dynamic>? _row;

  @override
  void initState() {
    super.initState();
    if (widget.links == null) _load();
  }

  @override
  void didUpdateWidget(SocialLinksBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.links == null && oldWidget.salonId != widget.salonId) _load();
  }

  Future<void> _load() async {
    try {
      final row = await Supabase.instance.client
          .from('salons')
          .select('facebook_url, youtube_url, tiktok_url')
          .eq('id', widget.salonId!)
          .maybeSingle();
      if (mounted) setState(() => _row = row);
    } catch (e) {
      debugPrint('❌ Social links load error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.links ?? _row;
    if (row == null) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;

    final buttons = <Widget>[];
    for (final p in SocialPlatform.values) {
      final url = normalizeSocialUrl(p, row[p.column]?.toString() ?? '');
      if (url == null) continue;
      final color = dark && p == SocialPlatform.tiktok ? Colors.white : p.color;
      buttons.add(
        OutlinedButton.icon(
          onPressed: () => _openOrWarn(context, p, url),
          icon: Icon(p.icon, color: color),
          label: Text(p.label),
        ),
      );
    }
    if (buttons.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: widget.padding,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.title != null) ...[
              Text(widget.title!, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
            ],
            Wrap(spacing: 8, runSpacing: 8, children: buttons),
          ],
        ),
      ),
    );
  }
}