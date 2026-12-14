// lib/screens/owner/owner_reviews_screen.dart
// Owner: reviews of the barbers in my business. Reply, report, block.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/widgets/review_safety.dart';
import 'package:flutter_application_1/screens/authantication/command/blocked_list_screen.dart';

class OwnerReviewsScreen extends StatefulWidget {
  /// Opens on this business. Null = first business of the owner.
  final int? salonId;

  const OwnerReviewsScreen({super.key, this.salonId});

  @override
  State<OwnerReviewsScreen> createState() => _OwnerReviewsScreenState();
}

class _OwnerReviewsScreenState extends State<OwnerReviewsScreen> {
  final supabase = Supabase.instance.client;

  List<Map<String, dynamic>> _salons = [];
  List<Map<String, dynamic>> _reviews = [];
  int? _salonId;
  String? _barberId; // null = all barbers
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSalons();
  }

  Future<void> _loadSalons() async {
    try {
      final uid = supabase.auth.currentUser?.id;
      if (uid == null) throw Exception('Not signed in');

      final rows = await supabase
          .from('salons')
          .select('id, name')
          .eq('owner_id', uid)
          .order('name');

      if (!mounted) return;
      _salons = List<Map<String, dynamic>>.from(rows);
      final ids = _salons.map((s) => s['id'] as int).toList();
      _salonId = ids.contains(widget.salonId)
          ? widget.salonId
          : (ids.isEmpty ? null : ids.first);
      await _loadReviews();
    } catch (e) {
      debugPrint('❌ Error loading businesses: $e');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your businesses.';
        _isLoading = false;
      });
    }
  }

  Future<void> _loadReviews() async {
    final salonId = _salonId;
    if (!mounted) return;
    if (salonId == null) {
      setState(() => _isLoading = false);
      return;
    }
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final rows = await supabase.rpc(
        'get_owner_reviews',
        params: {'p_salon_id': salonId},
      );
      if (!mounted || salonId != _salonId) return;
      setState(() {
        _reviews = List<Map<String, dynamic>>.from(rows as List);
        if (!_reviews.any((r) => r['barber_id'] == _barberId)) {
          _barberId = null;
        }
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading reviews: $e');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load reviews.';
        _isLoading = false;
      });
    }
  }

  Future<void> _reply(Map<String, dynamic> review) async {
    final messenger = ScaffoldMessenger.of(context);
    var text = review['owner_response']?.toString() ?? '';

    final save = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reply to review'),
        content: TextFormField(
          initialValue: text,
          autofocus: true,
          maxLines: 4,
          maxLength: 500,
          decoration: const InputDecoration(hintText: 'Write your reply...'),
          onChanged: (v) => text = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (save != true) return;

    try {
      await supabase
          .from('reviews')
          .update({
            'owner_response': text.trim().isEmpty ? null : text.trim(),
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', review['id'] as int);
      await _loadReviews();
    } on PostgrestException catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e.message.contains('BLOCKED_WORD')
                ? 'Your reply has a word that is not allowed.'
                : 'Could not save the reply. Please try again.',
          ),
        ),
      );
    } catch (e) {
      debugPrint('❌ Reply failed: $e');
      messenger.showSnackBar(
        const SnackBar(content: Text('Could not save the reply.')),
      );
    }
  }

  String _average(Iterable<Map<String, dynamic>> list) {
    // same rule as the public rating: only published reviews count
    final published = list.where((r) => r['status'] == 'published').toList();
    if (published.isEmpty) return '-';
    final sum = published.fold<int>(
      0,
      (total, r) => total + (r['overall_rating'] as num).toInt(),
    );
    return (sum / published.length).toStringAsFixed(1);
  }

  Widget _filters() {
    final barbers = <String, String>{
      for (final r in _reviews)
        r['barber_id'] as String: r['barber_name']?.toString() ?? 'Barber',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_salons.length > 1) ...[
          DropdownButtonFormField<int>(
            key: ValueKey('salon-$_salonId'),
            initialValue: _salonId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Business'),
            items: [
              for (final s in _salons)
                DropdownMenuItem(
                  value: s['id'] as int,
                  child: Text(s['name']?.toString() ?? ''),
                ),
            ],
            onChanged: (v) {
              _salonId = v;
              _barberId = null;
              _reviews = [];
              _loadReviews();
            },
          ),
          const SizedBox(height: 12),
        ],
        if (barbers.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              ChoiceChip(
                label: Text('All ★ ${_average(_reviews)}'),
                selected: _barberId == null,
                onSelected: (_) => setState(() => _barberId = null),
              ),
              for (final b in barbers.entries)
                ChoiceChip(
                  label: Text(
                    '${b.value} ★ '
                    '${_average(_reviews.where((r) => r['barber_id'] == b.key))}',
                  ),
                  selected: _barberId == b.key,
                  onSelected: (_) => setState(() => _barberId = b.key),
                ),
            ],
          ),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final blocked = r['is_blocked'] == true;
    final name = blocked
        ? 'Blocked user'
        : r['customer_name']?.toString() ?? 'Customer';
    final avatar = blocked ? '' : r['customer_avatar']?.toString() ?? '';
    final comment = blocked ? '' : r['comment']?.toString() ?? '';
    final rating = (r['overall_rating'] as num?)?.toInt() ?? 0;
    final created = DateTime.tryParse(r['created_at']?.toString() ?? '');
    final barberReply = r['barber_response']?.toString() ?? '';
    final ownerReply = r['owner_response']?.toString() ?? '';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundImage: avatar.isNotEmpty
                      ? CachedNetworkImageProvider(avatar)
                      : null,
                  child: avatar.isEmpty ? const Icon(Icons.person) : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        [
                          'Barber: ${r['barber_name'] ?? '-'}',
                          if (created != null)
                            DateFormat('d MMM yyyy').format(created.toLocal()),
                        ].join(' • '),
                        style: const TextStyle(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                ReviewMenu(
                  reviewId: r['id'] as int,
                  userId: r['customer_id'] as String,
                  userName: name,
                  isBlocked: blocked,
                  onBlocked: _loadReviews,
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                for (var i = 1; i <= 5; i++)
                  Icon(
                    i <= rating ? Icons.star : Icons.star_border,
                    size: 16,
                    color: Colors.amber,
                  ),
                const SizedBox(width: 8),
                if (r['status'] != 'published')
                  const Text(
                    'Hidden from customers (being checked)',
                    style: TextStyle(fontSize: 11, color: Colors.orange),
                  ),
              ],
            ),
            if (r['service_names'] != null)
              Text(
                '${r['service_names']}  ${r['booking_number'] ?? ''}',
                style: const TextStyle(fontSize: 12),
              ),
            if (comment.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(comment),
              ),
            if (barberReply.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Barber reply: $barberReply',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            if (ownerReply.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Your reply: $ownerReply',
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _reply(r),
                icon: const Icon(Icons.reply, size: 18),
                label: Text(ownerReply.isEmpty ? 'Reply' : 'Edit reply'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _barberId == null
        ? _reviews
        : _reviews.where((r) => r['barber_id'] == _barberId).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Barber Reviews'),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Blocked list',
            icon: const Icon(Icons.block),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const BlockedListScreen()),
              );
              await _loadReviews();
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadReviews,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                _filters(),
                if (_isLoading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  Center(child: Text(_error!))
                else if (visible.isEmpty)
                  const Center(child: Text('No reviews yet.'))
                else
                  for (final r in visible) _card(r),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
