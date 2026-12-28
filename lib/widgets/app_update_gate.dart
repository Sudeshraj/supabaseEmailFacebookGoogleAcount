import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

class AppUpdateGate extends StatefulWidget {
  final Widget child;
  const AppUpdateGate({super.key, required this.child});

  @override
  State<AppUpdateGate> createState() => _AppUpdateGateState();
}

class _AppUpdateGateState extends State<AppUpdateGate>
    with WidgetsBindingObserver {
  bool _show = false;
  bool _force = false;
  bool _dismissed = false; // "Later" - app eka close karanakam witharai
  bool _busy = false;
  String _message = '';
  String _storeUrl = '';
  String? _error;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _isIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (!_isAndroid && !_isIOS) return;

    try {
      final info = await PackageInfo.fromPlatform();
      final current = int.tryParse(info.buildNumber) ?? 0;

      final row = await Supabase.instance.client
          .from('app_config')
          .select()
          .eq('platform', _isAndroid ? 'android' : 'ios')
          .maybeSingle();
      if (row == null || !mounted) return;

      final minBuild = (row['min_build'] as num?)?.toInt() ?? 0;
      final latestBuild = (row['latest_build'] as num?)?.toInt() ?? 0;

      var url = (row['store_url'] as String?)?.trim() ?? '';
      if (url.isEmpty && _isAndroid) {
        url =
            'https://play.google.com/store/apps/details?id=${info.packageName}';
      }

      final force = current < minBuild;
      final optional = current < latestBuild;
      final message = (row['message'] as String?)?.trim() ?? '';

      setState(() {
        _force = force;
        _storeUrl = url;
        _message = message.isNotEmpty
            ? message
            : 'A new version of Beautibooker is available. '
                  'Please update to continue with the latest features.';
        // URL nathnam user hira wena nisa pennanne na
        _show = url.isNotEmpty && (force || (optional && !_dismissed));
      });
    } catch (e) {
      // Check eka fail unath app eka block karanne na
      debugPrint('⚠️ Update check failed: $e');
    }
  }

  Future<void> _update() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      if (_isAndroid && await _tryInAppUpdate()) return;

      final opened = await launchUrl(
        Uri.parse(_storeUrl),
        mode: LaunchMode.externalApplication,
      );
      if (!opened) _error = 'Could not open the store. Please try again.';
    } catch (e) {
      debugPrint('⚠️ Update failed: $e');
      _error = 'Could not open the store. Please try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Play eke full screen update eka. Bari nam false (store eka open wenawa).
  Future<bool> _tryInAppUpdate() async {
    try {
      final info = await InAppUpdate.checkForUpdate();
      final available =
          info.updateAvailability == UpdateAvailability.updateAvailable ||
          info.updateAvailability ==
              UpdateAvailability.developerTriggeredUpdateInProgress;
      if (!available || !info.immediateUpdateAllowed) return false;

      final result = await InAppUpdate.performImmediateUpdate();
      return result != AppUpdateResult.inAppUpdateFailed;
    } catch (e) {
      debugPrint('⚠️ In-app update not available: $e');
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_show) ...[
          const ModalBarrier(dismissible: false, color: Colors.black54),
          _buildDialog(context),
        ],
      ],
    );
  }

  Widget _buildDialog(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Material(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(20),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.system_update,
                      size: 56,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _force ? 'Update Required' : 'Update Available',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _message,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium,
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: _busy ? null : _update,
                      child: Text(_busy ? 'Please wait...' : 'Update Now'),
                    ),
                    if (!_force)
                      TextButton(
                        onPressed: () => setState(() {
                          _dismissed = true;
                          _show = false;
                        }),
                        child: const Text('Later'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}