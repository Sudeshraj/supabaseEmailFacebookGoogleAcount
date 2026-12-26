// lib/screens/profile/profile_screen.dart

import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_application_1/services/session_manager.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:image_picker/image_picker.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/profile_service.dart';
import '../../utils/image_compression.dart';

/// First visible character (safe for emoji / empty names).
String _initialOf(String? name) {
  final n = (name ?? '').trim();
  if (n.isEmpty) return '?';
  return String.fromCharCode(n.runes.first).toUpperCase();
}

// =====================================================
// PROFILE IMAGE PICKER WIDGET - Cross Platform
// =====================================================
class ProfileImagePicker extends StatelessWidget {
  final String? currentImageUrl;
  final dynamic tempImage;
  final String? fullName;
  final bool isLoading;
  final bool isEditing;
  final Function(dynamic) onImageSelected;
  final Function() onRemoveImage;

  /// Called with a user-friendly message when picking a photo fails
  /// (permission denied, no camera, unreadable file ...).
  final void Function(String message)? onError;

  const ProfileImagePicker({
    super.key,
    this.currentImageUrl,
    this.tempImage,
    this.fullName,
    this.isLoading = false,
    this.isEditing = false,
    required this.onImageSelected,
    required this.onRemoveImage,
    this.onError,
  });

  Future<void> _pickFrom(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final image = await picker.pickImage(
        source: source,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 90,
      );
      if (image == null) return; // cancelled

      // readAsBytes works on every platform (web + mobile).
      final rawBytes = await image.readAsBytes();
      // Resize + re-encode so the upload is small without a visible
      // quality drop.
      final compressed = await compressAvatarBytes(rawBytes);
      onImageSelected(compressed);
    } catch (e) {
      debugPrint('❌ Image pick failed: $e');
      onError?.call('Could not load the photo. Please try again.');
    }
  }

  Future<void> _pickImage(BuildContext context) async {
    final isDark = context.isDarkMode;

    await showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: isDark ? Colors.grey[700] : Colors.grey[300],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Change Profile Photo',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.photo_library, color: Colors.blue),
              title: Text(
                'Choose from Gallery',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickFrom(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: Colors.green),
              title: Text(
                'Take a Photo',
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _pickFrom(ImageSource.camera);
              },
            ),
            if (currentImageUrl != null && currentImageUrl!.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: const Text(
                  'Remove Photo',
                  style: TextStyle(color: Colors.red),
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  onRemoveImage();
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  ImageProvider? _getImageProvider() {
    // The compressed photo is always raw bytes (web AND mobile).
    if (tempImage is Uint8List) {
      return MemoryImage(tempImage as Uint8List);
    }
    if (!kIsWeb && tempImage is File) {
      return FileImage(tempImage as File);
    }

    final url = currentImageUrl?.trim();
    if (url != null && url.isNotEmpty) {
      return NetworkImage(url);
    }

    return null;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final imageProvider = _getImageProvider();

    return GestureDetector(
      onTap: (isLoading || !isEditing) ? null : () => _pickImage(context),
      child: Stack(
        children: [
          CircleAvatar(
            radius: 60,
            backgroundColor: isDark ? Colors.grey[800] : Colors.grey[200],
            // The letter is always the base layer: if the photo fails to
            // load, the letter stays visible instead of an empty circle.
            foregroundImage: imageProvider,
            onForegroundImageError: imageProvider == null
                ? null
                : (error, stackTrace) =>
                      debugPrint('⚠️ Profile image failed to load'),
            child: Text(
              _initialOf(fullName),
              style: TextStyle(
                fontSize: 40,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white54 : Colors.grey,
              ),
            ),
          ),
          if (isLoading)
            Positioned.fill(
              child: Container(
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.black26,
                ),
                child: const Center(
                  child: SizedBox(
                    height: 30,
                    width: 30,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2,
                    ),
                  ),
                ),
              ),
            )
          else if (isEditing)
            Positioned(
              bottom: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: const BoxDecoration(
                  color: AppTheme.primary,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.camera_alt,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// =====================================================
// ROLE BADGE WIDGET
// =====================================================
class RoleBadge extends StatelessWidget {
  final String role;
  final bool isSelected;

  const RoleBadge({super.key, required this.role, this.isSelected = false});

  @override
  Widget build(BuildContext context) {
    final service = ProfileService();
    final icon = service.getRoleIcon(role);
    final color = service.getRoleColor(role);
    final displayName = service.getRoleDisplayName(role);
    final isDark = context.isDarkMode;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: isSelected
            ? color.withValues(alpha: 0.15)
            : (isDark ? Colors.grey[800] : Colors.grey.withValues(alpha: 0.1)),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isSelected
              ? color
              : (isDark
                    ? Colors.grey[600]!
                    : Colors.grey.withValues(alpha: 0.3)),
          width: isSelected ? 2 : 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(icon, style: const TextStyle(fontSize: 14)),
          const SizedBox(width: 4),
          Text(
            displayName,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              color: isSelected
                  ? color
                  : (isDark ? Colors.white70 : Colors.grey[600]),
            ),
          ),
        ],
      ),
    );
  }
}

// =====================================================
// MAIN PROFILE SCREEN
// =====================================================
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final ProfileService _profileService = ProfileService();
  final SupabaseClient _supabase = Supabase.instance.client;

  bool _isLoading = true;
  bool _hasError = false;
  bool _isSaving = false;
  bool _isEditing = false;

  // Profile data
  String _userId = '';
  String _email = '';
  String _fullName = '';
  String _phone = '';
  String _bio = '';
  String _address = '';
  String _city = '';
  String _avatarUrl = '';
  List<String> _roles = [];
  String? _currentRole;
  String _joinedDate = '';

  // Temporary image data for preview
  dynamic _tempSelectedImage;
  bool _hasImageChanged = false;
  bool _isImageRemoved = false;

  // Controllers for editing
  final TextEditingController _fullNameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _bioController = TextEditingController();
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _cityController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  @override
  void dispose() {
    _fullNameController.dispose();
    _phoneController.dispose();
    _bioController.dispose();
    _addressController.dispose();
    _cityController.dispose();
    super.dispose();
  }

  String _str(dynamic v) => v?.toString() ?? '';

  Future<void> _loadProfile() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _hasError = false;
    });

    try {
      final currentUser = _supabase.auth.currentUser;
      if (currentUser == null) {
        if (mounted) {
          _showSnackBar('Please login again', Colors.red);
          context.go('/login');
        }
        return;
      }

      final userId = currentUser.id;
      final email = currentUser.email ?? '';

      final profile = await _profileService.getProfile(userId);

      // Roles are secondary: the profile is still shown if they fail.
      List<String> roles = [];
      try {
        roles = List<String>.from(
          (await _profileService.getUserRoles(userId)).map((r) => r.toString()),
        );
      } catch (e) {
        debugPrint('⚠️ Could not load roles: $e');
      }

      String? currentRole;
      try {
        currentRole = await SessionManager.getCurrentRole();
      } catch (_) {}

      if (!mounted) return;

      setState(() {
        _userId = userId;
        _email = email;

        if (profile != null) {
          _fullName = _str(profile['full_name']);
          _phone = _str(profile['phone']);
          _bio = _str(profile['bio']);
          _address = _str(profile['address']);
          _city = _str(profile['city']);
          _avatarUrl = _str(profile['avatar_url']);
          _joinedDate = _formatDate(profile['created_at']);

          _fullNameController.text = _fullName;
          _phoneController.text = _phone;
          _bioController.text = _bio;
          _addressController.text = _address;
          _cityController.text = _city;
        }

        _roles = roles.toSet().toList();
        _currentRole = currentRole;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading profile: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  String _formatDate(dynamic dateStr) {
    final s = dateStr?.toString();
    if (s == null || s.isEmpty) return '';
    final date = DateTime.tryParse(s)?.toLocal();
    if (date == null) return '';
    return '${date.day}/${date.month}/${date.year}';
  }

  // =====================================================
  // IMAGE HANDLING
  // =====================================================
  void _handleImageSelected(dynamic image) {
    if (!mounted) return;
    setState(() {
      _tempSelectedImage = image;
      _hasImageChanged = true;
      _isImageRemoved = false;
    });

    _showSnackBar('📸 Image selected. Tap Save to update.', Colors.blue);
  }

  void _handleRemoveImage() {
    if (!mounted) return;
    setState(() {
      _tempSelectedImage = null;
      _hasImageChanged = true;
      _isImageRemoved = true;
    });
    _showSnackBar('🗑️ Image will be removed on Save.', Colors.orange);
  }

  // =====================================================
  // VALIDATION
  // =====================================================
  bool _validPhone(String p) {
    if (p.isEmpty) return true; // optional
    if (!RegExp(r'^[+()\-\s\d]+$').hasMatch(p)) return false;
    final digits = p.replaceAll(RegExp(r'\D'), '').length;
    return digits >= 7 && digits <= 15;
  }

  bool get _hasUnsavedChanges {
    if (!_isEditing) return false;
    return _fullNameController.text.trim() != _fullName ||
        _phoneController.text.trim() != _phone ||
        _bioController.text.trim() != _bio ||
        _addressController.text.trim() != _address ||
        _cityController.text.trim() != _city ||
        _hasImageChanged;
  }

  /// The photo is always stored at the same path (upsert), so the URL does
  /// not change and cached copies would keep showing the old photo.
  /// A version parameter fixes that (skipped if the URL already has one).
  String _withCacheBust(String url) {
    if (url.contains('?')) return url;
    return '$url?v=${DateTime.now().millisecondsSinceEpoch}';
  }

  // =====================================================
  // PROFILE SAVE
  // =====================================================
  Future<void> _saveProfile() async {
    if (_isSaving) return;

    final newFullName = _fullNameController.text.trim();
    final newPhone = _phoneController.text.trim();
    final newBio = _bioController.text.trim();
    final newAddress = _addressController.text.trim();
    final newCity = _cityController.text.trim();

    final hasTextChanges =
        newFullName != _fullName ||
        newPhone != _phone ||
        newBio != _bio ||
        newAddress != _address ||
        newCity != _city;

    if (!hasTextChanges && !_hasImageChanged && !_isImageRemoved) {
      _showSnackBar('No changes to save', Colors.orange);
      return;
    }

    if (newFullName.isEmpty) {
      _showSnackBar('Please enter your name', Colors.red);
      return;
    }

    if (!_validPhone(newPhone)) {
      _showSnackBar('Please enter a valid phone number', Colors.red);
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _isSaving = true);

    final oldAvatarUrl = _avatarUrl;

    try {
      String newAvatarUrl = _avatarUrl;

      if (_isImageRemoved) {
        newAvatarUrl = '';
      } else if (_hasImageChanged && _tempSelectedImage != null) {
        // uploadProfileImage() always writes to a fixed path
        // ('$userId/avatar.jpg') with upsert:true, so it automatically
        // replaces the previous image.
        final imageUrl = await _profileService.uploadProfileImage(
          userId: _userId,
          imageFile: _tempSelectedImage!,
        );

        if (imageUrl == null || imageUrl.isEmpty) {
          if (!mounted) return;
          setState(() => _isSaving = false);
          _showSnackBar(
            'Could not upload the photo. Please try again.',
            Colors.red,
          );
          return;
        }
        newAvatarUrl = _withCacheBust(imageUrl);
      }

      final success = await _profileService.updateProfile(
        userId: _userId,
        fullName: newFullName,
        phone: newPhone.isEmpty ? null : newPhone,
        bio: newBio.isEmpty ? null : newBio,
        address: newAddress.isEmpty ? null : newAddress,
        city: newCity.isEmpty ? null : newCity,
        avatarUrl: newAvatarUrl,
      );

      if (!mounted) return;

      if (!success) {
        setState(() => _isSaving = false);
        _showSnackBar('Failed to update profile', Colors.red);
        return;
      }

      setState(() {
        _fullName = newFullName;
        _phone = newPhone;
        _bio = newBio;
        _address = newAddress;
        _city = newCity;
        _avatarUrl = newAvatarUrl;
        _isEditing = false;
        _isSaving = false;

        _tempSelectedImage = null;
        _hasImageChanged = false;
        _isImageRemoved = false;
      });

      // The profile is already saved. A failure below must not be shown
      // as "failed to save".
      try {
        await SessionManager.updateProfileInStorage(
          email: _email,
          name: newFullName,
          photo: newAvatarUrl,
          phone: newPhone,
          bio: newBio,
          address: newAddress,
          city: newCity,
        );
        await SessionManager.forceSyncAvailableProfiles();
      } catch (e) {
        debugPrint('⚠️ Local profile sync failed: $e');
      }

      // Old file is removed only AFTER the profile no longer points to it.
      if (newAvatarUrl.isEmpty && oldAvatarUrl.isNotEmpty) {
        try {
          await _profileService.deleteOldImage(oldAvatarUrl);
        } catch (e) {
          debugPrint('⚠️ Could not delete old image: $e');
        }
      }

      _showSnackBar('✅ Profile updated successfully', Colors.green);
    } catch (e) {
      debugPrint('❌ Error saving profile: $e');
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showSnackBar(
        'Could not save your profile. Please try again.',
        Colors.red,
      );
    }
  }

  void _showSnackBar(String message, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: color,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  void _cancelEditing() {
    FocusScope.of(context).unfocus();
    setState(() {
      _isEditing = false;
      _fullNameController.text = _fullName;
      _phoneController.text = _phone;
      _bioController.text = _bio;
      _addressController.text = _address;
      _cityController.text = _city;

      _tempSelectedImage = null;
      _hasImageChanged = false;
      _isImageRemoved = false;
    });
  }

  /// Back pressed while editing (PopScope blocked the pop).
  /// Lives in the State (not in build) so `mounted` guards `State.context`.
  Future<void> _handleBackAttempt() async {
    if (_isSaving) return;
    final leave = !_hasUnsavedChanges || await _confirmDiscard();
    if (!leave || !mounted) return;
    Navigator.of(context).pop();
  }

  Future<bool> _confirmDiscard() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard changes?'),
        content: const Text('You have unsaved changes. Leave without saving?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return result == true;
  }

  // =====================================================
  // UI BUILDERS
  // =====================================================
  Widget _buildInfoRow(String label, String value) {
    final isDark = context.isDarkMode;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                color: isDark ? Colors.white60 : Colors.grey[600],
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? 'Not provided' : value,
              style: TextStyle(
                fontSize: 14,
                color: value.isEmpty
                    ? (isDark ? Colors.white70 : Colors.grey[400])
                    : (isDark ? Colors.white : Colors.black87),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditableField({
    required String label,
    required TextEditingController controller,
    required IconData icon,
    required int maxLength,
    int maxLines = 1,
    TextInputType keyboardType = TextInputType.text,
    TextCapitalization capitalization = TextCapitalization.none,
  }) {
    final isDark = context.isDarkMode;

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextField(
        controller: controller,
        enabled: !_isSaving,
        maxLines: maxLines,
        keyboardType: keyboardType,
        textCapitalization: capitalization,
        // Limits the length without showing a counter
        inputFormatters: [LengthLimitingTextInputFormatter(maxLength)],
        style: TextStyle(color: isDark ? Colors.white : Colors.black87),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(
            color: isDark ? Colors.white60 : Colors.grey[600],
          ),
          prefixIcon: Icon(icon, color: AppTheme.primary),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: AppTheme.primary, width: 2),
          ),
          fillColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
          filled: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 14,
          ),
        ),
      ),
    );
  }

  Widget _buildSavingOverlay(bool isDark) {
    return Positioned.fill(
      child: Container(
        color: Colors.black38,
        child: Center(
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.15),
                  blurRadius: 20,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  height: 50,
                  width: 50,
                  child: CircularProgressIndicator(
                    valueColor: AlwaysStoppedAnimation<Color>(AppTheme.primary),
                    strokeWidth: 4,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'Saving Profile',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : AppTheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Please wait...',
                  style: TextStyle(
                    fontSize: 14,
                    color: isDark ? Colors.white60 : Colors.grey,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorView(bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline,
              size: 64,
              color: isDark ? Colors.white70 : Colors.grey,
            ),
            const SizedBox(height: 16),
            Text(
              'Could not load your profile.\nPlease check your connection and try again.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white70 : Colors.grey[700],
              ),
            ),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: _loadProfile,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Try Again'),
            ),
          ],
        ),
      ),
    );
  }

  // =====================================================
  // BUILD METHOD
  // =====================================================
  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    return PopScope(
      // While editing, back is handled here (saving: blocked, unsaved
      // changes: ask first).
      canPop: !_isEditing && !_isSaving,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBackAttempt();
      },
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
        appBar: AppBar(
          title: const Text(
            'My Profile',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: isWeb,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: _isSaving
                ? null
                : () => Navigator.of(context).maybePop(),
            tooltip: 'Back',
          ),
          actions: [
            if (!_isLoading && !_hasError && !_isEditing)
              IconButton(
                icon: const Icon(Icons.edit_outlined, color: Colors.white),
                tooltip: 'Edit',
                onPressed: () => setState(() => _isEditing = true),
              ),
            if (_isEditing)
              TextButton(
                onPressed: _isSaving ? null : _saveProfile,
                child: _isSaving
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : const Text(
                        'Save',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
              ),
            if (_isEditing)
              TextButton(
                onPressed: _isSaving ? null : _cancelEditing,
                child: Text(
                  'Cancel',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontSize: 16,
                  ),
                ),
              ),
          ],
        ),
        body: _isLoading
            ? Center(child: CircularProgressIndicator(color: AppTheme.primary))
            : _hasError
            ? _buildErrorView(isDark)
            : Stack(
                children: [
                  AbsorbPointer(
                    absorbing: _isSaving,
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: EdgeInsets.all(isWeb ? 32 : 16),
                      child: isWeb
                          ? Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 800,
                                ),
                                child: _buildContent(),
                              ),
                            )
                          : _buildContent(),
                    ),
                  ),
                  if (_isSaving) _buildSavingOverlay(isDark),
                ],
              ),
      ),
    );
  }

  Widget _buildContent() {
    final isDark = context.isDarkMode;

    return Column(
      children: [
        // Profile Image Section
        Center(
          child: Column(
            children: [
              ProfileImagePicker(
                currentImageUrl: _isImageRemoved ? null : _avatarUrl,
                tempImage: _tempSelectedImage,
                fullName: _fullName,
                isLoading: _isSaving,
                isEditing: _isEditing,
                onImageSelected: _handleImageSelected,
                onRemoveImage: _handleRemoveImage,
                onError: (m) => _showSnackBar(m, Colors.red),
              ),
              const SizedBox(height: 12),

              if (_isEditing && _hasImageChanged)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: _isImageRemoved
                        ? Colors.red.withValues(alpha: 0.1)
                        : Colors.blue.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _isImageRemoved
                          ? Colors.red.withValues(alpha: 0.3)
                          : Colors.blue.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _isImageRemoved
                            ? Icons.warning_amber_rounded
                            : Icons.photo_library,
                        size: 16,
                        color: _isImageRemoved ? Colors.red : Colors.blue,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _isImageRemoved
                            ? 'Image will be removed'
                            : 'New image selected (preview)',
                        style: TextStyle(
                          fontSize: 12,
                          color: _isImageRemoved ? Colors.red : Colors.blue,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 8),
              Text(
                _fullName.isEmpty ? 'Add your name' : _fullName,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _email,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: isDark ? Colors.white60 : Colors.grey[600],
                ),
              ),
              if (_joinedDate.isNotEmpty)
                Text(
                  'Joined: $_joinedDate',
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white70 : Colors.grey[500],
                  ),
                ),

              if (!_isEditing && !_isLoading)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Tap ✏️ Edit to change your photo',
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? Colors.white70 : Colors.grey[500],
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Role Badges (the current role is highlighted)
        if (_roles.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              children: [
                Text(
                  'Your Roles',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: isDark ? Colors.white60 : Colors.grey,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: _roles
                      .map(
                        (role) => RoleBadge(
                          role: role,
                          isSelected: role == _currentRole,
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ),

        const SizedBox(height: 8),
        Divider(color: isDark ? Colors.white12 : Colors.grey[200], height: 1),
        const SizedBox(height: 16),

        // Profile Details
        if (_isEditing) _buildEditForm() else _buildViewMode(),

        const SizedBox(height: 24),
      ],
    );
  }

  // =====================================================
  // VIEW MODE
  // =====================================================
  Widget _buildViewMode() {
    final isDark = context.isDarkMode;

    return Card(
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            _buildInfoRow('Full Name', _fullName),
            Divider(color: isDark ? Colors.white12 : Colors.grey[200]),
            _buildInfoRow('Phone', _phone),
            Divider(color: isDark ? Colors.white12 : Colors.grey[200]),
            _buildInfoRow('Bio', _bio.isEmpty ? 'No bio added' : _bio),
            Divider(color: isDark ? Colors.white12 : Colors.grey[200]),
            _buildInfoRow(
              'Address',
              _address.isEmpty ? 'No address added' : _address,
            ),
            Divider(color: isDark ? Colors.white12 : Colors.grey[200]),
            _buildInfoRow('City', _city.isEmpty ? 'No city added' : _city),
          ],
        ),
      ),
    );
  }

  // =====================================================
  // EDIT MODE
  // =====================================================
  Widget _buildEditForm() {
    final isDark = context.isDarkMode;

    return Card(
      elevation: 2,
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Edit Profile',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : AppTheme.primary,
              ),
            ),
            const SizedBox(height: 16),
            _buildEditableField(
              label: 'Full Name',
              controller: _fullNameController,
              icon: Icons.person_outline,
              maxLength: 80,
              capitalization: TextCapitalization.words,
            ),
            _buildEditableField(
              label: 'Phone Number',
              controller: _phoneController,
              icon: Icons.phone_outlined,
              maxLength: 20,
              keyboardType: TextInputType.phone,
            ),
            _buildEditableField(
              label: 'Bio',
              controller: _bioController,
              icon: Icons.description_outlined,
              maxLength: 300,
              maxLines: 3,
              capitalization: TextCapitalization.sentences,
            ),
            _buildEditableField(
              label: 'Address',
              controller: _addressController,
              icon: Icons.home_outlined,
              maxLength: 200,
              capitalization: TextCapitalization.words,
            ),
            _buildEditableField(
              label: 'City',
              controller: _cityController,
              icon: Icons.location_city_outlined,
              maxLength: 80,
              capitalization: TextCapitalization.words,
            ),
          ],
        ),
      ),
    );
  }
}
