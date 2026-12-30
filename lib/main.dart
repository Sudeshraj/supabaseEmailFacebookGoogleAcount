import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:app_links/app_links.dart';
import 'package:flutter_application_1/alertBox/account_restore_pending_screen.dart';
import 'package:flutter_application_1/firebase_options.dart';
import 'package:flutter_application_1/observers/route_observers.dart';
import 'package:flutter_application_1/screens/settings/currency_settings_screen.dart';
import 'package:flutter_application_1/screens/subscription/providers/customer_pro_provider.dart';
import 'package:flutter_application_1/screens/subscription/providers/subscription_provider.dart';
import 'package:flutter_application_1/services/staff_access_provider.dart';
import 'package:flutter_application_1/screens/authantication/command/auth_callback_handler.dart';
import 'package:flutter_application_1/screens/authantication/command/clear_data_screen.dart';
import 'package:flutter_application_1/screens/authantication/command/help_screen.dart';
import 'package:flutter_application_1/screens/authantication/command/data_consent_screen.dart';
import 'package:flutter_application_1/screens/authantication/command/email_verify_checker.dart';
import 'package:flutter_application_1/screens/authantication/command/registration_flow.dart';
import 'package:flutter_application_1/screens/authantication/command/reset_password_confirm.dart';
import 'package:flutter_application_1/screens/authantication/command/reset_password_form.dart';
import 'package:flutter_application_1/screens/authantication/command/reset_password_request.dart';
import 'package:flutter_application_1/screens/authantication/command/role_selector_screen.dart';
import 'package:flutter_application_1/screens/baber/barber_appointments_screen.dart';
import 'package:flutter_application_1/screens/baber/barber_reviews_screen.dart';
import 'package:flutter_application_1/screens/baber/barber_schedule_screen.dart';
import 'package:flutter_application_1/screens/customer/booking_flow_screen.dart';
import 'package:flutter_application_1/screens/customer/customer_history_screen.dart';
import 'package:flutter_application_1/screens/customer/followed_salons_screen.dart';
import 'package:flutter_application_1/screens/customer/loyalty_screen.dart';
import 'package:flutter_application_1/screens/customer/my_bookings_screen.dart';
import 'package:flutter_application_1/screens/customer/offers_screen.dart';
import 'package:flutter_application_1/screens/customer/salon_profile_screen.dart';
import 'package:flutter_application_1/screens/customer/search_salons_screen.dart';
import 'package:flutter_application_1/screens/customer/vip_booking_screen.dart';
import 'package:flutter_application_1/screens/owner/analytics_screen.dart';
import 'package:flutter_application_1/screens/owner/appointments_screen.dart';
import 'package:flutter_application_1/screens/owner/customer_list_screen.dart';
import 'package:flutter_application_1/screens/owner/reports_screen.dart';
import 'package:flutter_application_1/screens/owner/revenue_screen.dart';
import 'package:flutter_application_1/screens/owner/owner_reviews_screen.dart';
import 'package:flutter_application_1/screens/settings/auth_settings_screen.dart';
import 'package:flutter_application_1/screens/settings/change_password_screen.dart';
import 'package:flutter_application_1/screens/settings/delete_account_screen.dart';
import 'package:flutter_application_1/screens/settings/notification_screen.dart';
import 'package:flutter_application_1/screens/owner/add_barber_screen.dart';
import 'package:flutter_application_1/screens/owner/add_barber_service_screen.dart';
import 'package:flutter_application_1/screens/owner/add_services.dart';
import 'package:flutter_application_1/screens/owner/barber_leaves_screen.dart';
import 'package:flutter_application_1/screens/owner/barber_list_screen.dart';
import 'package:flutter_application_1/screens/owner/barber_schedule_screen.dart';
import 'package:flutter_application_1/screens/owner/create_salon.dart';
import 'package:flutter_application_1/screens/owner/edit_barber_services_screen.dart';
import 'package:flutter_application_1/screens/owner/edit_salon.dart';
import 'package:flutter_application_1/screens/owner/owner_offers_screen.dart';
import 'package:flutter_application_1/screens/owner/salon_holidays_screen.dart';
import 'package:flutter_application_1/screens/owner/service_management.dart';
import 'package:flutter_application_1/screens/settings/profile_management_screen.dart';
import 'package:flutter_application_1/screens/settings/profile_screen.dart';
import 'package:flutter_application_1/screens/settings/settings_screen.dart';
import 'package:flutter_application_1/screens/subscription/screens/customer_pro_screen.dart';
import 'package:flutter_application_1/screens/subscription/screens/payment_history_screen.dart';
import 'package:flutter_application_1/screens/subscription/screens/payment_return_screen.dart';
import 'package:flutter_application_1/screens/subscription/screens/plans_comparison_screen.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/services/notification_service.dart';
import 'package:flutter_application_1/services/timezone_service.dart';
import 'package:flutter_application_1/utils/app_version.dart';
import 'package:flutter_application_1/widgets/app_update_gate.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config/environment_manager.dart';

import 'package:flutter_application_1/theme/theme_notifier.dart';

// Screens
import 'screens/authantication/command/sign_in.dart';
import 'screens/authantication/command/signup_flow.dart';
import 'screens/authantication/command/multi_continue_screen.dart';
import 'screens/dashboard/customer_dashboard.dart';
import 'screens/dashboard/employee_dashboard.dart';
import 'screens/dashboard/owner_dashboard.dart';

// Services
import 'services/network_service.dart';
import 'services/app_state.dart';
import 'services/session_manager.dart';

// Utils
import 'screens/net_disconnect/network_banner.dart';
import 'screens/net_disconnect/verify_invalid.dart';

// ====================
// GLOBAL VARIABLES
// ====================
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> messengerKey =
    GlobalKey<ScaffoldMessengerState>();
// not `final`: the "Restart App" button runs main() a second time
late GoRouter router;
late AppState appState;
late EnvironmentManager environment;
String? pendingDeepLink;

// Deep link handling (mobile)
final AppLinks _appLinks = AppLinks();
// NOTE: the deep-link subscription is intentionally not stored. It is a
// global, app-lifetime listener (not owned by a widget State), so it must
// never be cancelled from a dispose().

// Stored so the auth-state listener can be cancelled/replaced safely
// instead of leaking a subscription that nothing ever references.
StreamSubscription<AuthState>? _authStateSub;

// Lightweight cache for _hasRecoverableRoles() so rapid, repeated
// GoRouter redirect evaluations for the same user don't all hit
// Supabase. Invalidated whenever appState changes at all.
bool? _cachedRecoverableRoles;
String? _cachedRecoverableRolesUserId;

void _invalidateRecoverableRolesCache() {
  _cachedRecoverableRoles = null;
  _cachedRecoverableRolesUserId = null;
}

//command eken flavor eka ganima
const String cmdFlavor = String.fromEnvironment('flavor', defaultValue: '');

// ✅ Global ThemeNotifier instance එක define කරන්න
final ThemeNotifier themeNotifier = ThemeNotifier();

// ==========================================
// FIREBASE BACKGROUND MESSAGE HANDLER | BACKGROUND TOOLCHAIN (TOP-LEVEL FUNCTIONS)
// ==========================================

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // A message that has a `notification` block is ALREADY displayed by the OS
  // (Android system tray / iOS) while the app is in the background or closed.
  // Showing it again here is exactly what created the duplicate.
  // Only data-only messages need to be displayed manually.
  if (message.notification != null) return;

  // Initialize Firebase for the background isolate
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  final notificationService = NotificationService();
  if (!notificationService.isWeb) {
    await notificationService.showMobileNotification(message);
  }
}

// ====================
// ERROR HANDLER
// ====================
void setupErrorHandling() {
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    if (kDebugMode) {
      print('Uncaught error: $error');
      print('Stack: $stack');
    }
    return true;
  };
}

// ====================
// SYSTEM UI OVERLAY STYLE (Status Bar / Nav Bar)
// ====================
// Explicitly sets status/navigation bar icon brightness based on the active
// theme so the icons never blend into the background. Called from main() at
// startup and from _MyAppState whenever the theme changes.
void applySystemUIOverlayStyle(bool isDark) {
  SystemChrome.setSystemUIOverlayStyle(
    SystemUiOverlayStyle(
      // Status bar
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light, // iOS
      // Navigation bar
      systemNavigationBarColor: isDark
          ? AppTheme.darkSurface
          : AppTheme.lightBackground,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
      systemNavigationBarDividerColor: Colors.transparent,
    ),
  );
}

// Resolves the effective brightness from the ThemeNotifier, falling
// back to the platform's brightness when the user has chosen
// ThemeMode.system.
bool _resolveIsDark() {
  switch (themeNotifier.currentTheme) {
    case ThemeMode.dark:
      return true;
    case ThemeMode.light:
      return false;
    case ThemeMode.system:
      return WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
  }
}

// ====================
// APP LIFECYCLE
// ====================
class AppLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        appState.refreshState(silent: true);
        _validateSessionOnResume();
        // ✅ App එකට ආපහු එද්දී network status එක verify කරන්න
        NetworkService.instanceOrNull?.recheckNow();
        break;
      case AppLifecycleState.paused:
        debugPrint('App backgrounded');
        break;
      default:
        break;
    }
  }
}

Future<void> _validateSessionOnResume() async {
  try {
    await Future.delayed(const Duration(milliseconds: 300));
    await SessionManager.validateAndRefreshSession();

    final currentUser = Supabase.instance.client.auth.currentUser;
    if (currentUser == null) {
      String? currentPath;
      try {
        currentPath =
            router.routerDelegate.currentConfiguration.last.matchedLocation;
      } catch (_) {
        currentPath = null;
      }

      if (currentPath == '/continue' || currentPath == '/login') {
        debugPrint(
          '⏭️ On $currentPath - skipping background auto-login (avoiding wrong-profile race)',
        );
        return;
      }

      final rememberMe = await SessionManager.isRememberMeEnabled();
      if (rememberMe) {
        debugPrint('Attempting auto-login...');
        await appState.attemptAutoLogin();
      }
    }
  } catch (e) {
    debugPrint('Error: $e');
  }
}

// ====================
// flover / build mode set kirima
// ====================

String getFlavor() {
  if (cmdFlavor.isNotEmpty) {
    return cmdFlavor;
  }

  if (kDebugMode) {
    return 'development';
  } else if (kProfileMode) {
    return 'staging';
  } else {
    return 'production';
  }
}

// ====================
// MAIN METHOD
// ====================
Future<void> main() async {
  usePathUrlStrategy(); // ✅ /#/privacy -> /privacy
  WidgetsFlutterBinding.ensureInitialized();
  setupErrorHandling();

  // Enable true edge-to-edge rendering explicitly (Android 15+ enforces it
  // anyway) and pair it with applySystemUIOverlayStyle() below.
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  debugPrint('${DateTime.now()}: Starting application...');

  try {
    // ========== PHASE 1: ENVIRONMENT ==========
    environment = EnvironmentManager();
    final flavor = getFlavor();
    await environment.init(flavor: flavor);

    // ========== PHASE 2 + 3: SUPABASE & FIREBASE (parallel) ==========
    // The two do not depend on each other, so run them together.
    await Future.wait([
      Supabase.initialize(
        url: environment.supabaseUrl,
        publishableKey: environment.supabaseAnonKey,
        debug: kDebugMode,
      ),
      Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform),
    ]);

    if (!kIsWeb) {
      // Must be registered early and synchronously.
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    } else {
      debugPrint('🌐 Web: Skipping background handler');
    }

    // ========== PHASE 4: NOTIFICATION SERVICE (background) ==========
    // Not awaited: a notification problem (or slowness) must never delay
    // or stop the app from starting.
    unawaited(() async {
      try {
        final notificationService = NotificationService();
        await notificationService.initWithoutPermission();
        debugPrint('🔔 Notification service initialized WITHOUT permission');
      } catch (e, st) {
        debugPrint('⚠️ Notification init failed (app continues): $e');
        debugPrint('Stack: $st');
      }
    }());

    // ========== PHASE 5: PLATFORM CONFIG ==========
    // Deep link setup is done in PHASE 9B, AFTER the router is created.

    // ========== PHASE 6: SERVICES ==========
    await SessionManager.init();

    // ========== PHASE 7: APP STATE ==========
    // Must stay awaited: the router redirect checks appState.loading.
    appState = AppState();
    await appState.initializeApp();

    // Independent of each other -> run in parallel.
    await Future.wait([TimezoneService.initialize(), AppVersion.init()]);

    // ========== PHASE 8: AUTH LISTENER ==========
    _setupAuthStateListener();

    // Also invalidate the recoverable-roles cache whenever appState
    // changes at all, so the cache can never cause a stale redirect loop.
    appState.addListener(_invalidateRecoverableRolesCache);

    // ========== PHASE 9: ROUTER ==========
    router = _createRouter();
    NotificationService.router = router;

    // ========== PHASE 9B: PLATFORM CONFIG (deep links) ==========
    await _setupPlatformSpecificConfig();

    // ========== PHASE 10: LIFECYCLE ==========
    WidgetsBinding.instance.addObserver(AppLifecycleObserver());

    // ========== PHASE 11: INITIAL STATUS BAR STYLE ==========
    // Best-effort overlay style before the first frame. _MyAppState
    // re-applies it once the saved theme preference finishes loading.
    applySystemUIOverlayStyle(_resolveIsDark());

    debugPrint('${DateTime.now()}: Initialization complete');
    runApp(MyApp());
        // Run any notification tap that arrived before the router existed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      NotificationService().flushPendingNavigation();
    });
    
  } catch (e, stackTrace) {
    debugPrint('CRITICAL ERROR: $e');
    debugPrint('Stack: $stackTrace');
    runApp(_ErrorApp(error: e.toString()));
  }
}

// ====================
// AUTH STATE LISTENER - FIXED
// ====================
void _setupAuthStateListener() {
  final supabase = Supabase.instance.client;

  // Stored globally, and any previous subscription is cancelled first, so
  // calling this twice can never stack duplicate listeners.
  _authStateSub?.cancel();
  _authStateSub = supabase.auth.onAuthStateChange.listen((data) async {
    final event = data.event;

    // A role can appear/disappear as recoverable across sign-in,
    // sign-out, or a user-data update, so drop the cache eagerly here.
    if (event == AuthChangeEvent.signedIn ||
        event == AuthChangeEvent.signedOut ||
        event == AuthChangeEvent.userUpdated) {
      _invalidateRecoverableRolesCache();
    }

    if (event == AuthChangeEvent.tokenRefreshed) {
      final session = data.session;
      final user = supabase.auth.currentUser;
      if (session != null && user?.email != null) {
        await SessionManager.saveRefreshToken(
          user!.email!,
          session.refreshToken,
        );
      }
    }

    if (event == AuthChangeEvent.signedIn) {
      await SessionManager.setPendingQuickLogout(false);
      appState.refreshState();
      await NotificationService().syncPendingToken();

      // ✅ Register THIS device's token for the user who just signed in
      // (web + mobile). Safe to call repeatedly - it is an upsert.
      try {
        await NotificationService().saveTokenManually();
      } catch (e) {
        debugPrint('⚠️ saveTokenManually failed: $e');
      }
    }

    if (event == AuthChangeEvent.signedOut ||
        event == AuthChangeEvent.userUpdated ||
        event == AuthChangeEvent.tokenRefreshed) {
      appState.refreshState();
    }

    if (event == AuthChangeEvent.passwordRecovery) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navigateTo('/reset-password-form');
      });
    }
  });
}

// ====================
// HELPER: Navigate
// ====================
void _navigateTo(String location, {Object? extra}) {
  try {
    final currentRoute =
        router.routerDelegate.currentConfiguration.last.matchedLocation;

    if (currentRoute == location) {
      debugPrint('Already on $location - skipping navigation');
      return;
    }

    if ((currentRoute == '/owner' ||
            currentRoute == '/barber' ||
            currentRoute == '/customer') &&
        (location == '/continue' || location == '/role-selector')) {
      debugPrint('Already on dashboard - staying here');
      return;
    }
  } catch (e) {
    // Ignore error
  }

  if (router.canPop()) {
    router.go(location, extra: extra);
  } else {
    router.pushReplacement(location, extra: extra);
  }
}

// ====================
// ROLE RECOVERY CHECK
// ====================
Future<bool> _hasRecoverableRoles() async {
  try {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return false;

    // Reuse a cached result for this same user instead of hitting
    // Supabase again - GoRouter's redirect callback can legitimately
    // run several times back-to-back while resolving one navigation.
    if (_cachedRecoverableRoles != null &&
        _cachedRecoverableRolesUserId == userId) {
      return _cachedRecoverableRoles!;
    }

    final response = await Supabase.instance.client
        .from('user_roles')
        .select('id')
        .eq('user_id', userId)
        .inFilter('status', ['inactive', 'scheduled_for_deletion'])
        .limit(1);

    _cachedRecoverableRoles = response.isNotEmpty;
    _cachedRecoverableRolesUserId = userId;
    return _cachedRecoverableRoles!;
  } catch (e) {
    debugPrint('❌ Error checking recoverable roles: $e');
    return false;
  }
}

// ============================================================
// ✅ SHARED SESSION-FROM-URL PROCESSOR
// ------------------------------------------------------------
// Single source of truth for turning a raw auth redirect URI
// (from either a mobile deep link OR the web's initial page URL)
// into an established Supabase session, using Supabase's own
// getSessionFromUrl() - which correctly reads BOTH query params
// (?code=...) AND the URL fragment (#access_token=...).
// ============================================================
Future<Map<String, dynamic>> _establishSessionFromUri(Uri uri) async {
  final fragParams = uri.fragment.isNotEmpty
      ? Uri.splitQueryString(uri.fragment)
      : <String, String>{};

  final hasQueryToken =
      uri.queryParameters.containsKey('code') ||
      uri.queryParameters.containsKey('access_token');
  final hasFragmentToken = fragParams.containsKey('access_token');

  final error = uri.queryParameters['error'] ?? fragParams['error'];
  final errorCode =
      uri.queryParameters['error_code'] ?? fragParams['error_code'];
  final errorDescription =
      uri.queryParameters['error_description'] ??
      fragParams['error_description'];

  // An explicit error in the URL (e.g. expired link) always wins,
  // regardless of whether a token is also present.
  if (error != null || errorCode != null) {
    debugPrint('⚠️ Auth URL contains an error: $error / $errorCode');
    return {
      'status': 'error',
      'error': error,
      'errorCode': errorCode,
      'errorDescription': errorDescription,
    };
  }

  if (!hasQueryToken && !hasFragmentToken) {
    debugPrint('ℹ️ Auth URL has no recognizable token, skipping');
    return {'status': 'none'};
  }

  try {
    debugPrint('🔐 Establishing session from URL');
    final response = await Supabase.instance.client.auth.getSessionFromUrl(uri);
    final user = response.session.user;

    debugPrint('✅ Session established for: ${user.email}');

    // Refresh global app state immediately so router redirect
    // logic reflects the new session right away.
    appState.refreshState();

    final type = uri.queryParameters['type'] ?? fragParams['type'];

    return {
      'status': 'success',
      'type': type,
      'userId': user.id,
      'email': user.email,
    };
  } catch (e) {
    debugPrint('❌ Error establishing session from URL: $e');
    return {
      'status': 'error',
      'error': e.toString(),
      'errorCode': null,
      'errorDescription': null,
    };
  }
}

Future<void> _setupPlatformSpecificConfig() async {
  if (kIsWeb) {
    debugPrint('Configuring for Web');
    final uri = Uri.base;
    final uriString = uri.toString();

    final looksLikeAuthCallback =
        uriString.contains('/auth/callback') ||
        uri.fragment.contains('access_token') ||
        uri.queryParameters.containsKey('code') ||
        uri.queryParameters.containsKey('error');

    if (looksLikeAuthCallback) {
      debugPrint('Web auth callback detected, establishing session...');
      final result = await _establishSessionFromUri(uri);
      try {
        router.go('/auth/callback', extra: result);
      } catch (e) {
        debugPrint('❌ Error navigating to auth callback on web: $e');
      }
    }
  } else {
    debugPrint('Configuring for Mobile');
    await _setupMobileDeepLinks();
  }
}

// ✅ app_links package පාවිච්චි කරලා, Android/iOS වලට reliable
// deep link handling (Uri.base වෙනුවට)
Future<void> _setupMobileDeepLinks() async {
  try {
    final initialUri = await _appLinks.getInitialLink();
    if (initialUri != null) {
      debugPrint('📱 Initial deep link received');
      pendingDeepLink = initialUri.toString();
      // Awaited: runs during startup (PHASE 9B), so the session must be
      // fully established and router.go('/auth/callback') made before
      // startup proceeds.
      await _handleDeepLink(initialUri);
    }

    _appLinks.uriLinkStream.listen(
      (uri) {
        debugPrint('📱 Deep link received');
        pendingDeepLink = uri.toString();
        // Runtime-received links are fine as fire-and-forget.
        _handleDeepLink(uri);
      },
      onError: (err) {
        debugPrint('❌ Deep link stream error: $err');
      },
    );
  } catch (e) {
    debugPrint('Mobile deep link error: $e');
  }
}

// ============================================================
// Delegates entirely to _establishSessionFromUri(), which checks both
// query AND fragment, then forwards a clean status result to the
// /auth/callback route via `extra`.
// ============================================================
Future<void> _handleDeepLink(Uri uri) async {
  final uriString = uri.toString();

  // https://www.beautibooker.com/customer/salon-profile?id=12 (public page)
  if (uri.scheme == 'https' && uri.path == '/customer/salon-profile') {
    final id = int.tryParse(uri.queryParameters['id'] ?? '');
    // the router redirect asks for login first and remembers the salon
    if (id != null) router.go('/customer/salon-profile?id=$id');
    return;
  }

  if (uriString.contains('com.beautibooker.app://') ||
      uriString.contains('/auth/callback')) {
    debugPrint('🔗 Auth deep link detected');

    final result = await _establishSessionFromUri(uri);

    if (result['status'] == 'none') {
      debugPrint('ℹ️ Deep link had no auth token, ignoring');
      return;
    }

    try {
      router.go('/auth/callback', extra: result);
    } catch (e) {
      debugPrint('❌ Error navigating to auth callback: $e');
    }
  }
}

// ====================
// PENDING SALON (public page -> login -> salon profile)
// Saved on the device: Google sign-in on web reloads the whole app.
// ====================
const _kPendingSalon = 'pending_salon_id';
const _kPendingSalonAt = 'pending_salon_at';

Future<void> _savePendingSalon(int id) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setInt(_kPendingSalon, id);
  await prefs.setInt(_kPendingSalonAt, DateTime.now().millisecondsSinceEpoch);
}

/// Returns the saved id once (null after 30 minutes).
Future<int?> _takePendingSalon() async {
  final prefs = await SharedPreferences.getInstance();
  final id = prefs.getInt(_kPendingSalon);
  if (id == null) return null;
  final at = prefs.getInt(_kPendingSalonAt) ?? 0;
  await prefs.remove(_kPendingSalon);
  await prefs.remove(_kPendingSalonAt);
  final age = DateTime.now().millisecondsSinceEpoch - at;
  return age < const Duration(minutes: 30).inMilliseconds ? id : null;
}

// ====================
// FIXED ROUTER - WITH PROPER ROLE HANDLING
// ====================
GoRouter _createRouter() {
  return GoRouter(
    navigatorKey: navigatorKey,
    refreshListenable: appState,
    initialLocation: '/',
    debugLogDiagnostics: kDebugMode,
    observers: [
      if (kDebugMode) MyRouteObserver(),
      customerdashboardRouteObs,
      ownerdashboardRouteObs,
    ],
    redirect: (context, state) async {
      final path = state.matchedLocation;
      final queryParams = state.uri.queryParameters;

      debugPrint('🔍 REDIRECT CHECK - Path: $path');
      debugPrint(
        '📊 AppState: loading=${appState.loading}, loggedIn=${appState.loggedIn}',
      );
      debugPrint('📊 AppState roles: ${appState.roles}');
      debugPrint('📊 AppState currentRole: ${appState.currentRole}');

      // 0. Came from a public salon page: remember it until login is done
      if (path == '/customer/salon-profile' && !appState.loggedIn) {
        final id = int.tryParse(queryParams['id'] ?? '');
        if (id != null) await _savePendingSalon(id);
      }

      // ============================================
      // 1. NEVER REDIRECT - Auth callbacks
      // ============================================
      if (path == '/auth/callback' ||
          queryParams.containsKey('code') ||
          queryParams.containsKey('access_token')) {
        debugPrint('✅ Auth callback - no redirect');
        return null;
      }

      // 2A. ROLE SWITCH IN PROGRESS - don't flag role/route mismatch
      if (appState.switchingRole) {
        debugPrint('🔄 Role switch in progress - no redirect');
        return null;
      }

      // ============================================
      // 2. APPSTATE LOADING - Wait
      // ============================================
      if (appState.loading) {
        debugPrint('⏳ AppState loading - no redirect');
        return null;
      }

      // ============================================
      // 2A-2. PROFILE CHECK FAILED (offline / network error)
      // The profile could not be verified, NOT "incomplete". Stay on the
      // current screen instead of sending a valid user to /reg. Once the
      // network is back, refreshState() clears the flag and the router
      // re-validates automatically.
      // ============================================
      if (appState.loggedIn &&
          appState.profileCheckFailed &&
          !appState.profileCompleted) {
        debugPrint('📴 Profile check failed (offline?) - staying put');
        return null;
      }

      // ============================================================
      // 2B. PENDING DELETION-RESTORE / REACTIVATION
      // ============================================================
      if (appState.loggedIn &&
          (appState.pendingDeletionRestore || appState.pendingReactivation)) {
        // restore screen එකේ ඉන්නවා නම් එතනම තියන්න (null), නැත්නම්
        // profileCompleted=false නිසා /reg එකට යවලා loop එකක් හැදෙනවා.
        if (path == '/account-restore-pending' || path == '/clear-data') {
          return null;
        }
        debugPrint(
          '⏸️ Pending restore/reactivation confirmation → /account-restore-pending',
        );
        return '/account-restore-pending';
      }

      // pending නැති වුණාට පස්සේ (restore / reactivate / logout)
      // ඒ screen එකේම හිර වෙන්නේ නැතුව ආපහු home එකට යවන්න.
      if (path == '/account-restore-pending') {
        debugPrint(
          '✅ No pending restore - leaving /account-restore-pending → /',
        );
        return '/';
      }

      // ============================================
      // 3. ALWAYS ACCESSIBLE ROUTES
      // ============================================
      if (path == '/clear-data') {
        debugPrint('✅ Clear data screen - allowing access');
        return null;
      }

      // ============================================
      // 3B. PAYMENT RETURN (PayHere redirect fallback)
      // Must keep its query params; only needs a logged-in user.
      // ============================================
      if (path == '/payment-return') {
        return appState.loggedIn ? null : '/login';
      }

      if (path == '/customer/pro') {
        return appState.loggedIn ? null : '/login';
      }

      // ============================================
      // 4. PUBLIC ROUTES
      // ============================================
      final publicRoutes = [
        '/',
        '/login',
        '/signup',
        '/finish',
        '/help',
        '/about',
        '/contact',
        '/data-consent',
        '/continue',
        '/verify-email',
        '/verify-invalid',
        '/reset-password',
        '/reset-password-confirm',
        '/reset-password-form',
        '/auth/callback',
        '/reg',
        '/role-selector',
      ];

      if (path == '/role-selector') {
        if (!appState.loggedIn) {
          debugPrint('❌ Not logged in → /login');
          return '/login';
        }
        debugPrint('✅ Role selector - allowing access');
        return null;
      }

      if (publicRoutes.contains(path)) {
        if (path == '/') {
          if (appState.loggedIn) {
            if (!appState.emailVerified) {
              debugPrint('📧 Email not verified → /verify-email');
              return '/verify-email';
            }
            if (!appState.profileCompleted) {
              if (appState.roles.isEmpty) {
                final recoverable = await _hasRecoverableRoles();
                if (recoverable) {
                  debugPrint(
                    '⏸️ No active roles but has recoverable roles → /settings/profiles',
                  );
                  return '/settings/profiles';
                }
              }
              debugPrint('📝 Profile not completed → /reg');
              return '/reg';
            }
            if (appState.roles.isEmpty) {
              final recoverable = await _hasRecoverableRoles();
              if (recoverable) {
                debugPrint(
                  '⏸️ No roles found but has recoverable roles → /settings/profiles',
                );
                return '/settings/profiles';
              }
              debugPrint('⚠️ No roles found → /reg');
              return '/reg';
            }

            if (appState.currentRole != null) {
              final targetRoute = '/${appState.currentRole}';
              debugPrint(
                '✅ Has current role: ${appState.currentRole} → $targetRoute',
              );
              return targetRoute;
            }

            if (appState.roles.length > 1) {
              debugPrint('🔄 Multiple roles, no current role → /role-selector');
              return '/role-selector';
            }

            if (appState.roles.length == 1) {
              final role = appState.roles.first;
              debugPrint('✅ Single role: $role → /$role');
              await SessionManager.saveCurrentRole(role);
              return '/$role';
            }
          } else {
            final hasProfile = await SessionManager.hasProfile();
            if (hasProfile) {
              debugPrint('💾 Has saved profiles → /continue');
              return '/continue';
            } else {
              debugPrint('🔐 No saved profiles → /login');
              return '/login';
            }
          }
        }

        if (path == '/reg') {
          if (!appState.loggedIn) {
            debugPrint('⚠️ /reg requires login → /login');
            return '/login';
          }
          debugPrint('✅ Allowing access to /reg');
          return null;
        }

        debugPrint('✅ Public route: $path');
        return null;
      }

      // ============================================
      // 5. PROTECTED ROUTES - Login Required
      // ============================================
      if (!appState.loggedIn) {
        final hasProfile = await SessionManager.hasProfile();
        if (hasProfile && path != '/continue') {
          debugPrint('❌ Not logged in but has profile → /continue');
          return '/continue';
        }
        debugPrint('❌ Not logged in → /login');
        return '/login';
      }

      if (!appState.emailVerified && path != '/verify-email') {
        debugPrint('❌ Email not verified → /verify-email');
        return '/verify-email';
      }

      if (!appState.profileCompleted &&
          path != '/reg' &&
          path != '/settings/profiles') {
        if (appState.roles.isEmpty && await _hasRecoverableRoles()) {
          return '/settings/profiles';
        }
        debugPrint('❌ Profile not completed → /reg');
        return '/reg';
      }

      if (appState.currentRole == null && appState.roles.isNotEmpty) {
        debugPrint('⚠️ No current role but has roles → /role-selector');
        return '/role-selector';
      }

      // ============================================
      // 6. CUSTOMER ROUTES
      // ============================================
      final isCustomerRoute = path.startsWith('/customer');

      if (isCustomerRoute) {
        debugPrint('🛍️ Customer route accessed: $path');

        // STAFF: the owner and employees open the existing customer Salon
        // profile / Book / VIP screens from their own dashboards.
        // Server side checks still apply.
        final isStaffRoute =
            path == '/customer/salon-profile' ||
            path == '/customer/booking-flow' ||
            path == '/customer/vip-booking';
        if (isStaffRoute &&
            (appState.currentRole == 'owner' ||
                appState.currentRole == 'barber')) {
          debugPrint('✅ Staff route access granted: $path');
          return null;
        }

        if (appState.currentRole != 'customer' &&
            !appState.roles.contains('customer')) {
          debugPrint('❌ Not a customer role, redirecting...');
          if (appState.currentRole != null) {
            return '/${appState.currentRole}';
          }
          if (appState.roles.isNotEmpty) {
            return '/role-selector';
          }
          return '/reg';
        }

        if (appState.currentRole != 'customer' &&
            appState.roles.contains('customer')) {
          debugPrint(
            '⚠️ Current role ${appState.currentRole} but has customer role → /role-selector',
          );
          return '/role-selector';
        }

        // after login, continue to the salon the visitor wanted
        if (path == '/customer') {
          final id = await _takePendingSalon();
          if (id != null) return '/customer/salon-profile?id=$id';
        }

        debugPrint('✅ Customer route access granted: $path');
        return null;
      }

      // ============================================
      // 7. OWNER ROUTES
      // ============================================
      // ⚠️ NOTE: '/owner/vip-requests', '/owner/genders/add',
      // '/owner/age-categories/add' and '/owner/categories/add' are
      // permitted here (they start with '/owner') but there is no
      // matching GoRoute defined below. If any screen navigates to one
      // of those paths, GoRouter will throw a "no matching route" error.
      final isOwnerRoute = path.startsWith('/owner');

      // STAFF TOOLS: an employee (cashier / admin) reuses these owner
      // screens. The route is only the door - what the employee can see or
      // change is decided by the database (RLS + auth_has_permission, which
      // also checks the owner's live subscription plan).
      const staffOwnerRoutes = <String>[
        '/owner/appointments',
        '/owner/customers',
        '/owner/services',
        '/owner/add-barber',
        '/owner/barber-schedule',
        '/owner/barber-leaves',
        '/owner/barbers',
        '/owner/edit-barber-services',
        '/owner/salon/holidays',
        '/owner/offers',
        '/owner/revenue',
        '/owner/reports',
        '/owner/analytics',
      ];
      final isStaffOwnerRoute =
          staffOwnerRoutes.any((r) => path == r || path.startsWith('$r/')) ||
          (path.startsWith('/owner/salon/') && path.endsWith('/add-service'));

      if (isOwnerRoute &&
          isStaffOwnerRoute &&
          appState.currentRole == 'barber') {
        debugPrint('✅ Staff (barber role) owner-screen access: $path');
        return null;
      }

      if (isOwnerRoute) {
        debugPrint('👑 Owner route accessed: $path');

        if (appState.currentRole != 'owner' &&
            !appState.roles.contains('owner')) {
          debugPrint('❌ Not an owner role, redirecting...');
          if (appState.currentRole != null) {
            return '/${appState.currentRole}';
          }
          if (appState.roles.isNotEmpty) {
            return '/role-selector';
          }
          return '/reg';
        }

        if (appState.currentRole != 'owner' &&
            appState.roles.contains('owner')) {
          debugPrint(
            '⚠️ Current role ${appState.currentRole} but has owner role → /role-selector',
          );
          return '/role-selector';
        }

        debugPrint('✅ Owner route access granted: $path');
        return null;
      }

      // ============================================
      // 8. BARBER ROUTES
      // ============================================
      final isBarberRoute = path.startsWith('/barber');

      if (isBarberRoute) {
        debugPrint('💇 Barber route accessed: $path');

        if (appState.currentRole != 'barber' &&
            !appState.roles.contains('barber')) {
          debugPrint('❌ Not a barber role, redirecting...');
          if (appState.currentRole != null) {
            return '/${appState.currentRole}';
          }
          if (appState.roles.isNotEmpty) {
            return '/role-selector';
          }
          return '/reg';
        }

        if (appState.currentRole != 'barber' &&
            appState.roles.contains('barber')) {
          debugPrint(
            '⚠️ Current role ${appState.currentRole} but has barber role → /role-selector',
          );
          return '/role-selector';
        }

        debugPrint('✅ Barber route access granted: $path');
        return null;
      }

      // ============================================
      // 9. DASHBOARD REDIRECTS
      // ============================================
      // NOTE: effectively unreachable for '/owner', '/barber', '/customer'
      // because steps 6-8 already match and return first. Harmless.
      final roleToPath = {
        'owner': '/owner',
        'barber': '/barber',
        'customer': '/customer',
      };

      for (var entry in roleToPath.entries) {
        if (path == entry.value) {
          if (appState.currentRole == entry.key) {
            debugPrint('✅ Already on correct dashboard: $path');
            return null;
          } else {
            final correctPath =
                '/${appState.currentRole ?? appState.roles.first}';
            debugPrint('⚠️ Wrong dashboard - redirecting to $correctPath');
            return correctPath;
          }
        }
      }

      // ============================================
      // 10. DEFAULT - Allow access
      // ============================================
      debugPrint('✅ Allowing access to: $path');
      return null;
    },
    routes: [
      // ✅ No SplashScreen. '/' is resolved by the redirect above straight to
      // /login, /continue or the dashboard. If it ever builds for a split
      // second, it shows the same logo + ring as the index.html cover,
      // so the user never sees a blank gap or a second "splash".
      GoRoute(path: '/', builder: (_, _) => const _StartupLoader()),
      GoRoute(
        path: '/login',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return SignInScreen(
            prefilledEmail: extra?['prefilledEmail'] as String?,
            showMessage: extra?['showMessage'] as bool? ?? false,
            message: extra?['message'] as String?,
          );
        },
      ),
      GoRoute(path: '/signup', builder: (_, _) => const SignupFlow()),
      GoRoute(
        path: '/reg',
        name: 'registration',
        pageBuilder: (context, state) {
          debugPrint('📍 /registration route called');
          final user = appState.currentUser;
          return MaterialPage(child: RegistrationFlow(user: user));
        },
      ),
      GoRoute(
        path: '/verify-email',
        builder: (_, _) => const EmailVerifyChecker(),
      ),
      GoRoute(
        path: '/verify-invalid',
        builder: (_, _) => const VerifyInvalidScreen(),
      ),
      GoRoute(path: '/continue', builder: (_, _) => const ContinueScreen()),
      // Restore / reactivate confirmation is a real PAGE (with its own
      // Restore / Log Out buttons) instead of a dialog.
      GoRoute(
        path: '/account-restore-pending',
        builder: (_, _) => const PendingRestoreScreen(),
      ),
      GoRoute(
        path: '/role-selector',
        name: 'roleSelector',
        builder: (context, state) {
          final extra = state.extra as Map?;
          List<String> roles = [];

          if (extra?['roles'] != null) {
            final dynamic rolesFromExtra = extra!['roles'];
            if (rolesFromExtra is List<String>) {
              roles = rolesFromExtra;
            } else if (rolesFromExtra is List) {
              roles = rolesFromExtra.map((e) => e.toString()).toList();
            }
          }

          if (roles.isEmpty) {
            roles = appState.roles;
          }

          final email =
              extra?['email'] as String? ?? appState.currentEmail ?? '';
          final userId =
              extra?['userId'] as String? ?? appState.currentUser?.id ?? '';

          return RoleSelectorScreen(roles: roles, email: email, userId: userId);
        },
      ),
      GoRoute(
        path: '/barber',
        builder: (_, _) {
          debugPrint('💇 Navigating to EmployeeDashboard');
          return const EmployeeDashboard();
        },
      ),
      GoRoute(
        path: '/owner',
        builder: (_, _) {
          debugPrint('👑 Navigating to OwnerDashboard');
          return const OwnerDashboard();
        },
      ),
      GoRoute(
        path: '/help',
        builder: (_, _) => const HelpScreen(screenType: 'help'),
      ),
      GoRoute(
        path: '/contact',
        builder: (_, _) => const HelpScreen(screenType: 'contact'),
      ),
      GoRoute(
        path: '/about',
        builder: (_, _) => const HelpScreen(screenType: 'about'),
      ),
      GoRoute(path: '/clear-data', builder: (_, _) => const ClearDataScreen()),
      GoRoute(
        path: '/data-consent',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return DataConsentScreen(
            email: extra?['email'] as String? ?? '',
            password: extra?['password'] as String? ?? '',
            source: extra?['source'] as String?,
          );
        },
      ),
      // This route reads `state.extra`, which is where
      // _establishSessionFromUri() result lands (status/type/userId/email).
      // Query params are still read as a fallback for direct-link cases.
      GoRoute(
        path: '/auth/callback',
        pageBuilder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;

          return MaterialPage(
            key: state.pageKey,
            child: AuthCallbackHandlerScreen(
              code: state.uri.queryParameters['code'],
              error:
                  extra?['error'] as String? ??
                  state.uri.queryParameters['error'],
              errorCode:
                  extra?['errorCode'] as String? ??
                  state.uri.queryParameters['error_code'],
              errorDescription:
                  extra?['errorDescription'] as String? ??
                  state.uri.queryParameters['error_description'],
              preProcessedStatus: extra?['status'] as String?,
              preProcessedType: extra?['type'] as String?,
              preProcessedUserId: extra?['userId'] as String?,
              preProcessedEmail: extra?['email'] as String?,
            ),
          );
        },
      ),
      GoRoute(
        path: '/reset-password',
        builder: (_, _) => const ResetPasswordRequestScreen(),
      ),
      GoRoute(
        path: '/reset-password-form',
        builder: (_, _) => const ResetPasswordFormScreen(),
      ),
      GoRoute(
        path: '/reset-password-confirm',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return ResetPasswordConfirmScreen(email: extra?['email'] ?? '');
        },
      ),
      GoRoute(
        path: '/notifications',
        builder: (context, state) {
          final role = state.uri.queryParameters['role'] ?? 'customer';
          return NotificationScreen(role: role);
        },
      ),
      // Settings Routes
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/settings/profiles',
        builder: (context, state) => const ProfileManagementScreen(),
      ),
      GoRoute(
        path: '/profile',
        name: 'profile',
        builder: (context, state) => const ProfileScreen(),
      ),
      GoRoute(
        path: '/settings/auth',
        builder: (context, state) => const AuthSettingsScreen(),
      ),
      GoRoute(
        path: '/settings/change-password',
        builder: (context, state) => const ChangePasswordScreen(),
      ),
      GoRoute(
        path: '/settings/delete-account',
        builder: (context, state) => const DeleteAccountScreen(),
      ),
      GoRoute(
        path: '/settings/currency',
        builder: (context, state) => const CurrencySettingsScreen(),
      ),
      // ============================================
      // OWNER ROUTES
      // ============================================
      GoRoute(
        path: '/owner/customers',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return CustomerListScreen(salonId: salonId, role: 'owner');
        },
      ),
      GoRoute(
        path: '/owner/add-barber',
        name: 'addBarber',
        builder: (context, state) {
          final refresh = state.uri.queryParameters['refresh'] == 'true';
          final salonId = state.uri.queryParameters['salonId'];
          return AddBarberScreen(refresh: refresh, salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/services/add',
        name: 'addService',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          final salonBarberId = state.uri.queryParameters['salonBarberId'];
          final barberName = state.uri.queryParameters['barberName'];
          final isEditing = state.uri.queryParameters['isEditing'] == 'true';
          final serviceId = state.uri.queryParameters['serviceId'];

          if (salonId == null || salonId.isEmpty) {
            debugPrint('❌ Error: salonId is required for adding service');
            return const OwnerDashboard();
          }

          int? parsedSalonId;
          try {
            parsedSalonId = int.parse(salonId);
          } catch (e) {
            debugPrint('❌ Error parsing salonId: $e');
            return const OwnerDashboard();
          }

          int? parsedSalonBarberId;
          if (salonBarberId != null && salonBarberId.isNotEmpty) {
            try {
              parsedSalonBarberId = int.parse(salonBarberId);
            } catch (e) {
              debugPrint('❌ Error parsing salonBarberId: $e');
            }
          }

          int? parsedServiceId;
          if (serviceId != null && serviceId.isNotEmpty && isEditing) {
            try {
              parsedServiceId = int.parse(serviceId);
            } catch (e) {
              debugPrint('❌ Error parsing serviceId: $e');
            }
          }

          final decodedBarberName = barberName != null
              ? Uri.decodeComponent(barberName)
              : null;

          debugPrint(
            '📍 Navigating to Add Service - Salon ID: $parsedSalonId, Barber: $decodedBarberName, Edit: $isEditing',
          );

          return AddServiceScreen(
            salonId: parsedSalonId,
            salonBarberId: parsedSalonBarberId,
            barberName: decodedBarberName,
            isEditing: isEditing,
            serviceId: parsedServiceId,
          );
        },
      ),
      GoRoute(
        path: '/owner/services',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          final salonName = state.uri.queryParameters['salonName'];

          if (salonId == null || salonId.isEmpty) {
            debugPrint('❌ Error: salonId is required for service management');
            return const OwnerDashboard();
          }

          int? parsedSalonId;
          try {
            parsedSalonId = int.parse(salonId);
          } catch (e) {
            debugPrint('❌ Error parsing salonId: $e');
            return const OwnerDashboard();
          }

          final decodedSalonName = salonName != null
              ? Uri.decodeComponent(salonName)
              : 'Salon';

          debugPrint(
            '📍 Navigating to Service Management - Salon ID: $parsedSalonId, Name: $decodedSalonName',
          );

          return ServiceManagementScreen(
            salonId: parsedSalonId,
            salonName: decodedSalonName,
          );
        },
      ),
      GoRoute(
        path: '/owner/salon/:salonId/barber/:barberId/add-service',
        name: 'addBarberService',
        pageBuilder: (context, state) {
          final salonId = state.pathParameters['salonId']!;
          final barberId = state.pathParameters['barberId']!;
          final extra = state.extra as Map<String, dynamic>?;

          return MaterialPage(
            key: state.pageKey,
            child: AddBarberServiceScreen(
              salonId: salonId,
              barberId: barberId,
              salonBarberId: extra?['salonBarberId'],
              barberName: extra?['barberName'],
            ),
          );
        },
      ),
      GoRoute(
        path: '/owner/salon/create',
        name: 'createSalon',
        builder: (context, state) => const CreateSalonScreen(),
      ),
      GoRoute(
        path: '/owner/salon/edit',
        builder: (context, state) {
          final salonIdStr = state.uri.queryParameters['salonId'];
          if (salonIdStr == null) {
            return const OwnerDashboard();
          }
          final salonId = int.parse(salonIdStr);
          return EditSalonScreen(salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/barber-schedule',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return BarberScheduleScreen(salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/barber-leaves',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return BarberLeavesScreen(salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/barbers',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return BarberListScreen(salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/edit-barber-services',
        builder: (context, state) {
          final barberId = state.uri.queryParameters['barberId']!;
          final salonId = state.uri.queryParameters['salonId']!;
          return EditBarberServicesScreen(barberId: barberId, salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/salon/holidays',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          final salonName = state.uri.queryParameters['salonName'] ?? 'Salon';
          if (salonId == null) return const OwnerDashboard();
          return SalonHolidaysScreen(
            salonId: int.parse(salonId),
            salonName: salonName,
          );
        },
      ),
      GoRoute(
        path: '/owner/offers/:salonId',
        name: 'owner-offers',
        builder: (context, state) {
          final salonId = state.pathParameters['salonId'];
          return OwnerOffersScreen(salonId: salonId);
        },
      ),
      GoRoute(
        path: '/owner/appointments',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          final filter = state.uri.queryParameters['filter'];
          return AppointmentsScreen(salonId: salonId, filter: filter);
        },
      ),
      GoRoute(
        path: '/owner/reviews',
        builder: (context, state) => OwnerReviewsScreen(
          salonId: int.tryParse(state.uri.queryParameters['salonId'] ?? ''),
        ),
      ),
      GoRoute(
        path: '/owner/revenue',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return RevenueScreen(salonId: salonId, role: 'owner');
        },
      ),
      GoRoute(
        path: '/owner/reports',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return ReportsScreen(salonId: salonId, role: 'owner');
        },
      ),
      GoRoute(
        path: '/owner/analytics',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return AnalyticsScreen(salonId: salonId, role: 'owner');
        },
      ),

      // ============================================
      // CUSTOMER ROUTES
      // ============================================
      GoRoute(
        path: '/customer',
        builder: (_, _) {
          debugPrint('🏠 Navigating to CustomerDashboard');
          return const CustomerDashboard();
        },
      ),
      GoRoute(
        path: '/customer/booking-flow',
        name: 'booking-flow',
        builder: (context, state) {
          final salon = state.extra as Map<String, dynamic>?;
          return BookingFlowScreen(initialSalon: salon);
        },
      ),
      GoRoute(
        path: '/customer/vip-booking',
        name: 'vip-booking',
        builder: (context, state) {
          final salon = state.extra as Map<String, dynamic>?;
          return VIPBookingScreen(initialSalon: salon);
        },
      ),
      GoRoute(
        path: '/customer/salon-profile',
        name: 'salon-profile',
        builder: (context, state) {
          // Falls back to an empty map instead of crashing when `extra`
          // is missing (stale deep link, browser back/forward on web...).
          final salon = Map<String, dynamic>.from(
            state.extra as Map<String, dynamic>? ?? <String, dynamic>{},
          );
          // /customer/salon-profile?id=12 (link from the public page)
          final id = int.tryParse(state.uri.queryParameters['id'] ?? '');
          if (salon['id'] == null && id != null) salon['id'] = id;
          if (salon['id'] == null) return const CustomerDashboard();
          return SalonProfileScreen(key: ValueKey(salon['id']), salon: salon);
        },
      ),
      GoRoute(
        path: '/customer/my-bookings',
        name: 'my-bookings',
        builder: (context, state) => const MyBookingsScreen(),
      ),
      GoRoute(
        path: '/customer/offers',
        name: 'customer-offers',
        builder: (context, state) => const OffersScreen(),
      ),
      GoRoute(
        path: '/customer/my-salons',
        name: 'my-salons',
        builder: (context, state) => const FollowedSalonsScreen(),
      ),
      GoRoute(
        path: '/customer/search-salons',
        name: 'search-salons',
        builder: (context, state) => const SearchSalonsScreen(),
      ),
      GoRoute(
        path: '/customer/history',
        name: 'customer-history',
        builder: (context, state) => const CustomerHistoryScreen(),
      ),
      GoRoute(
        path: '/customer/loyalty',
        builder: (context, state) => const LoyaltyScreen(),
      ),

      // ============================================
      // BABER ROUTES
      // ============================================
      GoRoute(
        path: '/barber/appointments',
        name: 'barber-appointments',
        builder: (context, state) => const BarberAppointmentsScreen(),
      ),
      GoRoute(
        path: '/barber/revenue',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return RevenueScreen(salonId: salonId, role: 'barber');
        },
      ),
      GoRoute(
        path: '/barber/reports',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return ReportsScreen(salonId: salonId, role: 'barber');
        },
      ),
      GoRoute(
        path: '/barber/analytics',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return AnalyticsScreen(salonId: salonId, role: 'barber');
        },
      ),
      GoRoute(
        path: '/barber/schedule',
        name: 'barber-schedule',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return BarberScheduleViewScreen(salonId: salonId);
        },
      ),
      GoRoute(
        path: '/barber/reviews',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return BarberReviewsScreen(salonId: salonId, barberId: null);
        },
      ),
      GoRoute(
        path: '/barber/customers',
        builder: (context, state) {
          final salonId = state.uri.queryParameters['salonId'];
          return CustomerListScreen(salonId: salonId, role: 'barber');
        },
      ),

      // ============================================
      // subscription
      // ============================================
      GoRoute(
        path: '/subscription/plans',
        name: 'subscription_plans',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return PlansComparisonScreen(
            salonId: extra?['salonId'] as int,
            ownerId: extra?['ownerId'] as String,
          );
        },
      ),
      GoRoute(
        path: '/subscription/history',
        name: 'subscription_history',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return PaymentHistoryScreen(ownerId: extra?['ownerId'] as String);
        },
      ),
      GoRoute(
        path: '/payment-return',
        name: 'payment_return',
        builder: (context, state) {
          final q = state.uri.queryParameters;
          return PaymentReturnScreen(
            salonId: int.tryParse(q['salon'] ?? ''),
            planName: q['plan'],
            status: q['payment'] ?? 'return',
            previousExpiryMs: int.tryParse(q['prev'] ?? ''),
            homePath: '/owner', // ඔයාගේ owner dashboard route එක
          );
        },
      ),
      GoRoute(
        path: '/customer/pro',
        name: 'customer_pro',
        builder: (context, state) => CustomerProScreen(
          returnStatus:
              state.uri.queryParameters['payment'], // 'return' | 'cancel'
        ),
      ),
    ],
  );
}

// ====================
// STARTUP LOADER (replaces the old SplashScreen)
// ====================
// Logo eka mada thiyala, logo eke outline eka vata karakenawa wage loading
// ring ekak (comet tail ekak ekka). Web eke index.html cover eke ring ekatama
// match wenawa (logo 88, gap 2, stroke 3 => 98px), so cover eken Flutter
// ekata maru wenakota jump ekak penne na.
// Router redirect eka '/' eka resolve karana thuru podi welawata witharai
// pennanne, so blank frame ekak hari second splash ekak hari penne na.
class _StartupLoader extends StatefulWidget {
  const _StartupLoader();

  @override
  State<_StartupLoader> createState() => _StartupLoaderState();
}

class _StartupLoaderState extends State<_StartupLoader>
    with SingleTickerProviderStateMixin {
  // index.html eke --logo / --gap / --stroke wage same values.
  static const double _logoSize = 88;
  static const double _ringGap = 2; // 0 = ring eka logo edge ekatama
  static const double _ringStroke = 3;

  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const double canvasSize = _logoSize + (_ringGap + _ringStroke) * 2;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Center(
        child: SizedBox(
          width: canvasSize,
          height: canvasSize,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Logo in the center
              ClipOval(
                child: Image.asset(
                  'assets/images/logo.png',
                  width: _logoSize,
                  height: _logoSize,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      const SizedBox(width: _logoSize, height: _logoSize),
                ),
              ),

              // Ring eka logo eke outline eka vata karakenawa.
              // RepaintBoundary: ring eka witharai repaint wenne.
              RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _controller,
                  builder: (context, _) {
                    return CustomPaint(
                      size: const Size(canvasSize, canvasSize),
                      painter: _OutlineRingPainter(
                        progress: _controller.value,
                        color: primary,
                        trackColor: isDark
                            ? Colors.white.withValues(alpha: 0.15)
                            : primary.withValues(alpha: 0.15),
                        strokeWidth: _ringStroke,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OutlineRingPainter extends CustomPainter {
  final double progress; // 0.0 -> 1.0 (one full rotation)
  final Color color;
  final Color trackColor;
  final double strokeWidth;

  _OutlineRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    // 1) Faint static track - full circle
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    // 2) Rotating comet: tail eka fade wela head eka solid
    const double twoPi = 6.283185307179586;
    final angle = progress * twoPi - twoPi / 4;

    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: twoPi,
        colors: [
          color.withValues(alpha: 0.0),
          color.withValues(alpha: 0.0),
          color,
        ],
        stops: const [0.0, 0.39, 1.0],
        transform: GradientRotation(angle),
      ).createShader(rect);

    canvas.drawArc(rect, angle, twoPi, false, arcPaint);
  }

  @override
  bool shouldRepaint(covariant _OutlineRingPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.trackColor != trackColor ||
      old.strokeWidth != strokeWidth;
}

// ====================
// MAIN APP - UPDATED WITH CONTEXT EXTENSIONS
// ====================
class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  late final NetworkService _networkService;
  StreamSubscription<bool>? _networkSub;
  bool _offline = false;

  // Large screen (tablet / foldable) = shortest side >= 600dp.
  // Android 16 ignores orientation locks on these, so we only lock to
  // portrait on phones and let large screens rotate freely.
  static const double _largeScreenBreakpoint = 600;
  // Max content width on tablets (mobile only; web is untouched).
  static const double _maxContentWidth = 840;
  bool? _isLargeScreen;

  // NOTE: the restore / reactivate dialogs were removed. That flow now
  // lives on the /account-restore-pending page (PendingRestoreScreen).

  @override
  void initState() {
    super.initState();
    _initNetworkMonitoring();
    themeNotifier.addListener(_onThemeChanged);

    // Keep the OS in sync with the platform brightness when the user's
    // preference is ThemeMode.system.
    WidgetsBinding.instance.addObserver(this);

    // Re-apply the status bar style once the widget tree exists, in
    // case ThemeNotifier finished loading the saved preference after
    // the best-effort call made in main().
    WidgetsBinding.instance.addPostFrameCallback((_) {
      applySystemUIOverlayStyle(_resolveIsDark());
    });
  }

  @override
  void didChangePlatformBrightness() {
    super.didChangePlatformBrightness();
    if (themeNotifier.currentTheme == ThemeMode.system) {
      applySystemUIOverlayStyle(_resolveIsDark());
      if (mounted) setState(() {});
    }
  }

  void _onThemeChanged() {
    applySystemUIOverlayStyle(_resolveIsDark());
    setState(() {});
  }

  // Phones: portrait only. Tablets / foldables (inner screen): all
  // orientations. Called from the MaterialApp builder, but the platform
  // call only runs when the phone/tablet state actually changes
  // (e.g. fold / unfold), never on every rebuild.
  void _applyOrientationPolicy(BuildContext context) {
    if (kIsWeb) return;

    final shortestSide = MediaQuery.of(context).size.shortestSide;
    final isLarge = shortestSide >= _largeScreenBreakpoint;
    if (_isLargeScreen == isLarge) return;
    _isLargeScreen = isLarge;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setPreferredOrientations(
        isLarge
            ? DeviceOrientation.values
            : const [DeviceOrientation.portraitUp],
      );
    });
  }

  void _initNetworkMonitoring() {
    // ✅ Supabase url + key දෙනවා - ඒ server එකම ping කරන්න.
    // (Singleton - වෙන තැනක NetworkService() කිව්වත් මේ instance එකමයි.)
    _networkService = NetworkService(
      supabaseUrl: environment.supabaseUrl,
      apiKey: environment.supabaseAnonKey,
    );

    // ✅ Service එක "changes only" emit කරන නිසා, මුල් status එක
    // ගන්නත් isOnline බලනවා.
    _offline = !_networkService.isOnline;

    _networkSub = _networkService.onStatusChange.listen((online) {
      debugPrint('🌐 MyApp network listener: online=$online');
      final wasOffline = _offline;
      if (mounted) setState(() => _offline = !online);
      // Only on an OFFLINE → ONLINE transition: re-verify the profile so
      // a failed check (and the frozen router) recovers without
      // restarting the app. (Never on every status tick.)
      if (online && wasOffline) {
        appState.refreshState(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _networkSub?.cancel();
    _networkService.dispose();
    // The mobile deep-link stream subscription is intentionally not
    // cancelled here - it's a global, app-lifetime listener.
    themeNotifier.removeListener(_onThemeChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // ✅ Subscription provider — app එකේ හැම තැනකම access කරන්න පුළුවන්
        ChangeNotifierProvider(create: (_) => SubscriptionProvider()),
        ChangeNotifierProvider(create: (_) => CustomerProProvider()),
        // ✅ Staff roles (cashier / admin) - loads itself on sign-in, clears on sign-out
        ChangeNotifierProvider(create: (_) => StaffAccessProvider()),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        scaffoldMessengerKey: messengerKey,
        debugShowCheckedModeBanner: false,
        title: 'Beautibooker',

        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: themeNotifier.currentTheme,

        builder: (context, child) {
          _applyOrientationPolicy(context);

          // ✅ EDGE-TO-EDGE: SafeArea for Android 16
          // AbsorbPointer removed: a false "offline" used to make the
          // whole app untouchable. Now only the banner shows.
          final Widget content = SafeArea(
            bottom: false,
            child: child ?? const SizedBox(),
          );

          // Mobile / tablet: keep content in a centered column on wide
          // screens so the UI does not stretch. Web keeps its own layout.
          final Widget body = kIsWeb
              ? content
              : ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: _maxContentWidth,
                      ),
                      child: content,
                    ),
                  ),
                );

          return AppUpdateGate(
            child: Stack(
              children: [
                body,
                if (_offline)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      top: false,
                      child: NetworkBanner(offline: _offline),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

// ====================
// ERROR APP - AppTheme based
// ====================
class _ErrorApp extends StatelessWidget {
  final String error;
  const _ErrorApp({required this.error});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: AppTheme.lightTheme,
      // Builder gives a context that IS a descendant of this MaterialApp,
      // so the context extensions (Theme.of(context)) resolve correctly.
      home: Builder(
        builder: (context) => Scaffold(
          backgroundColor: context.backgroundColor,
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(context.responsivePadding),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 64,
                    color: context.errorColor,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Unable to Start App',
                    style: context.headlineSmall.copyWith(
                      color: context.textColor,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    error,
                    textAlign: TextAlign.center,
                    style: context.bodyMedium.copyWith(
                      color: context.secondaryTextColor,
                    ),
                  ),
                  const SizedBox(height: 30),
                  ElevatedButton(
                    onPressed: () => main(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: context.primaryColor,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Restart App'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ====================
// ROUTE OBSERVER
// ====================
class MyRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (kDebugMode) debugPrint('🚀 Pushed: ${route.settings.name}');
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (kDebugMode) debugPrint('🔙 Popped: ${route.settings.name}');
  }
}
