import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// "Report" button for a business page:
///   ReportBusinessButton(salonId: salonId)
class ReportBusinessButton extends StatefulWidget {
  final int salonId;

  const ReportBusinessButton({super.key, required this.salonId});

  @override
  State<ReportBusinessButton> createState() => _ReportBusinessButtonState();
}

class _ReportBusinessButtonState extends State<ReportBusinessButton> {
  static const Map<String, String> _reasons = {
    'sexual_content': 'Sexual or inappropriate services',
    'fake_business': 'Fake or misleading business',
    'abusive': 'Offensive or abusive content',
    'other': 'Something else',
  };

  static const int _maxDetails = 500;

  // Prevents opening the dialog twice / sending the same report twice.
  bool _busy = false;

  Future<void> _report() async {
    if (_busy) return;
    _busy = true;

    // Captured before any await so it is safe to use afterwards, even if
    // this widget has been removed from the tree in the meantime.
    final messenger = ScaffoldMessenger.of(context);

    void show(String text) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }

    try {
      final supabase = Supabase.instance.client;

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
                    onChanged: (v) =>
                        setDialogState(() => reason = v ?? reason),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    maxLength: _maxDetails,
                    maxLines: 3,
                    textCapitalization: TextCapitalization.sentences,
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

      final cleaned = details.trim();

      try {
        await supabase
            .from('listing_reports')
            .insert({
              'salon_id': widget.salonId,
              'reason': reason,
              'details': cleaned.isEmpty ? null : cleaned,
            })
            .timeout(const Duration(seconds: 20));
        show('Thank you. We will review this business.');
      } on PostgrestException catch (e) {
        debugPrint('❌ Report failed: ${e.code} ${e.message}');
        // 23505 = an open report from this user already exists
        show(
          e.code == '23505'
              ? 'You already reported this business. We are reviewing it.'
              : 'Could not send the report. Please try again.',
        );
      } catch (e) {
        debugPrint('❌ Report failed: $e');
        show(
          'Could not send the report. Please check your connection and try again.',
        );
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: _report,
      icon: const Icon(Icons.flag_outlined, size: 18),
      label: const Text('Report'),
    );
  }
}
