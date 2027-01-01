import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Must match business_types.code in the database. To know if a business
/// needs review, use business_types.requires_review (spa and ayurveda).
const String kSpaTypeCode = 'spa_wellness';

/// Red * shown after the text of a required field
const TextSpan _requiredMark = TextSpan(
  text: ' *',
  style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold),
);

/// Registration copy (required), shown when a selected business type needs
/// review. Spa / Ayurveda also get the agreement checkbox.
class SpaComplianceSection extends StatelessWidget {
  final bool showConfirmation;
  final bool confirmed;
  final ValueChanged<bool> onConfirmedChanged;
  final XFile? licenceFile;
  final bool hasSavedLicence;
  final ValueChanged<XFile> onLicencePicked;

  const SpaComplianceSection({
    super.key,
    required this.confirmed,
    required this.onConfirmedChanged,
    required this.licenceFile,
    required this.onLicencePicked,
    this.hasSavedLicence = false,
    this.showConfirmation = true,
  });

  Future<void> _pick(BuildContext context) async {
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 2000,
        imageQuality: 85,
      );
      if (file != null) onLicencePicked(file);
    } catch (e) {
      debugPrint('❌ Licence pick failed: $e');
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the photo library')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final licenceText = licenceFile != null
        ? 'Selected: ${licenceFile!.name}'
        : hasSavedLicence
        ? 'Registration copy uploaded'
        : 'No file selected';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showConfirmation)
            CheckboxListTile(
              value: confirmed,
              onChanged: (v) => onConfirmedChanged(v ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              title: const Text.rich(
                TextSpan(
                  text:
                      'I confirm that my business offers only lawful, non-sexual services.',
                  children: [_requiredMark],
                ),
              ),
            ),
          const SizedBox(height: 4),
          Text.rich(
            const TextSpan(
              text: 'Business registration copy',
              children: [_requiredMark],
            ),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => _pick(context),
            icon: const Icon(Icons.upload_file),
            label: Text(
              licenceFile != null || hasSavedLicence
                  ? 'Change photo'
                  : 'Upload photo',
            ),
          ),
          const SizedBox(height: 4),
          Text(
            licenceText,
            style: theme.textTheme.bodySmall?.copyWith(
              color: licenceFile == null && !hasSavedLicence
                  ? theme.colorScheme.error
                  : null,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Spa, Ayurveda and health services are reviewed before customers '
            'can see them. If you offer only these, your whole listing is '
            'reviewed, also after you change its name, description or photos. '
            'If you offer other services too, those stay visible.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Uploads to the private bucket and returns the path to save in
/// salons.licence_path. A new file name each time, so the change is reviewed.
Future<String> uploadSpaLicence(int salonId, XFile file) async {
  final supabase = Supabase.instance.client;
  final userId = supabase.auth.currentUser?.id;
  if (userId == null) throw Exception('Not logged in');

  final path =
      '$userId/$salonId/licence_${DateTime.now().millisecondsSinceEpoch}.jpg';

  await supabase.storage
      .from('business-licences')
      .uploadBinary(
        path,
        await file.readAsBytes(),
        fileOptions: const FileOptions(contentType: 'image/jpeg'),
      );
  return path;
}

/// Shown to the owner while the business is not approved
class ListingStatusBanner extends StatelessWidget {
  final String status;
  final String? note;

  const ListingStatusBanner({super.key, required this.status, this.note});

  @override
  Widget build(BuildContext context) {
    if (status == 'approved') return const SizedBox.shrink();

    final rejected = status == 'rejected';
    final color = rejected ? Colors.red : Colors.orange;
    var message = rejected
        ? 'Not approved. Customers can not see or book this business.'
        : 'Waiting for review. Customers can not see or book this business yet.';
    if (note != null && note!.trim().isNotEmpty) {
      message = '$message\n${note!.trim()}';
    }

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            rejected ? Icons.block : Icons.hourglass_top,
            color: color,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

/// Turns the database errors into readable messages
String listingErrorMessage(Object e) {
  if (e is PostgrestException) {
    if (e.message.startsWith('BLOCKED_WORD:')) {
      final word = e.message.substring('BLOCKED_WORD:'.length).trim();
      return 'The word "$word" is not allowed. Please change the text.';
    }
    if (e.message.contains('NON_SEXUAL_CONFIRMATION_REQUIRED')) {
      return 'Please tick the confirmation for spa businesses.';
    }
    if (e.message.startsWith('LICENCE_REQUIRED')) {
      return 'Please upload your business registration copy first.';
    }
    if (e.message.startsWith('SERVICE_NOT_APPROVED')) {
      return 'This service is waiting for review and can not be booked yet.';
    }
  }
  return 'Error: $e';
}