// lib/widgets/review_safety.dart
// Report review, block user, block business.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Users blocked by the signed-in user (RLS returns only my own rows).
Future<Set<String>> loadBlockedUserIds() async {
  final supabase = Supabase.instance.client;
  if (supabase.auth.currentUser == null) return {};
  try {
    final rows = await supabase.from('user_blocks').select('blocked_id');
    return {for (final r in rows) r['blocked_id'] as String};
  } catch (e) {
    debugPrint('❌ Error loading blocked users: $e');
    return {};
  }
}

/// Businesses blocked by the signed-in customer.
Future<Set<int>> loadBlockedSalonIds() async {
  final supabase = Supabase.instance.client;
  if (supabase.auth.currentUser == null) return {};
  try {
    final rows = await supabase.from('salon_blocks').select('salon_id');
    return {for (final r in rows) r['salon_id'] as int};
  } catch (e) {
    debugPrint('❌ Error loading blocked businesses: $e');
    return {};
  }
}

void _show(ScaffoldMessengerState messenger, String text) =>
    messenger.showSnackBar(SnackBar(content: Text(text)));

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message,
  String action,
) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return ok == true;
}

const Map<String, String> _reviewReasons = {
  'offensive': 'Offensive language',
  'sexual_content': 'Sexual or inappropriate content',
  'harassment': 'Harassment or bullying',
  'fake': 'Fake or misleading review',
  'other': 'Something else',
};

Future<void> showReportReviewDialog(BuildContext context, int reviewId) async {
  final messenger = ScaffoldMessenger.of(context);
  final supabase = Supabase.instance.client;

  if (supabase.auth.currentUser == null) {
    _show(messenger, 'Please sign in to report a review.');
    return;
  }

  var reason = 'offensive';
  var details = '';

  final send = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: const Text('Report review'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: reason,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Reason'),
                items: [
                  for (final r in _reviewReasons.entries)
                    DropdownMenuItem(value: r.key, child: Text(r.value)),
                ],
                onChanged: (v) => setDialogState(() => reason = v ?? reason),
              ),
              const SizedBox(height: 12),
              TextField(
                maxLength: 500,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Details (optional)',
                ),
                onChanged: (v) => details = v,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Send report'),
          ),
        ],
      ),
    ),
  );

  if (send != true) return;

  try {
    await supabase.from('review_reports').insert({
      'review_id': reviewId,
      'reason': reason,
      'details': details.trim().isEmpty ? null : details.trim(),
    });
    _show(messenger, 'Thank you. We will check this review.');
  } on PostgrestException catch (e) {
    // 23505 = this user already reported this review
    _show(
      messenger,
      e.code == '23505'
          ? 'You already reported this review.'
          : 'Could not send the report. Please try again.',
    );
  } catch (e) {
    debugPrint('❌ Report failed: $e');
    _show(messenger, 'Could not send the report. Please try again.');
  }
}

/// Returns true when the user is now blocked.
Future<bool> confirmBlockUser(
  BuildContext context,
  String userId,
  String name,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final supabase = Supabase.instance.client;

  if (supabase.auth.currentUser == null) {
    _show(messenger, 'Please sign in to block a user.');
    return false;
  }

  if (!await _confirm(
    context,
    'Block $name?',
    'You will no longer see reviews written by this user. '
        'You can unblock them later in Blocked list.',
    'Block',
  )) {
    return false;
  }

  try {
    await supabase.from('user_blocks').insert({'blocked_id': userId});
  } on PostgrestException catch (e) {
    if (e.code != '23505') {
      _show(messenger, 'Could not block this user. Please try again.');
      return false;
    }
  } catch (e) {
    debugPrint('❌ Block failed: $e');
    _show(messenger, 'Could not block this user. Please try again.');
    return false;
  }
  _show(messenger, '$name is blocked.');
  return true;
}

/// ⋮ menu on a review card: report the review / block its author.
class ReviewMenu extends StatelessWidget {
  final int reviewId;
  final String userId;
  final String userName;
  final bool isBlocked;
  final VoidCallback? onBlocked;

  const ReviewMenu({
    super.key,
    required this.reviewId,
    required this.userId,
    required this.userName,
    this.isBlocked = false,
    this.onBlocked,
  });

  @override
  Widget build(BuildContext context) {
    // nobody reports or blocks himself
    if (Supabase.instance.client.auth.currentUser?.id == userId) {
      return const SizedBox.shrink();
    }
    return PopupMenuButton<String>(
      tooltip: 'Report or block',
      icon: const Icon(Icons.more_vert, size: 20),
      onSelected: (value) async {
        if (value == 'report') {
          await showReportReviewDialog(context, reviewId);
        } else if (await confirmBlockUser(context, userId, userName)) {
          onBlocked?.call();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'report', child: Text('Report review')),
        if (!isBlocked)
          const PopupMenuItem(value: 'block', child: Text('Block user')),
      ],
    );
  }
}

/// "Block" / "Unblock" button for a business page.
class BlockBusinessButton extends StatefulWidget {
  final int salonId;
  final VoidCallback? onBlocked;

  const BlockBusinessButton({super.key, required this.salonId, this.onBlocked});

  @override
  State<BlockBusinessButton> createState() => _BlockBusinessButtonState();
}

class _BlockBusinessButtonState extends State<BlockBusinessButton> {
  bool _blocked = false;

  @override
  void initState() {
    super.initState();
    loadBlockedSalonIds().then((ids) {
      if (mounted) setState(() => _blocked = ids.contains(widget.salonId));
    });
  }

  Future<void> _toggle() async {
    final messenger = ScaffoldMessenger.of(context);
    final supabase = Supabase.instance.client;

    if (supabase.auth.currentUser == null) {
      _show(messenger, 'Please sign in to block a business.');
      return;
    }

    final blocking = !_blocked;
    if (blocking &&
        !await _confirm(
          context,
          'Block this business?',
          'It will be removed from your search results and followed list. '
              'Your existing bookings are not cancelled.',
          'Block',
        )) {
      return;
    }

    try {
      if (blocking) {
        await supabase.from('salon_blocks').insert({
          'salon_id': widget.salonId,
        });
      } else {
        await supabase
            .from('salon_blocks')
            .delete()
            .eq('salon_id', widget.salonId);
      }
      _show(messenger, blocking ? 'Business blocked.' : 'Business unblocked.');
      if (!mounted) return;
      setState(() => _blocked = blocking);
      if (blocking) widget.onBlocked?.call();
    } catch (e) {
      debugPrint('❌ Block business failed: $e');
      _show(messenger, 'Something went wrong. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: _toggle,
      icon: const Icon(Icons.block, size: 18),
      label: Text(_blocked ? 'Unblock' : 'Block'),
    );
  }
}
