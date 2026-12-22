import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../functions/open_email.dart';
import 'package:flutter_application_1/services/session_manager.dart';

class EmailVerifyChecker extends StatefulWidget {
  const EmailVerifyChecker({super.key});

  @override
  State<EmailVerifyChecker> createState() => _EmailVerifyCheckerState();
}

class _EmailVerifyCheckerState extends State<EmailVerifyChecker>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final supabase = Supabase.instance.client;

  bool canResend = true;
  int remainingSeconds = 0;
  Timer? resendTimer;

  late final AnimationController _controller;
  late final Animation<double> _scaleAnim;
  late final Animation<double> _fadeAnim;

  StreamSubscription<AuthState>? _authSub;

  // Email confirmation happens in the browser, so the app has to find out
  // about it in one of three ways (whichever comes first wins):
  //   1. the auth state listener (deep link / fresh session),
  //   2. the app coming back to the foreground,
  //   3. a periodic poll as a last-resort safety net.
  Timer? _pollTimer;
  bool _verifiedHandled = false;
  bool _checking = false;
  bool _resending = false;
  bool _loggingOut = false;

  // Email shown on screen (loaded once, not on every rebuild).
  String? _email;

  // ------------------------------------------------------------
  // INIT
  // ------------------------------------------------------------
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _setupAnimation();
    _restoreCooldown();
    _loadEmail();
    _startAuthListener();
    _startPolling();

    // Check once immediately, in case the user already verified.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkEmailVerified();
    });
  }

  // ------------------------------------------------------------
  // ANIMATION
  // ------------------------------------------------------------
  void _setupAnimation() {
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );

    _fadeAnim = CurvedAnimation(parent: _controller, curve: Curves.easeIn);

    _scaleAnim = Tween<double>(
      begin: 0.9,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutBack));

    _controller.forward();
  }

  // ------------------------------------------------------------
  // LIFECYCLE — check when the app comes back to the foreground
  // ------------------------------------------------------------
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      debugPrint('📲 App resumed — checking email verification status');
      _checkEmailVerified();
    }
  }

  // ------------------------------------------------------------
  // AUTH STATE LISTENER
  // ------------------------------------------------------------
  void _startAuthListener() {
    _authSub = supabase.auth.onAuthStateChange.listen(
      (data) {
        if (_verifiedHandled || _loggingOut) return;
        debugPrint('🔔 Auth event on verify screen: ${data.event}');

        // If the event already carries a verified user, no network call needed.
        if (data.session?.user.emailConfirmedAt != null) {
          _onVerified();
          return;
        }

        // NOTE: tokenRefreshed is intentionally NOT handled here. The check
        // itself refreshes the session, so reacting to that event would
        // trigger another refresh, and so on forever.
        if (data.event == AuthChangeEvent.userUpdated ||
            data.event == AuthChangeEvent.signedIn) {
          _checkEmailVerified();
        }
      },
      onError: (Object e) {
        debugPrint('⚠️ Auth listener error on verify screen: $e');
      },
    );
  }

  // ------------------------------------------------------------
  // PERIODIC POLL
  // ------------------------------------------------------------
  void _startPolling() {
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      _checkEmailVerified();
    });
  }

  // ------------------------------------------------------------
  // THE ACTUAL CHECK
  // ------------------------------------------------------------
  Future<void> _checkEmailVerified() async {
    if (_verifiedHandled || _loggingOut || _checking || !mounted) return;

    _checking = true;
    try {
      // Ask the server directly; the cached user won't reflect a
      // confirmation that happened in the browser.
      final response = await supabase.auth.refreshSession();
      final user = response.user ?? supabase.auth.currentUser;

      if (user?.emailConfirmedAt != null) {
        await _onVerified();
      }
    } catch (e) {
      // No active session yet / network hiccup / not verified yet —
      // expected while the user hasn't clicked the link. Retry later.
      debugPrint('ℹ️ Verification check: not verified yet ($e)');
    } finally {
      _checking = false;
    }
  }

  Future<void> _onVerified() async {
    if (_verifiedHandled || _loggingOut) return;
    _verifiedHandled = true;

    debugPrint('✅ Email verified! Redirecting to /reg');
    _pollTimer?.cancel();
    _authSub?.cancel();

    // Refresh global app state so the router's redirect logic
    // (which reads appState.emailVerified) sees the change too.
    try {
      await appState.refreshState();
    } catch (e) {
      debugPrint('⚠️ refreshState failed after verification: $e');
    }

    if (!mounted) return;
    context.go('/reg');
  }

  // ------------------------------------------------------------
  // RESTORE COOLDOWN
  // ------------------------------------------------------------
  Future<void> _restoreCooldown() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastSent = prefs.getInt('lastVerificationSent') ?? 0;

      if (lastSent == 0) return;

      final now = DateTime.now().millisecondsSinceEpoch;
      const cooldownMs = 30 * 1000;

      final diff = now - lastSent;
      if (diff >= 0 && diff < cooldownMs) {
        final remaining = ((cooldownMs - diff) / 1000).ceil();
        if (!mounted) return;
        startCooldown(remaining);
      }
    } catch (e) {
      debugPrint('⚠️ Could not restore resend cooldown: $e');
    }
  }

  // ------------------------------------------------------------
  // RESOLVE EMAIL
  // ------------------------------------------------------------
  Future<String?> _resolveEmail() async {
    final currentEmail = supabase.auth.currentUser?.email;
    if (currentEmail != null && currentEmail.isNotEmpty) return currentEmail;

    try {
      final recentUser = await SessionManager.getMostRecentUser();
      final recentEmail = recentUser?['email']?.toString();
      if (recentEmail != null && recentEmail.isNotEmpty) return recentEmail;

      final lastUser = await SessionManager.getLastUser();
      final lastEmail = lastUser?['email']?.toString();
      if (lastEmail != null && lastEmail.isNotEmpty) return lastEmail;
    } catch (e) {
      debugPrint('⚠️ Could not resolve email: $e');
    }

    return null;
  }

  Future<void> _loadEmail() async {
    final email = await _resolveEmail();
    if (!mounted) return;
    setState(() => _email = email);
  }

  // ------------------------------------------------------------
  // COOLDOWN TIMER
  // ------------------------------------------------------------
  void startCooldown(int seconds) {
    if (!mounted) return;
    resendTimer?.cancel();

    setState(() {
      canResend = false;
      remainingSeconds = seconds;
    });

    resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }

      if (remainingSeconds <= 1) {
        timer.cancel();
        setState(() {
          canResend = true;
          remainingSeconds = 0;
        });
      } else {
        setState(() => remainingSeconds--);
      }
    });
  }

  // ------------------------------------------------------------
  // RESEND EMAIL
  // ------------------------------------------------------------
  bool _isRateLimitError(Object e) {
    if (e is AuthException) {
      final status = e.statusCode;
      final msg = e.message.toLowerCase();
      return status == '429' ||
          msg.contains('rate limit') ||
          msg.contains('seconds') ||
          msg.contains('too many');
    }
    return false;
  }

  Future<void> resendVerification() async {
    if (!canResend || _resending) return;
    _resending = true;

    try {
      final email = _email ?? await _resolveEmail();
      if (email == null) {
        if (!mounted) return;
        context.showErrorSnackBar("Session expired. Please login again.");
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch;

      try {
        await supabase.auth.resend(type: OtpType.signup, email: email);

        await prefs.setInt('lastVerificationSent', now);
        if (!mounted) return;
        startCooldown(30);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Verification email sent.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } catch (e) {
        debugPrint('❌ Resend verification failed: $e');
        if (!mounted) return;

        if (_isRateLimitError(e)) {
          await prefs.setInt('lastVerificationSent', now);
          if (!mounted) return;
          startCooldown(30);
          context.showWarningSnackBar(
            "Please wait before resending verification.",
          );
        } else {
          context.showErrorSnackBar(
            "Could not resend the email. Please check your connection and try again.",
          );
        }
      }
    } finally {
      _resending = false;
    }
  }

  // ------------------------------------------------------------
  // LOGOUT
  // ------------------------------------------------------------
  Future<void> logout() async {
    if (_loggingOut) return;
    _loggingOut = true;
    _pollTimer?.cancel();
    _authSub?.cancel();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('lastVerificationSent');
      await appState.logoutForContinue();
    } catch (e) {
      debugPrint('Logout error: $e');
    }

    if (!mounted) return;
    context.go('/');
  }

  // ------------------------------------------------------------
  // OPEN EMAIL APP
  // ------------------------------------------------------------
  Future<void> _openEmailApp() async {
    final email = _email ?? await _resolveEmail();

    if (!mounted) return;

    openEmailApp(context, email);
  }

  // ------------------------------------------------------------
  // BUTTONS
  // ------------------------------------------------------------
  Widget _primaryButton({
    required String text,
    required IconData icon,
    required VoidCallback? onPressed,
    bool enabled = true,
  }) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;

    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        icon: Icon(icon, color: Colors.white),
        onPressed: enabled ? onPressed : null,
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryColor,
          disabledBackgroundColor: isDark
              ? Colors.white12
              : Colors.grey.shade300,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
        ),
        label: Text(
          text,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _outlineButton({
    required String text,
    required IconData icon,
    required VoidCallback? onPressed,
    Color? color,
  }) {
    final isDark = context.isDarkMode;
    final primaryColor = context.primaryColor;
    final buttonColor = color ?? primaryColor;

    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        icon: Icon(icon, color: buttonColor),
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          side: BorderSide(
            color: isDark ? buttonColor.withValues(alpha: 0.5) : buttonColor,
          ),
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          backgroundColor: isDark
              ? buttonColor.withValues(alpha: 0.1)
              : buttonColor.withValues(alpha: 0.05),
          foregroundColor: buttonColor,
        ),
        label: Text(
          text,
          style: TextStyle(color: buttonColor, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  // ------------------------------------------------------------
  // BUILD
  // ------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final backgroundColor = context.backgroundColor;
    final primaryColor = context.primaryColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    final size = MediaQuery.of(context).size;
    final bool isWeb = size.width > 700;
    final double maxWidth = isWeb ? 480 : double.infinity;

    return Scaffold(
      backgroundColor: backgroundColor,
      body: SafeArea(
        child: SingleChildScrollView(
          child: Center(
            child: FadeTransition(
              opacity: _fadeAnim,
              child: ScaleTransition(
                scale: _scaleAnim,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: size.height - 40),
                    child: Container(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 20,
                      ),
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.03)
                            : Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: isDark ? Colors.white12 : Colors.grey.shade200,
                        ),
                      ),
                      child: Column(
                        children: [
                          // 🔙 Back Button
                          Align(
                            alignment: Alignment.topLeft,
                            child: IconButton(
                              icon: Icon(
                                Icons.arrow_back_ios_new_rounded,
                                color: textColor,
                                size: 22,
                              ),
                              onPressed: _loggingOut
                                  ? null
                                  : () => context.go('/'),
                            ),
                          ),

                          Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox(height: 12),
                              Icon(
                                Icons.mark_email_read_rounded,
                                size: 70,
                                color: primaryColor,
                              ),
                              const SizedBox(height: 24),
                              Text(
                                "Verify your email",
                                style: TextStyle(
                                  color: textColor,
                                  fontSize: 22,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                "We've sent a verification link to:",
                                textAlign: TextAlign.center,
                                style: TextStyle(color: secondaryTextColor),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _email ?? 'your email',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: primaryColor,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                "Open it to continue.",
                                textAlign: TextAlign.center,
                                style: TextStyle(color: secondaryTextColor),
                              ),
                              const SizedBox(height: 24),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: primaryColor,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    "Waiting for verification…",
                                    style: TextStyle(color: secondaryTextColor),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 30),

                              _primaryButton(
                                text: canResend
                                    ? "Resend Verification Email"
                                    : "Wait $remainingSeconds s",
                                icon: Icons.refresh,
                                enabled: canResend && !_loggingOut,
                                onPressed: resendVerification,
                              ),
                              const SizedBox(height: 12),

                              _outlineButton(
                                text: "Open Email App",
                                icon: Icons.open_in_new,
                                onPressed: _loggingOut
                                    ? null
                                    : () => _openEmailApp(),
                              ),
                              const SizedBox(height: 12),

                              _outlineButton(
                                text: "Logout",
                                icon: Icons.logout,
                                color: Colors.redAccent,
                                onPressed: _loggingOut ? null : () => logout(),
                              ),
                              const SizedBox(height: 12),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    resendTimer?.cancel();
    _pollTimer?.cancel();
    _authSub?.cancel();
    _controller.dispose();
    super.dispose();
  }
}