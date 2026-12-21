// lib/screens/customer/salon_reviews_screen.dart
// Public reviews of one business. Rating is given only from My Bookings.

import 'package:flutter/material.dart';
import 'package:flutter_application_1/screens/authantication/command/blocked_list_screen.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/widgets/review_safety.dart';

class SalonReviewsScreen extends StatefulWidget {
  final int salonId;
  final String salonName;

  const SalonReviewsScreen({
    super.key,
    required this.salonId,
    required this.salonName,
  });

  @override
  State<SalonReviewsScreen> createState() => _SalonReviewsScreenState();
}

class _SalonReviewsScreenState extends State<SalonReviewsScreen> {
  static const int _pageSize = 20;

  final supabase = Supabase.instance.client;

  final List<Map<String, dynamic>> _reviews = [];
  double _average = 0;
  int _total = 0;
  bool _isLoading = true;
  bool _hasMore = false;
  String? _error;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({bool reset = false}) async {
    if (!mounted) return;
    // load-more taps while a load runs are ignored; a refresh always wins
    if (_isLoading && !reset) return;
    final int seq = ++_loadSeq;
    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final page = await supabase.rpc(
        'get_salon_reviews',
        params: {
          'p_salon_id': widget.salonId,
          'p_limit': _pageSize,
          'p_offset': reset ? 0 : _reviews.length,
        },
      );
      final rows = page is List
          ? page
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList()
          : <Map<String, dynamic>>[];

      int? total;
      double? average;
      if (reset) {
        final ratings = await supabase
            .from('reviews')
            .select('overall_rating')
            .eq('salon_id', widget.salonId)
            .eq('status', 'published');
        var sum = 0.0;
        for (final r in ratings) {
          sum += (r['overall_rating'] as num?)?.toDouble() ?? 0.0;
        }
        total = ratings.length;
        average = ratings.isEmpty ? 0 : sum / ratings.length;
      }

      if (!mounted || seq != _loadSeq) return;
      setState(() {
        if (reset) {
          _reviews.clear();
          _total = total ?? 0;
          _average = average ?? 0;
        }
        _reviews.addAll(rows);
        _hasMore = rows.length == _pageSize;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading salon reviews: $e');
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _error = 'Could not load reviews. Please check your connection and try again.';
        _isLoading = false;
      });
    }
  }

  Widget _stars(int rating) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 1; i <= 5; i++)
        Icon(
          i <= rating ? Icons.star : Icons.star_border,
          size: 16,
          color: Colors.amber,
        ),
    ],
  );

  Widget _reply(String title, String text) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(text, style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final name = r['customer_name']?.toString() ?? 'Customer';
    final avatar = r['customer_avatar']?.toString() ?? '';
    final created = DateTime.tryParse(r['created_at']?.toString() ?? '');
    final comment = r['comment']?.toString() ?? '';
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
                      ? CachedNetworkImageProvider(avatar, errorListener: (_) {})
                      : null,
                  child: avatar.isEmpty
                      ? Text(name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase())
                      : null,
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
                      if (created != null)
                        Text(
                          DateFormat('d MMM yyyy').format(created.toLocal()),
                          style: const TextStyle(fontSize: 11),
                        ),
                    ],
                  ),
                ),
                _stars((r['overall_rating'] as num?)?.toInt() ?? 0),
                if (r['id'] is num && r['customer_id'] != null)
                  ReviewMenu(
                    reviewId: (r['id'] as num).toInt(),
                    userId: r['customer_id'].toString(),
                    userName: name,
                    onBlocked: () => _load(reset: true),
                  ),
              ],
            ),
            if (r['barber_name'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Service by ${r['barber_name']}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            if (comment.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(comment),
              ),
            if (barberReply.isNotEmpty) _reply('Employee reply', barberReply),
            if (ownerReply.isNotEmpty) _reply('Business reply', ownerReply),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.salonName} reviews'),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        actions: [
          if (supabase.auth.currentUser != null)
            IconButton(
              tooltip: 'Blocked list',
              icon: const Icon(Icons.block),
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const BlockedListScreen()),
                );
                await _load(reset: true);
              },
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(reset: true),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                if (_total > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        Text(
                          _average.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(width: 12),
                        _stars(_average.round()),
                        const SizedBox(width: 8),
                        Text('$_total ${_total == 1 ? 'review' : 'reviews'}'),
                      ],
                    ),
                  ),
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'You can rate your employee from My Bookings after a '
                    'completed appointment.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElevatedButton.icon(
                          onPressed: () => _load(reset: _reviews.isEmpty),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.primary,
                            foregroundColor: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                for (final r in _reviews) _card(r),
                if (_isLoading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (!_isLoading && _error == null && _reviews.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('No reviews yet.')),
                  ),
                if (!_isLoading && _hasMore && _error == null)
                  TextButton(
                    onPressed: () => _load(),
                    child: const Text('Load more'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}