import 'dart:async';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_application_1/config/environment_manager.dart';
import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/alertBox/show_custom_alert.dart';
import 'package:flutter_application_1/services/google_sign_in_service.dart';
import 'package:flutter_application_1/services/session_manager.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/utils/legal_links.dart';
import 'package:flutter_facebook_auth/flutter_facebook_auth.dart';
import 'package:flutter_svg/svg.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_application_1/alertBox/simple_toast.dart';
import 'package:flutter_application_1/utils/app_version.dart';

final supabase = Supabase.instance.client;
final GoogleSignInService _googleSignInService = GoogleSignInService();

enum _OAuthAttemptResult { success, cancelled, failed }

// ============================================================
// MOBILE APP DOWNLOAD LINKS  -> paste your real links here later
//   (use the same links as in the sign-in screen)
//   Android e.g. https://play.google.com/store/apps/details?id=your.app.id
//   iOS     e.g. https://apps.apple.com/app/id1234567890
// While a link is empty, the button shows a "coming soon" message.
// ============================================================
const String _kAndroidAppUrl = '';
const String _kIosAppUrl = '';

// ============================================================
// HELP & COMMUNITY LINKS  -> paste your real links here later
//   YouTube channel (watch videos) / Facebook page
// While a link is empty, the button shows a "coming soon" message.
// ============================================================
const String _kYoutubeUrl = '';
const String _kFacebookPageUrl = '';

class ContinueScreen extends StatefulWidget {
  const ContinueScreen({super.key});

  @override
  State<ContinueScreen> createState() => _ContinueScreenState();
}

class _ContinueScreenState extends State<ContinueScreen> {
  final EnvironmentManager _env = EnvironmentManager();
  final FacebookAuth _facebookAuth = FacebookAuth.instance;
  List<Map<String, dynamic>> profiles = [];
  bool _loading = true;
  String? _selectedEmail;
  final Map<String, bool> _profileLoadingStates = {};
  bool _isGoogleImageRateLimited = false;
  DateTime? _lastGoogleImageError;
  bool _selectionMode = false;
  final Set<String> _selectedProfiles = {};
  int _selectedCount = 0;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _profileLoadingStates.clear();
    _loadProfiles();
    _checkCompliance();
    unawaited(_initGoogleSdk());
  }

  Future<void> _initGoogleSdk() async {
    try {
      await _googleSignInService.initialize();
    } catch (e) {
      debugPrint('⚠️ Google SDK init failed: $e');
    }
  }

  String _getDisplayName(Map<String, dynamic> profile) {
    final email = profile['email'] as String? ?? 'User';

    if (profile['full_name'] != null &&
        profile['full_name'].toString().isNotEmpty) {
      return profile['full_name'].toString();
    }

    if (profile['name'] != null && profile['name'].toString().isNotEmpty) {
      return profile['name'].toString();
    }

    if (profile['extra_data'] is Map) {
      final extraData = Map<String, dynamic>.from(profile['extra_data'] as Map);
      if (extraData['full_name'] != null &&
          extraData['full_name'].toString().isNotEmpty) {
        return extraData['full_name'].toString();
      }
      if (extraData['company_name'] != null &&
          extraData['company_name'].toString().isNotEmpty) {
        return extraData['company_name'].toString();
      }
      if (extraData['name'] != null &&
          extraData['name'].toString().isNotEmpty) {
        return extraData['name'].toString();
      }
    }

    if (profile['user_metadata'] is Map) {
      final metadata = Map<String, dynamic>.from(profile['user_metadata'] as Map);
      if (metadata['full_name'] != null &&
          metadata['full_name'].toString().isNotEmpty) {
        return metadata['full_name'].toString();
      }
      if (metadata['name'] != null && metadata['name'].toString().isNotEmpty) {
        return metadata['name'].toString();
      }
    }

    return email.split('@').first;
  }

  bool _hasValidSession() {
    try {
      final session = supabase.auth.currentSession;
      if (session == null) return false;

      if (session.expiresAt != null) {
        // ✅ FIX: Session.expiresAt is Unix SECONDS - needs * 1000 for
        // fromMillisecondsSinceEpoch (it used to give a 1970 date, so
        // _hasValidSession() was always false and the DB role/status
        // checks below were silently skipped).
        final expiryTime = DateTime.fromMillisecondsSinceEpoch(
          session.expiresAt! * 1000,
        );
        return DateTime.now().isBefore(expiryTime);
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  Future<bool> _hasActiveRoles(String email, List<String> roles) async {
    try {
      if (roles.isEmpty) return false;

      final availableProfiles = await SessionManager.getAvailableProfiles();
      debugPrint(
        '📊 Available profiles: ${availableProfiles.length}',
      );

      for (String role in roles) {
        final exists = availableProfiles.any(
          (p) => p['email'] == email && p['role'] == role,
        );
        if (exists) {
          debugPrint('✅ Role $role found in available profiles');
          return true;
        }
      }

      final allProfiles = await SessionManager.getProfiles();
      for (var profile in allProfiles) {
        if (profile['email'] == email) {
          final profileRoles = profile['roles'] as List? ?? [];
          if (profileRoles.isNotEmpty) {
            debugPrint('✅ Profile has roles in SessionManager: $profileRoles');
            return true;
          }
        }
      }

      final currentUser = supabase.auth.currentUser;
      final session = supabase.auth.currentSession;

      if (currentUser != null && session != null) {
        bool sessionValid = true;
        if (session.expiresAt != null) {
          final expiryTime = DateTime.fromMillisecondsSinceEpoch(
            session.expiresAt! * 1000,
          );
          sessionValid = DateTime.now().isBefore(expiryTime);
        }

        if (sessionValid) {
          debugPrint('🔄 Valid session found, checking DB for roles...');
          int activeCount = 0;
          for (String role in roles) {
            try {
              final response = await supabase.rpc(
                'get_role_status',
                params: {'p_user_id': currentUser.id, 'p_role': role},
              );

              if (response != null) {
                final status = response['status'] as String? ?? 'active';
                debugPrint('📊 Role $role status from DB: $status');
                if (status == 'active' || status == 'scheduled_for_deletion') {
                  activeCount++;
                }
              }
            } catch (e) {
              debugPrint('⚠️ Error checking role $role in DB: $e');
              activeCount++;
            }
          }
          return activeCount > 0;
        } else {
          debugPrint('⏭️ Session expired, skipping DB check');
        }
      } else {
        debugPrint('⏭️ No valid session, skipping DB check');
      }

      debugPrint('⚠️ No active roles found for $email');
      return false;
    } catch (e) {
      debugPrint('❌ Error checking active roles: $e');
      return true;
    }
  }

  Future<Map<String, dynamic>?> _getProfileStatus(
    String email,
    String role,
  ) async {
    try {
      final availableProfiles = await SessionManager.getAvailableProfiles();

      Map<String, dynamic>? cachedProfile = availableProfiles.firstWhere(
        (p) => p['email'] == email && p['role'] == role,
        orElse: () => {},
      );

      if (cachedProfile.isNotEmpty) {
        final status = cachedProfile['status'] as String? ?? 'active';

        if (status != 'active') {
          final currentUser = supabase.auth.currentUser;
          final session = supabase.auth.currentSession;

          if (currentUser != null && session != null) {
            bool sessionValid = true;
            if (session.expiresAt != null) {
              final expiryTime = DateTime.fromMillisecondsSinceEpoch(
                session.expiresAt! * 1000,
              );
              sessionValid = DateTime.now().isBefore(expiryTime);
            }

            if (sessionValid) {
              debugPrint(
                '🔄 Valid session found, checking DB for latest status...',
              );
              try {
                final response = await supabase.rpc(
                  'get_role_status',
                  params: {'p_user_id': currentUser.id, 'p_role': role},
                );

                if (response != null) {
                  debugPrint('✅ Got latest status from DB: $response');
                  return response as Map<String, dynamic>?;
                }
              } catch (e) {
                debugPrint('⚠️ RPC failed, using cached status: $e');
              }
            } else {
              debugPrint('⏭️ Session expired, using cached status');
            }
          } else {
            debugPrint('⏭️ No valid session, using cached status');
          }
        }

        return {
          'status': status,
          'days_remaining': cachedProfile['days_remaining'],
          'deletion_due_date': cachedProfile['deletion_due_date'],
          'source': 'cache',
        };
      }

      final allProfiles = await SessionManager.getProfiles();
      for (var profile in allProfiles) {
        if (profile['email'] == email) {
          final extraData =
              profile['extra_data'] as Map<String, dynamic>? ?? {};
          final roleKey = 'profile_$role';

          if (extraData.containsKey(roleKey)) {
            final roleData = extraData[roleKey] as Map<String, dynamic>? ?? {};
            final status = roleData['status'] as String? ?? 'active';

            return {
              'status': status,
              'days_remaining': roleData['days_remaining'],
              'deletion_due_date': roleData['deletion_due_date'],
              'source': 'extra_data',
            };
          }
        }
      }

      final currentUser = supabase.auth.currentUser;
      final session = supabase.auth.currentSession;

      if (currentUser != null && session != null) {
        bool sessionValid = true;
        if (session.expiresAt != null) {
          final expiryTime = DateTime.fromMillisecondsSinceEpoch(
            session.expiresAt! * 1000,
          );
          sessionValid = DateTime.now().isBefore(expiryTime);
        }

        if (sessionValid) {
          debugPrint('🔄 Checking DB for status (not found in cache)...');
          try {
            final response = await supabase.rpc(
              'get_role_status',
              params: {'p_user_id': currentUser.id, 'p_role': role},
            );

            if (response != null) {
              debugPrint('✅ Got status from DB: $response');
              return response as Map<String, dynamic>?;
            }
          } catch (e) {
            debugPrint('⚠️ RPC failed: $e');
          }
        }
      }
      return {'status': 'active', 'source': 'fallback'};
    } catch (e) {
      debugPrint('⚠️ Error getting profile status: $e');
      return {'status': 'active', 'source': 'error_fallback'};
    }
  }

  Future<void> _loadProfiles() async {
    final seq = ++_loadSeq;
    try {
      if (mounted) setState(() => _loading = true);

      await SessionManager.forceSyncAvailableProfiles();

      final bool hasValidSession = _hasValidSession();

      final allProfiles = await SessionManager.getProfiles();
      final availableProfiles = await SessionManager.getAvailableProfiles();

      final Map<String, String> photoMap = {};
      for (var profile in availableProfiles) {
        final email = profile['email'] as String?;
        final role = profile['role'] as String?;
        final photo = profile['photo'] as String?;
        if (email != null &&
            role != null &&
            photo != null &&
            photo.isNotEmpty) {
          final key = '$email-$role';
          photoMap[key] = photo;
          debugPrint('📸 Photo map entry added');
        }
        if (email != null && photo != null && photo.isNotEmpty) {
          photoMap[email] = photo;
        }
      }

      final Map<String, String> savedPhotoMap = {};
      for (var profile in allProfiles) {
        final email = profile['email'] as String?;
        final photo = profile['photo'] as String?;
        if (email != null && photo != null && photo.isNotEmpty) {
          savedPhotoMap[email] = photo;
          debugPrint('📸 Saved photo map entry added');
        }
      }

      if (allProfiles.isEmpty) {
        debugPrint('⚠️ No profiles found');
        if (!mounted || seq != _loadSeq) return;
        setState(() {
          profiles = [];
          _loading = false;
        });
        return;
      }

      final List<Map<String, dynamic>> expandedProfiles = [];

      for (var profile in allProfiles.where((p) => p['rememberMe'] == true)) {
        final dynamic rolesDynamic = profile['roles'];
        final List<String> roles = rolesDynamic is List
            ? rolesDynamic.map((e) => e.toString()).toList()
            : [];

        final email = profile['email'] as String? ?? 'unknown';
        final profileLastLogin = profile['lastLogin'] as String?;

        final displayName = _getDisplayName(profile);
        profile['display_name'] = displayName;

        // ═══════════════════════════════════════════════════════════
        // 🔥 FIX: Roles empty කියලා profile එකම skip කරන්නේ නෑ.
        // Previously: `continue` දාලා profile එකම expandedProfiles
        // list එකට add වෙන්නෙම නැති නිසා, "role select කරලා නැති"
        // (reg flow එක complete කරලා නැති) user කෙනෙක්ගේ profile එකම
        // Continue screen එකේ පේන්නෙම නෑ - "No Saved Profiles"
        // කියලා පෙන්නනවා, ඒත් SharedPreferences එකේ profile එකම
        // තියෙනවා.
        //
        // Fix: role-less profile එකක් විදිහටම (empty roles: [])
        // list එකට add කරනවා. _buildProfileCard() එකේදී මේකට
        // special UI badge එකක් (roles-select-ම කරලා නෑ) පෙන්නනවා,
        // සහ _handleProfileLogin() එකේදී login success උනාට පස්සේ
        // verify-email/reg screen එකට redirect කරනවා.
        // ═══════════════════════════════════════════════════════════
        if (roles.isEmpty) {
          debugPrint(
            '  → Profile has NO roles (registration incomplete): $email - adding as role-less card',
          );

          final newProfile = Map<String, dynamic>.from(profile);
          newProfile['lastLogin'] = profileLastLogin;
          newProfile['display_name'] = displayName;
          newProfile['roles'] = <String>[];

          String? syncedPhoto = photoMap[email];
          if (syncedPhoto == null || syncedPhoto.isEmpty) {
            syncedPhoto = savedPhotoMap[email];
          }
          if (syncedPhoto == null || syncedPhoto.isEmpty) {
            syncedPhoto = newProfile['photo'] as String?;
          }
          if (syncedPhoto != null && syncedPhoto.isNotEmpty) {
            newProfile['photo'] = syncedPhoto;
          }

          // Role නැති නිසා DB role-status check කරන්න දෙයක් නෑ -
          // status එකම 'active' විදිහටම තියාගන්නවා, card එකේ
          // "Complete Registration" badge එකෙන් වෙනස කියනවා.
          newProfile['status'] = 'active';

          expandedProfiles.add(newProfile);
          continue;
        }

        bool hasActiveRoles = true;
        if (hasValidSession) {
          try {
            hasActiveRoles = await _hasActiveRoles(email, roles);
          } catch (e) {
            debugPrint('⚠️ _hasActiveRoles error for $email: $e');
            hasActiveRoles = true;
          }
        } else {
          debugPrint(
            '⏭️ Skipping _hasActiveRoles (no valid session) for $email',
          );
        }

        if (!hasActiveRoles) {
          debugPrint('  → Skipping profile with no active roles: $email');
          continue;
        }

        debugPrint('  → Profile has active roles: $roles');

        if (roles.length == 1) {
          final newProfile = Map<String, dynamic>.from(profile);
          newProfile['lastLogin'] = profileLastLogin;
          newProfile['display_name'] = displayName;
          newProfile['roles'] = [roles.first];

          String? syncedPhoto = photoMap[email];
          if (syncedPhoto == null || syncedPhoto.isEmpty) {
            syncedPhoto = savedPhotoMap[email];
          }
          if (syncedPhoto == null || syncedPhoto.isEmpty) {
            syncedPhoto = newProfile['photo'] as String?;
          }

          if (syncedPhoto != null && syncedPhoto.isNotEmpty) {
            newProfile['photo'] = syncedPhoto;
            debugPrint('📸 Using synced photo');
          }

          Map<String, dynamic>? statusInfo;
          if (hasValidSession) {
            try {
              statusInfo = await _getProfileStatus(email, roles.first);
            } catch (e) {
              debugPrint('⚠️ _getProfileStatus error for $email: $e');
              statusInfo = {'status': 'active'};
            }
          } else {
            debugPrint(
              '⏭️ Skipping _getProfileStatus (no valid session) for $email',
            );
            statusInfo = {'status': 'active'};
          }

          if (statusInfo != null) {
            newProfile['status'] = statusInfo['status'] ?? 'active';
            newProfile['days_remaining'] = statusInfo['days_remaining'];
            newProfile['deletion_due_date'] = statusInfo['deletion_due_date'];
          } else {
            newProfile['status'] = 'active';
          }

          expandedProfiles.add(newProfile);
          debugPrint(
            '  → Added profile with single role: ${roles.first}, name: $displayName, status: ${newProfile['status']}, photo: ${newProfile['photo']}',
          );
        } else {
          debugPrint('  → Splitting into ${roles.length} profiles');

          for (var role in roles) {
            final roleProfile = Map<String, dynamic>.from(profile);
            roleProfile['roles'] = [role];
            roleProfile['lastLogin'] = profileLastLogin;
            roleProfile['display_name'] = displayName;

            String? syncedPhoto = photoMap[email];
            if (syncedPhoto == null || syncedPhoto.isEmpty) {
              syncedPhoto = savedPhotoMap[email];
            }
            if (syncedPhoto == null || syncedPhoto.isEmpty) {
              syncedPhoto = roleProfile['photo'] as String?;
            }

            if (syncedPhoto != null && syncedPhoto.isNotEmpty) {
              roleProfile['photo'] = syncedPhoto;
              debugPrint('📸 Using synced photo for $role');
            }

            Map<String, dynamic>? statusInfo;
            if (hasValidSession) {
              try {
                statusInfo = await _getProfileStatus(email, role);
              } catch (e) {
                debugPrint('⚠️ _getProfileStatus error for $email - $role: $e');
                statusInfo = {'status': 'active'};
              }
            } else {
              statusInfo = {'status': 'active'};
            }

            if (statusInfo != null) {
              roleProfile['status'] = statusInfo['status'] ?? 'active';
              roleProfile['days_remaining'] = statusInfo['days_remaining'];
              roleProfile['deletion_due_date'] =
                  statusInfo['deletion_due_date'];
            } else {
              roleProfile['status'] = 'active';
            }

            expandedProfiles.add(roleProfile);
          }
        }
      }

      expandedProfiles.sort((a, b) {
        final aProvider = a['provider'] as String? ?? 'email';
        final bProvider = b['provider'] as String? ?? 'email';
        if (aProvider != 'email' && bProvider == 'email') return -1;
        if (aProvider == 'email' && bProvider != 'email') return 1;
        return 0;
      });

      for (var profile in expandedProfiles) {
        await _optimizeProfileImage(profile);
      }

      if (!mounted || seq != _loadSeq) return;
      setState(() {
        profiles = expandedProfiles;
        _loading = false;
      });
    } catch (e) {
      debugPrint('❌ Error loading profiles: $e');
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _optimizeProfileImage(Map<String, dynamic> profile) async {
    try {
      String? photoUrl;
      if (profile['photo'] != null && (profile['photo'] as String).isNotEmpty) {
        photoUrl = profile['photo'] as String;
      } else if (profile['avatar_url'] != null &&
          (profile['avatar_url'] as String).isNotEmpty) {
        photoUrl = profile['avatar_url'] as String;
      } else if (profile['picture'] != null &&
          (profile['picture'] as String).isNotEmpty) {
        photoUrl = profile['picture'] as String;
      } else if (profile['image'] != null &&
          (profile['image'] as String).isNotEmpty) {
        photoUrl = profile['image'] as String;
      }

      if (photoUrl != null && photoUrl.isNotEmpty) {
        photoUrl = photoUrl.replaceAll('"', '').trim();
        if (!photoUrl.startsWith('http')) {
          photoUrl = 'https:$photoUrl';
        }
        if (photoUrl.contains('googleusercontent.com')) {
          photoUrl = _optimizeGoogleProfileUrl(photoUrl) ?? photoUrl;
        }
        profile['photo'] = photoUrl;
      }
    } catch (e) {
      debugPrint('Error optimizing profile image: $e');
    }
  }

  String? _optimizeGoogleProfileUrl(String? photoUrl) {
    if (photoUrl == null || !photoUrl.contains('googleusercontent.com')) {
      return photoUrl;
    }
    try {
      if (photoUrl.startsWith('//')) photoUrl = 'https:$photoUrl';
      final hasSizeParam =
          photoUrl.contains('=s96') ||
          photoUrl.contains('=s') ||
          photoUrl.contains('?sz=') ||
          photoUrl.contains('/s96-c/');
      if (hasSizeParam) {
        if (photoUrl.contains('=s96')) {
          photoUrl = photoUrl.replaceAll('=s96', '=s200');
        }
        return photoUrl;
      }
      if (!photoUrl.contains('=s') && !photoUrl.contains('?sz=')) {
        if (photoUrl.contains('?')) {
          return '$photoUrl&sz=200';
        } else {
          return '$photoUrl?sz=200';
        }
      }
      return photoUrl;
    } catch (e) {
      debugPrint('Error optimizing Google URL: $e');
      return photoUrl;
    }
  }

  void _handleGoogleImageError() {
    final now = DateTime.now();
    if (_lastGoogleImageError != null) {
      final difference = now.difference(_lastGoogleImageError!);
      if (difference.inMinutes < 5) {
        _isGoogleImageRateLimited = true;
        Future.delayed(const Duration(minutes: 5), () {
          if (mounted) setState(() => _isGoogleImageRateLimited = false);
        });
      }
    }
    _lastGoogleImageError = now;
  }

  Future<void> _checkCompliance() async {
    try {
      final rememberMe = await SessionManager.isRememberMeEnabled();
      if (!rememberMe && mounted) setState(() {});
    } catch (e) {
      debugPrint('⚠️ Compliance check failed: $e');
    }
  }

  Future<void> _handleProfileLogin(
    Map<String, dynamic> profile,
    String role,
    String uniqueId,
  ) async {
    // Only one login at a time (also blocks tapping another profile).
    if (_profileLoadingStates.values.any((v) => v)) {
      debugPrint('⏭️ Already processing login for $uniqueId, ignoring tap');
      return;
    }

    setState(() {
      _profileLoadingStates[uniqueId] = true;
    });

    debugPrint('🔐 ===== _handleProfileLogin START =====');
    debugPrint('🔐 Role: $role, UniqueId: $uniqueId');
    debugPrint('🔑 Provider: ${profile['provider']}');

    final email = profile['email'] as String?;
    final provider = profile['provider'] as String?;

    if (email == null) {
      debugPrint('❌ No email found');
      setState(() => _profileLoadingStates[uniqueId] = false);
      return;
    }

    setState(() {
      _selectedEmail = email;
    });

    try {
      bool loginSuccess = false;
      bool userCancelled = false;

      debugPrint('🔄 Attempting auto login for: $email');
      loginSuccess = await SessionManager.tryAutoLogin(email);

      if (loginSuccess) {
        debugPrint('✅ Auto login successful! (NO POPUP)');
        await SessionManager.setCurrentUser(email);
        // role empty (role-less profile) නම් null/empty save කරන්නේ නෑ
        if (role.isNotEmpty) {
          await SessionManager.saveCurrentRole(role);
        }
      } else {
        debugPrint('❌ Auto-login failed');

        debugPrint('🔄 Trying direct session restore...');
        loginSuccess = await SessionManager.restoreSessionDirectly(email);

        if (loginSuccess) {
          debugPrint('✅ Direct session restore successful! (NO POPUP)');
          await SessionManager.setCurrentUser(email);
          if (role.isNotEmpty) {
            await SessionManager.saveCurrentRole(role);
          }
        } else {
          debugPrint('❌ Direct session restore failed');

          if (provider == 'email') {
            debugPrint('🔐 Email login flow started');
            SessionManager.setLocationContinuesc(true);
            final password = await _showPasswordDialog(email);

            if (password == null) {
              debugPrint('⏭️ User cancelled password dialog');
              userCancelled = true;
            } else {
              AuthResponse? response;
              try {
                response = await supabase.auth.signInWithPassword(
                  email: email,
                  password: password,
                );
              } on AuthException catch (e) {
                debugPrint('❌ Password login failed: ${e.code}');
                if (mounted) {
                  await showCustomAlert(
                    context: context,
                    title: "Login Failed",
                    message: _authErrorMessage(e),
                    isError: true,
                  );
                }
                // Alert already shown - no second generic alert.
                userCancelled = true;
              }
              loginSuccess = response?.user != null;
              debugPrint('📊 Email login success: $loginSuccess');

              if (response != null && response.user != null) {
                await SessionManager.saveUserProfile(
                  email: email,
                  userId: response.user!.id,
                  name:
                      response.user!.userMetadata?['full_name'] ??
                      email.split('@').first,
                  photo: response.user!.userMetadata?['avatar_url'],
                  roles: role.isNotEmpty ? [role] : [],
                  rememberMe: true,
                  provider: 'email',
                  refreshToken: response.session?.refreshToken,
                  accessToken: response.session?.accessToken,
                );
              }
            }
          } else {
            debugPrint(
              '🔐 OAuth login flow started for $provider (popup will show)',
            );
            final oauthResult = await _handleOAuthLoginForProfile(profile);
            loginSuccess = oauthResult == _OAuthAttemptResult.success;
            userCancelled = oauthResult == _OAuthAttemptResult.cancelled;
            debugPrint('📊 OAuth login result: $oauthResult');
          }
        }
      }

      if (loginSuccess && mounted) {
        debugPrint(
          '✅ Login successful for role: ${role.isEmpty ? "(none)" : role}',
        );

        final savedToken = await SessionManager.getRefreshToken(email);
        debugPrint(
          '🔑 Refresh token saved: ${savedToken != null ? "✅ YES" : "❌ NO"}',
        );

        await SessionManager.setCurrentUser(email);
        if (role.isNotEmpty) {
          await SessionManager.saveCurrentRole(role);
          debugPrint('💾 Saved role: $role to SessionManager');

          try {
            final currentUser = supabase.auth.currentUser;
            if (currentUser != null) {
              await supabase.auth.updateUser(
                UserAttributes(
                  data: {
                    ...currentUser.userMetadata ?? {},
                    'current_role': role,
                  },
                ),
              );
              debugPrint('📝 Updated user metadata with role: $role');
            }
          } catch (e) {
            // Login already succeeded - this must not turn it into a failure.
            debugPrint('⚠️ Failed to update role metadata: $e');
          }
        }

        await SessionManager.setPendingQuickLogout(false);
        await appState.refreshState();
        if (!mounted) return;

        // ═══════════════════════════════════════════════════════════
        // ✅ NEW: Delete කරන්න schedule කරපු / deactivate කරපු
        // account එකක් නම් කෙලින්ම restore screen එකට යවන්න.
        // role.isEmpty branch එකේ /verify-email හෝ /reg එකට යන්න
        // කලින් මේක check වෙන්න ඕන, නැත්නම් user ව වැරදි screen
        // එකකට යවනවා.
        //
        // (`return` කළත් පහළ `finally` block එක තාම run වෙලා
        // loading state reset කරනවා.)
        // ═══════════════════════════════════════════════════════════
        if (appState.pendingDeletionRestore || appState.pendingReactivation) {
          debugPrint(
            '⏸️ Pending restore/reactivation → /account-restore-pending',
          );
          context.go('/account-restore-pending');
          return;
        }

        // ═══════════════════════════════════════════════════════════
        // 🔥 FIX: role.isEmpty (role select කරලා නෑ / reg flow එක
        // complete කරලා නෑ) නම්, කෙලින්ම '/' route එකට යනවා වෙනුවට
        // explicit විදිහටම නිවැරදි screen එකට redirect කරනවා:
        //   - Email/Password account, email verify කරලා නෑ නම්
        //     → /verify-email
        //   - Email/Password account, email verify කරලා තියෙනවා නම්
        //     → /reg
        //   - OAuth account (google/facebook/apple) නම් කෙලින්ම
        //     → /reg  (Supabase OAuth accounts auto-verified නිසා
        //       verify-email screen එකක් අවශ්‍ය නෑ)
        //
        // role.isNotEmpty නම් (සාමාන්‍ය case), '/' route එකට යනවා -
        // router redirect logic එකෙන්ම (main.dart) නිවැරදි
        // dashboard එකට යනවා.
        // ═══════════════════════════════════════════════════════════
        if (role.isEmpty) {
          final currentUser = supabase.auth.currentUser;
          final isOAuth = provider != null && provider != 'email';

          if (!isOAuth) {
            final isVerified = currentUser?.emailConfirmedAt != null;
            if (!isVerified) {
              debugPrint(
                '📧 Role-less email account, not verified → /verify-email',
              );
              context.go('/verify-email');
              return;
            }
          }

          debugPrint(
            '📝 Role-less ${isOAuth ? "OAuth" : "email"} account, verified/OAuth → /reg',
          );
          context.go('/reg');
        } else {
          context.go('/');
        }
      } else if (userCancelled) {
        debugPrint('⏭️ Login cancelled by user - no error shown');
      } else {
        debugPrint('❌ Login failed for role: $role');
        if (mounted) {
          await showCustomAlert(
            context: context,
            title: "Login Failed",
            message: "Could not log in with this profile. Please try again.",
            isError: true,
          );
        }
      }
    } catch (e) {
      debugPrint('❌ Login error: $e');
      if (mounted) {
        await showCustomAlert(
          context: context,
          title: "Login Failed",
          message: _friendlyLoginError(e),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _profileLoadingStates[uniqueId] = false;
          _selectedEmail = null;
        });
      }
      debugPrint('🔐 ===== _handleProfileLogin END =====');
    }
  }

  Future<_OAuthAttemptResult> _handleOAuthLoginForProfile(
    Map<String, dynamic> profile,
  ) async {
    final email = profile['email'] as String?;
    final provider = profile['provider'] as String?;
    if (email == null || provider == null) return _OAuthAttemptResult.failed;
    final roles = profile['roles'] as List? ?? [];
    // role-less profile (roles empty) නම් pending role selection එකක්
    // save කරන්නේ නෑ - 'customer' කියලා hardcode කරලා default දාන්නෙත්
    // නෑ, ඒක වැරදියි (role select කරලාම නෑ නම් customer කියලා assume
    // කරන්න බෑ).
    final role = roles.isNotEmpty ? roles.first.toString() : '';

    final bool isMobile =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;

    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser?.email == email) return _OAuthAttemptResult.success;

      final autoSuccess = await SessionManager.tryAutoLogin(email);
      if (autoSuccess) {
        debugPrint('✅ Auto-login successful from Continue screen!');
        return _OAuthAttemptResult.success;
      }

      final restored = await SessionManager.restoreSessionDirectly(email);
      if (restored) {
        debugPrint('✅ Direct session restore successful from Continue screen!');
        return _OAuthAttemptResult.success;
      }

      if (role.isNotEmpty) {
        await SessionManager.setPendingRoleSelection(email: email, role: role);
      }

      switch (provider) {
        // ---------------------------------------------------------
        // GOOGLE
        // ---------------------------------------------------------
        case 'google':
          if (isMobile) {
            debugPrint(
              '🔐 Continue screen - using native Google Sign-In (MOBILE)',
            );

            final authData = await _googleSignInService
                .authenticateAndGetDetails();

            if (authData == null || authData['idToken'] == null) {
              debugPrint('⏭️ Native Google authentication cancelled');
              return _OAuthAttemptResult.cancelled;
            }

            User? googleUser;
            Session? googleSession;

            try {
              final response = await supabase.auth.signInWithIdToken(
                provider: OAuthProvider.google,
                idToken: authData['idToken']!,
                accessToken: authData['accessToken'],
              );
              googleUser = response.user;
              googleSession = response.session;
            } catch (e) {
              debugPrint(
                '❌ Native Google sign-in failed (Continue screen): $e',
              );
              return _OAuthAttemptResult.failed;
            }

            if (googleUser == null) return _OAuthAttemptResult.failed;

            // The account picked in the Google dialog must be the SAME
            // account as the saved profile that was tapped.
            if (!await _matchesSavedEmail(googleUser, email, 'Google')) {
              await _googleSignInService.signOut();
              return _OAuthAttemptResult.cancelled;
            }

            await _finishNativeLogin(
              email: email,
              role: role,
              user: googleUser,
              session: googleSession,
              provider: 'google',
              name: authData['displayName'],
              photo: authData['photoUrl'],
            );

            debugPrint('✅ Continue screen: Google profile saved');
            return _OAuthAttemptResult.success;
          }

          debugPrint('🔐 Continue screen - using browser OAuth (WEB)');
          await supabase.auth.signInWithOAuth(
            OAuthProvider.google,
            redirectTo: _env.getRedirectUrl(),
            scopes: 'email profile',
          );
          SessionManager.setLocationContinuesc(true);
          break;

        // ---------------------------------------------------------
        // FACEBOOK
        //  iOS     -> Limited Login (LimitedToken.tokenString = OIDC ID token)
        //  Android -> webOnly + 'openid' (ClassicToken.authenticationToken)
        //  Needs flutter_facebook_auth >= 7.1.7
        // ---------------------------------------------------------
        case 'facebook':
          if (isMobile) {
            debugPrint(
              '🔐 Continue screen - using native Facebook Sign-In (MOBILE)',
            );

            User? fbUser;
            Session? fbSession;

            try {
              // Clear any stale Facebook SDK token first.
              try {
                await _facebookAuth.logOut();
              } catch (_) {}

              final LoginResult fbResult;

              if (defaultTargetPlatform == TargetPlatform.iOS) {
                fbResult = await _facebookAuth.login(
                  permissions: ['public_profile', 'email'],
                  loginTracking: LoginTracking.limited,
                );
              } else {
                fbResult = await _facebookAuth.login(
                  permissions: ['public_profile', 'email', 'openid'],
                  loginBehavior: LoginBehavior.webOnly,
                );
              }

              if (fbResult.status == LoginStatus.cancelled ||
                  fbResult.status == LoginStatus.operationInProgress) {
                debugPrint('⏭️ Native Facebook login cancelled / in progress');
                return _OAuthAttemptResult.cancelled;
              }

              if (fbResult.status != LoginStatus.success) {
                throw Exception('Facebook login failed: ${fbResult.message}');
              }

              final token = fbResult.accessToken;
              String? idToken;

              if (token is LimitedToken) {
                idToken = token.tokenString;
              } else if (token is ClassicToken) {
                idToken = token.authenticationToken;
              }

              if (idToken == null || idToken.isEmpty) {
                throw Exception(
                  'No OIDC ID token from Facebook (needs '
                  'flutter_facebook_auth >= 7.1.7)',
                );
              }

              final response = await supabase.auth.signInWithIdToken(
                provider: OAuthProvider.facebook,
                idToken: idToken,
              );

              fbUser = response.user;
              fbSession = response.session;
            } catch (e) {
              debugPrint('⚠️ Native Facebook login failed, falling back: $e');
            }

            // Native login worked -> finish here (no browser, no 2nd prompt).
            if (fbUser != null) {
              if (!await _matchesSavedEmail(fbUser, email, 'Facebook')) {
                return _OAuthAttemptResult.cancelled;
              }

              await _finishNativeLogin(
                email: email,
                role: role,
                user: fbUser,
                session: fbSession,
                provider: 'facebook',
              );

              debugPrint('✅ Continue screen: Facebook profile saved');
              return _OAuthAttemptResult.success;
            }
          }

          debugPrint('🔐 Continue screen - using browser OAuth for Facebook');
          await supabase.auth.signInWithOAuth(
            OAuthProvider.facebook,
            redirectTo: _env.getRedirectUrl(),
            scopes: 'email public_profile',
            authScreenLaunchMode: kIsWeb
                ? LaunchMode.platformDefault
                : LaunchMode.inAppBrowserView,
          );
          SessionManager.setLocationContinuesc(true);
          break;

        // ---------------------------------------------------------
        // APPLE
        // ---------------------------------------------------------
        case 'apple':
          if (defaultTargetPlatform == TargetPlatform.iOS) {
            debugPrint('🔐 Continue screen - using native Apple Sign-In (iOS)');

            User? appleUser;
            Session? appleSession;

            try {
              final credential = await SignInWithApple.getAppleIDCredential(
                scopes: [
                  AppleIDAuthorizationScopes.email,
                  AppleIDAuthorizationScopes.fullName,
                ],
              );

              final identityToken = credential.identityToken;
              if (identityToken == null) {
                throw Exception('Apple did not return an identity token');
              }

              final response = await supabase.auth.signInWithIdToken(
                provider: OAuthProvider.apple,
                idToken: identityToken,
              );

              appleUser = response.user;
              appleSession = response.session;

              if (appleUser != null && credential.authorizationCode.isNotEmpty) {
                try {
                  await supabase.functions.invoke(
                    'save-apple-auth-code',
                    body: {'authorizationCode': credential.authorizationCode},
                  );
                } catch (e) {
                  debugPrint('⚠️ Failed to save Apple authorization code: $e');
                }
              }
            } on SignInWithAppleAuthorizationException catch (e) {
              if (e.code == AuthorizationErrorCode.canceled) {
                debugPrint('⏭️ User cancelled native Apple Sign-In');
                return _OAuthAttemptResult.cancelled;
              }
              debugPrint(
                '⚠️ Native Apple authorization error: ${e.code} - ${e.message}',
              );
            } catch (e) {
              debugPrint('⚠️ Native Apple Sign-In failed: $e');
            }

            if (appleUser != null) {
              if (!await _matchesSavedEmail(appleUser, email, 'Apple')) {
                return _OAuthAttemptResult.cancelled;
              }

              await _finishNativeLogin(
                email: email,
                role: role,
                user: appleUser,
                session: appleSession,
                provider: 'apple',
              );

              debugPrint('✅ Continue screen: Apple profile saved');
              return _OAuthAttemptResult.success;
            }
          }

          debugPrint('🔐 Continue screen - using browser OAuth for Apple');
          await supabase.auth.signInWithOAuth(
            OAuthProvider.apple,
            redirectTo: _env.getRedirectUrl(),
            scopes: 'email name',
            authScreenLaunchMode: kIsWeb
                ? LaunchMode.platformDefault
                : LaunchMode.inAppBrowserView,
          );
          SessionManager.setLocationContinuesc(true);
          break;

        default:
          return _OAuthAttemptResult.failed;
      }

      for (int i = 0; i < 60; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
        if (!mounted) return _OAuthAttemptResult.cancelled;
        final user = supabase.auth.currentUser;
        if (user?.email == email) {
          final session = supabase.auth.currentSession;
          if (session != null) {
            await SessionManager.saveUserProfile(
              email: email,
              userId: user!.id,
              name: user.userMetadata?['full_name'] ?? email.split('@').first,
              photo: user.userMetadata?['avatar_url'],
              roles: role.isNotEmpty ? [role] : [],
              rememberMe: true,
              provider: provider,
              refreshToken: session.refreshToken,
              accessToken: session.accessToken,
            );
          }
          await SessionManager.setCurrentUser(email);
          if (role.isNotEmpty) {
            await SessionManager.saveCurrentRole(role);
          }
          return _OAuthAttemptResult.success;
        }
      }

      return _OAuthAttemptResult.failed;
    } catch (e) {
      debugPrint('OAuth error: $e');
      return _OAuthAttemptResult.failed;
    }
  }

  /// After a native sign-in: checks that the account the user picked is the
  /// SAME account as the saved profile that was tapped. If not, signs out,
  /// shows a message and returns false (so profiles never get mixed up).
  Future<bool> _matchesSavedEmail(
    User? user,
    String savedEmail,
    String provider,
  ) async {
    final signedInEmail = user?.email?.trim().toLowerCase();
    if (signedInEmail != null &&
        signedInEmail == savedEmail.trim().toLowerCase()) {
      return true;
    }

    try {
      await supabase.auth.signOut();
    } catch (e) {
      debugPrint('⚠️ signOut after account mismatch failed: $e');
    }

    if (mounted) {
      await showCustomAlert(
        context: context,
        title: "Different Account",
        message: signedInEmail == null
            ? "$provider did not share your email address, so we could not confirm this profile ($savedEmail). Please try again or use another sign-in method."
            : "You signed in with a different $provider account than the saved profile ($savedEmail). Please choose the same account, or use \"Use another profile\".",
        isError: true,
      );
    }
    return false;
  }

  /// Saves everything after a successful native sign-in
  /// (profile, available profiles, current user, current role).
  Future<void> _finishNativeLogin({
    required String email,
    required String role,
    required User user,
    required Session? session,
    required String provider,
    String? name,
    String? photo,
  }) async {
    final metaName = user.userMetadata?['full_name']?.toString();
    final metaPhoto = user.userMetadata?['avatar_url']?.toString();

    await SessionManager.saveUserProfile(
      email: email,
      userId: user.id,
      name: metaName ?? name ?? email.split('@').first,
      photo: metaPhoto ?? photo,
      roles: role.isNotEmpty ? [role] : [],
      rememberMe: true,
      provider: provider,
      refreshToken: session?.refreshToken,
      accessToken: session?.accessToken,
    );

    if (role.isNotEmpty) {
      await _addToAvailableProfiles(
        email: email,
        role: role,
        userId: user.id,
        photo: photo ?? metaPhoto,
      );
    }

    await SessionManager.setCurrentUser(email);
    if (role.isNotEmpty) {
      await SessionManager.saveCurrentRole(role);
    }
  }

  Future<void> _addToAvailableProfiles({
    required String email,
    required String role,
    required String userId,
    String? photo,
  }) async {
    final availableProfiles = await SessionManager.getAvailableProfiles();
    final exists = availableProfiles.any(
      (p) => p['email'] == email && p['role'] == role,
    );
    if (!exists) {
      availableProfiles.add({
        'id': userId,
        'email': email,
        'role': role,
        'photo': photo,
        'is_active': true,
        'last_used': DateTime.now().toIso8601String(),
      });
      await SessionManager.saveAvailableProfiles(availableProfiles);
    }
  }

  String _authErrorMessage(AuthException e) {
    final code = (e.code ?? '').toLowerCase();
    final msg = e.message.toLowerCase();
    if (code.contains('invalid') ||
        code.contains('credentials') ||
        msg.contains('invalid login credentials')) {
      return "Incorrect password. Please try again.";
    }
    if (code.contains('rate_limit') || code.contains('too_many')) {
      return "Too many attempts. Please try again later.";
    }
    if (code.contains('email_not_confirmed') ||
        msg.contains('email not confirmed')) {
      return "Please verify your email address before logging in.";
    }
    return "Could not log in with this profile. Please try again.";
  }

  String _friendlyLoginError(Object e) {
    if (e is AuthException) return _authErrorMessage(e);
    final raw = e.toString().toLowerCase();
    if (raw.contains('socketexception') ||
        raw.contains('failed host lookup') ||
        raw.contains('clientexception') ||
        raw.contains('authretryablefetchexception') ||
        raw.contains('xmlhttprequest error')) {
      return "Please check your internet connection and try again.";
    }
    return "Could not log in with this profile. Please try again.";
  }

  Future<String?> _showPasswordDialog(String email) async {
    if (!mounted) return null;
    return await showDialog<String?>(
      context: context,
      barrierDismissible: false,
      builder: (context) => SecurityCompliantPasswordDialog(email: email),
    );
  }

  // ============================================================
  // ✅ HELPER METHODS - AppTheme based
  // ============================================================

  Color _getProviderColor(String? provider) {
    final isDark = context.isDarkMode;
    if (isDark) {
      return Colors.white.withValues(alpha: 0.2);
    }
    return const Color.fromARGB(255, 242, 241, 241);
  }

  Color _getRoleColor(String role) {
    switch (role.toLowerCase()) {
      case 'owner':
        return Colors.blueAccent;
      case 'barber':
        return Colors.orangeAccent;
      case 'customer':
        return Colors.greenAccent;
      default:
        return Colors.grey;
    }
  }

  IconData _getRoleIcon(String role) {
    switch (role.toLowerCase()) {
      case 'owner':
        return Icons.work_outline;
      case 'barber':
        return Icons.content_cut;
      case 'customer':
        return Icons.person_outline;
      default:
        return Icons.help_outline;
    }
  }

  String _getRoleDisplayName(String role) {
    switch (role.toLowerCase()) {
      case 'owner':
        return 'Owner';
      case 'barber':
        return 'Employee';
      case 'customer':
        return 'Customer';
      default:
        return role;
    }
  }

  Widget _buildProviderIcon(String provider) {
    final isDark = context.isDarkMode;
    final color = isDark
        ? Colors.white
        : _getButtonColor(provider.toLowerCase());

    switch (provider.toLowerCase()) {
      case 'google':
        return SvgPicture.asset(
          'assets/icons/google.svg',
          width: 18,
          height: 18,
        );
      case 'facebook':
        return SvgPicture.asset(
          'assets/icons/facebook.svg',
          width: 18,
          height: 18,
        );
      case 'apple':
        // Black in light mode, white in dark mode (always readable)
        return SvgPicture.asset(
          'assets/icons/apple.svg',
          width: 20,
          height: 20,
          colorFilter: ColorFilter.mode(
            isDark ? Colors.white : Colors.black,
            BlendMode.srcIn,
          ),
        );
      case 'email':
        return Icon(Icons.email_rounded, size: 18, color: color);
      default:
        return const SizedBox();
    }
  }

  Color _getButtonColor(String provider) {
    switch (provider) {
      case 'google':
        return const Color.fromARGB(255, 227, 44, 8);
      case 'facebook':
        return const Color(0xFF1877F2);
      case 'apple':
        return const Color.fromARGB(255, 227, 227, 227);
      case 'email':
        return const Color.fromARGB(255, 30, 30, 31);
      default:
        return const Color.fromARGB(255, 228, 230, 234);
    }
  }

  // ============================================================
  // ✅ PROFILE CARD - AppTheme based
  // ============================================================

  Widget _buildProfileCard(Map<String, dynamic> profile, int index) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final backgroundColor = context.backgroundColor;

    final email = profile['email'] as String? ?? 'Unknown';
    final provider = profile['provider'] as String? ?? 'email';
    final roles = profile['roles'] as List? ?? [];

    // ═══════════════════════════════════════════════════════════
    // 🔥 FIX: role empty (role select කරලා නෑ) profile එකකට 'customer'
    // කියලා default දාන්නේ නෑ - ඒක වැරදියි. hasRole = false විදිහටම
    // තියාගෙන, UI එකට වෙනස් "Complete Registration" badge එකක්
    // පෙන්නනවා.
    // ═══════════════════════════════════════════════════════════
    final bool hasRole = roles.isNotEmpty;
    final profileRole = hasRole ? roles.first.toString() : '';
    final uniqueId = '$email-$index-$profileRole';
    final isLoading = _profileLoadingStates[uniqueId] == true;
    final isSelected = _selectedProfiles.contains(uniqueId);
    final photoUrl = profile['photo'] as String?;
    final displayName =
        profile['display_name'] as String? ?? email.split('@').first;

    final hasPhoto = photoUrl != null && photoUrl.isNotEmpty;
    final roleColor = hasRole ? _getRoleColor(profileRole) : Colors.orange;
    final roleIcon = hasRole
        ? _getRoleIcon(profileRole)
        : Icons.person_add_alt_1;
    final roleDisplayName = hasRole
        ? _getRoleDisplayName(profileRole)
        : 'Complete Registration';
    final providerColor = _getProviderColor(provider);

    final status = profile['status']?.toString() ?? 'active';
    final isActive = status == 'active';
    final isScheduledForDeletion = status == 'scheduled_for_deletion';
    final isInactive = status == 'inactive';
    final daysRemaining = (profile['days_remaining'] as num?)?.toInt();

    final cardBgColor = isDark
        ? (isSelected
              ? roleColor.withValues(alpha: 0.2)
              : backgroundColor.withValues(alpha: 0.05))
        : (isSelected ? roleColor.withValues(alpha: 0.1) : Colors.grey.shade50);

    final borderColor = isSelected
        ? primaryColor.withValues(alpha: 0.3)
        : !hasRole
        ? Colors.orange.withValues(alpha: 0.35)
        : isScheduledForDeletion
        ? Colors.orange.withValues(alpha: 0.3)
        : isInactive
        ? Colors.grey.withValues(alpha: 0.2)
        : (isDark ? Colors.white.withValues(alpha: 0.1) : Colors.grey.shade200);

    return GestureDetector(
      onTap: () {
        if (_selectionMode) {
          _toggleProfileSelection(profile, uniqueId);
        } else if (isLoading) {
          return;
        } else {
          _handleProfileLogin(profile, profileRole, uniqueId);
        }
      },
      onLongPress: () {
        if (!_selectionMode) {
          _startSelectionMode();
          _toggleProfileSelection(profile, uniqueId);
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: cardBgColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: borderColor, width: isLoading ? 2 : 1.5),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Profile Image with Icons
              SizedBox(
                width: 70,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 70,
                      height: 70,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: !hasRole
                              ? Colors.orange.withValues(alpha: 0.5)
                              : isScheduledForDeletion
                              ? Colors.orange.withValues(alpha: 0.5)
                              : isInactive
                              ? Colors.grey.withValues(alpha: 0.3)
                              : roleColor.withValues(alpha: 0.3),
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color:
                                (!hasRole
                                        ? Colors.orange
                                        : isScheduledForDeletion
                                        ? Colors.orange
                                        : isInactive
                                        ? Colors.grey
                                        : roleColor)
                                    .withValues(alpha: 0.2),
                            blurRadius: 8,
                            spreadRadius: 0,
                          ),
                        ],
                      ),
                      child: _buildLargeProfileImage(
                        profile,
                        provider,
                        photoUrl,
                        hasPhoto,
                      ),
                    ),

                    // Provider Icon Badge - Using backgroundColor
                    if (!isLoading && !_selectionMode)
                      Positioned(
                        top: -4,
                        left: -4,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: providerColor,
                            border: Border.all(
                              color: isDark
                                  ? Colors.grey[800]!
                                  : backgroundColor,
                              width: 2.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: providerColor.withValues(alpha: 0.5),
                                blurRadius: 4,
                                spreadRadius: 0,
                              ),
                            ],
                          ),
                          child: Center(child: _buildProviderIcon(provider)),
                        ),
                      ),

                    // Role Icon Badge - Using backgroundColor
                    if (!isLoading && !_selectionMode)
                      Positioned(
                        bottom: -4,
                        right: -4,
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: !hasRole
                                ? Colors.orange
                                : isScheduledForDeletion
                                ? Colors.orange
                                : isInactive
                                ? Colors.grey
                                : roleColor,
                            border: Border.all(
                              color: isDark
                                  ? Colors.grey[800]!
                                  : backgroundColor,
                              width: 2.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color:
                                    (!hasRole
                                            ? Colors.orange
                                            : isScheduledForDeletion
                                            ? Colors.orange
                                            : isInactive
                                            ? Colors.grey
                                            : roleColor)
                                        .withValues(alpha: 0.5),
                                blurRadius: 4,
                                spreadRadius: 0,
                              ),
                            ],
                          ),
                          child: Center(
                            child: Icon(
                              roleIcon,
                              color: Colors.white,
                              size: 16,
                            ),
                          ),
                        ),
                      ),

                    // Selection check badge - Using primaryColor
                    if (isSelected && _selectionMode)
                      Positioned(
                        top: 0,
                        right: 0,
                        child: Container(
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: primaryColor,
                            border: Border.all(
                              color: isDark
                                  ? Colors.grey[800]!
                                  : backgroundColor,
                              width: 2,
                            ),
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.check,
                              color: Colors.white,
                              size: 16,
                            ),
                          ),
                        ),
                      ),

                    // Loading indicator
                    if (isLoading)
                      Positioned.fill(
                        child: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black.withValues(alpha: 0.6),
                          ),
                          child: Center(
                            child: SizedBox(
                              width: 30,
                              height: 30,
                              child: CircularProgressIndicator(
                                strokeWidth: 3,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  roleColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),

              const SizedBox(width: 16),

              // Profile Info - Using textColor
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            displayName,
                            style: TextStyle(
                              color: isInactive ? Colors.grey : textColor,
                              fontWeight: FontWeight.w600,
                              fontSize: 16,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        // Status Badge (informational only)
                        if (!isActive && hasRole)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: isScheduledForDeletion
                                  ? Colors.orange.withValues(alpha: 0.2)
                                  : Colors.grey.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isScheduledForDeletion
                                    ? Colors.orange.withValues(alpha: 0.3)
                                    : Colors.grey.withValues(alpha: 0.3),
                              ),
                            ),
                            child: Text(
                              isScheduledForDeletion
                                  ? '⚠️ Deleting'
                                  : '⏸ Inactive',
                              style: TextStyle(
                                color: isScheduledForDeletion
                                    ? Colors.orange
                                    : Colors.grey,
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color:
                                (!hasRole
                                        ? Colors.orange
                                        : isScheduledForDeletion
                                        ? Colors.orange
                                        : isInactive
                                        ? Colors.grey
                                        : roleColor)
                                    .withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            roleDisplayName,
                            style: TextStyle(
                              color: !hasRole
                                  ? Colors.orange
                                  : isScheduledForDeletion
                                  ? Colors.orange
                                  : isInactive
                                  ? Colors.grey
                                  : roleColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (isScheduledForDeletion && daysRemaining != null)
                          Text(
                            '${daysRemaining}d left',
                            style: TextStyle(
                              color: Colors.orange.withValues(alpha: 0.7),
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              // Arrow indicator - Using primaryColor
              if (!isLoading && !_selectionMode)
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color:
                        (!hasRole
                                ? Colors.orange
                                : isScheduledForDeletion
                                ? Colors.orange
                                : isInactive
                                ? Colors.grey
                                : roleColor)
                            .withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.arrow_forward_ios,
                    color:
                        (!hasRole
                                ? Colors.orange
                                : isScheduledForDeletion
                                ? Colors.orange
                                : isInactive
                                ? Colors.grey
                                : primaryColor)
                            .withValues(alpha: 0.7),
                    size: 14,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLargeProfileImage(
    Map<String, dynamic> profile,
    String? provider,
    String? photoUrl,
    bool hasPhoto,
  ) {
    final isDark = context.isDarkMode;
    final isGoogle = provider == 'google';

    if (isGoogle && _isGoogleImageRateLimited && hasPhoto) {
      return _getFallbackAvatar(profile, provider);
    }
    if (hasPhoto) {
      try {
        return ClipRRect(
          borderRadius: BorderRadius.circular(35),
          child: Image.network(
            photoUrl!,
            width: 70,
            height: 70,
            fit: BoxFit.cover,
            loadingBuilder: (context, child, loadingProgress) {
              if (loadingProgress == null) return child;
              return Center(
                child: Container(
                  width: 70,
                  height: 70,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isDark
                        ? Colors.grey[800]!.withValues(alpha: 0.3)
                        : _getProviderColor(provider).withValues(alpha: 0.2),
                  ),
                  child: Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: isDark
                          ? Colors.white54
                          : _getProviderColor(provider),
                    ),
                  ),
                ),
              );
            },
            errorBuilder: (context, error, stackTrace) {
              debugPrint('Image error: $error');
              if (photoUrl.contains('googleusercontent.com')) {
                _handleGoogleImageError();
              }
              return _getFallbackAvatar(profile, provider);
            },
          ),
        );
      } catch (e) {
        debugPrint('Error loading image: $e');
        return _getFallbackAvatar(profile, provider);
      }
    } else {
      return _getFallbackAvatar(profile, provider);
    }
  }

  Widget _getFallbackAvatar(Map<String, dynamic> profile, String? provider) {
    final email = profile['email'] as String? ?? 'Unknown';
    final displayName =
        profile['display_name'] as String? ?? email.split('@').first;
    final isOAuth = provider != 'email';
    final isDark = context.isDarkMode;

    // The OAuth avatar background is light grey in light mode, so the
    // letter / icon must not be white there.
    final Color oauthFg = isDark ? Colors.white : Colors.grey.shade700;

    if (isOAuth) {
      return Container(
        width: 70,
        height: 70,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: _getProviderColor(provider),
        ),
        child: Center(
          child: provider == 'google'
              ? Text(
                  'G',
                  style: TextStyle(
                    color: oauthFg,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                )
              : provider == 'facebook'
              ? Text(
                  'f',
                  style: TextStyle(
                    color: oauthFg,
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                  ),
                )
              : provider == 'apple'
              ? Icon(Icons.apple, color: oauthFg, size: 28)
              : Icon(Icons.email, color: oauthFg, size: 24),
        ),
      );
    }

    final String initial = displayName.isNotEmpty
        ? displayName[0].toUpperCase()
        : '?';

    return Container(
      width: 70,
      height: 70,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDark ? Colors.grey[800] : Colors.blueAccent,
      ),
      child: Center(
        child: Text(
          initial,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 24,
          ),
        ),
      ),
    );
  }

  // ============================================================
  // 🔥 SELECTION METHODS
  // ============================================================

  void _toggleProfileSelection(Map<String, dynamic> profile, String uniqueId) {
    setState(() {
      if (_selectedProfiles.contains(uniqueId)) {
        _selectedProfiles.remove(uniqueId);
      } else {
        _selectedProfiles.add(uniqueId);
      }
      _selectedCount = _selectedProfiles.length;
      if (_selectedCount == 0) _selectionMode = false;
    });
  }

  void _selectAllProfiles() {
    setState(() {
      _selectedProfiles.clear();
      for (int i = 0; i < profiles.length; i++) {
        final email = profiles[i]['email'] as String? ?? '';
        final role = profiles[i]['roles']?.isNotEmpty == true
            ? profiles[i]['roles'].first
            : '';
        if (email.isNotEmpty) {
          _selectedProfiles.add('$email-$i-$role');
        }
      }
      _selectedCount = _selectedProfiles.length;
    });
  }

  void _deselectAllProfiles() {
    if (!mounted) return;
    setState(() {
      _selectedProfiles.clear();
      _selectedCount = 0;
      _selectionMode = false;
    });
  }

  Future<void> _removeSelectedProfiles() async {
    if (_selectedProfiles.isEmpty) return;

    final isDarkMode = context.isDarkMode;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        // Was a dark background in light mode too (dark text on dark
        // background = unreadable). Now theme aware.
        backgroundColor: isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
        title: Text(
          "Remove Selected Profiles?",
          style: TextStyle(color: context.textColor),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Remove $_selectedCount profile${_selectedCount == 1 ? '' : 's'} from this device?",
              style: TextStyle(color: context.secondaryTextColor),
            ),
            const SizedBox(height: 8),
            const Text(
              "This will not delete your accounts, only remove them from this device.",
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              "Cancel",
              style: TextStyle(color: context.secondaryTextColor),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text("Remove"),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final Set<String> emailsToRemove = {};
      for (final uniqueId in _selectedProfiles) {
        final parts = uniqueId.split('-');
        // අන්තිම කොටස් දෙක = index සහ role (role හිස් වෙන්නත් පුළුවන්)
        if (parts.length >= 3) {
          emailsToRemove.add(parts.sublist(0, parts.length - 2).join('-'));
        }
      }

      try {
        for (final email in emailsToRemove) {
          await SessionManager.removeProfile(email);
        }
      } catch (e) {
        debugPrint('❌ Error removing profiles: $e');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not remove the profiles. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
        await _loadProfiles();
        _deselectAllProfiles();
        return;
      }

      if (!mounted) return;
      await _loadProfiles();
      _deselectAllProfiles();

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${emailsToRemove.length} profile${emailsToRemove.length == 1 ? '' : 's'} removed',
          ),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _startSelectionMode() {
    setState(() {
      _selectionMode = true;
      _selectedProfiles.clear();
      _selectedCount = 0;
    });
  }

  // ============================================================
  // ✅ UI HELPERS (design only - no logic changes)
  // ============================================================

  /// Circular logo - image clipped to a perfect circle, no background
  /// colour / gradient / glow behind it.
  Widget _buildLogo({required double size}) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final ringColor = isDark
        ? Colors.white24
        : primaryColor.withValues(alpha: 0.25);

    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: ringColor, width: 2),
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/images/logo.png',
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) {
            return Container(
              color: primaryColor,
              child: Center(
                child: Icon(
                  Icons.account_circle,
                  color: Colors.white,
                  size: size * 0.55,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// "Manage Profiles" menu.
  /// Mobile -> three-dot icon, Web ([settingsIcon] = true) -> settings gear
  /// icon (Facebook style).
  Widget _buildMenuButton({bool settingsIcon = false}) {
    final isDark = context.isDarkMode;
    final textColor = context.textColor;

    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDark
            ? Colors.white.withValues(alpha: 0.1)
            : Colors.grey.shade200,
      ),
      child: PopupMenuButton<String>(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.1)
                : Colors.grey.shade300,
          ),
        ),
        icon: Icon(
          settingsIcon ? Icons.settings_rounded : Icons.more_vert,
          color: textColor,
          size: 20,
        ),
        tooltip: settingsIcon ? 'Settings' : 'Manage Profiles',
        itemBuilder: (context) => [
          PopupMenuItem<String>(
            value: 'select',
            child: Row(
              children: [
                const Icon(
                  Icons.delete_outline,
                  color: Colors.redAccent,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Text(
                  'Remove Selected',
                  style: TextStyle(
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ],
            ),
          ),
          PopupMenuItem<String>(
            value: 'remove',
            child: Row(
              children: [
                const Icon(
                  Icons.manage_accounts,
                  color: Colors.blueAccent,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Text(
                  'Manage Account Data',
                  style: TextStyle(
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ],
            ),
          ),
        ],
        onSelected: (value) {
          if (value == 'select') {
            _startSelectionMode();
          } else if (value == 'remove') {
            context.go('/clear-data');
          }
        },
      ),
    );
  }

  /// Selection-mode header bar (back / count / select all / delete)
  Widget _buildSelectionBar({required BorderRadius radius}) {
    final isDark = context.isDarkMode;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.grey.shade100,
        borderRadius: radius,
        border: Border(
          bottom: BorderSide(
            color: isDark ? Colors.white10 : Colors.grey.shade200,
          ),
        ),
      ),
      child: _buildSelectionModeHeader(),
    );
  }

  // ============================================================
  // 📚 HELP & COMMUNITY (web only, bottom of the left panel): video guide,
  // YouTube channel (watch videos) and Facebook page
  // ============================================================

  Future<void> _openExternalLink(String url, String label) async {
    if (url.trim().isEmpty) {
      SimpleToast.info(context, '$label link will be added soon');
      return;
    }
    try {
      final ok = await launchUrl(
        Uri.parse(url.trim()),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        SimpleToast.info(context, 'Could not open the link');
      }
    } catch (e) {
      debugPrint('Error opening link: $e');
      if (mounted) {
        SimpleToast.info(context, 'Could not open the link');
      }
    }
  }

  /// Compact help / community links bar - sits at the bottom of the LEFT
  /// panel, next to the middle divider line (app download, YouTube, Facebook).
  Widget _buildHelpLinksBar() {
    final secondaryTextColor = context.secondaryTextColor;
    final textColor = context.textColor;

    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 8,
      children: [
        // ----- mobile app download (small, left of the YouTube button) -----
        Text(
          'Get the app',
          style: TextStyle(
            color: secondaryTextColor,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        _PillLink(
          icon: Icons.android,
          color: const Color(0xFF3DDC84),
          label: 'Android',
          tooltip: 'Download for Android',
          onTap: () => _openAppLink(_kAndroidAppUrl, 'Android'),
        ),
        _PillLink(
          icon: Icons.apple,
          color: textColor,
          label: 'iOS',
          tooltip: 'Download for iOS',
          onTap: () => _openAppLink(_kIosAppUrl, 'iOS'),
        ),

        // ----- YouTube + Facebook -----
        _PillLink(
          icon: Icons.smart_display_rounded,
          color: const Color(0xFFFF0000),
          label: 'Watch',
          tooltip: 'Watch videos on YouTube',
          onTap: () => _openExternalLink(_kYoutubeUrl, 'YouTube'),
        ),
        _PillLink(
          icon: Icons.facebook_rounded,
          color: const Color(0xFF1877F2),
          tooltip: 'Visit our Facebook page',
          onTap: () => _openExternalLink(_kFacebookPageUrl, 'Facebook page'),
        ),
      ],
    );
  }

  // ============================================================
  // 📲 APP DOWNLOAD (web only)
  // ============================================================

  Future<void> _openAppLink(String url, String storeName) async {
    if (url.trim().isEmpty) {
      SimpleToast.info(context, '$storeName app link is coming soon');
      return;
    }
    try {
      final ok = await launchUrl(
        Uri.parse(url.trim()),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        SimpleToast.info(context, 'Could not open the download link');
      }
    } catch (e) {
      debugPrint('Error opening app link: $e');
      if (mounted) {
        SimpleToast.info(context, 'Could not open the download link');
      }
    }
  }

  // ============================================================
  // 💻 WEB LAYOUT (same design as the sign-in screen)
  //   left  : logo + animated role showcase (image cards, headline,
  //           text list)
  //   right : narrow panel -> saved profiles + buttons + app download
  //   bottom: Privacy Policy · Terms of Service · Help
  // ============================================================

  /// Right slot: fixed (narrow) width next to the hero, or full width when
  /// the hero panel is hidden.
  Widget _rightSlot(bool showHero, double width, Widget child) {
    return showHero
        ? SizedBox(width: width, child: child)
        : Expanded(child: child);
  }

  /// Left panel: logo (top-left) + animated role showcase
  Widget _buildWebHero() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 24, 36, 20),
      child: _RoleShowcase(
        logo: _buildLogo(size: 60),
        footer: _buildHelpLinksBar(),
      ),
    );
  }

  /// Small role chips - shown above the profiles when the hero is hidden
  Widget _buildRoleChips() {
    final secondaryTextColor = context.secondaryTextColor;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _kRoles.map((r) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: r.color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(r.icon, size: 14, color: r.color),
              const SizedBox(width: 6),
              Text(
                r.title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: secondaryTextColor,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  /// "Create New Account" outlined pill button (web right panel)
  Widget _buildCreateAccountButton() {
    final primaryColor = context.primaryColor;

    return SizedBox(
      width: double.infinity,
      height: 46,
      child: OutlinedButton(
        onPressed: () => context.go('/signup'),
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: primaryColor, width: 1.5),
          foregroundColor: primaryColor,
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 24),
        ),
        child: Text(
          'Create New Account',
          style: TextStyle(
            color: primaryColor,
            fontSize: 15,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  /// Page footer: Privacy Policy · Terms of Service · Help (+ app version)
  // ============================================================
  // 🌐 PUBLIC PAGES: /services and /salons are plain web pages,
  // About and Contact are app screens.
  // ============================================================
  Future<void> _openSitePage(String path) async {
    try {
      await launchUrl(
        Uri.parse('https://www.beautibooker.com$path'),
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      debugPrint('Error opening $path: $e');
    }
  }

  Widget _buildWebFooter() {
    final secondaryTextColor = context.secondaryTextColor;
    final primaryColor = context.primaryColor;

    Widget link(String label, VoidCallback onTap) {
      return InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            label,
            style: TextStyle(
              color: secondaryTextColor,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 24),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          link('Services', () => _openSitePage('/services')),
          link('Businesses', () => _openSitePage('/salons')),
          link('About', () => context.push('/about')),
          link('Contact', () => context.push('/contact')),
          link('Privacy Policy', () => openLegalPage(context, '/privacy')),
          link('Terms of Service', () => openLegalPage(context, '/terms')),
          link(
            'Help',
            () => context.push(
              '/help?from=${Uri.encodeComponent('/continue')}',
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              'v${AppVersion.version}',
              style: TextStyle(
                color: primaryColor.withValues(alpha: 0.6),
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWebLayout(Size size) {
    final isDark = context.isDarkMode;
    final backgroundColor = context.backgroundColor;
    final cardColor = context.cardColor;
    final dividerColor = context.dividerColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    // Hide the left hero panel on medium widths so the profiles never get cramped
    final bool showHero = size.width >= 1000;

    // Right panel is narrow (about 1/3), the left side takes the rest
    final double rightW = (size.width * 0.32).clamp(400.0, 480.0).toDouble();

    // Bounded height for the profile list (it scrolls inside)
    final double listMaxHeight = (size.height - 470)
        .clamp(160.0, 460.0)
        .toDouble();

    return Scaffold(
      backgroundColor: backgroundColor,
      body: SafeArea(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: 1),
          duration: const Duration(milliseconds: 700),
          curve: Curves.easeIn,
          builder: (context, v, child) => Opacity(opacity: v, child: child),
          child: Column(
            children: [
              // ---------------- MAIN AREA (fills the screen) ----------------
              Expanded(
                child: Row(
                  children: [
                    // ===== LEFT: logo + image cards + headline + text list =====
                    if (showHero) Expanded(child: _buildWebHero()),

                    // ===== vertical divider =====
                    if (showHero)
                      VerticalDivider(
                        width: 1,
                        thickness: 1,
                        color: dividerColor,
                      ),

                    // ===== RIGHT: saved profiles =====
                    _rightSlot(
                      showHero,
                      rightW,
                      Center(
                        child: SingleChildScrollView(
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 32,
                            vertical: 24,
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Logo shown here only when hero panel is hidden
                                if (!showHero)
                                  Center(
                                    child: Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 20,
                                      ),
                                      child: _buildLogo(size: 72),
                                    ),
                                  ),

                                // Title + menu
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 20),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Continue to Beautibooker',
                                              style: TextStyle(
                                                color: textColor,
                                                fontSize: 17,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              'Pick a saved profile to log in quickly.',
                                              style: TextStyle(
                                                color: secondaryTextColor,
                                                fontSize: 13,
                                              ),
                                            ),
                                            if (!showHero) ...[
                                              const SizedBox(height: 12),
                                              _buildRoleChips(),
                                            ],
                                          ],
                                        ),
                                      ),
                                      if (profiles.isNotEmpty &&
                                          !_selectionMode) ...[
                                        const SizedBox(width: 12),
                                        _buildMenuButton(settingsIcon: true),
                                      ],
                                    ],
                                  ),
                                ),

                                // Profiles list - bounded height, internal scroll
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: listMaxHeight,
                                  ),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? cardColor.withValues(alpha: 0.5)
                                          : Colors.grey.shade100,
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: isDark
                                            ? Colors.white10
                                            : Colors.grey.shade200,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (_selectionMode)
                                          _buildSelectionBar(
                                            radius: const BorderRadius.only(
                                              topLeft: Radius.circular(16),
                                              topRight: Radius.circular(16),
                                            ),
                                          ),
                                        Flexible(
                                          child:
                                              _loading &&
                                                  (_selectedEmail != null ||
                                                      profiles.isEmpty)
                                              ? _buildLoadingState()
                                              : profiles.isEmpty
                                              ? _buildEmptyState()
                                              : ListView.builder(
                                                  shrinkWrap: true,
                                                  itemCount: profiles.length,
                                                  itemBuilder: (context, index) {
                                                    return Padding(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            vertical: 4,
                                                          ),
                                                      child: _buildProfileCard(
                                                        profiles[index],
                                                        index,
                                                      ),
                                                    );
                                                  },
                                                ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                if (!_selectionMode) ...[
                                  // "Use another profile"
                                  _buildAddAnotherAccountButton(),
                                  const SizedBox(height: 12),

                                  // "Create New Account"
                                  _buildCreateAccountButton(),
                                  const SizedBox(height: 16),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // ---------------- FOOTER ----------------
              Divider(
                height: 1,
                thickness: 1,
                color: isDark ? Colors.white12 : dividerColor,
              ),
              _buildWebFooter(),
            ],
          ),
        ),
      ),
    );
  }

  // ============================================================
  // ✅ UI BUILD
  //   • Web / wide screen  -> full-screen split layout (same as login)
  //   • Mobile             -> frame removed, full screen layout
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final backgroundColor = context.backgroundColor;

    final Size screenSize = MediaQuery.of(context).size;
    final bool isWeb = screenSize.width > 700;

    // ------------------------------------------------------------
    // 📱 MOBILE - full screen, no frame / card / border
    // ------------------------------------------------------------
    if (!isWeb) {
      return Scaffold(
        backgroundColor: backgroundColor,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // ---------- TOP: logo + menu + profiles ----------
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Stack(
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 24,
                                  bottom: 24,
                                ),
                                child: Center(child: _buildLogo(size: 80)),
                              ),
                              if (profiles.isNotEmpty && !_selectionMode)
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: _buildMenuButton(),
                                ),
                            ],
                          ),

                          if (_selectionMode)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: _buildSelectionBar(
                                radius: BorderRadius.circular(16),
                              ),
                            ),

                          if (_loading && (_selectedEmail != null || profiles.isEmpty))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: _buildLoadingState(scrollable: false),
                            )
                          else if (profiles.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: _buildEmptyState(scrollable: false),
                            )
                          else
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (int i = 0; i < profiles.length; i++)
                                  _buildProfileCard(profiles[i], i),
                              ],
                            ),

                          if (!_selectionMode)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: _buildAddAnotherAccountButton(),
                            ),
                        ],
                      ),

                      // ---------- BOTTOM: footer ----------
                      if (!_selectionMode)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: _buildFooter(),
                        )
                      else
                        const SizedBox.shrink(),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    // ------------------------------------------------------------
    // 💻 WEB - full screen split layout (same design as the login screen)
    // ------------------------------------------------------------
    return _buildWebLayout(screenSize);
  }

  Widget _buildEmptyState({bool scrollable = true}) {
    final isDark = context.isDarkMode;
    final textColor = context.textColor;
    final primaryColor = context.primaryColor;

    final content = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.person_add_disabled,
            size: 60, // ✅ original size retained
            color: isDark
                ? Colors.white.withValues(alpha: 0.3)
                : Colors.grey.shade400,
          ),
          const SizedBox(height: 15),
          Text(
            'No Saved Profiles',
            style: TextStyle(
              color: textColor,
              fontSize: 16,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Enable "Remember Me" during login\nto save your profile',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.6)
                  : Colors.grey.shade600,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 20),
          OutlinedButton(
            onPressed: () => context.go('/login'),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: primaryColor),
              foregroundColor: primaryColor,
            ),
            child: const Text('Go to Login'),
          ),
        ],
      ),
    );

    if (!scrollable) return content;
    return SingleChildScrollView(
      physics: const ClampingScrollPhysics(),
      child: content,
    );
  }

  Widget _buildLoadingState({bool scrollable = true}) {
    final textColor = context.textColor;

    final content = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation<Color>(Colors.blueAccent),
          ),
          const SizedBox(height: 15),
          Text(
            _selectedEmail != null ? 'Logging in...' : 'Loading profiles...',
            style: TextStyle(
              color: textColor.withValues(alpha: 0.7),
              fontSize: 14,
            ),
          ),
          if (_selectedEmail != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _selectedEmail!,
                style: TextStyle(
                  color: textColor.withValues(alpha: 0.6),
                  fontSize: 12,
                ),
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );

    if (!scrollable) return content;
    return SingleChildScrollView(
      physics: const ClampingScrollPhysics(),
      child: content,
    );
  }

  Widget _buildSelectionModeHeader() {
    final isDark = context.isDarkMode;
    final textColor = context.textColor;
    final primaryColor = context.primaryColor;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton(
          icon: Icon(Icons.arrow_back, color: textColor, size: 24),
          onPressed: _deselectAllProfiles,
          tooltip: 'Cancel Selection',
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              '$_selectedCount selected',
              style: TextStyle(
                color: textColor,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              'Tap to select/deselect',
              style: TextStyle(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.7)
                    : Colors.grey.shade600,
                fontSize: 12,
              ),
            ),
          ],
        ),
        Row(
          children: [
            IconButton(
              icon: Icon(
                _selectedCount == profiles.length
                    ? Icons.deselect
                    : Icons.select_all,
                color: primaryColor,
                size: 24,
              ),
              onPressed: _selectedCount == profiles.length
                  ? _deselectAllProfiles
                  : _selectAllProfiles,
              tooltip: _selectedCount == profiles.length
                  ? 'Deselect All'
                  : 'Select All',
            ),
            if (_selectedCount > 0)
              IconButton(
                icon: const Icon(
                  Icons.delete_outline,
                  color: Colors.redAccent,
                  size: 24,
                ),
                onPressed: _removeSelectedProfiles,
                tooltip: 'Remove Selected',
              ),
          ],
        ),
      ],
    );
  }

  /// "Use another profile" - Facebook style
  /// (soft grey pill button, placed right under the profile cards)
  Widget _buildAddAnotherAccountButton() {
    final isDark = context.isDarkMode;
    final bgColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.grey.shade200;
    final fgColor = isDark ? Colors.white70 : Colors.grey.shade700;

    return Container(
      margin: const EdgeInsets.only(top: 12),
      width: double.infinity,
      height: 46,
      child: ElevatedButton(
        onPressed: () => context.go('/login'),
        style: ElevatedButton.styleFrom(
          backgroundColor: bgColor,
          foregroundColor: fgColor,
          elevation: 0,
          shadowColor: Colors.transparent,
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 24),
        ),
        child: Text(
          'Use another profile',
          style: TextStyle(
            color: fgColor,
            fontSize: 15,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildFooter() {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final secondaryTextColor = context.secondaryTextColor;

    return Container(
      margin: const EdgeInsets.only(top: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Create new account - Facebook style outlined pill button
          SizedBox(
            width: double.infinity,
            height: 46,
            child: OutlinedButton(
              onPressed: () => context.go('/signup'),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: primaryColor, width: 1.5),
                foregroundColor: primaryColor,
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(horizontal: 24),
              ),
              child: Text(
                'Create New Account',
                style: TextStyle(
                  color: primaryColor,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: () => openLegalPage(context, '/privacy'),
                child: Text(
                  'Privacy',
                  style: TextStyle(color: secondaryTextColor),
                ),
              ),
              Container(
                width: 1,
                height: 12,
                color: isDark ? Colors.white30 : Colors.grey.shade400,
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => openLegalPage(context, '/terms'),
                child: Text(
                  'Terms',
                  style: TextStyle(color: secondaryTextColor),
                ),
              ),
              Container(
                width: 1,
                height: 12,
                color: isDark ? Colors.white30 : Colors.grey.shade400,
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => context.push(
                  '/help?from=${Uri.encodeComponent('/continue')}',
                ),
                child: Text(
                  'Help',
                  style: TextStyle(color: secondaryTextColor),
                ),
              ),
            ],
          ),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              TextButton(
                onPressed: () => _openSitePage('/services'),
                child: Text(
                  'Services',
                  style: TextStyle(
                    color: context.secondaryTextColor,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _openSitePage('/salons'),
                child: Text(
                  'Businesses',
                  style: TextStyle(
                    color: context.secondaryTextColor,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => context.push('/about'),
                child: Text(
                  'About',
                  style: TextStyle(
                    color: context.secondaryTextColor,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => context.push('/contact'),
                child: Text(
                  'Contact',
                  style: TextStyle(
                    color: context.secondaryTextColor,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================
// 🔥 PASSWORD DIALOG - AppTheme based
// ============================================================

class SecurityCompliantPasswordDialog extends StatefulWidget {
  final String email;
  const SecurityCompliantPasswordDialog({super.key, required this.email});

  @override
  State<SecurityCompliantPasswordDialog> createState() =>
      _SecurityCompliantPasswordDialogState();
}

class _SecurityCompliantPasswordDialogState
    extends State<SecurityCompliantPasswordDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _obscurePassword = true;
  bool _isValid = false;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    setState(() => _isValid = _controller.text.isNotEmpty);
  }

  Future<void> _submitPassword() async {
    if (_isSubmitting || !_isValid) return;
    setState(() => _isSubmitting = true);
    await Future.delayed(const Duration(milliseconds: 200));
    if (!mounted) return;
    final enteredPassword = _controller.text;
    Navigator.pop(context, enteredPassword);
  }

  void _clearPassword() {
    _controller.clear();
    setState(() => _isValid = false);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final backgroundColor = context.backgroundColor;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;

    final Size screenSize = MediaQuery.of(context).size;
    final bool isWeb = screenSize.width > 700;
    double dialogWidth = isWeb
        ? screenSize.width * 0.25
        : screenSize.width * 0.85;
    final double calculatedWidth = dialogWidth.clamp(300.0, 400.0).toDouble();

    return Dialog(
      backgroundColor: backgroundColor,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: EdgeInsets.symmetric(
        horizontal: isWeb ? (screenSize.width - calculatedWidth) / 2 : 20,
        vertical: isWeb ? 100 : 20,
      ),
      child: Container(
        width: calculatedWidth,
        padding: EdgeInsets.all(isWeb ? 24 : 20),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(16),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Enter Password',
                          style: TextStyle(
                            color: textColor,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.email,
                          style: TextStyle(
                            color: primaryColor,
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (_controller.text.isNotEmpty && !_isSubmitting)
                    IconButton(
                      icon: Icon(
                        Icons.clear,
                        size: 18,
                        color: isDark ? Colors.white70 : Colors.grey.shade600,
                      ),
                      onPressed: _clearPassword,
                      tooltip: 'Clear',
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      TextField(
                        controller: _controller,
                        obscureText: _obscurePassword,
                        autofocus: true,
                        enabled: !_isSubmitting,
                        style: TextStyle(color: textColor, fontSize: 16),
                        decoration: InputDecoration(
                          labelText: 'Password',
                          labelStyle: TextStyle(
                            color: isDark
                                ? Colors.white70
                                : Colors.grey.shade600,
                          ),
                          hintText: 'Enter your password',
                          hintStyle: TextStyle(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.4)
                                : Colors.grey.shade400,
                          ),
                          filled: true,
                          fillColor: isDark
                              ? Colors.white.withValues(alpha: 0.08)
                              : Colors.grey.shade50,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          suffixIcon: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_controller.text.isNotEmpty)
                                IconButton(
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_off
                                        : Icons.visibility,
                                    color: isDark
                                        ? Colors.white70
                                        : Colors.grey.shade600,
                                    size: 20,
                                  ),
                                  onPressed: _isSubmitting
                                      ? null
                                      : () => setState(
                                          () => _obscurePassword =
                                              !_obscurePassword,
                                        ),
                                ),
                              if (_isValid && !_isSubmitting)
                                Container(
                                  margin: const EdgeInsets.only(right: 8),
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Colors.greenAccent,
                                  ),
                                  child: const Icon(
                                    Icons.check,
                                    color: Colors.black,
                                    size: 12,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        textInputAction: TextInputAction.done,
                        onSubmitted: (value) => _submitPassword(),
                      ),
                      if (_isSubmitting)
                        Positioned.fill(
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.5),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Center(
                              child: CircularProgressIndicator(
                                color: Colors.blueAccent,
                                strokeWidth: 2,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isSubmitting
                        ? null
                        : () => Navigator.pop(context, null),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      foregroundColor: isDark
                          ? Colors.white70
                          : Colors.grey.shade600,
                    ),
                    // Was a fixed white70 colour (invisible in light mode);
                    // now it follows foregroundColor above.
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  ElevatedButton(
                    onPressed: _isValid && !_isSubmitting
                        ? _submitPassword
                        : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blueAccent,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.blueAccent.withValues(
                        alpha: 0.5,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'Login',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// ROLE DATA
//  Put your photos in  assets/images/roles/  (and list that folder in
//  pubspec.yaml under flutter -> assets). If a photo is missing, the
//  card automatically shows a coloured background with a big icon,
//  so nothing ever breaks.
// ============================================================

class _RoleCardInfo {
  final String label;
  final IconData icon;
  final String image;

  const _RoleCardInfo(this.label, this.icon, this.image);
}

class _RoleInfo {
  final String title;
  final IconData icon;
  final Color color;
  final String headlineTop;
  final String headlineAccent;
  final List<String> texts; // the text list shown on the right side
  final List<_RoleCardInfo> cards;
  final IconData badgeIcon;
  final Color badgeColor;
  final String? badgeText;

  const _RoleInfo({
    required this.title,
    required this.icon,
    required this.color,
    required this.headlineTop,
    required this.headlineAccent,
    required this.texts,
    required this.cards,
    required this.badgeIcon,
    required this.badgeColor,
    this.badgeText,
  });
}

const List<_RoleInfo> _kRoles = [
  _RoleInfo(
    title: 'Customer',
    icon: Icons.person_rounded,
    color: Colors.green,
    headlineTop: 'Find the\nstyle\n',
    headlineAccent: 'you love.',
    texts: [
      'Find businesses & employees',
      'Book appointments fast',
      'Track your bookings',
    ],
    cards: [
      _RoleCardInfo(
        'Top businesses',
        Icons.storefront_rounded,
        'assets/images/roles/customer_1.webp',
      ),
      _RoleCardInfo(
        'Book in seconds',
        Icons.calendar_month_rounded,
        'assets/images/roles/customer_2.webp',
      ),
      _RoleCardInfo(
        'Your employee',
        Icons.content_cut_rounded,
        'assets/images/roles/customer_3.webp',
      ),
    ],
    badgeIcon: Icons.favorite_rounded,
    badgeColor: Color(0xFFE53958),
  ),
  _RoleInfo(
    title: 'Employee',
    icon: Icons.content_cut_rounded,
    color: Colors.orange,
    headlineTop: 'Manage\nyour day\n',
    headlineAccent: 'your way.',
    texts: [
      'Manage your appointments',
      'See your daily schedule',
      'Serve customers at your business',
    ],
    cards: [
      _RoleCardInfo(
        'Appointments',
        Icons.event_available_rounded,
        'assets/images/roles/barber_1.webp',
      ),
      _RoleCardInfo(
        'Daily schedule',
        Icons.schedule_rounded,
        'assets/images/roles/barber_2.webp',
      ),
      _RoleCardInfo(
        'Happy clients',
        Icons.sentiment_very_satisfied_rounded,
        'assets/images/roles/barber_3.webp',
      ),
    ],
    badgeIcon: Icons.schedule_rounded,
    badgeColor: Color(0xFF5B5BD6),
    badgeText: '10:30',
  ),
  _RoleInfo(
    title: 'Business Owner',
    icon: Icons.storefront_rounded,
    color: Colors.blueAccent,
    headlineTop: 'Build the\nbusiness\n',
    headlineAccent: 'you dream of.',
    texts: [
      'Create & manage your business',
      'Add & manage your employees',
      'All appointments in one place',
    ],
    cards: [
      _RoleCardInfo(
        'Your business',
        Icons.storefront_rounded,
        'assets/images/roles/owner_1.webp',
      ),
      _RoleCardInfo(
        'Your employees',
        Icons.groups_rounded,
        'assets/images/roles/owner_2.webp',
      ),
      _RoleCardInfo(
        'All bookings',
        Icons.event_note_rounded,
        'assets/images/roles/owner_3.webp',
      ),
    ],
    badgeIcon: Icons.trending_up_rounded,
    badgeColor: Color(0xFF1E9E5A),
  ),
];

// ============================================================
// ANIMATION SPEED  (change these numbers to make it faster / slower)
// ============================================================
const Duration _kRoleHold = Duration(seconds: 6); // time each role stays
const Duration _kSceneAnim = Duration(milliseconds: 1600); // cards in
const Duration _kTextAnim = Duration(milliseconds: 1500); // text list in
const Duration _kHeadlineAnim = Duration(milliseconds: 600); // headline in
const Duration _kFadeOut = Duration(milliseconds: 300); // old content out

// ============================================================
// IMAGE CARD SCENE SIZE
//   The 3 cards are drawn on a canvas of _kSceneW x _kSceneH and then
//   scaled up/down to fit the screen. Raise _kSceneMaxScale to allow
//   even bigger cards on very large monitors.
// ============================================================
const double _kSceneW = 560;
const double _kSceneH = 410;
const double _kSceneMaxScale = 2.4;

Widget _topLeftLayout(Widget? current, List<Widget> previous) {
  return Stack(
    alignment: Alignment.topLeft,
    clipBehavior: Clip.none,
    children: [...previous, ?current],
  );
}

// ============================================================
// ANIMATED ROLE SHOWCASE
//  - Own StatefulWidget + own Timer: only THIS widget rebuilds, the
//    login form (text fields) is never rebuilt by the animation.
//  - Implicit animations only (no per-frame controllers),
//    RepaintBoundary around the scene.
//  - Keeps changing no matter where the user clicks. It only stops when
//    a role chip is tapped (tap the same chip again to resume).
//    Respects the "reduce motion" accessibility setting.
// ============================================================

class _RoleShowcase extends StatefulWidget {
  final Widget logo;
  final Widget? footer; // e.g. help links, bottom-right (next to the divider)

  const _RoleShowcase({required this.logo, this.footer});

  @override
  State<_RoleShowcase> createState() => _RoleShowcaseState();
}

class _RoleShowcaseState extends State<_RoleShowcase> {
  Timer? _timer;
  int _active = 0;
  bool _pinned = false; // true after the user taps a role chip

  @override
  void initState() {
    super.initState();
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(_kRoleHold, (_) {
      if (!mounted || _pinned) return;
      setState(() => _active = (_active + 1) % _kRoles.length);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    final fadeIn = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 350);
    final fadeOut = reduceMotion ? Duration.zero : _kFadeOut;
    final headlineIn = reduceMotion ? Duration.zero : _kHeadlineAnim;
    final chipAnim = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 300);

    final role = _kRoles[_active];
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;
    final isDark = context.isDarkMode;

    Widget buildHeadline(double fs) => SizedBox(
      height: fs * 3.4,
      child: AnimatedSwitcher(
        duration: headlineIn,
        reverseDuration: fadeOut,
        layoutBuilder: _topLeftLayout,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: Text.rich(
          key: ValueKey(_active),
          TextSpan(
            style: TextStyle(
              color: textColor,
              fontSize: fs,
              height: 1.1,
              fontWeight: FontWeight.w800,
              letterSpacing: -1,
            ),
            children: [
              TextSpan(text: role.headlineTop),
              TextSpan(
                text: role.headlineAccent,
                style: TextStyle(color: role.color),
              ),
            ],
          ),
        ),
      ),
    );

    final textList = SizedBox(
      height: 100,
      child: AnimatedSwitcher(
        duration: fadeIn,
        reverseDuration: fadeOut,
        layoutBuilder: _topLeftLayout,
        child: _RoleTextList(
          key: ValueKey(_active),
          info: role,
          instant: reduceMotion,
        ),
      ),
    );

    final roleChips = Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < _kRoles.length; i++)
          InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              if (_pinned && _active == i) {
                // tapping the pinned role again -> auto change resumes
                setState(() => _pinned = false);
                _startTimer();
              } else {
                // user picked a role -> auto change stops
                _timer?.cancel();
                setState(() {
                  _active = i;
                  _pinned = true;
                });
              }
            },
            child: AnimatedContainer(
              duration: chipAnim,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: i == _active
                    ? _kRoles[i].color.withValues(alpha: 0.15)
                    : (isDark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Colors.grey.shade100),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: i == _active
                      ? _kRoles[i].color.withValues(alpha: 0.6)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _kRoles[i].icon,
                    size: 16,
                    color: i == _active ? _kRoles[i].color : secondaryTextColor,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _kRoles[i].title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: i == _active ? textColor : secondaryTextColor,
                    ),
                  ),
                  if (_pinned && i == _active) ...[
                    const SizedBox(width: 6),
                    Icon(
                      Icons.push_pin_rounded,
                      size: 12,
                      color: _kRoles[i].color,
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );

    return Padding(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ---------- top row: logo (left) + role chips (right) ----------
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              widget.logo,
              const SizedBox(width: 24),
              Expanded(child: roleChips),
            ],
          ),

          // ---------- body: image cards + headline + text list ----------
          // The layout is picked automatically (cards on top with the text
          // under them, OR text on the left with the cards on the right) so the
          // image cards are as BIG as possible on laptops, tablets and big
          // monitors.
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) {
                const double sw = _kSceneW; // scene canvas
                const double sh = _kSceneH;

                // ----- option A: cards on top, text under them -----
                final double fsA = c.maxWidth >= 700 ? 44 : 32;
                final bool rowText = c.maxWidth >= 560;
                final double textBlockH = rowText
                    ? fsA * 3.4 + 12
                    : fsA * 3.4 + 4 + 100 + 12;
                final double sxA = c.maxWidth / sw;
                final double syA = (c.maxHeight - textBlockH) / sh;
                final double scaleA = sxA < syA ? sxA : syA;

                // ----- option B: text on the left, cards on the right -----
                const double textW = 330;
                const double gap = 24;
                final double sxB = (c.maxWidth - textW - gap) / sw;
                final double syB = c.maxHeight / sh;
                final double scaleB = sxB < syB ? sxB : syB;

                final bool sideBySide =
                    c.maxWidth >= 720 &&
                    c.maxHeight >= 300 &&
                    scaleB > scaleA * 1.05;

                Widget sceneBox(double rawScale) {
                  final double scale = rawScale
                      .clamp(0.3, _kSceneMaxScale)
                      .toDouble();
                  return RepaintBoundary(
                    child: SizedBox(
                      width: sw * scale,
                      height: sh * scale,
                      child: FittedBox(
                        fit: BoxFit.contain,
                        child: SizedBox(
                          width: sw,
                          height: sh,
                          child: AnimatedSwitcher(
                            duration: fadeIn,
                            reverseDuration: fadeOut,
                            child: _RoleScene(
                              key: ValueKey(_active),
                              info: role,
                              instant: reduceMotion,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }

                if (sideBySide) {
                  return Row(
                    children: [
                      SizedBox(
                        width: textW,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            buildHeadline(44),
                            const SizedBox(height: 16),
                            textList,
                          ],
                        ),
                      ),
                      const SizedBox(width: gap),
                      Expanded(child: Center(child: sceneBox(scaleB))),
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Center(child: sceneBox(scaleA))),
                    const SizedBox(height: 12),
                    if (rowText)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          buildHeadline(fsA),
                          const SizedBox(width: 24),
                          Expanded(child: textList),
                        ],
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          buildHeadline(fsA),
                          const SizedBox(height: 4),
                          textList,
                        ],
                      ),
                  ],
                );
              },
            ),
          ),

          if (widget.footer != null) ...[
            const SizedBox(height: 14),
            Align(alignment: Alignment.centerRight, child: widget.footer!),
          ],
        ],
      ),
    );
  }
}

/// The text list for ONE role. Each line slides in from the RIGHT
/// towards the left, one after another.
class _RoleTextList extends StatelessWidget {
  final _RoleInfo info;
  final bool instant;

  const _RoleTextList({super.key, required this.info, this.instant = false});

  @override
  Widget build(BuildContext context) {
    final textColor = context.textColor;
    final total = instant ? Duration.zero : _kTextAnim;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < info.texts.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _StaggerIn(
              duration: total,
              start: 0.15 + i * 0.2,
              end: (0.15 + i * 0.2 + 0.4).clamp(0.0, 1.0),
              offset: const Offset(56, 0), // starts on the right
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.check_circle_rounded, size: 18, color: info.color),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      info.texts[i],
                      style: TextStyle(
                        color: textColor,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// The 3 image cards + floating badge for ONE role.
/// Each card slides/fades in one after another (staggered, slow).
class _RoleScene extends StatelessWidget {
  final _RoleInfo info;
  final bool instant;

  const _RoleScene({super.key, required this.info, this.instant = false});

  @override
  Widget build(BuildContext context) {
    final cards = info.cards;
    final hasText = info.badgeText != null;
    final total = instant ? Duration.zero : _kSceneAnim;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // back-left card
        Positioned(
          left: 0,
          top: 90,
          child: _StaggerIn(
            duration: total,
            start: 0.0,
            end: 0.4,
            child: _ImageCard(
              info: cards[0],
              color: info.color,
              shade: 0.0,
              width: 190,
              height: 240,
            ),
          ),
        ),

        // main tall card (right)
        Positioned(
          left: 160,
          top: 0,
          child: _StaggerIn(
            duration: total,
            start: 0.15,
            end: 0.55,
            child: _ImageCard(
              info: cards[1],
              color: info.color,
              shade: 0.22,
              width: 240,
              height: 340,
            ),
          ),
        ),

        // bottom card (overlaps the other two)
        Positioned(
          left: 330,
          top: 230,
          child: _StaggerIn(
            duration: total,
            start: 0.3,
            end: 0.7,
            child: _ImageCard(
              info: cards[2],
              color: info.color,
              shade: 0.42,
              width: 230,
              height: 170,
            ),
          ),
        ),

        // floating badge (heart / time / trend)
        Positioned(
          left: 405,
          top: 150,
          child: _PopIn(
            duration: total,
            start: 0.6,
            end: 1.0,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: hasText ? 14 : 16,
                vertical: hasText ? 10 : 16,
              ),
              decoration: BoxDecoration(
                color: info.badgeColor,
                borderRadius: BorderRadius.circular(40),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.25),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    info.badgeIcon,
                    color: Colors.white,
                    size: hasText ? 18 : 26,
                  ),
                  if (hasText) ...[
                    const SizedBox(width: 6),
                    Text(
                      info.badgeText!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One image card: photo (or coloured fallback with a big icon),
/// small icon badge on the top-left, label at the bottom.
class _ImageCard extends StatelessWidget {
  final _RoleCardInfo info;
  final Color color;
  final double shade;
  final double width;
  final double height;

  const _ImageCard({
    required this.info,
    required this.color,
    required this.shade,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final base = Color.lerp(color, Colors.black, shade) ?? color;

    // Shown when the photo is not available -> big icon instead
    Widget fallback() {
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              base.withValues(alpha: 0.95),
              base.withValues(alpha: 0.55),
            ],
          ),
        ),
        child: Center(
          child: Icon(
            info.icon,
            size: (width < height ? width : height) * 0.38,
            color: Colors.white.withValues(alpha: 0.9),
          ),
        ),
      );
    }

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.22),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              info.image,
              fit: BoxFit.cover,
              cacheWidth: 1400,
              errorBuilder: (context, error, stackTrace) => fallback(),
            ),

            // soft dark gradient so the label is always readable
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.55),
                  ],
                  stops: const [0.55, 1.0],
                ),
              ),
            ),

            // small icon badge (top-left)
            Positioned(
              left: 12,
              top: 12,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(info.icon, size: 18, color: base),
              ),
            ),

            // label (bottom-left)
            Positioned(
              left: 14,
              right: 14,
              bottom: 12,
              child: Text(
                info.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fade + slide in. It plays only between [start] and [end] (0..1) of the
/// total [duration], so several of these can be staggered one after another.
/// [offset] is where it starts from (default: 24px below its final place).
class _StaggerIn extends StatelessWidget {
  final Duration duration;
  final double start;
  final double end;
  final Offset offset;
  final Widget child;

  const _StaggerIn({
    required this.duration,
    required this.child,
    this.start = 0.0,
    this.end = 1.0,
    this.offset = const Offset(0, 24),
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: duration,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
      child: child,
      builder: (context, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(offset.dx * (1 - v), offset.dy * (1 - v)),
          child: child,
        ),
      ),
    );
  }
}

/// Pop (scale) in with a little bounce, between [start] and [end].
class _PopIn extends StatelessWidget {
  final Duration duration;
  final double start;
  final double end;
  final Widget child;

  const _PopIn({
    required this.duration,
    required this.child,
    this.start = 0.0,
    this.end = 1.0,
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: duration,
      curve: Interval(start, end, curve: Curves.easeOutBack),
      child: child,
      builder: (context, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.scale(scale: v, child: child),
      ),
    );
  }
}

// ============================================================
// PILL LINK (YouTube / Facebook icon buttons)
//   label given   -> pill with icon + text
//   label == null -> round icon-only button (with tooltip)
// ============================================================

class _PillLink extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String? label;
  final String? tooltip;
  final VoidCallback onTap;

  const _PillLink({
    required this.icon,
    required this.color,
    required this.onTap,
    this.label,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final textColor = context.textColor;
    final hasLabel = label != null;

    final button = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: hasLabel ? 14 : 10,
            vertical: 10,
          ),
          decoration: BoxDecoration(
            color: color.withValues(alpha: isDark ? 0.16 : 0.1),
            borderRadius: BorderRadius.circular(30),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: color),
              if (hasLabel) ...[
                const SizedBox(width: 8),
                Text(
                  label!,
                  style: TextStyle(
                    color: textColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}