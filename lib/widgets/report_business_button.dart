import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// "Report" button for a business page:
///   ReportBusinessButton(salonId: salonId)
class ReportBusinessButton extends StatelessWidget {
  final int salonId;

  const ReportBusinessButton({super.key, required this.salonId});

  static const Map<String, String> _reasons = {
    'sexual_content': 'Sexual or inappropriate services',
    'fake_business': 'Fake or misleading business',
    'abusive': 'Offensive or abusive content',
    'other': 'Something else',
  };

  Future<void> _report(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final supabase = Supabase.instance.client;

    void show(String text) =>
        messenger.showSnackBar(SnackBar(content: Text(text)));

    if (supabase.auth.currentUser == null) {
      show('Please sign in to report a business.');
      return;
    }

    var reason = 'sexual_content';
    var details = '';

    final send = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Report business'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: reason,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Reason'),
                  items: [
                    for (final r in _reasons.entries)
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
      await supabase.from('listing_reports').insert({
        'salon_id': salonId,
        'reason': reason,
        'details': details.trim().isEmpty ? null : details.trim(),
      });
      show('Thank you. We will review this business.');
    } on PostgrestException catch (e) {
      // 23505 = an open report from this user already exists
      show(
        e.code == '23505'
            ? 'You already reported this business. We are reviewing it.'
            : 'Could not send the report. Please try again.',
      );
    } catch (e) {
      debugPrint('❌ Report failed: $e');
      show('Could not send the report. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: () => _report(context),
      icon: const Icon(Icons.flag_outlined, size: 18),
      label: const Text('Report'),
    );
  }
}
