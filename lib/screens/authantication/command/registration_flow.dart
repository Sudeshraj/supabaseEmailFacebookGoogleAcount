import 'package:flutter/material.dart';
import 'package:flutter_application_1/screens/authantication/command/help_screen.dart';
import 'package:flutter_application_1/screens/authantication/command/welcome.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_platform/universal_platform.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_application_1/screens/authantication/command/name_screen.dart';
import 'package:flutter_application_1/alertBox/show_custom_alert.dart';
import 'package:flutter_application_1/screens/authantication/functions/loading_overlay.dart';
import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/services/session_manager.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';

class RegistrationFlow extends StatefulWidget {
  final User? user;

  const RegistrationFlow({super.key, this.user});

  @override
  State<RegistrationFlow> createState() => _RegistrationFlowState();
}

class _RegistrationFlowState extends State<RegistrationFlow> {
  late final PageController _controller;

  // Platform detection
  bool get isWeb => UniversalPlatform.isWeb;
  bool get isMobile => !isWeb;
  bool get isAndroid => UniversalPlatform.isAndroid;
  bool get isIOS => UniversalPlatform.isIOS;

  // Form data
  String? roles;
  String? firstName;
  String? lastName;
  String? phone;

  // Flags
  bool _isNewProfile = false;
  bool _isLoading = false;
  bool _didCheckQueryParams = false;

  // Cache role IDs
  Map<String, int>? _roleIds;

  @override
  void initState() {
    super.initState();
    debugPrint('📍 RegistrationFlow initState');
    _controller = PageController(initialPage: 0);
    _loadRoleIds();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didCheckQueryParams) {
      _didCheckQueryParams = true;
      _checkQueryParameters();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // ============================================================
  // 🔥 LOAD ROLE IDS
  // ============================================================
  Future<void> _loadRoleIds() async {
    try {
      final response = await Supabase.instance.client
          .from('roles')
          .select('id, name');

      _roleIds = {
        for (var role in response)
          if (role['name'] != null && role['id'] is num)
            role['name'].toString(): (role['id'] as num).toInt(),
      };

      debugPrint('✅ Role IDs loaded');
    } catch (e) {
      debugPrint('❌ Error loading role IDs: $e');
    }
  }

  // ============================================================
  // CHECK QUERY PARAMETERS
  // ============================================================
  void _checkQueryParameters() {
    try {
      final GoRouterState state = GoRouterState.of(context);
      debugPrint('📍 GoRouterState path: ${state.path}');
      debugPrint('📍 GoRouterState query params: ${state.uri.queryParameters}');

      final role = state.uri.queryParameters['role'];
      final isNew = state.uri.queryParameters['new'] == 'true';

      debugPrint('📱 Extracted - role: $role, isNew: $isNew');

      if (role != null && role.isNotEmpty) {
        setState(() {
          roles = role;
          _isNewProfile = isNew;
        });

        debugPrint('📱 New profile creation for role: $role');

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_controller.hasClients) return;
          debugPrint('📍 Jumping to page 1 (skip welcome)');
          _controller.jumpToPage(1);
        });
      } else {
        setState(() {
          roles = null;
          _isNewProfile = false;
        });
        debugPrint('📱 First time registration - showing welcome screen');
      }
    } catch (e) {
      debugPrint('❌ Error reading query parameters: $e');
      setState(() {
        roles = null;
        _isNewProfile = false;
      });
    }
  }

  // ============================================================
  // HANDLE BACK BUTTON
  // ============================================================
  void _handleBack() {
    debugPrint('📍 _handleBack called');
    debugPrint('📍 _isNewProfile: $_isNewProfile');
    debugPrint('📍 Current role: $roles');

    if (_isNewProfile) {
      debugPrint('📍 New profile - going to $roles dashboard');
      if (context.canPop()) {
        context.pop();
      } else {
        switch (roles) {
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
      }
    } else {
      if (_controller.hasClients) {
        if ((_controller.page ?? 0) > 0) {
          debugPrint('📍 Going to previous page in flow');
          setState(() {
            roles = null;
          });
          _controller
              .previousPage(
                duration: const Duration(milliseconds: 300),
                curve: Curves.ease,
              )
              .then((_) {
                debugPrint('📍 Navigation complete, roles cleared');
              });
        } else {
          debugPrint('📍 At page 0 - going back to login');
          context.go('/login');
        }
      } else {
        debugPrint('📍 No clients - using pop');
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/login');
        }
      }
    }
  }

  // ============================================================
  // GET ROLE ID FROM CACHE OR DATABASE
  // ============================================================
  Future<int> _getRoleId(String roleName) async {
    if (_roleIds != null && _roleIds!.containsKey(roleName)) {
      return _roleIds![roleName]!;
    }

    final response = await Supabase.instance.client
        .from('roles')
        .select('id')
        .eq('name', roleName)
        .single();

    return (response['id'] as num).toInt();
  }

  // ============================================================
  // CHECK IF USER ALREADY HAS THIS ROLE
  // ============================================================
  Future<bool> _userHasRole(String userId, int roleId) async {
    try {
      final response = await Supabase.instance.client
          .from('user_roles')
          .select()
          .eq('user_id', userId)
          .eq('role_id', roleId)
          .maybeSingle();

      return response != null;
    } catch (e) {
      debugPrint('Error checking user role: $e');
      return false;
    }
  }

  // ============================================================
  // GET USER'S EXISTING ROLES (Only active ones)
  // ============================================================
  Future<List<String>> _getUserRoles(String userId) async {
    try {
      final response = await Supabase.instance.client
          .from('user_roles')
          .select('''
            role_id,
            roles!inner (name),
            status
          ''')
          .eq('user_id', userId)
          .eq('status', 'active');

      return response.map((r) => r['roles']['name'] as String).toList();
    } catch (e) {
      debugPrint('Error getting user roles: $e');
      return [];
    }
  }

  // ============================================================
  // GET USER'S ALL ROLES WITH STATUS
  // ============================================================
  Future<List<Map<String, dynamic>>> _getAllUserRolesWithStatus(
    String userId,
  ) async {
    try {
      final response = await Supabase.instance.client
          .from('user_roles')
          .select('''
            role_id,
            roles!inner (name),
            status
          ''')
          .eq('user_id', userId);

      return response
          .map(
            (r) => {
              'role': r['roles']['name'] as String,
              'status': r['status'] as String? ?? 'active',
            },
          )
          .toList();
    } catch (e) {
      debugPrint('Error getting all user roles: $e');
      return [];
    }
  }

  // ============================================================
  // ✅ FIX: turns a raw error into a message the USER can
  // actually understand and act on, instead of dumping
  // `e.toString()` (which for a PostgrestException looks like
  // the raw JSON: {code: 42501, details: null, hint: null,
  // message: "new row violates row-level security policy..."}).
  //
  // Add more `case` branches here any time a new error needs
  // its own custom wording — this is the single place that
  // controls what the user sees for profile-setup failures.
  // ============================================================
  String _friendlyProfileErrorMessage(Object e) {
    if (e is PostgrestException) {
      switch (e.code) {
        case '42501':
          // RLS rejected the write — almost always means the
          // profile row wasn't ready yet when we tried to save to
          // it (a timing issue right after signup), not something
          // the user did wrong.
          return "We're still finishing setting up your account. "
              "Please wait a few seconds and tap Continue again.";
        case '23505':
          // unique_violation — e.g. role already assigned
          return "It looks like this was already set up. "
              "Please try continuing again.";
        case '23503':
          // foreign_key_violation
          return "Something about your account reference couldn't be "
              "found. Please log out and back in, then try again.";
        default:
          return "We couldn't save your profile right now. "
              "Please try again in a moment.";
      }
    }

    // Non-Postgrest errors (network issues, etc.)
    return "Something went wrong while setting up your profile. "
        "Please check your connection and try again.";
  }

  // ============================================================
  // CREATE PROFILE IN DATABASE
  // ============================================================
  Future<void> _createProfile() async {
    if (!mounted || _isLoading) return;

    final user = widget.user ?? supabase.auth.currentUser;
    if (user == null) {
      if (mounted) {
        await showCustomAlert(
          context: context,
          title: "Error",
          message: "User not found. Please login again.",
          isError: true,
        );
        if (mounted) context.go('/login');
      }
      return;
    }

    final email = user.email;
    if (email == null) {
      if (mounted) {
        await showCustomAlert(
          context: context,
          title: "Error",
          message: "User email not found.",
          isError: true,
        );
      }
      return;
    }

    if (roles == null) {
      if (mounted) {
        await showCustomAlert(
          context: context,
          title: "Error",
          message: "Please select a role.",
          isError: true,
        );
      }
      return;
    }

    if (firstName == null ||
        lastName == null ||
        firstName!.trim().isEmpty ||
        lastName!.trim().isEmpty) {
      if (mounted) {
        await showCustomAlert(
          context: context,
          title: "Error",
          message: "Please enter your full name.",
          isError: true,
        );
      }
      return;
    }

    if (!mounted) return;
    setState(() => _isLoading = true);
    LoadingOverlay.show(context, message: "Setting up your profile...");

    try {
      final supabase = Supabase.instance.client;

      final roleId = await _getRoleId(roles!);
      final fullName = "${firstName!.trim()} ${lastName!.trim()}";

      final Map<String, dynamic> extraData = {
        'full_name': fullName,
        'first_name': firstName!.trim(),
        'last_name': lastName!.trim(),
        'registered_at': DateTime.now().toIso8601String(),
        'role': roles,
        'profile_$roles': {
          'role': roles,
          'status': 'active',
          'created_at': DateTime.now().toIso8601String(),
        },
        'profile_status': {
          'status': 'active',
          'created_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        },
      };

      if (phone != null && phone!.isNotEmpty) extraData['phone'] = phone;

      final platform = isWeb
          ? 'web'
          : (isAndroid ? 'android' : (isIOS ? 'ios' : 'mobile'));

      final existingProfile = await supabase
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      // ============================================================
      // ✅ FIX: this used to branch on existingProfile == null and
      // call `.insert(...)` in that case. That INSERT is now
      // GUARANTEED to fail with 42501 — the profiles_insert RLS
      // policy only allows `auth.role() = 'service_role'` (see
      // fix_profile_trigger.sql), and this client always runs as
      // 'authenticated'. The profiles row is supposed to already
      // exist by this point (created server-side by the
      // on_auth_user_created trigger the instant the user signed
      // up), so we now ONLY ever update it.
      //
      // If existingProfile really is null here, it means the row
      // genuinely hasn't been created yet — most likely because
      // the trigger hasn't run/finished yet, or this user signed up
      // before the trigger existed and hasn't been backfilled. We
      // surface that as a clear, actionable message instead of
      // attempting a write we know will be rejected.
      // ============================================================
      if (existingProfile == null) {
        throw StateError(
          "Your account isn't fully set up yet. Please wait a moment "
          "and try again, or log out and back in.",
        );
      }

      debugPrint('🔄 Updating existing profile');

      final existingExtra = existingProfile['extra_data'] is Map
          ? Map<String, dynamic>.from(existingProfile['extra_data'] as Map)
          : <String, dynamic>{};

      final mergedExtra = {...existingExtra, ...extraData};

      if (!mergedExtra.containsKey('profile_status')) {
        mergedExtra['profile_status'] = {
          'status': 'active',
          'created_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        };
      } else {
        final profileStatus =
            mergedExtra['profile_status'] as Map<String, dynamic>;
        profileStatus['status'] = 'active';
        profileStatus['updated_at'] = DateTime.now().toIso8601String();
      }

      final updateResponse = await supabase
          .from('profiles')
          .update({
            'email': email,
            'full_name': fullName,
            'avatar_url':
                user.userMetadata?['avatar_url'] ??
                user.userMetadata?['picture'],
            'extra_data': mergedExtra,
            'platform': platform,
            'is_active': true,
            'updated_at': DateTime.now().toIso8601String(),
          })
          .eq('id', user.id)
          .select();

      // ✅ An UPDATE that matches zero rows doesn't throw by itself —
      // it just silently affects nothing. Detect that explicitly so
      // a "row not found" case doesn't get treated as success.
      if (updateResponse.isEmpty) {
        throw StateError(
          "Your account isn't fully set up yet. Please wait a moment "
          "and try again, or log out and back in.",
        );
      }

      final hasRole = await _userHasRole(user.id, roleId);

      if (!hasRole) {
        debugPrint('➕ Assigning role ${roles!} to user with status active');

        await supabase.from('user_roles').insert({
          'user_id': user.id,
          'role_id': roleId,
          'status': 'active',
          'created_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        });

        final verifyRole = await supabase
            .from('user_roles')
            .select('id, status')
            .eq('user_id', user.id)
            .eq('role_id', roleId)
            .maybeSingle();

        if (verifyRole == null) {
          debugPrint('⚠️ Role assignment may have failed');
        } else {
          debugPrint('✅ Role verified: status=${verifyRole['status']}');
        }
      } else {
        debugPrint('🔄 Updating existing role status to active');
        await supabase
            .from('user_roles')
            .update({
              'status': 'active',
              'updated_at': DateTime.now().toIso8601String(),
            })
            .eq('user_id', user.id)
            .eq('role_id', roleId);
      }

      var userRoles = await _getUserRoles(user.id);
      // The lookup swallows errors and returns []; never save an empty role
      // list for a user who just got this role.
      if (userRoles.isEmpty) userRoles = [roles!];
      debugPrint('📝 Active user roles: $userRoles');

      final allRolesWithStatus = await _getAllUserRolesWithStatus(user.id);
      debugPrint('📝 All roles with status: $allRolesWithStatus');

      final currentMetadata = user.userMetadata ?? {};
      Map<String, dynamic> metadataUpdate = {
        ...currentMetadata,
        'roles': userRoles,
        'current_role': roles,
        'profile_created_at': DateTime.now().toIso8601String(),
        'profile_created': true,
        'needs_profile': false,
        'registration_complete': true,
      };

      try {
        await supabase.auth.updateUser(UserAttributes(data: metadataUpdate));
      } catch (e) {
        // The profile + role are already saved; a retry would be pointless.
        debugPrint('⚠️ Failed to update auth metadata: $e');
      }

      debugPrint('📱 Saving profile to SessionManager');

      final photoUrl =
          user.userMetadata?['avatar_url'] ?? user.userMetadata?['picture'];

      await SessionManager.saveUserProfile(
        email: email,
        userId: user.id,
        name: fullName,
        photo: photoUrl,
        roles: userRoles,
        rememberMe: true,
        provider: await _getUserProvider(user, photoUrl),
      );

      await SessionManager.saveCurrentRole(roles!);

      try {
        await SessionManager.syncProfileStatusWithDB(
          email: email,
          role: roles!,
        );
      } catch (e) {
        debugPrint('⚠️ syncProfileStatusWithDB error: $e');
      }

      for (String role in userRoles) {
        try {
          await SessionManager.autoRestoreProfileOnLogin(
            email: email,
            role: role,
          );
        } catch (e) {
          debugPrint('⚠️ autoRestoreProfileOnLogin error for $role: $e');
        }
      }

      await appState.refreshState();

      LoadingOverlay.hide();
      if (mounted) {
        setState(() => _isLoading = false);

        // ✅ Direct redirect — no alert
        if (userRoles.length > 1 && !_isNewProfile) {
          context.go(
            '/role-selector',
            extra: {'roles': userRoles, 'email': email, 'userId': user.id},
          );
        } else {
          _redirectBasedOnRole(roles!);
        }
      }
    } catch (e) {
      debugPrint('❌ Profile creation error: $e');

      LoadingOverlay.hide();
      if (mounted) {
        // ============================================================
        // ✅ FIX: custom, user-understandable message instead of a
        // raw exception dump — via _friendlyProfileErrorMessage(),
        // which specifically recognizes 42501 (RLS) and gives a
        // clear "please wait / try again" message.
        // ============================================================
        setState(() {
          _isLoading = false;
        });

        final isMissingProfile = e is StateError;
        final friendlyMessage = isMissingProfile
            ? e.message
            : _friendlyProfileErrorMessage(e);

        await showCustomAlert(
          context: context,
          title: isMissingProfile ? "Account Setup Issue" : "Setup Incomplete",
          message: friendlyMessage,
          isError: true,
        );

        // ============================================================
        // ✅ NEW: the "profile row missing" case (existingProfile ==
        // null, or the UPDATE matched zero rows) can't actually be
        // fixed by retrying on this screen — the trigger that creates
        // the profiles row only fires on signUp(), not on login, so
        // staying on /reg and tapping Continue again just repeats the
        // same failure forever. Signing out and sending the user back
        // to /login is the honest outcome here: it ends the loop
        // instead of leaving them stuck, and gives them a clean path
        // to try again or contact support if it keeps happening.
        // ============================================================
        if (isMissingProfile && mounted) {
          try {
            await Supabase.instance.client.auth.signOut();
          } catch (signOutError) {
            debugPrint('⚠️ Sign-out before redirect failed: $signOutError');
          }
          if (mounted) {
            context.go('/login');
          }
        }
      }
    }
  }

  // ============================================================
  // HELPER: Get user provider
  // ============================================================
  Future<String> _getUserProvider(User user, String? photoUrl) async {
    if (photoUrl != null && photoUrl.isNotEmpty) {
      if (photoUrl.contains('googleusercontent.com')) return 'google';
      if (photoUrl.contains('fbcdn.net') ||
          photoUrl.contains('facebook.com') ||
          photoUrl.contains('platform-lookaside.fbsbx.com')) {
        return 'facebook';
      }
      if (photoUrl.contains('apple.com')) return 'apple';
    }

    final provider = user.appMetadata['provider'];
    if (provider != null) return provider.toString();

    return 'email';
  }

  // ============================================================
  // REDIRECT BASED ON ROLE
  // ============================================================
  void _redirectBasedOnRole(String role) {
    if (!mounted) return;

    final email = widget.user?.email ?? supabase.auth.currentUser?.email;

    if (email == null) {
      debugPrint('⚠️ No email found, redirecting to login');
      context.go('/login');
      return;
    }

    debugPrint('🎯 Redirecting based on role: $role');

    switch (role) {
      case 'owner':
        debugPrint('👑 Going to owner dashboard');
        context.go('/owner');
        break;
      case 'barber':
        debugPrint('💇 Going to barber dashboard');
        context.go('/barber');
        break;
      default:
        debugPrint('👤 Going to customer dashboard');
        context.go('/customer');
        break;
    }
  }

  void _nextPage() => _controller.nextPage(
    duration: const Duration(milliseconds: 300),
    curve: Curves.ease,
  );

  // ============================================================
  // BUILD METHOD - With AppTheme & Context Extensions
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final backgroundColor = context.backgroundColor;

    // The PageView is kept alive while saving (LoadingOverlay covers it), so
    // NameEntry keeps what the user typed if saving fails.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _isLoading) return;
        _handleBack();
      },
      child: Scaffold(
      backgroundColor: backgroundColor,
      body: IgnorePointer(
          ignoring: _isLoading,
          child: PageView(
              controller: _controller,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                // PAGE 0: WELCOME SCREEN
                if (roles == null)
                  WelcomeScreen(
                    onNext: (selectedRole) {
                      debugPrint('📍 WelcomeScreen onNext: $selectedRole');
                      setState(() {
                        roles = selectedRole;
                      });
                      _nextPage();
                    },
                    onBack: _handleBack,
                  )
                else
                  const SizedBox.shrink(),

                // PAGE 1: NAME ENTRY
                NameEntry(
                  onNext: (f, l) {
                    setState(() {
                      firstName = f;
                      lastName = l;
                    });
                    _createProfile();
                  },
                  controller: _controller,
                  onBack: _handleBack,
                ),
              ],
            ),
        ),
      ),
    );
  }
}