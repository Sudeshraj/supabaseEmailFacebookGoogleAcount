// ignore_for_file: unused_field
import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_application_1/observers/route_observers.dart';
import 'package:flutter_application_1/services/notification_service.dart';
import 'package:flutter_application_1/services/permission_service.dart';
import 'package:flutter_application_1/services/permission_manager.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/services/timezone_service.dart';
import 'package:flutter_application_1/widgets/permission_card.dart';
import 'package:flutter_application_1/widgets/side_menu.dart';
import 'package:flutter_application_1/widgets/staff_tools.dart';
import 'package:flutter_application_1/widgets/dashboard_stat_card.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/services/ad_service.dart';
import 'package:flutter_application_1/widgets/ad_banner.dart';
import 'package:flutter_application_1/screens/owner/owner_reviews_screen.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_platform/universal_platform.dart';
import 'package:url_launcher/url_launcher.dart';

import '../subscription/providers/subscription_provider.dart';
import '../../services/session_manager.dart';

/// Backward-compatible alias: other files that imported `routeObserver`
/// from this file keep working, but it now points to the shared observer
/// that is registered in the router (same one the customer dashboard uses).
final routeObserver = ownerdashboardRouteObs;

class OwnerDashboard extends StatefulWidget {
  const OwnerDashboard({super.key});

  @override
  State<OwnerDashboard> createState() => _OwnerDashboardState();
}

class _OwnerDashboardState extends State<OwnerDashboard>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin, RouteAware {
  bool _drawerOpen = false; // web ad is hidden under the drawer
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final NotificationService _notificationService = NotificationService();
  final PermissionService _permissionService = PermissionService();
  final PermissionManager _permissionManager = PermissionManager();

  // ==================== ✅ CURRENCY + TIMEZONE ====================
  final CurrencyService _currencyService = CurrencyService.instance;
  String _salonCurrencyCode = 'LKR';

  // ✅ SALON TIMEZONE (loaded from DB, for time conversions)
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';
  String _salonTimezone = _kDefaultSalonTimezone;

  // ✅ Cached "today" per timezone (perf)
  String? _cachedSalonToday;
  String? _cachedTimezoneForToday;

  // ==================== ✅ ROLE IDS (dynamic, loaded once) ====================
  int? _ownerRoleId;
  int? _barberRoleId;

  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  bool _hasPermission = false;
  bool _showPermissionCard = false;
  bool _isRequestingPermission = false; // ✅ NEW: browser/system prompt open
  bool _isLoading = true;
  bool _isSwitchingSalon = false;

  /// ✅ Operation token to avoid stale salon-switch races
  int _switchOperationToken = 0;

  bool _isActive = true;
  bool _isCheckingStatus = true;

  // Dashboard data
  int _completedToday = 0;
  int _pendingBookings = 0;
  int _todayAppointments = 0;
  double _totalRevenue = 0.0;
  int _totalCustomers = 0;
  int _activeBarbers = 0;

  // Multiple salons support
  List<Map<String, dynamic>> _ownerSalons = [];
  String? _selectedSalonId;
  String? _selectedSalonName;

  // User info
  String _userName = 'Business Owner';
  String? _userEmail;
  String? _profileImageUrl;

  // Notification count
  int _unreadNotificationCount = 0;

  // Responsive
  bool _isLargeScreen = false;
  bool _isTablet = false;
  bool _isWeb = false;

  // Onboarding
  int _completedSteps = 0;
  final int _totalSteps = 5;
  bool _hasSalon = false;
  bool _hasServices = false;
  bool _hasBarbers = false;
  bool _hasBarberSchedule = false;
  bool _hasHolidays = false;

  /// ✅ step_key -> YouTube link (from the `setup_videos` table)
  Map<String, String> _setupVideos = {};

  final supabase = Supabase.instance.client;

  final ScrollController _scrollController = ScrollController();

  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onOpenedSub;

  bool _initialLoadDone = false;

  /// ✅ Guard so overlapping refreshes (e.g. dialog pops) don't pile up
  bool _isReloading = false;

  // ============================================================
  // ✅ SALON TIMEZONE HELPERS
  // ============================================================

  DateTime get _salonNow {
    final tz = _salonTimezone.isNotEmpty
        ? _salonTimezone
        : _kDefaultSalonTimezone;
    try {
      return TimezoneService.getNowInTimezone(tz);
    } catch (e) {
      debugPrint('❌ Error getting salon now: $e');
      return DateTime.now();
    }
  }

  /// ✅ Cached per-timezone for perf
  String get _salonTodayString {
    if (_cachedTimezoneForToday == _salonTimezone &&
        _cachedSalonToday != null) {
      return _cachedSalonToday!;
    }
    try {
      _cachedSalonToday = DateFormat('yyyy-MM-dd').format(_salonNow);
      _cachedTimezoneForToday = _salonTimezone;
      return _cachedSalonToday!;
    } catch (e) {
      debugPrint('❌ Error formatting salon today: $e');
      return DateTime.now().toIso8601String().split('T')[0];
    }
  }

  // ============================================================
  // ✅ CURRENCY HELPERS
  // ============================================================

  bool get _isPhone => MediaQuery.sizeOf(context).shortestSide < 600;

  /// Bigger text on phones only
  Widget _mobileText(Widget child) {
    if (!_isPhone) return child;
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(
        textScaler: TextScaler.linear(mq.textScaler.scale(14) / 14 * 1.12),
      ),
      child: child,
    );
  }

  String _formatPrice(dynamic price) {
    return _currencyService.format(
      price: price,
      currencyCode: _salonCurrencyCode,
    );
  }

  String get _salonCurrencySymbol =>
      _currencyService.getSymbol(_salonCurrencyCode);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(
      begin: -6,
      end: 0,
    ).animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));

    _initializeAndLoad();
    _setupNotificationListeners();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      ownerdashboardRouteObs.subscribe(this, route);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _checkScreenSize();
    });
  }

  // ✅ UPDATED: also re-checks the real permission state on resume, so if the
  // user allowed notifications from browser / device settings, the banner
  // disappears automatically (no page refresh needed).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      debugPrint('🔄 Owner dashboard resumed - refreshing notification count');
      _loadNotificationCount();
      _syncPermissionState();
    }
  }

  void _checkScreenSize() {
    if (!mounted) return;
    final size = MediaQuery.sizeOf(context);
    final isLarge = size.width > 800 || size.height > 800;
    final isTablet = size.shortestSide >= 600;
    final isWeb = size.width > 800;

    if (_isLargeScreen != isLarge || _isTablet != isTablet || _isWeb != isWeb) {
      setState(() {
        _isLargeScreen = isLarge;
        _isTablet = isTablet;
        _isWeb = isWeb;
      });
    }
  }

  @override
  void didPopNext() {
    debugPrint('🔄 Dashboard: Returning from child screen, refreshing data');
    if (!mounted) return;
    _refreshAllData();
    _refreshSubscription();
    // plan bought on the child screen -> the banner goes away
    AdService.instance.refresh();
  }

  @override
  void dispose() {
    ownerdashboardRouteObs.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _onMessageSub?.cancel();
    _onOpenedSub?.cancel();
    _pulseCtrl.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _initializeAndLoad() async {
    await TimezoneService.initialize();
    await _loadRoleIds(); // ✅ Load role ids first
    await _ensureOwnerRole();
    if (!mounted) return;
    await _loadAllData();
  }

  // ============================================================
  // ✅ LOAD ROLE IDS (dynamic — no hardcoded 2/3)
  // ============================================================
  Future<void> _loadRoleIds() async {
    try {
      final roles = await supabase.from('roles').select('id, name');
      for (var r in roles) {
        if (r['name'] == 'owner') _ownerRoleId = r['id'] as int;
        if (r['name'] == 'barber') _barberRoleId = r['id'] as int;
      }
    } catch (e) {
      debugPrint('⚠️ Failed to load role ids: $e');
    }
    // Safe fallbacks for legacy migrations (seed order: customer=1, barber=2, owner=3)
    _ownerRoleId ??= 3;
    _barberRoleId ??= 2;
    debugPrint('✅ Role ids → owner: $_ownerRoleId, barber: $_barberRoleId');
  }

  Future<void> _ensureOwnerRole() async {
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) {
        debugPrint('❌ No user logged in');
        return;
      }

      final ownerRoleId = _ownerRoleId ?? 3;
      debugPrint(
        '🔍 Ensuring owner role for user: $userId (role: $ownerRoleId)',
      );

      final ownerCheck = await supabase
          .from('user_roles')
          .select('id, status')
          .eq('user_id', userId)
          .eq('role_id', ownerRoleId)
          .maybeSingle();

      if (!mounted) return;

      if (ownerCheck == null) {
        debugPrint('🔄 Creating owner role...');
        await supabase.from('user_roles').insert({
          'user_id': userId,
          'role_id': ownerRoleId,
          'status': 'active',
        });
        debugPrint('✅ Owner role created');
      } else if (ownerCheck['status'] != 'active') {
        debugPrint('🔄 Updating owner role to active...');
        await supabase
            .from('user_roles')
            .update({
              'status': 'active',
              'updated_at': DateTime.now().toIso8601String(),
            })
            .eq('user_id', userId)
            .eq('role_id', ownerRoleId);
        debugPrint('✅ Owner role activated');
      } else {
        debugPrint('✅ Owner role already active');
      }

      await supabase.auth.refreshSession();
      debugPrint('✅ Session refreshed');
    } catch (e) {
      debugPrint('❌ Error ensuring owner role: $e');
    }
  }

  // ============================================================
  // ✅ SUBSCRIPTION HELPERS
  // ============================================================

  Future<void> _loadSubscription() async {
    if (!mounted || _selectedSalonId == null) return;
    final salonId = int.tryParse(_selectedSalonId!);
    if (salonId == null) return;

    try {
      await SessionManager.saveCurrentSalonId(salonId);

      if (!mounted) return;

      await context.read<SubscriptionProvider>().loadCapabilities(salonId);
      debugPrint('✅ Subscription capabilities loaded for salon $salonId');
    } catch (e) {
      debugPrint('❌ Error loading subscription: $e');
    }
  }

  Future<void> _refreshSubscription() async {
    if (!mounted || _selectedSalonId == null) return;
    try {
      await context.read<SubscriptionProvider>().refresh();
      debugPrint('✅ Subscription refreshed');
    } catch (e) {
      debugPrint('❌ Error refreshing subscription: $e');
    }
  }

  // ============================================================
  // ✅ SALON LIMIT CHECK (returns false on error)
  // ============================================================

  Future<bool> _checkCanCreateSalon() async {
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) return false;

      final usage = await supabase.rpc(
        'get_owner_salon_usage',
        params: {'p_owner_id': userId},
      );

      if (!mounted) return false;

      final canCreate = usage['can_create_more'] as bool? ?? true;

      // salon limit reached: show the plan that allows more salons
      if (!canCreate) _openPlans(reason: 'salons');

      return canCreate;
    } catch (e) {
      debugPrint('❌ Error checking salon limit: $e');
      // ✅ Safer: block creation if we can't verify
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not verify business limit. Please try again.'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return false;
    }
  }

  // ============================================================
  // ✅ PROFILE IMAGE
  // ============================================================

  Widget _buildProfileImage() {
    final hasImage = _profileImageUrl != null && _profileImageUrl!.isNotEmpty;
    final isDark = context.isDarkMode;

    return GestureDetector(
      onTap: () {
        context.push('/profile');
      },
      child: Container(
        margin: const EdgeInsets.only(right: 4),
        child: CircleAvatar(
          radius: 18,
          backgroundColor: Colors.white.withValues(alpha: 0.2),
          backgroundImage: hasImage ? NetworkImage(_profileImageUrl!) : null,
          onBackgroundImageError: hasImage
              ? (exception, stackTrace) {
                  debugPrint('⚠️ Failed to load avatar image: $exception');
                }
              : null,
          child: !hasImage
              ? Text(
                  _userName.isNotEmpty ? _userName[0].toUpperCase() : '?',
                  style: TextStyle(
                    color: isDark ? Colors.grey[300] : Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                )
              : null,
        ),
      ),
    );
  }

  // ============================================================
  // ✅ NOTIFICATION COUNT (cached + guarded, same as customer)
  // ============================================================

  Future<void> _loadNotificationCount() async {
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null || userId.isEmpty) {
        debugPrint('⚠️ No user ID for notification count');
        return;
      }

      // ✅ Side menu එකේ වගේම — no cache, live fetch
      final count = await _notificationService.getUnreadCountWithRole(
        userId: userId,
        role: 'owner',
      );

      if (!mounted) return;
      setState(() => _unreadNotificationCount = count);
      debugPrint('✅ Unread notifications (owner): $count');
    } catch (e) {
      debugPrint('❌ Error loading notification count: $e');
    }
  }

  /// ✅ Same layout as the customer dashboard (48x48 tap target,
  /// badge anchored at right:8 / top:8) so it looks right on mobile AND web.
  Widget _buildNotificationIcon() {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          icon: const Icon(Icons.notifications_outlined, color: Colors.white),
          onPressed: _viewNotifications,
          tooltip: 'Notifications',
          splashRadius: 24,
          iconSize: 24,
        ),
        if (_unreadNotificationCount > 0)
          Positioned(
            right: 8,
            top: 8,
            child: GestureDetector(
              onTap: _viewNotifications,
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: const BoxDecoration(
                  color: Colors.red,
                  shape: BoxShape.circle,
                ),
                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                child: Text(
                  _unreadNotificationCount > 99
                      ? '99+'
                      : '$_unreadNotificationCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// ✅ Prevents AppBar actions from overflowing on narrow screens
  List<Widget> _safeActions(List<Widget> children) {
    return [
      Flexible(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    ];
  }

  /// ✅ Icon-only plan badge (same style as the customer dashboard's Pro
  /// button: 48x48 IconButton). The icon colour changes with the package.
  Widget _buildPlanBadge() {
    return Consumer<SubscriptionProvider>(
      builder: (context, sub, _) {
        final planName = sub.currentPlanDisplay;
        final rank = sub.currentPlanRank;

        final Color badgeColor = rank == 4
            ? Colors.amber
            : rank == 3
            ? Colors.orange
            : rank == 2
            ? Colors.blueGrey
            : Colors.brown;

        return IconButton(
          icon: Icon(Icons.workspace_premium, color: badgeColor),
          tooltip: '$planName Plan',
          splashRadius: 24,
          iconSize: 24,
          onPressed: () {
            if (_selectedSalonId == null) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('No active business found')),
              );
              return;
            }
            _openPlans();
          },
        );
      },
    );
  }

  // ============================================================
  // ✅ NOTIFICATION DIALOGS
  // ============================================================

  void _showNewBookingAlert(RemoteMessage message) {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.notifications_active,
                color: AppTheme.primary,
                size: 28,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'New Booking!',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blue.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.blue.withValues(alpha: 0.1)),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, color: Colors.blue[700], size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      message.notification?.body ??
                          'A customer has booked an appointment',
                      style: TextStyle(
                        fontSize: 14,
                        color: isDark ? Colors.white70 : Colors.grey[700],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Would you like to view this booking now?',
              style: TextStyle(
                fontSize: 13,
                color: isDark ? Colors.white60 : Colors.grey[500],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            style: TextButton.styleFrom(
              foregroundColor: isDark ? Colors.white60 : Colors.grey[600],
            ),
            child: const Text('Later'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _viewBookings();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            child: const Text('View Now'),
          ),
        ],
      ),
    );
  }

  void _showNewAssignmentAlert(RemoteMessage message) {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.blue.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.assignment_add,
                color: Colors.blue,
                size: 28,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'New Booking Assigned!',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.green.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.green.withValues(alpha: 0.1)),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle, color: Colors.green[700], size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      message.notification?.title ?? 'New Appointment',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: isDark ? Colors.white70 : Colors.grey[800],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message.notification?.body ??
                  'You have a new booking assigned to your business',
              style: TextStyle(
                fontSize: 13,
                color: isDark ? Colors.white60 : Colors.grey[500],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            style: TextButton.styleFrom(
              foregroundColor: isDark ? Colors.white60 : Colors.grey[600],
            ),
            child: const Text('Later'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _viewBookings();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
            child: const Text('View Now'),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ✅ SALON SELECTOR CHIP
  //  - Logo + name tap -> salon profile
  //  - Arrow tap       -> switch business (2+ businesses)
  // ============================================================

  void _navigateToSalonProfile() {
    if (!mounted || _isSwitchingSalon || _selectedSalonId == null) return;
    final salon = _ownerSalons.firstWhere(
      (s) => s['id'].toString() == _selectedSalonId,
      orElse: () => <String, dynamic>{},
    );
    if (salon.isEmpty) return;

    context.push(
      '/customer/salon-profile',
      extra: <String, dynamic>{
        ...salon,
        'staff_view': true,
        'can_book': true,
        'can_vip': true,
      },
    );
  }

  Widget _buildSalonSelectorChip() {
    if (_ownerSalons.isEmpty) return const SizedBox.shrink();

    final isDark = context.isDarkMode;
    final hasMultipleSalons = _ownerSalons.length > 1;

    if (!hasMultipleSalons) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: InkWell(
          borderRadius: BorderRadius.circular(99),
          onTap: _navigateToSalonProfile,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildSalonLogo(),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _selectedSalonName ?? 'Business',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.7,
          ),
          child: Material(
            color: AppTheme.primary.withValues(alpha: isDark ? 0.15 : 0.08),
            shape: StadiumBorder(
              side: BorderSide(color: AppTheme.primary.withValues(alpha: 0.3)),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: InkWell(
                    onTap: _navigateToSalonProfile,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildSalonLogo(),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              _selectedSalonName ?? 'Business',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                InkWell(
                  onTap: _showSalonSelectorDialog,
                  child: const Padding(
                    padding: EdgeInsets.fromLTRB(0, 12, 10, 12),
                    child: Icon(
                      Icons.arrow_drop_down,
                      size: 20,
                      color: AppTheme.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Logo of the selected salon, same size as the profile image.
  /// Shows the store icon when there is no logo or it fails to load.
  Widget _buildSalonLogo() {
    final salon = _ownerSalons.firstWhere(
      (s) => s['id'].toString() == _selectedSalonId,
      orElse: () => <String, dynamic>{},
    );
    final logoUrl = salon['logo_url'] as String?;
    final hasLogo = logoUrl != null && logoUrl.isNotEmpty;

    return CircleAvatar(
      radius: 18,
      backgroundColor: AppTheme.primary.withValues(alpha: 0.12),
      foregroundImage: hasLogo ? NetworkImage(logoUrl) : null,
      onForegroundImageError: hasLogo
          ? (exception, stackTrace) {
              debugPrint('⚠️ Failed to load salon logo: $exception');
            }
          : null,
      child: const Icon(Icons.store, size: 18, color: AppTheme.primary),
    );
  }

  Future<void> _showSalonSelectorDialog() async {
    if (_ownerSalons.length <= 1) return;
    final isDark = context.isDarkMode;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.75,
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Select Business',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Choose a business to view its data',
                style: TextStyle(
                  fontSize: 14,
                  color: isDark ? Colors.white60 : Colors.grey,
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _ownerSalons.length,
                  itemBuilder: (context, index) {
                    final salon = _ownerSalons[index];
                    final isSelected =
                        salon['id'].toString() == _selectedSalonId;
                    return ListTile(
                      leading: CircleAvatar(
                        radius: 20,
                        backgroundColor: isSelected
                            ? AppTheme.primary
                            : Colors.grey[200],
                        backgroundImage: salon['logo_url'] != null
                            ? NetworkImage(salon['logo_url'])
                            : null,
                        child: salon['logo_url'] == null
                            ? Icon(
                                Icons.store,
                                color: isSelected
                                    ? Colors.white
                                    : Colors.grey[600],
                                size: 20,
                              )
                            : null,
                      ),
                      title: Text(
                        salon['name'] ?? 'Unknown Business',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: isSelected
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      subtitle: Text(
                        salon['address'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDark ? Colors.white60 : Colors.grey[600],
                        ),
                      ),
                      trailing: isSelected
                          ? const Icon(
                              Icons.check_circle,
                              color: AppTheme.primary,
                            )
                          : null,
                      onTap: () {
                        Navigator.pop(context);
                        _switchSalon(salon['id'].toString());
                      },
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

  // ============================================================
  // ✅ PERMISSION METHODS
  // ============================================================

  /// Re-checks the real permission state on resume (no reload).
  ///  - Allowed (e.g. from browser / device settings) -> hide the banner.
  ///  - Still not allowed -> coming back to the app shows the banner again,
  ///    even if the user closed it earlier.
  Future<void> _syncPermissionState() async {
    // Don't interfere while the browser / system prompt is open
    if (_isRequestingPermission) return;

    try {
      final has = await _notificationService.hasPermission();
      if (!mounted) return;

      if (has) {
        if (!_hasPermission || _showPermissionCard) {
          setState(() {
            _hasPermission = true;
            _showPermissionCard = false;
          });
          await _permissionManager.markPermissionGranted();
          try {
            await _notificationService.saveTokenManually();
          } catch (e) {
            debugPrint('⚠️ saveTokenManually failed: $e');
          }
        }
        return;
      }

      // Not allowed: returning to the app -> allow the banner again
      _permissionManager.onAppResumed();
      final shouldShow = await _permissionManager.shouldShowPermissionCard(
        screen: 'owner_dashboard', // <-- change per dashboard
        action: null,
      );
      if (!mounted) return;

      if (_hasPermission || shouldShow != _showPermissionCard) {
        setState(() {
          _hasPermission = false;
          _showPermissionCard = shouldShow;
        });
      }
    } catch (e) {
      debugPrint('⚠️ _syncPermissionState error: $e');
    }
  }

  /// ✅ Enable button -> goes DIRECTLY to the browser / system prompt
  /// (no extra custom dialog, no page refresh, no data reload).
  ///  - Allowed  -> card disappears.
  ///  - Not allowed (blocked / dismissed) -> card stays visible.
  Future<void> _enableNotifications() async {
    if (_isRequestingPermission) return;
    setState(() => _isRequestingPermission = true);

    final bool isWeb = UniversalPlatform.isWeb;

    try {
      bool granted = false;

      if (isWeb) {
        granted = await _notificationService.requestWebPermission();
      } else if (UniversalPlatform.isIOS) {
        granted = await _notificationService.requestIOSPermission();
      } else if (UniversalPlatform.isAndroid) {
        granted = await _notificationService.requestAndroidPermission();
      }

      // Double-check the real state
      if (!granted) {
        granted = await _notificationService.hasPermission();
      }

      if (!mounted) return;

      if (granted) {
        await _permissionManager.markPermissionGranted();
        try {
          await _notificationService.saveTokenManually();
        } catch (e) {
          debugPrint('⚠️ saveTokenManually failed: $e');
        }
        if (!mounted) return;

        setState(() {
          _hasPermission = true;
          _showPermissionCard = false;
        });

        final messenger = ScaffoldMessenger.of(context);
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              isWeb
                  ? '✅ Notifications enabled in browser!'
                  : '✅ Notifications enabled!',
            ),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 3),
          ),
        );
        return;
      }

      // ❌ Not allowed -> keep the card visible
      setState(() => _showPermissionCard = true);

      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();

      if (isWeb) {
        final status = await _notificationService.getWebPermissionStatus();
        if (!mounted) return;

        if (status == 'denied') {
          // Browser will not show its prompt again -> tell the user how
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Notifications are blocked in your browser.'),
              backgroundColor: Colors.orange,
              duration: const Duration(seconds: 6),
              action: SnackBarAction(
                label: 'How to enable',
                textColor: Colors.white,
                onPressed: _showWebPermissionHelp,
              ),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Tap Allow to get booking updates instantly.'),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 3),
            ),
          );
        }
      } else {
        messenger.showSnackBar(
          SnackBar(
            content: const Text('Notifications are turned off for this app.'),
            backgroundColor: Colors.orange,
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: 'Settings',
              textColor: Colors.white,
              onPressed: () => _permissionService.openAppSettings(),
            ),
          ),
        );
      }
    } catch (e) {
      debugPrint('❌ Error enabling notifications: $e');
      if (mounted) {
        setState(() => _showPermissionCard = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not enable notifications. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isRequestingPermission = false);
    }
  }

  /// Only shown when the browser has BLOCKED notifications (it cannot
  /// show its own prompt again). No page reload button anymore.
  void _showWebPermissionHelp() {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('🌐'),
            SizedBox(width: 8),
            Flexible(
              child: Text(
                'Browser Notification Settings',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'To enable notifications, please follow these steps:',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              _buildWebStep('1', 'Click the 🔒 lock icon in the address bar'),
              const SizedBox(height: 8),
              _buildWebStep('2', 'Click "Site settings" or "Permissions"'),
              const SizedBox(height: 8),
              _buildWebStep('3', 'Find "Notifications" and select "Allow"'),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.shade200),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.info_outline, color: Colors.amber.shade700),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'After you allow it, come back to this tab - '
                        'the notification banner will disappear automatically.',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.amber.shade800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 36),
            ),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  Widget _buildWebStep(String number, String text) {
    final isDark = context.isDarkMode;

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: AppTheme.primary.withAlpha(20),
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Text(
              number,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppTheme.primary,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 14,
              color: isDark ? Colors.white : Colors.black87,
            ),
          ),
        ),
      ],
    );
  }

  /// X button on the card: just hide it. Buttons keep working either way.
  Future<void> _handleNotNow() async {
    setState(() => _showPermissionCard = false);
    await _permissionManager.markPermissionShown('owner_dashboard');
  }

  // ============================================================
  // ✅ NAVIGATION METHODS
  // (No permission check here anymore - buttons ALWAYS work,
  //  whether the notification banner is visible or not.)
  // ============================================================

  void _showNoSalonSelectedDialog() {
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: const Text('No Business Selected'),
        content: const Text(
          'Please select a business first to view this data.\n\n'
          'You can select a business from the dropdown above or create a new business.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _navigateToCreateSalon();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('Create Business'),
          ),
        ],
      ),
    );
  }

  /// Opens the subscription screen. With [reason] the plan that unlocks the
  /// feature is highlighted there.
  void _openPlans({String? reason, String? requiredPlan}) {
    final userId = supabase.auth.currentUser?.id;
    final salonId = int.tryParse(_selectedSalonId ?? '');
    if (userId == null || salonId == null) return;

    context.pushNamed(
      'subscription_plans',
      queryParameters: {'reason': ?reason, 'required': ?requiredPlan},
      extra: {'salonId': salonId, 'ownerId': userId},
    );
  }

  void _viewBookings() {
    if (!mounted) return;
    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      _showNoSalonSelectedDialog();
      return;
    }
    context.push('/owner/appointments?salonId=$_selectedSalonId');
  }

  void _navigateToOffers() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }

    final sub = context.read<SubscriptionProvider>();
    if (!sub.canManageOffers) {
      _openPlans(reason: 'manage_offers', requiredPlan: 'Silver');
      return;
    }

    context.push('/owner/offers/$_selectedSalonId');
  }

  void _navigateToAddBarber() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    context.push('/owner/add-barber?salonId=$_selectedSalonId');
  }

  Future<void> _navigateToAddService() async {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    final result = await context.push(
      '/owner/services/add?salonId=$_selectedSalonId',
    );
    if (result == true && mounted) await _refreshAllData();
  }

  void _navigateToBarberLeaves() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    context.push('/owner/barber-leaves?salonId=$_selectedSalonId');
  }

  void _navigateToBarberSchedule() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    context.push('/owner/barber-schedule?salonId=$_selectedSalonId');
  }

  void _navigateToBarberList() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    context.push('/owner/barbers?salonId=$_selectedSalonId');
  }

  void _navigateToServiceList() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    final salon = _ownerSalons.firstWhere(
      (s) => s['id'].toString() == _selectedSalonId,
      orElse: () => _ownerSalons.first,
    );
    context.push(
      '/owner/services?salonId=${salon['id']}&salonName=${Uri.encodeComponent(salon['name'] ?? 'Business')}',
    );
  }

  void _viewAllCustomers() {
    if (!mounted) return;
    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      _showNoSalonSelectedDialog();
      return;
    }

    final sub = context.read<SubscriptionProvider>();
    if (!sub.canViewCustomers) {
      _openPlans(reason: 'customers_screen', requiredPlan: 'Silver');
      return;
    }

    context.push('/owner/customers?salonId=$_selectedSalonId');
  }

  /// Reviews of the barbers in the selected salon (every plan).
  void _viewBarberReviews() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            OwnerReviewsScreen(salonId: int.tryParse(_selectedSalonId!)),
      ),
    );
  }

  void _viewRevenue() {
    if (!mounted) return;
    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      _showNoSalonSelectedDialog();
      return;
    }

    final sub = context.read<SubscriptionProvider>();
    if (!sub.canViewRevenue) {
      _openPlans(reason: 'revenue', requiredPlan: 'Silver');
      return;
    }

    context.push('/owner/revenue?salonId=$_selectedSalonId');
  }

  void _viewSalonHolidays() {
    if (!mounted) return;
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    if (_selectedSalonId == null) {
      _showNoSalonSelectedDialog();
      return;
    }
    context.push('/owner/salon/holidays?salonId=$_selectedSalonId');
  }

  void _viewReports() {
    if (!mounted) return;
    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      _showNoSalonSelectedDialog();
      return;
    }

    final sub = context.read<SubscriptionProvider>();
    if (!sub.canViewReports) {
      _openPlans(reason: 'reports', requiredPlan: 'Platinum');
      return;
    }

    context.push('/owner/reports?salonId=$_selectedSalonId');
  }

  void _viewAnalytics() {
    if (!mounted) return;
    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      _showNoSalonSelectedDialog();
      return;
    }

    final sub = context.read<SubscriptionProvider>();
    if (!sub.canViewAnalytics) {
      _openPlans(reason: 'analytics', requiredPlan: 'Platinum');
      return;
    }

    context.push('/owner/analytics?salonId=$_selectedSalonId');
  }

  void _viewSubscription() {
    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      _showNoSalonSelectedDialog();
      return;
    }
    _openPlans();
  }

  /// ✅ Refreshes the unread count as soon as we come back
  Future<void> _viewNotifications() async {
    if (!mounted) return;
    await context.push('/notifications?role=owner');
    if (mounted) await _loadNotificationCount();
  }

  // ============================================================
  // ✅ LOAD DATA - MAIN
  // ============================================================

  Future<void> _loadAllData() async {
    if (!mounted) return;
    if (!_initialLoadDone) setState(() => _isLoading = true);
    try {
      debugPrint('🔄 _loadAllData() started');

      await _loadUserProfile();
      debugPrint('✅ User profile loaded');
      if (!mounted) return;

      await _loadOwnerSalons();
      debugPrint('✅ Owner salons loaded: ${_ownerSalons.length}');
      if (!mounted) return;

      try {
        await _loadDashboardStats();
        debugPrint('✅ Dashboard stats loaded');
      } catch (e) {
        debugPrint('⚠️ Dashboard stats error (non-critical): $e');
        if (mounted) {
          setState(() {
            _todayAppointments = 0;
            _pendingBookings = 0;
            _activeBarbers = 0;
            _totalCustomers = 0;
            _totalRevenue = 0.0;
            _completedToday = 0;
          });
        }
      }

      try {
        await _checkOnboardingStatus();
        debugPrint('✅ Onboarding status checked');
      } catch (e) {
        debugPrint('⚠️ Onboarding status error (non-critical): $e');
      }

      await _loadSetupVideos();

      await _loadNotificationCount();
      debugPrint('✅ Notification count loaded');

      await _loadSubscription();
      debugPrint('✅ Subscription capabilities loaded');

      _hasPermission = await _notificationService.hasPermission();
      debugPrint('✅ Has permission: $_hasPermission');

      if (!_hasPermission) {
        // Card only. No automatic dialogs on load.
        _showPermissionCard = await _permissionManager.shouldShowPermissionCard(
          screen: 'owner_dashboard',
          action: null,
        );
      } else {
        _showPermissionCard = false;
      }

      if (mounted) {
        _initialLoadDone = true;
        setState(() => _isLoading = false);
        debugPrint('✅ _loadAllData() completed');
      }
    } catch (e) {
      debugPrint('❌ Error loading data: $e');
      if (mounted) {
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error loading data: ${e.toString()}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _loadUserProfile() async {
    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        if (mounted) setState(() => _isActive = false);
        return;
      }

      final profileCheck = await supabase
          .from('profiles')
          .select('is_active, is_blocked')
          .eq('id', currentUser.id)
          .maybeSingle();

      if (!mounted) return;

      if (profileCheck != null) {
        if (profileCheck['is_blocked'] == true) {
          debugPrint('⚠️ User account is blocked');
          if (mounted) {
            setState(() => _isActive = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Your account has been blocked. Please contact support.',
                ),
                backgroundColor: Colors.red,
              ),
            );
          }
          return;
        }
        if (profileCheck['is_active'] == false) {
          debugPrint('⚠️ User profile is inactive');
          if (mounted) {
            setState(() => _isActive = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Your profile is inactive. Please contact support.',
                ),
                backgroundColor: Colors.orange,
              ),
            );
          }
          return;
        }
      }

      if (mounted) setState(() => _isActive = true);

      final profileResponse = await supabase
          .from('profiles')
          .select('full_name, email, avatar_url, extra_data')
          .eq('id', currentUser.id)
          .maybeSingle();

      if (!mounted) return;

      if (profileResponse != null) {
        setState(() {
          _userName =
              profileResponse['full_name'] ??
              profileResponse['extra_data']?['full_name'] ??
              'Business Owner';
          _userEmail = profileResponse['email'] ?? currentUser.email;
          _profileImageUrl = profileResponse['avatar_url'];
        });
      }
    } catch (e) {
      debugPrint('Error loading user profile: $e');
      // ✅ Keep current _isActive on error
    } finally {
      if (mounted && _isCheckingStatus) {
        setState(() => _isCheckingStatus = false);
      }
    }
  }

  /// ✅ Load salons with timezone + currency (preserves data on transient error)
  Future<void> _loadOwnerSalons() async {
    try {
      final userId = supabase.auth.currentUser?.id;
      debugPrint('🔍 Current User ID: $userId');

      if (userId == null) {
        debugPrint('❌ No user logged in');
        if (mounted) {
          setState(() {
            _ownerSalons = [];
            _hasSalon = false;
            _selectedSalonId = null;
            _selectedSalonName = null;
            _salonCurrencyCode = 'LKR';
            _salonTimezone = _kDefaultSalonTimezone;
          });
        }
        return;
      }

      debugPrint('🔍 Loading salons for owner: $userId');

      final response = await supabase
          .from('salons')
          .select(
            'id, name, address, phone, email, description, is_active, '
            'created_at, updated_at, logo_url, cover_url, open_time, '
            'close_time, timezone, currency_code',
          )
          .eq('owner_id', userId)
          .eq('is_active', true)
          .order('created_at', ascending: false);

      debugPrint('🔍 Found ${response.length} salons');

      if (!mounted) return;

      setState(() {
        _ownerSalons = List<Map<String, dynamic>>.from(response);

        if (_ownerSalons.isNotEmpty) {
          _hasSalon = true;

          if (_selectedSalonId == null) {
            final firstCreatedSalon = _ownerSalons.last;
            _selectedSalonId = firstCreatedSalon['id'].toString();
            _selectedSalonName =
                firstCreatedSalon['name']?.toString() ?? 'Business';

            _salonCurrencyCode =
                firstCreatedSalon['currency_code'] as String? ?? 'LKR';
            _salonTimezone =
                firstCreatedSalon['timezone'] as String? ??
                _kDefaultSalonTimezone;
            _cachedTimezoneForToday = null; // invalidate cache

            debugPrint(
              '✅ Selected first-created salon: $_selectedSalonName '
              '(ID: $_selectedSalonId, Currency: $_salonCurrencyCode, TZ: $_salonTimezone)',
            );
          } else {
            final selected = _ownerSalons.firstWhere(
              (s) => s['id'].toString() == _selectedSalonId,
              orElse: () => _ownerSalons.first,
            );

            if (selected['id'].toString() != _selectedSalonId) {
              debugPrint(
                '⚠️ Previously selected salon not found — falling back to: ${selected['name']}',
              );
              _selectedSalonId = selected['id'].toString();
            }

            _selectedSalonName = selected['name']?.toString() ?? 'Business';
            _salonCurrencyCode = selected['currency_code'] as String? ?? 'LKR';
            _salonTimezone =
                selected['timezone'] as String? ?? _kDefaultSalonTimezone;
            _cachedTimezoneForToday = null;

            debugPrint(
              '✅ Kept selected salon: $_selectedSalonName '
              '(ID: $_selectedSalonId, Currency: $_salonCurrencyCode, TZ: $_salonTimezone)',
            );
          }
        } else {
          _hasSalon = false;
          _selectedSalonId = null;
          _selectedSalonName = null;
          _salonCurrencyCode = 'LKR';
          _salonTimezone = _kDefaultSalonTimezone;
          _cachedTimezoneForToday = null;
          debugPrint('⚠️ No active salons found for this owner');
        }
      });
    } catch (e) {
      debugPrint('❌ Error loading salons: $e');
      if (!mounted) return;

      // ✅ Preserve previous data on error (only clear on first load failure)
      if (_ownerSalons.isEmpty) {
        setState(() {
          _hasSalon = false;
          _selectedSalonId = null;
          _selectedSalonName = null;
          _salonCurrencyCode = 'LKR';
          _salonTimezone = _kDefaultSalonTimezone;
        });
      } else {
        // Keep previous data, just show error
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Failed to refresh businesses. Showing cached data.'),
            backgroundColor: Colors.orange,
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _loadDashboardStats() async {
    debugPrint('📊 _loadDashboardStats() called');

    if (_selectedSalonId == null || _ownerSalons.isEmpty) {
      debugPrint('⚠️ No salon selected or no salons found');
      if (mounted) {
        setState(() {
          _todayAppointments = 0;
          _pendingBookings = 0;
          _activeBarbers = 0;
          _totalCustomers = 0;
          _totalRevenue = 0.0;
          _completedToday = 0;
        });
      }
      return;
    }

    try {
      // ✅ Salon timezone date
      final today = _salonTodayString;
      final salonIdInt = int.parse(_selectedSalonId!);

      debugPrint(
        '📊 Stats: salonId=$salonIdInt, today=$today '
        '(salon TZ: $_salonTimezone)',
      );

      final results = await Future.wait([
        supabase
            .from('appointments')
            .select('id, status, price')
            .eq('salon_id', salonIdInt)
            .eq('appointment_date', today),

        supabase
            .from('appointments')
            .select('id')
            .eq('salon_id', salonIdInt)
            .eq('appointment_date', today)
            .eq('status', 'pending'),

        supabase
            .from('salon_barbers')
            .select('barber_id')
            .eq('salon_id', salonIdInt)
            .eq('status', 'active'),

        supabase
            .from('salon_followers')
            .select('id')
            .eq('salon_id', salonIdInt),
      ]);

      if (!mounted) return;

      final todayAppointments = results[0] as List;
      final pendingBookings = results[1] as List;
      final activeBarbers = results[2] as List;
      final followers = results[3] as List;

      int activeBarberCount = 0;
      if (activeBarbers.isNotEmpty && _barberRoleId != null) {
        final barberIds = activeBarbers
            .map((b) => b['barber_id'] as String)
            .toList();

        final validBarbers = await supabase
            .from('user_roles')
            .select('user_id')
            .inFilter('user_id', barberIds)
            .eq('role_id', _barberRoleId!) // ✅ dynamic
            .eq('status', 'active');

        if (!mounted) return;
        activeBarberCount = validBarbers.length;
      }

      final totalFollowers = followers.length;

      // ✅ Revenue only from COMPLETED appointments (preserve decimals)
      final revenue = todayAppointments
          .where((a) => a['status'] == 'completed')
          .fold<double>(
            0.0,
            (sum, item) => sum + ((item['price'] as num?)?.toDouble() ?? 0.0),
          );

      final completedToday = todayAppointments
          .where((a) => a['status'] == 'completed')
          .length;

      if (!mounted) return;
      setState(() {
        _todayAppointments = todayAppointments.length;
        _pendingBookings = pendingBookings.length;
        _activeBarbers = activeBarberCount;
        _totalCustomers = totalFollowers;
        _totalRevenue = revenue;
        _completedToday = completedToday;
      });
    } catch (e) {
      debugPrint('❌ Dashboard stats error: $e');
      if (mounted) {
        setState(() {
          _todayAppointments = 0;
          _pendingBookings = 0;
          _activeBarbers = 0;
          _totalCustomers = 0;
          _totalRevenue = 0.0;
          _completedToday = 0;
        });
      }
    }
  }

  Future<void> _checkOnboardingStatus() async {
    if (_ownerSalons.isEmpty || _selectedSalonId == null) {
      if (mounted) {
        setState(() {
          _hasSalon = false;
          _hasServices = false;
          _hasBarbers = false;
          _hasBarberSchedule = false;
          _hasHolidays = false;
          _completedSteps = 0;
        });
      }
      return;
    }

    try {
      final salonId = int.parse(_selectedSalonId!);

      final servicesResponse = await supabase
          .from('services')
          .select('id')
          .eq('salon_id', salonId)
          .eq('is_active', true)
          .limit(1);
      _hasServices = servicesResponse.isNotEmpty;

      final barbers = await supabase
          .from('salon_barbers')
          .select('barber_id')
          .eq('salon_id', salonId)
          .eq('status', 'active');

      bool hasActiveBarbers = false;
      if (barbers.isNotEmpty && _barberRoleId != null) {
        final barberIds = barbers.map((b) => b['barber_id'] as String).toList();

        final validBarbers = await supabase
            .from('user_roles')
            .select('user_id')
            .inFilter('user_id', barberIds)
            .eq('role_id', _barberRoleId!) // ✅ dynamic
            .eq('status', 'active')
            .limit(1);

        hasActiveBarbers = validBarbers.isNotEmpty;
      }
      _hasBarbers = hasActiveBarbers;

      if (_hasBarbers) {
        final schedulesResponse = await supabase
            .from('barber_schedules')
            .select('id')
            .eq('salon_id', salonId)
            .limit(1);
        _hasBarberSchedule = schedulesResponse.isNotEmpty;
      } else {
        _hasBarberSchedule = false;
      }

      final holidaysResponse = await supabase
          .from('salon_holidays')
          .select('id')
          .eq('salon_id', salonId)
          .limit(1);
      _hasHolidays = holidaysResponse.isNotEmpty;

      if (!mounted) return;
      setState(() {
        _hasSalon = true;
        _completedSteps =
            (_hasSalon ? 1 : 0) +
            (_hasServices ? 1 : 0) +
            (_hasBarbers ? 1 : 0) +
            (_hasBarberSchedule ? 1 : 0) +
            (_hasHolidays ? 1 : 0);
      });
    } catch (e) {
      debugPrint('❌ Onboarding error: $e');
    }
  }

  // ============================================================
  // ✅ SETUP HELP VIDEOS
  // ============================================================

  Future<void> _loadSetupVideos() async {
    try {
      final rows = await supabase
          .from('setup_videos')
          .select('step_key, youtube_url');
      if (!mounted) return;
      setState(() {
        _setupVideos = {
          for (final r in rows)
            if ((r['youtube_url'] as String?)?.trim().isNotEmpty ?? false)
              r['step_key'] as String: (r['youtube_url'] as String).trim(),
        };
      });
    } catch (e) {
      debugPrint('⚠️ Setup videos not loaded: $e');
    }
  }

  /// Opens the YouTube app if installed, otherwise the browser / a new tab.
  Future<void> _openSetupVideo(String url) async {
    bool opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      debugPrint('❌ Could not open video: $e');
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the video.')),
      );
    }
  }

  /// ✅ Overlap-safe refresh: if a reload is already running, skip
  Future<void> _refreshAllData() async {
    if (_isReloading) {
      debugPrint('⏭️ Reload already in progress, skipping');
      return;
    }
    _isReloading = true;
    try {
      await _loadAllData();
    } finally {
      _isReloading = false;
    }
  }

  /// ✅ Race-safe salon switch (operation token)
  Future<void> _switchSalon(String salonId) async {
    if (_isSwitchingSalon || salonId == _selectedSalonId) return;

    final token = ++_switchOperationToken;

    setState(() {
      _isSwitchingSalon = true;
      _selectedSalonId = salonId;
      final selected = _ownerSalons.firstWhere(
        (s) => s['id'].toString() == salonId,
        orElse: () => {},
      );
      _selectedSalonName = selected['name']?.toString();

      if (selected.isNotEmpty) {
        _salonCurrencyCode = selected['currency_code'] as String? ?? 'LKR';
        _salonTimezone =
            selected['timezone'] as String? ?? _kDefaultSalonTimezone;
        _cachedTimezoneForToday = null; // invalidate
        debugPrint(
          '✅ Salon switched → Currency: $_salonCurrencyCode, TZ: $_salonTimezone',
        );
      }
    });

    try {
      await Future.wait([_loadDashboardStats(), _checkOnboardingStatus()]);
      if (!mounted || token != _switchOperationToken) {
        debugPrint('⚠️ Stale salon switch ignored');
        return;
      }

      await _loadNotificationCount();
      if (token != _switchOperationToken) return;

      await _loadSubscription();
      if (token != _switchOperationToken) return;

      debugPrint('✅ Subscription reloaded after salon switch');
    } catch (e) {
      debugPrint('Error switching salon: $e');
    } finally {
      if (mounted && token == _switchOperationToken) {
        setState(() => _isSwitchingSalon = false);
      }
    }
  }

  // ============================================================
  // ✅ NOTIFICATION LISTENERS
  // ============================================================

  void _setupNotificationListeners() {
    try {
      _onMessageSub = FirebaseMessaging.onMessage.listen((
        RemoteMessage message,
      ) {
        if (!mounted) return;
        debugPrint('📨 New notification received: ${message.data}');

        if (message.data['type'] == 'new_booking') {
          _showNewBookingAlert(message);
          setState(() {
            _pendingBookings++;
          });
          _loadNotificationCount();
        } else if (message.data['type'] == 'new_booking_assigned') {
          _showNewAssignmentAlert(message);
          _loadNotificationCount();
        } else {
          // any other foreground message → keep the badge in sync
          _loadNotificationCount();
        }
      });

      _onOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen((
        RemoteMessage message,
      ) {
        if (!mounted) return;
        _loadNotificationCount();
        if (message.data['type'] == 'new_booking') _viewBookings();
      });

      FirebaseMessaging.instance.getInitialMessage().then((message) {
        if (!mounted) return;
        if (message != null) {
          debugPrint('📱 App launched from terminated state with notification');
          _loadNotificationCount();
          if (message.data['type'] == 'new_booking') {
            _viewBookings();
          }
        }
      });
    } catch (e) {
      debugPrint('Error setting up notification listeners: $e');
    }
  }

  // ============================================================
  // ✅ UI BUILDERS
  // ============================================================

  Widget _buildQuickAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    bool enabled = true,
  }) {
    final isDark = context.isDarkMode;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(14),
        splashColor: color.withValues(alpha: 0.15),
        highlightColor: color.withValues(alpha: 0.08),
        child: Container(
          padding: EdgeInsets.symmetric(
            vertical: 14,
            horizontal: _isPhone ? 4 : 8,
          ),
          decoration: BoxDecoration(
            color: enabled
                ? (isDark
                      ? color.withValues(alpha: 0.14)
                      : color.withValues(alpha: 0.08))
                : (isDark
                      ? Colors.white.withValues(alpha: 0.03)
                      : Colors.grey.withValues(alpha: 0.05)),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: enabled
                  ? color.withValues(alpha: isDark ? 0.35 : 0.18)
                  : (isDark
                        ? Colors.white12
                        : Colors.grey.withValues(alpha: 0.12)),
              width: 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: enabled
                      ? color.withValues(alpha: isDark ? 0.28 : 0.15)
                      : (isDark
                            ? Colors.white10
                            : Colors.grey.withValues(alpha: 0.12)),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  color: enabled
                      ? color
                      : (isDark ? Colors.grey[600] : Colors.grey[400]),
                  size: 20,
                ),
              ),
              const SizedBox(height: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: enabled
                        ? (isDark ? color.withValues(alpha: 0.95) : color)
                        : (isDark ? Colors.grey[500] : Colors.grey[500]),
                    fontWeight: FontWeight.w600,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResponsiveStatCards() {
    if (_isTablet) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: _isPhone ? 8 : 16),
        child: GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: _isLargeScreen ? 4 : 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: 1.2,
          children: [
            DashboardStatCard(
              title: "Today's",
              value: '$_todayAppointments',
              icon: Icons.calendar_today,
              color: Colors.blue,

              onTap: _viewBookings,
            ),
            DashboardStatCard(
              title: 'Customers',
              value: '$_totalCustomers',
              icon: Icons.people,
              color: Colors.purple,

              onTap: _viewAllCustomers,
            ),
            DashboardStatCard(
              title: 'Employees',
              value: '$_activeBarbers',
              icon: Icons.content_cut,
              color: Colors.green,
              onTap: _navigateToBarberList,
            ),
            DashboardStatCard(
              title: 'Revenue',
              value: _formatPrice(_totalRevenue),
              iconText: _salonCurrencySymbol,
              color: Colors.orange,
              onTap: _viewRevenue,
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: _isPhone ? 8 : 16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Expanded(
                child: DashboardStatCard(
                  title: "Today's",
                  value: '$_todayAppointments',
                  icon: Icons.calendar_today,
                  color: Colors.blue,

                  onTap: _viewBookings,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DashboardStatCard(
                  title: 'Customers',
                  value: '$_totalCustomers',
                  icon: Icons.people,
                  color: Colors.purple,

                  onTap: _viewAllCustomers,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: _isPhone ? 8 : 16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Expanded(
                child: DashboardStatCard(
                  title: 'Employees',
                  value: '$_activeBarbers',
                  icon: Icons.content_cut,
                  color: Colors.green,
                  onTap: _navigateToBarberList,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DashboardStatCard(
                  title: 'Revenue',
                  value: _formatPrice(_totalRevenue),
                  iconText: _salonCurrencySymbol,
                  color: Colors.orange,
                  fullWidth: true,
                  onTap: _viewRevenue,
                  hideIconTextOnMobile: true,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ============================================================
  // ✅ BUILD METHOD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWeb = screenWidth > 800;
    final isDark = context.isDarkMode;

    if (_isCheckingStatus) {
      return Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          leading: Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openDrawer(),
              tooltip: 'Menu',
              iconSize: 28,
            ),
          ),
          title: null,
          actions: _safeActions([_buildProfileImage()]),
        ),
        drawer: SideMenu(
          userRole: 'owner',
          userName: _userName,
          userEmail: _userEmail,
          profileImageUrl: _profileImageUrl,
          onMenuItemSelected: () {},
        ),
        body: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: AppTheme.primary),
              SizedBox(height: 16),
              Text('Loading your dashboard...'),
            ],
          ),
        ),
      );
    }

    if (!_isActive) {
      return Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          leading: Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openDrawer(),
              tooltip: 'Menu',
              iconSize: 28,
            ),
          ),
          title: null,
          actions: _safeActions([_buildProfileImage()]),
        ),
        drawer: SideMenu(
          userRole: 'owner',
          userName: _userName,
          userEmail: _userEmail,
          profileImageUrl: _profileImageUrl,
          onMenuItemSelected: () {},
        ),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.person_off_outlined,
                size: 64,
                color: Colors.grey[400],
              ),
              const SizedBox(height: 16),
              Text(
                'Profile Inactive',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey[700],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Your owner profile is not active.\nPlease contact support for assistance.',
                style: TextStyle(fontSize: 14, color: Colors.grey[500]),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _loadAllData,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Check Status'),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: isWeb,
        leadingWidth: 56,
        titleSpacing: 0,
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.menu, color: Colors.white),
            onPressed: () => Scaffold.of(context).openDrawer(),
            tooltip: 'Menu',
            iconSize: 28,
          ),
        ),
        title: null,
        actions: _safeActions([
          _buildPlanBadge(),
          _buildNotificationIcon(),
          _buildProfileImage(),
          const SizedBox(width: 8),
        ]),
      ),
      onDrawerChanged: (open) => setState(() => _drawerOpen = open),
      drawer: SideMenu(
        userRole: 'owner',
        userName: _userName,
        userEmail: _userEmail,
        profileImageUrl: _profileImageUrl,
        selectedSalonId: _selectedSalonId,
        onMenuItemSelected: () => _refreshAllData(),
        onSalonChanged: (String salonId) {
          _switchSalon(salonId);
        },
      ),
      bottomNavigationBar: AdBanner(
        audience: AdAudience.owner,
        covered: _drawerOpen,
      ),
      body: SafeArea(
        child: isDark
            ? Container(
                color: const Color(0xFF121212),
                child: _buildBody(isWeb),
              )
            : _buildBody(isWeb),
      ),
    );
  }

  /// ✅ FIX: On web the Scrollbar + ScrollView now span the FULL screen width
  /// (so the scrollbar sits at the far-right edge of the screen). The 1200px
  /// max-width centering is applied INSIDE the scroll view, so the content
  /// layout looks exactly the same as before.
  Widget _buildBody(bool isWeb) {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.primary),
      );
    }

    if (isWeb) {
      return Scrollbar(
        controller: _scrollController,
        thumbVisibility: true,
        trackVisibility: true,
        thickness: 8.0,
        radius: const Radius.circular(10),
        scrollbarOrientation: ScrollbarOrientation.right,
        child: SingleChildScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: _buildDashboardContent(),
              ),
            ),
          ),
        ),
      );
    }

    // Mobile layout (unchanged)
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: double.infinity),
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          child: _mobileText(_buildDashboardContent()),
        ),
      ),
    );
  }

  Widget _buildDashboardContent() {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isDesktop = screenWidth > 800;
    final isDark = context.isDarkMode;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ✅ Compact notification banner (very top of the dashboard)
        if (_showPermissionCard && !_hasPermission)
          PermissionCard(
            onEnable: _enableNotifications,
            onNotNow: _handleNotNow,
            title: 'Turn on notifications',
            message: 'Get instant alerts for new bookings and updates.',
            compact: true,
            isLoading: _isRequestingPermission,
          ),

        if (_ownerSalons.isNotEmpty) _buildSalonSelectorChip(),

        const SizedBox(height: 8),

        if (_completedSteps < _totalSteps) _buildStepFlow(),

        if (_ownerSalons.isEmpty)
          Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.warning, color: Colors.orange, size: 40),
                const SizedBox(height: 8),
                const Text(
                  'No Businesses Found',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.orange,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Create your first business to get started',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  onPressed: _navigateToCreateSalon,
                  icon: const Icon(Icons.add_business, size: 18),
                  label: const Text('Create Business'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                  ),
                ),
              ],
            ),
          ),

        if (_ownerSalons.isNotEmpty)
          _isSwitchingSalon
              ? const Padding(
                  padding: EdgeInsets.all(32.0),
                  child: Center(
                    child: CircularProgressIndicator(color: AppTheme.primary),
                  ),
                )
              : _buildResponsiveStatCards(),

        const SizedBox(height: 16),

        // ✅ BOOK / VIP for a customer who comes in (reuses the customer screens)
        //    Book and VIP: every plan.
        if (_ownerSalons.isNotEmpty &&
            _selectedSalonId != null &&
            !_isSwitchingSalon) ...[
          Consumer<SubscriptionProvider>(
            builder: (context, sub, _) => StaffBookButtons(
              salonId: int.parse(_selectedSalonId!),
              showBook: true,
              showVip: true,
              vipLocked: false,
              onVipLocked: () =>
                  _openPlans(reason: 'vip_booking', requiredPlan: 'Silver'),
              onBooked: _refreshAllData,
            ),
          ),
          const SizedBox(height: 8),
        ],

        _buildManagementSection(isDesktop: isDesktop, isDark: isDark),

        const SizedBox(height: 80),
      ],
    );
  }

  // ============================================================
  // ✅ MANAGEMENT SECTION
  // ============================================================

  Widget _buildManagementSection({
    required bool isDesktop,
    required bool isDark,
  }) {
    final categories = <_ManagementCategory>[
      _ManagementCategory(
        title: 'Business Management',
        icon: Icons.storefront_rounded,
        color: AppTheme.primary,
        actions: [
          _ManagementAction(
            icon: Icons.add_business,
            label: 'Create Business',
            color: AppTheme.primary,
            onTap: _navigateToCreateSalon,
          ),
          _ManagementAction(
            icon: Icons.edit,
            label: 'Edit Business',
            color: Colors.blue,
            onTap: _navigateToEditSalon,
            enabled: _ownerSalons.isNotEmpty,
          ),
          _ManagementAction(
            icon: Icons.beach_access,
            label: 'Holidays',
            color: Colors.teal,
            onTap: _viewSalonHolidays,
            enabled: _ownerSalons.isNotEmpty,
          ),
        ],
      ),
      _ManagementCategory(
        title: 'Service Management',
        icon: Icons.design_services_rounded,
        color: Colors.green,
        actions: [
          _ManagementAction(
            icon: Icons.build,
            label: 'Add Service',
            color: Colors.green,
            onTap: _navigateToAddService,
            enabled: _ownerSalons.isNotEmpty,
          ),
          _ManagementAction(
            icon: Icons.list,
            label: 'Service List',
            color: Colors.cyan,
            onTap: _navigateToServiceList,
            enabled: _ownerSalons.isNotEmpty,
          ),
        ],
      ),
      _ManagementCategory(
        title: 'Employee Management',
        icon: Icons.content_cut_rounded,
        color: Colors.purple,
        actions: [
          _ManagementAction(
            icon: Icons.person_add,
            label: 'Add Employee',
            color: Colors.purple,
            onTap: _navigateToAddBarber,
            enabled: _ownerSalons.isNotEmpty,
          ),
          _ManagementAction(
            icon: Icons.calendar_month,
            label: 'Schedule',
            color: Colors.teal,
            onTap: _navigateToBarberSchedule,
            enabled: _ownerSalons.isNotEmpty,
          ),
          _ManagementAction(
            icon: Icons.beach_access,
            label: 'Leaves',
            color: Colors.orange,
            onTap: _navigateToBarberLeaves,
            enabled: _ownerSalons.isNotEmpty,
          ),
          _ManagementAction(
            icon: Icons.list,
            label: 'Employee List',
            color: Colors.indigo,
            onTap: _navigateToBarberList,
            enabled: _ownerSalons.isNotEmpty,
          ),
          _ManagementAction(
            icon: Icons.reviews,
            label: 'Reviews',
            color: Colors.amber,
            onTap: _viewBarberReviews,
            enabled: _ownerSalons.isNotEmpty,
          ),
        ],
      ),
      _ManagementCategory(
        title: 'Offers & Promotions',
        icon: Icons.local_offer_rounded,
        color: Colors.pinkAccent,
        actions: [
          _ManagementAction(
            icon: Icons.local_offer,
            label: 'Manage Offers',
            color: AppTheme.primary,
            onTap: _navigateToOffers,
            enabled: _ownerSalons.isNotEmpty,
          ),
        ],
      ),
      _ManagementCategory(
        title: 'Reports & Insights',
        icon: Icons.insights_rounded,
        color: Colors.deepOrange,
        actions: [
          _ManagementAction(
            icon: Icons.bar_chart,
            label: 'Reports',
            color: Colors.deepOrange,
            onTap: _viewReports,
          ),
          _ManagementAction(
            icon: Icons.analytics,
            label: 'Analytics',
            color: Colors.indigoAccent,
            onTap: _viewAnalytics,
          ),
          _ManagementAction(
            icon: Icons.workspace_premium,
            label: 'Subscription',
            color: Colors.amber,
            onTap: _viewSubscription,
          ),
          _ManagementAction(
            icon: Icons.settings,
            label: 'Settings',
            color: Colors.grey,
            onTap: _viewSettings,
          ),
        ],
      ),
    ];

    return Container(
      margin: EdgeInsets.symmetric(horizontal: _isPhone ? 6 : 16, vertical: 8),
      padding: EdgeInsets.all(_isPhone ? 8 : 18),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : Colors.transparent,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.08),
            blurRadius: 16.0,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.settings_suggest_rounded,
                  size: 20,
                  color: AppTheme.primary,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  'Management',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          ...categories.map(
            (category) => Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: _buildManagementCategoryCard(
                category: category,
                isDesktop: isDesktop,
                isDark: isDark,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildManagementCategoryCard({
    required _ManagementCategory category,
    required bool isDesktop,
    required bool isDark,
  }) {
    return Container(
      padding: EdgeInsets.all(_isPhone ? 8 : 14),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : category.color.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.06)
              : category.color.withValues(alpha: 0.12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: category.color.withValues(alpha: isDark ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(category.icon, size: 15, color: category.color),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  category.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white70 : Colors.grey[800],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final maxWidth = constraints.maxWidth;
              final minTileWidth = isDesktop ? 128.0 : 96.0;
              int columns = (maxWidth / minTileWidth).floor();
              if (columns < 1) columns = 1;
              if (columns > 6) columns = 6;
              const spacing = 10.0;
              final tileWidth = (maxWidth - spacing * (columns - 1)) / columns;

              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: category.actions
                    .map(
                      (action) => SizedBox(
                        width: tileWidth,
                        child: _buildQuickAction(
                          icon: action.icon,
                          label: action.label,
                          color: action.color,
                          onTap: action.onTap,
                          enabled: action.enabled,
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ✅ NAVIGATION HELPERS
  // ============================================================

  Future<void> _navigateToCreateSalon() async {
    final canCreate = await _checkCanCreateSalon();
    if (!mounted) return;

    if (!canCreate) return;

    final result = await context.push('/owner/salon/create');
    if (result == true && mounted) await _refreshAllData();
  }

  Future<void> _navigateToEditSalon() async {
    if (_ownerSalons.isEmpty) {
      _showCreateSalonFirstDialog();
      return;
    }
    final result = await context.push(
      '/owner/salon/edit?salonId=$_selectedSalonId',
    );
    if (result == true && mounted) await _refreshAllData();
  }

  void _viewSettings() => context.push('/settings');

  void _showCreateSalonFirstDialog() {
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: const Text('Create Business First'),
        content: const Text(
          'You need to create a business before managing employees or services.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _navigateToCreateSalon();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
              minimumSize: const Size(0, 36),
            ),
            child: const Text('Create Business'),
          ),
        ],
      ),
    );
  }

  // ============================================================
  // ✅ STEP FLOW
  // ============================================================

  /// ✅ The 5 setup steps (single source of truth for the guide + the list).
  List<({String key, String label, bool done, bool locked, VoidCallback onTap})>
  _setupSteps() {
    return <
      ({String key, String label, bool done, bool locked, VoidCallback onTap})
    >[
      (
        key: 'create_salon',
        label: 'Create Business',
        done: _hasSalon,
        locked: false,
        onTap: _navigateToCreateSalon,
      ),
      (
        key: 'add_services',
        label: 'Add Services',
        done: _hasServices,
        locked: !_hasSalon,
        onTap: _navigateToAddService,
      ),
      (
        key: 'add_barbers',
        label: 'Add Employees',
        done: _hasBarbers,
        locked: !_hasSalon,
        onTap: _navigateToAddBarber,
      ),
      (
        key: 'set_schedules',
        label: 'Set Schedules',
        done: _hasBarberSchedule,
        locked: !_hasBarbers,
        onTap: _navigateToBarberSchedule,
      ),
      (
        key: 'set_holidays',
        label: 'Set Holidays',
        done: _hasHolidays,
        locked: !_hasSalon,
        onTap: _viewSalonHolidays,
      ),
    ];
  }

  /// ✅ Layout: guide image | "Follow this step" (middle) | step bar (right).
  ///  - Bar fills from the BOTTOM up (step 1 at the bottom, step 5 on top).
  ///  - The pending step's text pulses (no separate button anymore).
  ///  - Image top == bar top; "Follow this step" sits a little above step 5.
  ///  - Sizes scale for small phones, normal phones and web.
  Widget _buildStepFlow() {
    final steps = _setupSteps();

    final nextIdx = steps.indexWhere((s) => !s.done && !s.locked);
    if (nextIdx < 0) return const SizedBox.shrink();

    final isDark = context.isDarkMode;
    final currentVideo = _setupVideos[steps[nextIdx].key];

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: _isPhone ? 8 : 16, vertical: 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            padding: EdgeInsets.fromLTRB(
              _isPhone ? 8 : 14,
              12,
              _isPhone ? 8 : 14,
              8,
            ),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF1E1E1E)
                  : Color.alphaBlend(
                      AppTheme.primary.withValues(alpha: 0.04),
                      Colors.white,
                    ),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: AppTheme.primary.withValues(alpha: isDark ? 0.35 : 0.22),
              ),
              boxShadow: [
                BoxShadow(
                  color: AppTheme.primary.withValues(
                    alpha: isDark ? 0.15 : 0.10,
                  ),
                  blurRadius: 18.0,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final compact = w < 300;
                final wide = w >= 450;

                final rowH = compact ? 42.0 : (wide ? 50.0 : 46.0);
                const gap = 4.0;
                final listW = compact ? 142.0 : (wide ? 190.0 : 166.0);
                final fontSize = compact ? 13.0 : (wide ? 15.0 : 14.0);
                final headerFont = compact ? 13.0 : (wide ? 17.0 : 15.0);

                const headerH = 30.0; // space above step 5 for the heading
                const counterH = 20.0;
                final rowsH = rowH * steps.length + gap * (steps.length - 1);

                return SizedBox(
                  height: headerH + rowsH + counterH,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ✅ Image: top aligned with the bar, same height as the rows
                      Flexible(
                        flex: 3,
                        child: Padding(
                          padding: const EdgeInsets.only(top: headerH),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Image.asset(
                              'assets/images/setup_guide.webp',
                              height: rowsH,
                              fit: BoxFit.contain,
                            ),
                          ),
                        ),
                      ),
                      // ✅ Middle: one-line heading on top (centered) and the
                      //    "Step N" label centered between image and bar.
                      Expanded(
                        flex: 3,
                        child: SizedBox(
                          height: headerH + rowsH + counterH,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                height: headerH,
                                child: OverflowBox(
                                  alignment: Alignment.center,
                                  minWidth: 0,
                                  maxWidth: double.infinity,
                                  child: Text(
                                    'Follow this step 👇',
                                    maxLines: 1,
                                    softWrap: false,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: headerFont,
                                      fontWeight: FontWeight.bold,
                                      color: isDark
                                          ? Colors.white
                                          : const Color(0xFF1A1A1A),
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                top: headerH,
                                left: 0,
                                right: 0,
                                height: rowsH,
                                child: Center(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        InkWell(
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                          onTap: steps[nextIdx].onTap,
                                          child: _buildStepLabel(
                                            number: nextIdx + 1,
                                            isDark: isDark,
                                            fontSize: headerFont + 1,
                                          ),
                                        ),
                                        // ✅ Pending step's video link lives HERE
                                        //    (not inside the pulsing step text)
                                        if (currentVideo != null) ...[
                                          const SizedBox(height: 10),
                                          _buildVideoLink(
                                            url: currentVideo,
                                            isDark: isDark,
                                            large: true,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // ✅ Step bar (right)
                      SizedBox(
                        width: listW,
                        child: Padding(
                          padding: const EdgeInsets.only(top: headerH),
                          child: _buildStepProgress(
                            steps: steps,
                            nextIdx: nextIdx,
                            isDark: isDark,
                            rowH: rowH,
                            gap: gap,
                            fontSize: fontSize,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// Compact "Step N" tag (scales down on small screens).
  Widget _buildStepLabel({
    required int number,
    required bool isDark,
    required double fontSize,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 10.0,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Container(
        padding: const EdgeInsets.only(left: 8),
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(color: AppTheme.primary, width: 3)),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            'Step $number',
            maxLines: 1,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              color: isDark ? Colors.white : const Color(0xFF1A1A1A),
            ),
          ),
        ),
      ),
    );
  }

  /// Step 5 on top ... step 1 at the bottom. The bar fills from the bottom.
  /// Each row: [text (+ tiny video link)] [bar segment].
  Widget _buildStepProgress({
    required List<_Step> steps,
    required int nextIdx,
    required bool isDark,
    required double rowH,
    required double gap,
    required double fontSize,
  }) {
    const green = Color(0xFF22C55E);
    final emptyBar = isDark ? Colors.white12 : const Color(0xFFE5E7EB);
    final titleColor = isDark ? Colors.white : const Color(0xFF1A1A1A);
    final mutedColor = isDark ? Colors.white38 : const Color(0xFF9CA3AF);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = steps.length - 1; i >= 0; i--)
          Padding(
            padding: EdgeInsets.only(bottom: i == 0 ? 0 : gap),
            child: SizedBox(
              height: rowH,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _buildStepRowText(
                      index: i,
                      step: steps[i],
                      isCurrent: i == nextIdx,
                      green: green,
                      titleColor: titleColor,
                      mutedColor: mutedColor,
                      isDark: isDark,
                      fontSize: fontSize,
                    ),
                  ),
                  const SizedBox(width: 6),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 500),
                    curve: Curves.easeOut,
                    width: 8,
                    decoration: BoxDecoration(
                      color: steps[i].done
                          ? green
                          : (i == nextIdx ? AppTheme.primary : emptyBar),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 4),
        // ✅ FIX: fixed height (4 + 16 = counterH 20), so the font's line
        //    height or the device text scale can't overflow the column.
        SizedBox(
          height: 16,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              '$_completedSteps/${steps.length}',
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white70 : const Color(0xFF4B5563),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Small, separate tap target for the YouTube help video.
  Widget _buildVideoLink({
    required String url,
    required bool isDark,
    bool large = false,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _openSetupVideo(url),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: large ? 10 : 4,
          vertical: large ? 6 : 2,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.play_circle_fill,
              size: large ? 20 : 14,
              color: const Color(0xFFFF0000),
            ),
            const SizedBox(width: 4),
            Text(
              large ? 'Watch video' : 'Video',
              maxLines: 1,
              style: TextStyle(
                fontSize: large ? 12.5 : 10.5,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white70 : const Color(0xFF4B5563),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One bar row's text.
  ///  - Pending step: ONLY the pulsing text (tap -> opens the screen).
  ///    Its video link is shown under the "Step N" label instead.
  ///  - Other steps: text + a small gap + a separate "Video" tap target.
  Widget _buildStepRowText({
    required int index,
    required _Step step,
    required bool isCurrent,
    required Color green,
    required Color titleColor,
    required Color mutedColor,
    required bool isDark,
    required double fontSize,
  }) {
    final videoUrl = isCurrent ? null : _setupVideos[step.key];
    final Color textColor = step.done
        ? green
        : (step.locked
              ? mutedColor
              : (isCurrent ? AppTheme.primary : titleColor));

    final label = Text(
      '${index + 1}. ${step.label}',
      maxLines: 1,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
        color: textColor,
      ),
    );

    void openStep() {
      if (step.locked) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Finish the previous step first.'),
              duration: Duration(seconds: 2),
            ),
          );
        return;
      }
      step.onTap();
    }

    Widget textTarget;
    if (isCurrent) {
      // ✅ The pending step is the only animated element
      textTarget = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedBuilder(
            animation: _pulseAnim,
            builder: (context, child) => Transform.translate(
              offset: Offset(_pulseAnim.value, 0),
              child: child,
            ),
            child: Transform.rotate(
              angle: math.pi / 2, // finger points to the label
              child: const Icon(
                Icons.touch_app,
                size: 22,
                color: AppTheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 2),
          Material(
            color: AppTheme.primary.withValues(alpha: isDark ? 0.2 : 0.1),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: AppTheme.primary.withValues(alpha: 0.35)),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: openStep,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                child: label,
              ),
            ),
          ),
        ],
      );
    } else {
      textTarget = InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: openStep,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: label,
        ),
      );
    }

    return Align(
      alignment: Alignment.centerRight,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            textTarget,
            if (videoUrl != null) ...[
              const SizedBox(height: 3), // small gap: no accidental taps
              _buildVideoLink(url: videoUrl, isDark: isDark),
            ],
          ],
        ),
      ),
    );
  }
}

typedef _Step = ({
  String key,
  String label,
  bool done,
  bool locked,
  VoidCallback onTap,
});

// ============================================================
// ✅ Small data holders for the responsive Management section
// ============================================================

class _ManagementCategory {
  final String title;
  final IconData icon;
  final Color color;
  final List<_ManagementAction> actions;

  _ManagementCategory({
    required this.title,
    required this.icon,
    required this.color,
    required this.actions,
  });
}

class _ManagementAction {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final bool enabled;

  _ManagementAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.enabled = true,
  });
}
