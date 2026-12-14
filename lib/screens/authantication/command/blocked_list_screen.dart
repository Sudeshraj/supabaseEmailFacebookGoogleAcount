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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await supabase.rpc('get_my_blocks');
      if (!mounted) return;
      setState(() {
        _items = List<Map<String, dynamic>>.from(rows as List);
        _error = null;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading blocked list: $e');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your blocked list.';
        _isLoading = false;
      });
    }
  }

  Future<void> _unblock(Map<String, dynamic> item) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      if (item['kind'] == 'business') {
        await supabase
            .from('salon_blocks')
            .delete()
            .eq('salon_id', int.parse(item['target'] as String));
      } else {
        await supabase
            .from('user_blocks')
            .delete()
            .eq('blocked_id', item['target'] as String);
      }
      await _load();
    } catch (e) {
      debugPrint('❌ Unblock failed: $e');
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not unblock. Please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Blocked list'),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text(_error!))
          : _items.isEmpty
          ? const Center(child: Text('You have not blocked anyone.'))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 700),
                child: ListView.separated(
                  itemCount: _items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = _items[index];
                    final isBusiness = item['kind'] == 'business';
                    return ListTile(
                      leading: Icon(isBusiness ? Icons.store : Icons.person),
                      title: Text(item['name']?.toString() ?? ''),
                      subtitle: Text(isBusiness ? 'Business' : 'User'),
                      trailing: TextButton(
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
}
