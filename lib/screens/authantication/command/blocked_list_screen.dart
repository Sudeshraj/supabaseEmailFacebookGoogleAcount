// lib/screens/authantication/command/blocked_list_screen.dart
// Everything I have blocked (all roles).

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_application_1/theme/app_theme.dart';

class BlockedListScreen extends StatefulWidget {
  const BlockedListScreen({super.key});

  @override
  State<BlockedListScreen> createState() => _BlockedListScreenState();
}

class _BlockedListScreenState extends State<BlockedListScreen> {
  final supabase = Supabase.instance.client;

  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _error;

  // Stale-response guard + "currently unblocking" keys (one tap per row)
  int _loadSeq = 0;
  final Set<String> _unblocking = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _keyOf(Map<String, dynamic> item) =>
      '${item['kind']}:${item['target']}';

  /// [showLoader] false = pull-to-refresh / after unblock: the current list
  /// stays on screen and a failure only shows a snackbar.
  Future<void> _load({bool showLoader = true}) async {
    final seq = ++_loadSeq;
    final hadData = _items.isNotEmpty;

    if (showLoader && mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final rows = await supabase.rpc('get_my_blocks');
      if (!mounted || seq != _loadSeq) return;

      final list = <Map<String, dynamic>>[
        if (rows is List)
          for (final r in rows)
            if (r is Map) Map<String, dynamic>.from(r),
      ];

      setState(() {
        _items = list;
        _error = null;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading blocked list: $e');
      if (!mounted || seq != _loadSeq) return;

      if (!showLoader && hadData) {
        setState(() => _isLoading = false);
        _showSnack("Couldn't refresh the list. Please try again.");
        return;
      }
      setState(() {
        _error = 'Could not load your blocked list.';
        _isLoading = false;
      });
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _unblock(Map<String, dynamic> item) async {
    final key = _keyOf(item);
    if (_unblocking.contains(key)) return;

    setState(() => _unblocking.add(key));

    try {
      final target = item['target']?.toString() ?? '';
      if (target.isEmpty) throw StateError('Missing target');

      if (item['kind'] == 'business') {
        final salonId = int.tryParse(target);
        if (salonId == null) throw StateError('Bad business id');
        await supabase.from('salon_blocks').delete().eq('salon_id', salonId);
      } else {
        await supabase.from('user_blocks').delete().eq('blocked_id', target);
      }

      if (!mounted) return;
      // Remove it right away, then sync with the server quietly.
      setState(() {
        _items = _items.where((i) => _keyOf(i) != key).toList();
      });
      _load(showLoader: false);
    } catch (e) {
      debugPrint('❌ Unblock failed: $e');
      _showSnack('Could not unblock. Please try again.');
    } finally {
      if (mounted) setState(() => _unblocking.remove(key));
    }
  }

  Widget _buildMessage({
    required IconData icon,
    required String text,
    VoidCallback? onRetry,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: onRetry,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Try Again'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget body;

    if (_isLoading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = _buildMessage(
        icon: Icons.error_outline,
        text: _error!,
        onRetry: () => _load(),
      );
    } else if (_items.isEmpty) {
      // Scrollable so pull-to-refresh also works on the empty state.
      body = RefreshIndicator(
        onRefresh: () => _load(showLoader: false),
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            child: SizedBox(
              height: constraints.maxHeight,
              child: _buildMessage(
                icon: Icons.block,
                text: 'You have not blocked anyone.',
              ),
            ),
          ),
        ),
      );
    } else {
      body = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: RefreshIndicator(
            onRefresh: () => _load(showLoader: false),
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final item = _items[index];
                final isBusiness = item['kind'] == 'business';
                final busy = _unblocking.contains(_keyOf(item));
                final name = item['name']?.toString().trim() ?? '';

                return ListTile(
                  leading: Icon(isBusiness ? Icons.store : Icons.person),
                  title: Text(
                    name.isEmpty ? 'Unknown' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(isBusiness ? 'Business' : 'User'),
                  trailing: busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : TextButton(
                          onPressed: () => _unblock(item),
                          child: const Text('Unblock'),
                        ),
                );
              },
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Blocked list'),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
      ),
      body: body,
    );
  }
}