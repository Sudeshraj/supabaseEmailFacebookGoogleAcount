import 'package:flutter/material.dart';
import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/services/session_manager.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// ============================================================
// Safe parsing helpers (DB / JSON values can have any type)
// ============================================================

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map) {
    try {
      return Map<String, dynamic>.from(v);
    } catch (_) {
      return {};
    }
  }
  return {};
}

int? _asInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString() ?? '');
}

String? _asStr(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

DateTime? _parseDate(dynamic v) {
  final s = _asStr(v);
  return s == null ? null : DateTime.tryParse(s);
}

/// Safe message shown to the user (never a raw exception).
class _ProfileActionError implements Exception {
  final String message;
  const _ProfileActionError(this.message);
}

class ProfileManagementScreen extends StatefulWidget {
  const ProfileManagementScreen({super.key});

  @override
  State<ProfileManagementScreen> createState() =>
      _ProfileManagementScreenState();
}

class _ProfileManagementScreenState extends State<ProfileManagementScreen> {
  List<ProfileData> _profiles = [];
  bool _isLoading = true;
  bool _hasError = false;
  bool _signedOut = false;

  // true while a status change / role switch is running (blocks double taps)
  bool _busy = false;

  // Stale-response guard
  int _loadSeq = 0;

  // Web scroll controller
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadProfiles();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _snack(String text, {Color? color, int seconds = 3}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: color,
          duration: Duration(seconds: seconds),
        ),
      );
  }

  String _friendly(Object e, String fallback) {
    if (e is _ProfileActionError) return e.message;
    return fallback;
  }

  // ============================================================
  // LOAD PROFILES FROM DATABASE
  // ============================================================

  /// [showLoader] false = silent refresh (list stays on screen; a snackbar is
  /// shown if the refresh fails).
  Future<bool> _loadProfiles({bool showLoader = true}) async {
    if (!mounted) return false;

    final seq = ++_loadSeq;

    if (showLoader) {
      setState(() {
        _isLoading = true;
        _hasError = false;
        _signedOut = false;
      });
    }

    try {
      final supabase = Supabase.instance.client;
      final user = supabase.auth.currentUser;

      if (user == null) {
        if (!mounted || seq != _loadSeq) return false;
        setState(() {
          _profiles = [];
          _signedOut = true;
          _hasError = false;
          _isLoading = false;
        });
        return false;
      }

      final currentRole = await SessionManager.getCurrentRole();

      final userRolesResponse = await supabase
          .from('user_roles')
          .select('''
            role_id,
            roles!inner (
              id,
              name,
              description
            ),
            status,
            created_at,
            updated_at
          ''')
          .eq('user_id', user.id);

      final profileResponse = await supabase
          .from('profiles')
          .select('''
            id,
            full_name,
            avatar_url,
            email,
            extra_data,
            is_active,
            is_blocked,
            created_at,
            updated_at
          ''')
          .eq('id', user.id)
          .maybeSingle();

      if (!mounted || seq != _loadSeq) return false;

      if (profileResponse == null) {
        debugPrint('⚠️ No profile found for user');
        setState(() {
          _profiles = [];
          _signedOut = false;
          _hasError = false;
          _isLoading = false;
        });
        return true;
      }

      final extraData = _asMap(profileResponse['extra_data']);
      final isProfileLevelStatus = extraData.containsKey('profile_status');

      final List<ProfileData> profileList = [];

      String profileLevelStatus = 'active';
      DateTime? profileDeletionDueDate;
      int profileGracePeriodDays = 90;

      if (isProfileLevelStatus) {
        final profileStatus = _asMap(extraData['profile_status']);
        profileLevelStatus = _asStr(profileStatus['status']) ?? 'active';

        if (profileLevelStatus == 'scheduled_for_deletion') {
          profileDeletionDueDate = _parseDate(
            profileStatus['deletion_due_date'],
          );
          profileGracePeriodDays =
              _asInt(profileStatus['grace_period_days']) ?? 90;
        }
      }

      // Display name: first non-empty value.
      final displayName =
          _asStr(profileResponse['full_name']) ??
          _asStr(extraData['full_name']) ??
          _asStr(user.email?.split('@').first) ??
          'User';

      final email = _asStr(profileResponse['email']) ?? user.email ?? '';
      final isBlocked = profileResponse['is_blocked'] == true;

      for (final roleEntry in userRolesResponse) {
        // 'roles' can come back as a Map or as a one-item List.
        final rawRole = roleEntry['roles'];
        final Map? role = rawRole is Map
            ? rawRole
            : (rawRole is List && rawRole.isNotEmpty && rawRole.first is Map
                  ? rawRole.first as Map
                  : null);
        if (role == null) continue;

        // Roles that were purged ('deleted') are not shown as cards.
        if (_asStr(roleEntry['status']) == 'deleted') continue;

        final roleName = _asStr(role['name']);
        if (roleName == null) continue;

        String roleStatus = _asStr(roleEntry['status']) ?? 'active';
        final roleKey = 'profile_$roleName';

        // The role's own status (user_roles) is used, unless the WHOLE
        // account is not active - then the account status wins.
        final accountLevelNotActive =
            isProfileLevelStatus && profileLevelStatus != 'active';

        if (accountLevelNotActive) {
          roleStatus = profileLevelStatus;
        }

        DateTime? deletionDueDate;
        DateTime? scheduledAt;
        int gracePeriodDays = 90;

        if (extraData.containsKey(roleKey)) {
          final roleData = _asMap(extraData[roleKey]);

          if (roleStatus == 'scheduled_for_deletion') {
            deletionDueDate = _parseDate(roleData['deletion_due_date']);
            scheduledAt = _parseDate(roleData['deletion_scheduled_at']);
            gracePeriodDays = _asInt(roleData['grace_period_days']) ?? 90;
          }
        }

        if (accountLevelNotActive &&
            profileLevelStatus == 'scheduled_for_deletion') {
          deletionDueDate = profileDeletionDueDate;
          gracePeriodDays = profileGracePeriodDays;
        }

        profileList.add(
          ProfileData(
            role: roleName,
            roleId: _asInt(roleEntry['role_id']) ?? 0,
            displayName: displayName,
            email: email,
            avatarUrl: _asStr(profileResponse['avatar_url']),
            status: roleStatus,
            isCurrent: roleName == currentRole,
            isActive: roleStatus == 'active',
            isBlocked: isBlocked,
            deletionDueDate: deletionDueDate,
            scheduledAt: scheduledAt,
            gracePeriodDays: gracePeriodDays,
            extraData: extraData,
            isProfileLevel: isProfileLevelStatus,
            profileLevelStatus: profileLevelStatus,
          ),
        );
      }

      debugPrint('📋 Loaded ${profileList.length} profiles');

      setState(() {
        _profiles = profileList;
        _signedOut = false;
        _hasError = false;
        _isLoading = false;
      });
      return true;
    } catch (e) {
      debugPrint('❌ Error loading profiles: $e');
      if (!mounted || seq != _loadSeq) return false;

      if (_profiles.isNotEmpty && !showLoader) {
        // keep what the user already sees
        setState(() => _isLoading = false);
        _snack(
          'Could not refresh your profiles. Please try again.',
          color: Colors.orange,
        );
      } else {
        setState(() {
          _hasError = true;
          _isLoading = false;
        });
      }
      return false;
    }
  }

  // ============================================================
  // STATUS UPDATES
  // ============================================================

  /// Reload profiles + app state after a successful change. A failure here
  /// does not turn a successful change into an error.
  Future<void> _afterChange() async {
    await _loadProfiles(showLoader: false);
    try {
      await appState.refreshState();
    } catch (e) {
      debugPrint('⚠️ appState.refreshState failed: $e');
    }
  }

  Future<void> _updateRoleStatus(ProfileData profile, String status) async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      debugPrint('📝 Updating role status: ${profile.role} -> $status');

      // The profile-level RPC is used only when the WHOLE account is
      // inactive / scheduled for deletion (restore). Normally only this
      // role is changed.
      final bool success;
      if (profile.accountLevelNotActive) {
        success = await SessionManager.updateProfileLevelStatus(
          email: profile.email,
          status: status,
          gracePeriodDays: 90,
        );
      } else {
        success = await SessionManager.updateRoleStatus(
          email: profile.email,
          role: profile.role,
          status: status,
          gracePeriodDays: 90,
        );
      }

      if (!success) {
        throw const _ProfileActionError(
          'Could not update this role. Please try again.',
        );
      }

      await _afterChange();

      _snack(
        _getStatusMessage(profile.role, status),
        color: status == 'active' ? Colors.green : Colors.orange,
      );
    } catch (e) {
      debugPrint('❌ Error updating status: $e');
      _snack(
        _friendly(e, 'Could not update this role. Please try again.'),
        color: Colors.red,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _updateProfileLevelStatus(
    ProfileData profile,
    String status,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);

    try {
      debugPrint('📝 Updating profile level status: $status');

      final success = await SessionManager.updateProfileLevelStatus(
        email: profile.email,
        status: status,
        gracePeriodDays: 90,
      );

      if (!success) {
        throw const _ProfileActionError(
          'Could not update your profile. Please try again.',
        );
      }

      await _afterChange();

      _snack(
        _getProfileStatusMessage(status),
        color: status == 'active' ? Colors.green : Colors.orange,
      );
    } catch (e) {
      debugPrint('❌ Error updating profile level status: $e');
      _snack(
        _friendly(e, 'Could not update your profile. Please try again.'),
        color: Colors.red,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ============================================================
  // DIALOG HELPERS
  // ============================================================

  Widget _iconNotice(IconData icon, Color color, String text) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: context.bodySmall.copyWith(color: color)),
          ),
        ],
      ),
    );
  }

  /// Generic confirm dialog. Returns true only when the user confirmed AND the
  /// screen is still alive.
  Future<bool> _confirm({
    required String title,
    required List<Widget> content,
    required String confirmLabel,
    required Color confirmColor,
    Color? confirmForeground,
  }) async {
    if (!mounted) return false;

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: dialogContext.backgroundColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          title,
          style: dialogContext.titleLarge.copyWith(
            color: dialogContext.textColor,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: content,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: confirmColor,
              foregroundColor: confirmForeground ?? Colors.white,
            ),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );

    return result == true && mounted;
  }

  Widget _dialogText(String text) {
    return Text(
      text,
      style: context.bodyMedium.copyWith(color: context.textColor),
    );
  }

  // ============================================================
  // PROFILE LEVEL ACTIONS
  // ============================================================

  Future<void> _deactivateCompleteProfile(ProfileData profile) async {
    if (_busy) return;
    final ok = await _confirm(
      title: 'Deactivate Complete Profile?',
      content: [
        _dialogText('Are you sure you want to deactivate your entire profile?'),
        const SizedBox(height: 12),
        _iconNotice(
          Icons.info_outline,
          Colors.orange,
          'All your roles will be deactivated. You can reactivate anytime.',
        ),
      ],
      confirmLabel: 'Deactivate All',
      confirmColor: Colors.orange,
    );
    if (ok) await _updateProfileLevelStatus(profile, 'inactive');
  }

  Future<void> _reactivateCompleteProfile(ProfileData profile) async {
    if (_busy) return;
    final ok = await _confirm(
      title: 'Reactivate Complete Profile?',
      content: [
        _dialogText('Your entire profile will be reactivated immediately.'),
      ],
      confirmLabel: 'Reactivate All',
      confirmColor: Colors.green,
    );
    if (ok) await _updateProfileLevelStatus(profile, 'active');
  }

  // ============================================================
  // ROLE ACTIONS
  // ============================================================

  Future<void> _switchProfile(ProfileData profile) async {
    if (_busy) return;
    final roleName = _getRoleDisplayName(profile.role);

    final ok = await _confirm(
      title: 'Switch to $roleName?',
      content: [_dialogText('You are switching to your $roleName profile.')],
      confirmLabel: 'Switch',
      confirmColor: AppTheme.primary,
    );
    if (!ok) return;

    setState(() => _busy = true);

    try {
      await SessionManager.updateUserRole(profile.role);

      final supabase = Supabase.instance.client;
      final user = supabase.auth.currentUser;
      if (user != null) {
        await supabase.auth.updateUser(
          UserAttributes(
            data: {...?user.userMetadata, 'current_role': profile.role},
          ),
        );
      }

      try {
        await appState.refreshState();
      } catch (e) {
        debugPrint('⚠️ appState.refreshState failed: $e');
      }

      if (!mounted) return;

      _snack('Switched to $roleName profile', color: Colors.green);
      await _loadProfiles(showLoader: false);
      _navigateToDashboard(profile.role);
    } catch (e) {
      debugPrint('❌ Error switching profile: $e');
      _snack('Could not switch profile. Please try again.', color: Colors.red);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deactivateProfile(ProfileData profile) async {
    if (_busy) return;
    final ok = await _confirm(
      title: 'Deactivate Role?',
      content: [
        _dialogText(
          'Are you sure you want to deactivate your ${_getRoleDisplayName(profile.role)} role?',
        ),
        const SizedBox(height: 12),
        _iconNotice(
          Icons.info_outline,
          Colors.orange,
          'You can reactivate this role anytime from settings.',
        ),
      ],
      confirmLabel: 'Deactivate',
      confirmColor: Colors.orange,
    );
    if (ok) await _updateRoleStatus(profile, 'inactive');
  }

  Future<void> _scheduleDeletion(ProfileData profile) async {
    if (_busy) return;
    final ok = await _confirm(
      title: 'Delete Role?',
      content: [
        _dialogText(
          'Are you sure you want to delete your ${_getRoleDisplayName(profile.role)} role?',
        ),
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.blue.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.withValues(alpha: 0.2)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '📌 What happens next?',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: context.textColor,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '• Your role will be deactivated immediately\n'
                '• You have 90 days to reactivate it\n'
                '• After 90 days, it will be permanently deleted\n'
                '• Your other roles will not be affected',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: context.textColor,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _iconNotice(
          Icons.restore,
          Colors.green,
          'You can restore this role at any time within 90 days by logging in or clicking "Reactivate".',
        ),
      ],
      confirmLabel: 'Schedule Deletion',
      confirmColor: Colors.red,
    );
    if (ok) await _updateRoleStatus(profile, 'scheduled_for_deletion');
  }

  Future<void> _reactivateProfile(ProfileData profile) async {
    if (_busy) return;
    final ok = await _confirm(
      title: 'Reactivate ${_getRoleDisplayName(profile.role)}?',
      content: [_dialogText('Your role will be reactivated immediately.')],
      confirmLabel: 'Reactivate',
      confirmColor: Colors.green,
    );
    if (ok) await _updateRoleStatus(profile, 'active');
  }

  Future<void> _cancelDeletion(ProfileData profile) async {
    if (_busy) return;
    final ok = await _confirm(
      title: 'Cancel Deletion?',
      content: [
        _dialogText('Your role will be reactivated and will not be deleted.'),
      ],
      confirmLabel: 'Cancel Deletion',
      confirmColor: Colors.green,
    );
    if (ok) await _updateRoleStatus(profile, 'active');
  }

  // ============================================================
  // NAVIGATION
  // ============================================================

  void _navigateToDashboard(String role) {
    if (!mounted) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      switch (role) {
        case 'owner':
          context.go('/owner');
          break;
        case 'barber':
          context.go('/barber');
          break;
        case 'customer':
          context.go('/customer');
          break;
        default:
          context.go('/');
      }
    });
  }

  // ============================================================
  // HELPER METHODS
  // ============================================================

  String _getStatusMessage(String role, String status) {
    final roleName = _getRoleDisplayName(role);
    switch (status) {
      case 'active':
        return '$roleName role reactivated successfully';
      case 'inactive':
        return '$roleName role deactivated';
      case 'scheduled_for_deletion':
        return '$roleName role will be deleted in 90 days';
      default:
        return 'Role updated';
    }
  }

  String _getProfileStatusMessage(String status) {
    switch (status) {
      case 'active':
        return '✅ Profile reactivated successfully';
      case 'inactive':
        return '⏸️ Profile deactivated';
      case 'scheduled_for_deletion':
        return '🗑️ Profile will be deleted in 90 days';
      default:
        return 'Profile updated';
    }
  }

  String _getDeletionStatusText(DateTime? dueDate) {
    if (dueDate == null) return 'Deletion date not available';

    final remaining = dueDate.difference(DateTime.now());

    if (remaining.inDays >= 1) {
      final d = remaining.inDays;
      return 'Will be permanently deleted in $d ${d == 1 ? 'day' : 'days'}';
    } else if (remaining.inSeconds > 0) {
      return 'Will be permanently deleted in less than a day';
    }
    return 'Pending deletion...';
  }

  IconData _getRoleIcon(String role) {
    switch (role) {
      case 'owner':
        return Icons.work_outline;
      case 'barber':
        return Icons.content_cut;
      case 'customer':
        return Icons.person_outline;
      default:
        return Icons.error_outline;
    }
  }

  Color _getRoleColor(String role) {
    switch (role) {
      case 'owner':
        return Colors.blue;
      case 'barber':
        return Colors.orange;
      case 'customer':
        return Colors.green;
      default:
        return Colors.grey;
    }
  }

  String _getRoleDisplayName(String role) {
    switch (role) {
      case 'owner':
        return 'Business Owner';
      case 'barber':
        return 'Employee';
      case 'customer':
        return 'Customer';
      default:
        return role;
    }
  }

  /// 'some_status' -> 'Some status'
  String _prettyStatus(String s) {
    final t = s.replaceAll('_', ' ').trim();
    if (t.isEmpty) return 'Unknown';
    return t[0].toUpperCase() + t.substring(1);
  }

  String _initial(String name) {
    final n = name.trim();
    if (n.isEmpty) return 'U';
    return String.fromCharCode(n.runes.first).toUpperCase();
  }

  // ============================================================
  // UI BUILDERS
  // ============================================================

  Widget _buildActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onPressed,
  }) {
    final isDark = context.isDarkMode;

    return ElevatedButton.icon(
      // disabled while another action is running (no double taps)
      onPressed: _busy ? null : onPressed,
      icon: Icon(icon, size: 18),
      label: Text(
        label,
        style: TextStyle(color: isDark ? Colors.white : color),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: isDark
            ? color.withValues(alpha: 0.15)
            : color.withValues(alpha: 0.1),
        foregroundColor: isDark ? Colors.white : color,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: isDark
                ? color.withValues(alpha: 0.4)
                : color.withValues(alpha: 0.3),
          ),
        ),
        textStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: isDark ? Colors.white : color,
        ),
      ),
    );
  }

  Widget _buildAvatar(ProfileData profile) {
    final color = _getRoleColor(profile.role);
    final url = profile.avatarUrl?.trim();

    final letter = Center(
      child: Text(
        _initial(profile.displayName),
        style: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );

    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.1),
      ),
      child: (url == null || url.isEmpty)
          ? letter
          : ClipOval(
              child: Image.network(
                url,
                width: 56,
                height: 56,
                fit: BoxFit.cover,
                // A broken image falls back to the first letter
                errorBuilder: (_, _, _) => letter,
              ),
            ),
    );
  }

  Widget _buildProfileCard(ProfileData profile) {
    final isDark = context.isDarkMode;
    final isCurrent = profile.isCurrent;
    final isActive = profile.isActive;
    final isScheduledForDeletion = profile.status == 'scheduled_for_deletion';
    final isInactive = profile.status == 'inactive';
    final isBlocked = profile.isBlocked;
    final isProfileLevel = profile.isProfileLevel;

    // true only when the WHOLE account is not active
    final accountNotActive = profile.accountLevelNotActive;

    // A scheduled deletion can be cancelled while the due date is in the
    // future (or unknown).
    final due = profile.deletionDueDate;
    final canRestoreScheduled =
        isScheduledForDeletion &&
        !isBlocked &&
        (due == null || due.isAfter(DateTime.now()));

    Color statusColor;
    String statusText;
    IconData statusIcon;

    if (isBlocked) {
      statusColor = Colors.red;
      statusText = 'Blocked';
      statusIcon = Icons.block;
    } else if (isActive) {
      statusColor = Colors.green;
      statusText = 'Active';
      statusIcon = Icons.check_circle_outline;
    } else if (isScheduledForDeletion) {
      statusColor = Colors.orange;
      statusText = 'Scheduled for Deletion';
      statusIcon = Icons.schedule;
    } else if (isInactive) {
      statusColor = Colors.grey;
      statusText = 'Inactive';
      statusIcon = Icons.pause_circle_outline;
    } else {
      statusColor = Colors.red;
      statusText = _prettyStatus(profile.status);
      statusIcon = Icons.error_outline;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: isCurrent
            ? BorderSide(color: AppTheme.primary, width: 2)
            : BorderSide.none,
      ),
      elevation: isCurrent ? 4 : 2,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header Row
            Row(
              children: [
                _buildAvatar(profile),
                const SizedBox(width: 16),
                // Name and Role
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              profile.displayName,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (isCurrent)
                            Container(
                              margin: const EdgeInsets.only(left: 8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.primary,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Text(
                                'Current',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        alignment: WrapAlignment.start,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // Role icon and name
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _getRoleIcon(profile.role),
                                size: 14,
                                color: _getRoleColor(profile.role),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _getRoleDisplayName(profile.role),
                                style: TextStyle(
                                  fontSize: 14,
                                  color: _getRoleColor(profile.role),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          // Status badge
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: statusColor.withValues(alpha: 0.3),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(statusIcon, size: 12, color: statusColor),
                                const SizedBox(width: 4),
                                Text(
                                  statusText,
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: statusColor,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Only when the whole account is not active
                          if (accountNotActive)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.purple.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: Colors.purple.withValues(alpha: 0.2),
                                ),
                              ),
                              child: Text(
                                'Profile Level',
                                style: TextStyle(
                                  fontSize: 9,
                                  color: isDark
                                      ? Colors.purple[300]
                                      : Colors.purple,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        profile.email,
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.white60 : Colors.grey[500],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Status Info
            if (isScheduledForDeletion) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.orange.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.timer_outlined,
                      size: 18,
                      color: Colors.orange[700],
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            accountNotActive
                                ? 'Complete profile scheduled for deletion'
                                : 'Role scheduled for deletion',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Colors.orange[700],
                            ),
                          ),
                          Text(
                            _getDeletionStatusText(due),
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.orange[600],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (isInactive) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.grey[800]
                      : Colors.grey.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark
                        ? Colors.grey[700]!
                        : Colors.grey.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 18,
                      color: isDark ? Colors.white60 : Colors.grey[600],
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        accountNotActive
                            ? 'Complete profile is inactive. You can reactivate it anytime.'
                            : 'This role is inactive. You can reactivate it anytime.',
                        style: TextStyle(
                          fontSize: 13,
                          color: isDark ? Colors.white60 : Colors.grey,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 16),

            // Action Buttons
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.start,
              children: [
                if (!isCurrent && isActive && !isBlocked)
                  _buildActionButton(
                    icon: Icons.swap_horiz,
                    label: 'Switch',
                    color: Colors.blue,
                    onPressed: () => _switchProfile(profile),
                  ),

                if (isInactive && !isBlocked)
                  _buildActionButton(
                    icon: Icons.restore,
                    label: 'Reactivate',
                    color: Colors.green,
                    onPressed: () => _reactivateProfile(profile),
                  ),

                if (canRestoreScheduled)
                  _buildActionButton(
                    icon: Icons.restore,
                    label: 'Reactivate',
                    color: Colors.green,
                    onPressed: () => _reactivateProfile(profile),
                  ),

                if (isActive && !isCurrent && !isBlocked)
                  _buildActionButton(
                    icon: Icons.pause_circle_outline,
                    label: 'Deactivate',
                    color: Colors.orange,
                    onPressed: () => _deactivateProfile(profile),
                  ),

                if ((isActive || isInactive) && !isCurrent && !isBlocked)
                  _buildActionButton(
                    icon: Icons.delete_outline,
                    label: 'Delete Role',
                    color: Colors.red,
                    onPressed: () => _scheduleDeletion(profile),
                  ),

                if (canRestoreScheduled)
                  _buildActionButton(
                    icon: Icons.cancel_outlined,
                    label: 'Cancel Deletion',
                    color: Colors.grey,
                    onPressed: () => _cancelDeletion(profile),
                  ),

                if (isProfileLevel) ...[
                  // "Deactivate All" - while the account is active
                  if (isActive && !accountNotActive && !isBlocked)
                    _buildActionButton(
                      icon: Icons.pause_circle_filled,
                      label: 'Deactivate All',
                      color: Colors.deepOrange,
                      onPressed: () => _deactivateCompleteProfile(profile),
                    ),

                  // "Reactivate All" - only when the WHOLE account is
                  // inactive / scheduled for deletion
                  if (accountNotActive && !isBlocked)
                    _buildActionButton(
                      icon: Icons.restore,
                      label: 'Reactivate All',
                      color: Colors.green,
                      onPressed: () => _reactivateCompleteProfile(profile),
                    ),
                ],
              ],
            ),

            if (isProfileLevel && !accountNotActive) ...[
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  'Want to delete your entire account? Go to Settings → Delete Account.',
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? Colors.white70 : Colors.grey[500],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ============================================================
  // BUILD METHOD - WITH WEB FRAME
  // ============================================================

  /// Centered message that stays scrollable (pull-to-refresh friendly, no
  /// overflow on small screens).
  Widget _centeredMessage({
    required IconData icon,
    required String text,
    Widget? action,
  }) {
    final isDark = context.isDarkMode;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : 0,
            ),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 64,
                      color: isDark ? Colors.white70 : Colors.grey,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      text,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        color: isDark ? Colors.white70 : Colors.grey,
                      ),
                    ),
                    if (action != null) ...[const SizedBox(height: 20), action],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    Widget body;
    if (_isLoading) {
      body = Center(child: CircularProgressIndicator(color: AppTheme.primary));
    } else if (_hasError) {
      body = _centeredMessage(
        icon: Icons.error_outline,
        text:
            'Could not load your profiles.\nPlease check your connection and try again.',
        action: ElevatedButton(
          onPressed: () => _loadProfiles(),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.primary,
            foregroundColor: Colors.white,
          ),
          child: const Text('Try Again'),
        ),
      );
    } else if (_signedOut) {
      body = _centeredMessage(
        icon: Icons.lock_outline,
        text: 'Please sign in to manage your profiles.',
      );
    } else if (_profiles.isEmpty) {
      body = _centeredMessage(
        icon: Icons.person_off_outlined,
        text: 'No profiles found',
      );
    } else {
      body = isWeb ? _buildWebLayout() : _buildMobileLayout();
    }

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        title: const Text(
          'Profile Management',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: isWeb,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
          tooltip: 'Back',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh, color: Colors.white),
            tooltip: 'Refresh',
            onPressed: (_isLoading || _busy) ? null : () => _loadProfiles(),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Shown while a status change / switch is running
            if (_busy) const LinearProgressIndicator(minHeight: 3),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  // WEB LAYOUT - Centered with Scrollbar
  Widget _buildWebLayout() {
    final isDark = context.isDarkMode;

    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 800),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? Colors.grey[800]! : Colors.grey[200]!,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.05),
              blurRadius: 20,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: Scrollbar(
            controller: _scrollController,
            thumbVisibility: true,
            trackVisibility: true,
            thickness: 8.0,
            radius: const Radius.circular(10),
            scrollbarOrientation: ScrollbarOrientation.right,
            child: SingleChildScrollView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(24),
              child: _buildContent(),
            ),
          ),
        ),
      ),
    );
  }

  // MOBILE LAYOUT (pull to refresh keeps the list on screen)
  Widget _buildMobileLayout() {
    return RefreshIndicator(
      onRefresh: () async {
        await _loadProfiles(showLoader: false);
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: _buildContent(),
      ),
    );
  }

  Widget _buildContent() {
    return Column(
      children: [
        ..._profiles.map((profile) => _buildProfileCard(profile)),
        const SizedBox(height: 20),
      ],
    );
  }
}

// ============================================================
// PROFILE DATA MODEL
// ============================================================
class ProfileData {
  final String role;
  final int roleId;
  final String displayName;
  final String email;
  final String? avatarUrl;
  final String status;
  final bool isCurrent;
  final bool isActive;
  final bool isBlocked;
  final DateTime? deletionDueDate;
  final DateTime? scheduledAt;
  final int gracePeriodDays;
  final Map<String, dynamic> extraData;
  final bool isProfileLevel;
  final String? profileLevelStatus;

  ProfileData({
    required this.role,
    required this.roleId,
    required this.displayName,
    required this.email,
    this.avatarUrl,
    required this.status,
    required this.isCurrent,
    this.isActive = false,
    this.isBlocked = false,
    this.deletionDueDate,
    this.scheduledAt,
    this.gracePeriodDays = 90,
    this.extraData = const {},
    this.isProfileLevel = false,
    this.profileLevelStatus,
  });

  /// true only when the WHOLE account (profile_status) is inactive /
  /// scheduled_for_deletion. When profile_status is 'active' this is false
  /// and role actions affect only that role.
  bool get accountLevelNotActive =>
      isProfileLevel &&
      profileLevelStatus != null &&
      profileLevelStatus != 'active';
}
