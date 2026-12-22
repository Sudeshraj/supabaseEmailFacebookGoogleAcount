import 'package:flutter/material.dart';
import 'package:flutter_application_1/main.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:go_router/go_router.dart';
// ✅ අලුතෙන් import කරන්න
import 'package:flutter_application_1/alertBox/show_logout_conf.dart';

class WelcomeScreen extends StatefulWidget {
  final void Function(String) onNext;

  const WelcomeScreen({
    super.key,
    required this.onNext,
    required void Function() onBack,
  });

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  late Animation<Offset> _slideAnimation;

  // ✅ Role colors - using theme colors
  static const Color _customerGreen = Color(0xFF43A047);
  static const Color _businessBlue = Color(0xFF1E88E5);
  static const Color _employeeOrange = Color(0xFFFF9800);

  // Guards against double taps
  bool _picked = false;
  bool _loggingOut = false;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );

    _fadeAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOut,
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.05),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

    _controller.forward();
  }

  /// Role pick with a short lock so a double tap can't navigate twice.
  void _pickRole(String role) {
    if (_picked) return;
    _picked = true;
    widget.onNext(role);
    Future.delayed(const Duration(seconds: 1), () {
      if (mounted) _picked = false;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // ✅ වෙනස් කළ logout method එක - SideMenu එකේ dialog එක use කරනවා
  Future<void> _handleLogout() async {
    debugPrint('📍 Logout button pressed');

    if (!mounted) return;

    // ✅ SideMenu එකේ තියෙන showLogoutConfirmation use කරන්න
    showLogoutConfirmation(
      context,
      onLogoutConfirmed: () async {
        debugPrint('✅ Logout confirmed');

        if (!mounted || _loggingOut) return;
        _loggingOut = true;
        final rootNav = Navigator.of(context, rootNavigator: true);

        // Loading dialog
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => const Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: EdgeInsets.all(0),
            child: Center(child: CircularProgressIndicator(color: Colors.white)),
          ),
        );

        try {
          await appState.logoutForContinue();

          // Close the loading dialog first, otherwise it can stay on top
          // of the next screen.
          if (rootNav.canPop()) rootNav.pop();

          if (!mounted) return;

          debugPrint('📍 Navigating to /');
          context.go('/');
        } catch (e) {
          debugPrint('❌ Logout error: $e');
          _loggingOut = false;

          // Close the loading dialog
          if (rootNav.canPop()) rootNav.pop();

          if (!mounted) return;

          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Could not sign out. Please try again.'),
              backgroundColor: Colors.red,
              duration: Duration(seconds: 3),
            ),
          );
        }
      },
    );
  }

  // ============================================================
  // ✅ Circular logo - image clipped to a perfect circle, no
  // background colour / gradient / glow behind it.
  // ============================================================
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

  Widget _roleCard({
    required String image,
    required String title,
    required IconData fallbackIcon,
    required Color accentColor,
    required VoidCallback onTap,
  }) {
    final isDark = context.isDarkMode;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        splashColor: accentColor.withValues(alpha: 0.2),
        highlightColor: accentColor.withValues(alpha: 0.1),
        child: AspectRatio(
          aspectRatio: 3 / 4,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: accentColor.withValues(alpha: 0.4),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: accentColor.withValues(alpha: 0.15),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                  spreadRadius: -2,
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.asset(
                    image,
                    fit: BoxFit.cover,
                    cacheWidth: 300,
                    cacheHeight: 400,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (context, error, stackTrace) {
                      return Container(
                        color: isDark ? Colors.grey[800] : Colors.grey[300],
                        child: Icon(
                          fallbackIcon,
                          color: accentColor.withValues(alpha: 0.3),
                          size: 50,
                        ),
                      );
                    },
                  ),
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            accentColor.withValues(alpha: 0.5),
                            accentColor.withValues(alpha: 0.8),
                          ],
                          stops: const [0.4, 0.7, 1.0],
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 8,
                    left: 8,
                    right: 8,
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        shadows: [
                          Shadow(
                            color: Colors.black26,
                            blurRadius: 4,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionButton({
    required String label,
    required Color color,
    required VoidCallback onPressed,
    IconData? icon,
  }) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: color.withValues(alpha: 0.1),
          foregroundColor: color,
          elevation: 0,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
            side: BorderSide(color: color.withValues(alpha: 0.5), width: 1),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 20),
              const SizedBox(width: 8),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final backgroundColor = context.backgroundColor;
    final textColor = context.textColor;
    final secondaryTextColor = context.secondaryTextColor;

    final size = MediaQuery.sizeOf(context);
    final bool isWeb = size.width > 700;
    final bool isTablet = size.width > 600 && size.width <= 700;
    final double maxWidth = isWeb ? 560 : (isTablet ? 600 : double.infinity);
    final double horizontalPadding = isWeb ? 32.0 : 20.0;

    return Scaffold(
      backgroundColor: backgroundColor,
      body: SafeArea(
        child: FadeTransition(
          opacity: _fadeAnimation,
          child: SlideTransition(
            position: _slideAnimation,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontalPadding,
                    vertical: isWeb ? 32 : 24,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header with Logo
                      Stack(
                        children: [
                          Container(
                            margin: const EdgeInsets.only(top: 10, bottom: 25),
                            child: Center(
                              child: Column(
                                children: [
                                  // Logo (circle)
                                  _buildLogo(size: isWeb ? 72 : 80),
                                  const SizedBox(height: 15),
                                  Text(
                                    'Welcome to Beautibooker',
                                    style: TextStyle(
                                      color: textColor,
                                      fontSize: 24,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Choose your role to continue',
                                    style: TextStyle(
                                      color: secondaryTextColor,
                                      fontSize: 16,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 32),
                      // Role Cards
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _roleCard(
                              image: 'assets/images/saloncus.webp',
                              title: 'Customer',
                              fallbackIcon: Icons.person,
                              accentColor: _customerGreen,
                              onTap: () => _pickRole('customer'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _roleCard(
                              image: 'assets/images/salon.webp',
                              title: 'Business Owner',
                              fallbackIcon: Icons.business,
                              accentColor: _businessBlue,
                              onTap: () => _pickRole('owner'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _roleCard(
                              image: 'assets/images/barber.webp',
                              title: 'Employee',
                              fallbackIcon: Icons.work,
                              accentColor: _employeeOrange,
                              onTap: () => _pickRole('barber'),
                            ),
                          ),
                        ],
                      ),
                      
                      const SizedBox(height: 32),
                      // Action Buttons
                      _actionButton(
                        label: 'Create Customer account',
                        color: _customerGreen,
                        icon: Icons.person_add_alt_1,
                        onPressed: () => _pickRole('customer'),
                      ),
                      const SizedBox(height: 12),
                      _actionButton(
                        label: 'Create business account',
                        color: _businessBlue,
                        icon: Icons.storefront,
                        onPressed: () => _pickRole('owner'),
                      ),
                      const SizedBox(height: 12),
                      _actionButton(
                        label: 'Create Employee account',
                        color: _employeeOrange,
                        icon: Icons.person_add,
                        onPressed: () => _pickRole('barber'),
                      ),
                      const SizedBox(height: 16),
                      // ✅ Logout button - දැන් SideMenu එකේ dialog එකම use කරනවා
                      Center(
                        child: TextButton(
                          onPressed: _handleLogout,
                          style: TextButton.styleFrom(
                            foregroundColor: secondaryTextColor,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.logout,
                                size: 18,
                                color: secondaryTextColor,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Sign Out',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  color: secondaryTextColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}