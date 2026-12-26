// lib/screens/owner/owner_reviews_screen.dart
// Owner: reviews of the employees in my business. Reply, report, block.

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
  String? _barberId; // null = all employees
  bool _isLoading = true;
  bool _hasLoadedOnce = false;
  bool _replying = false;
  String? _error;

  // Stale-response guard
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadSalons();
  }

  // ============================================================
  // HELPERS
  // ============================================================
  int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ============================================================
  // LOAD
  // ============================================================
  Future<void> _loadSalons() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final uid = supabase.auth.currentUser?.id;
      if (uid == null) throw Exception('Not signed in');

      final rows = await supabase
          .from('salons')
          .select('id, name')
          .eq('owner_id', uid)
          .order('name');

      if (!mounted) return;

      final salons = <Map<String, dynamic>>[];
      for (final r in rows) {
        if (_asInt(r['id']) != null) {
          salons.add(Map<String, dynamic>.from(r));
        }
      }
      final ids = salons.map((s) => _asInt(s['id'])!).toList();

      _salons = salons;
      _salonId = ids.contains(widget.salonId)
          ? widget.salonId
          : (ids.isEmpty ? null : ids.first);

      await _loadReviews();
    } catch (e) {
      debugPrint('❌ Error loading businesses: $e');
      if (!mounted) return;
      setState(() {
        _error = 'Could not load your businesses. Please try again.';
        _isLoading = false;
      });
    }
  }

  /// [showLoader] false = silent refresh: the old list stays on screen and a
  /// failure only shows a snackbar.
  Future<void> _loadReviews({bool showLoader = true}) async {
    if (!mounted) return;
    final salonId = _salonId;
    final seq = ++_loadSeq;

    if (salonId == null) {
      setState(() {
        _reviews = [];
        _isLoading = false;
        _hasLoadedOnce = true;
      });
      return;
    }

    if (showLoader || !_hasLoadedOnce) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final rows = await supabase.rpc(
        'get_owner_reviews',
        params: {'p_salon_id': salonId},
      );
      if (!mounted || seq != _loadSeq) return;

      final list = <Map<String, dynamic>>[];
      if (rows is List) {
        for (final r in rows) {
          if (r is Map) list.add(Map<String, dynamic>.from(r));
        }
      }

      setState(() {
        _reviews = list;
        if (_barberId != null &&
            !_reviews.any((r) => r['barber_id']?.toString() == _barberId)) {
          _barberId = null;
        }
        _error = null;
        _isLoading = false;
        _hasLoadedOnce = true;
      });
    } catch (e) {
      debugPrint('❌ Error loading reviews: $e');
      if (!mounted || seq != _loadSeq) return;

      if (!showLoader && _hasLoadedOnce && _error == null) {
        // keep the list that is already on screen
        setState(() => _isLoading = false);
        _snack('Could not refresh reviews. Please try again.');
      } else {
        setState(() {
          _reviews = [];
          _error = 'Could not load reviews. Please try again.';
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _silentRefresh() => _loadReviews(showLoader: false);

  // ============================================================
  // REPLY
  // ============================================================
  Future<void> _reply(Map<String, dynamic> review) async {
    if (_replying) return;
    final reviewId = _asInt(review['id']);
    if (reviewId == null) return;

    final existing = review['owner_response']?.toString() ?? '';
    var text = existing;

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

    if (save != true || !mounted) return;

    final trimmed = text.trim();
    if (trimmed == existing.trim()) return; // nothing changed

    setState(() => _replying = true);
    try {
      final updated = await supabase
          .from('reviews')
          .update({
            'owner_response': trimmed.isEmpty ? null : trimmed,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', reviewId)
          .select('id');

      if (updated.isEmpty) {
        _snack('Could not save the reply. Please refresh and try again.');
      } else {
        await _silentRefresh();
      }
    } on PostgrestException catch (e) {
      debugPrint('❌ Reply failed: ${e.message}');
      _snack(
        e.message.contains('BLOCKED_WORD')
            ? 'Your reply has a word that is not allowed.'
            : 'Could not save the reply. Please try again.',
      );
    } catch (e) {
      debugPrint('❌ Reply failed: $e');
      _snack('Could not save the reply. Please try again.');
    } finally {
      if (mounted) setState(() => _replying = false);
    }
  }

  // ============================================================
  // WIDGETS
  // ============================================================
  String _average(Iterable<Map<String, dynamic>> list) {
    // same rule as the public rating: only published reviews count
    var sum = 0;
    var count = 0;
    for (final r in list) {
      if (r['status'] != 'published') continue;
      final rating = _asInt(r['overall_rating']);
      if (rating == null || rating < 1) continue;
      sum += rating;
      count++;
    }
    if (count == 0) return '-';
    return (sum / count).toStringAsFixed(1);
  }

  Widget _filters() {
    final barbers = <String, String>{};
    for (final r in _reviews) {
      final id = r['barber_id']?.toString();
      if (id == null || id.isEmpty) continue;
      barbers[id] = r['barber_name']?.toString() ?? 'Employee';
    }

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
                  value: _asInt(s['id']),
                  child: Text(
                    s['name']?.toString() ?? '',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) {
              if (v == null || v == _salonId) return;
              setState(() {
                _salonId = v;
                _barberId = null;
                _reviews = [];
              });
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
                    '${_average(_reviews.where((r) => r['barber_id']?.toString() == b.key))}',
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
    final rating = _asInt(r['overall_rating']) ?? 0;
    final created = DateTime.tryParse(r['created_at']?.toString() ?? '');
    final barberReply = r['barber_response']?.toString() ?? '';
    final ownerReply = r['owner_response']?.toString() ?? '';
    final reviewId = _asInt(r['id']);
    final customerId = r['customer_id']?.toString();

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
                  onBackgroundImageError: avatar.isNotEmpty ? (_, _) {} : null,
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
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        [
                          'Employee: ${r['barber_name'] ?? '-'}',
                          if (created != null)
                            DateFormat('d MMM yyyy').format(created.toLocal()),
                        ].join(' • '),
                        style: const TextStyle(fontSize: 11),
                      ),
                    ],
                  ),
                ),
                if (reviewId != null && customerId != null)
                  ReviewMenu(
                    reviewId: reviewId,
                    userId: customerId,
                    userName: name,
                    isBlocked: blocked,
                    onBlocked: _silentRefresh,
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
                  const Flexible(
                    child: Text(
                      'Hidden from customers (being checked)',
                      style: TextStyle(fontSize: 11, color: Colors.orange),
                    ),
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
                  'Employee reply: $barberReply',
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
                onPressed: _replying ? null : () => _reply(r),
                icon: const Icon(Icons.reply, size: 18),
                label: Text(ownerReply.isEmpty ? 'Reply' : 'Edit reply'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stateMessage(String message, {bool retry = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          Text(message, textAlign: TextAlign.center),
          if (retry) ...[
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: _loadSalons,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Retry'),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _barberId == null
        ? _reviews
        : _reviews
              .where((r) => r['barber_id']?.toString() == _barberId)
              .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Employee Reviews'),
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
              if (!mounted) return;
              await _silentRefresh();
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          if (_salonId == null && _error != null) {
            await _loadSalons();
          } else {
            await _silentRefresh();
          }
        },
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
                  _stateMessage(_error!, retry: true)
                else if (_salonId == null)
                  _stateMessage("You don't own any business yet.")
                else if (visible.isEmpty)
                  _stateMessage('No reviews yet.')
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
