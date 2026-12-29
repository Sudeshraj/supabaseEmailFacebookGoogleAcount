import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_application_1/observers/route_observers.dart';
import 'package:flutter_application_1/services/notification_service.dart';
import 'package:flutter_application_1/services/permission_service.dart';
import 'package:flutter_application_1/services/permission_manager.dart';
import 'package:flutter_application_1/services/session_manager.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/widgets/permission_card.dart';
import 'package:flutter_application_1/widgets/side_menu.dart';
import 'package:flutter_application_1/widgets/staff_tools.dart';
import 'package:flutter_application_1/services/staff_access_provider.dart';
import 'package:flutter_application_1/widgets/dashboard_stat_card.dart';
import 'package:flutter_application_1/widgets/booking_tile.dart';
import 'package:flutter_application_1/widgets/section_header.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_platform/universal_platform.dart';
import '../../services/timezone_service.dart';
import 'package:intl/intl.dart';

/// Backward-compatible alias: other files that imported `routeObserver`
/// from this file keep working, but it now points to the shared observer
/// that is registered in the router (same one the customer dashboard uses).
final routeObserver = ownerdashboardRouteObs;

class EmployeeDashboard extends StatefulWidget {
  const EmployeeDashboard({super.key});

  @override
  State<EmployeeDashboard> createState() => _EmployeeDashboardState();
}

class _EmployeeDashboardState extends State<EmployeeDashboard>
    with WidgetsBindingObserver, RouteAware {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final NotificationService _notificationService = NotificationService();
  final PermissionService _permissionService = PermissionService();
  final PermissionManager _permissionManager = PermissionManager();
  final supabase = Supabase.instance.client;

  // ==================== ✅ CURRENCY SERVICE ====================
  final CurrencyService _currencyService = CurrencyService.instance;
  String _salonCurrencyCode = 'LKR';

  String get _salonCurrencySymbol =>
      _currencyService.getSymbol(_salonCurrencyCode);

  /// ✅ FIXED: Explicit list — currencies with no matching Material icon
  /// Everything else uses the icon from CurrencyInfo.
  static const Set<String> _kTextIconCurrencies = {
    'LKR',
    'INR',
    'PKR',
    'BDT',
    'NPR',
    'AED',
    'MYR',
    'THB',
    'CHF',
  };

  bool get _useCurrencyText =>
      _kTextIconCurrencies.contains(_salonCurrencyCode.toUpperCase());

  bool _hasPermission = false;
  bool _showPermissionCard = false;
  bool _isRequestingPermission = false; // ✅ NEW: browser/system prompt open
  bool _isLoading = true;

  // Status check state
  bool _isActive = true;
  bool _isCheckingStatus = true;
  String _inactiveReason = 'Your employee profile is not active.';

  // Employee Dashboard Data
  int _todaysAppointments = 0;
  int _completedToday = 0;
  int _noShowToday = 0;
  int _onTimePercentage = 0;
  int _totalCustomers = 0;
  double _todayEarnings = 0;
  double _monthlyEarnings = 0;
  double _rating = 0.0;
  String _employeeName = 'Loading...';
  String _employeeId = '';
  String _employeeEmail = '';
  String _employeeAvatar = '';

  // Multi-salon support
  List<Map<String, dynamic>> _assignedSalons = [];
  String? _selectedSalonId;
  String _selectedSalonName = '';

  // ✅ SALON TIMEZONE (for converting times) — NOT user timezone!
  String _salonTimezone = 'Asia/Colombo';

  // Appointments list
  List<Map<String, dynamic>> _todaysAppointmentsList = [];

  // Notification count
  int _unreadNotificationCount = 0;

  // ✅ Guard so overlapping refreshes (e.g. dialog pops) don't pile up
  bool _isReloading = false;

  // FCM foreground subscription (cancelled in dispose)
  StreamSubscription<RemoteMessage>? _onMessageSub;

  // Responsive screen variables
  bool _isLargeScreen = false;
  bool _isTablet = false;
  bool _isWeb = false;

  // ✅ Timezone init flag (no user TZ tracking needed — dashboard uses salon TZ)
  bool _isTimezoneLoaded = false;

  // Web Scroll Controller
  final ScrollController _scrollController = ScrollController();

  // ============================================================
  // ✅ SALON "NOW" — consistent timezone reference
  // ============================================================
  DateTime get _salonNow {
    final tz = _salonTimezone.isNotEmpty ? _salonTimezone : 'Asia/Colombo';
    try {
      return TimezoneService.getNowInTimezone(tz);
    } catch (e) {
      debugPrint('❌ Error getting salon now: $e');
      return DateTime.now();
    }
  }

  DateTime get _salonToday {
    final now = _salonNow;
    return DateTime(now.year, now.month, now.day);
  }

  // ============================================================
  // ✅ CURRENCY HELPERS
  // ============================================================

  /// ✅ withSymbol parameter — Earnings tile එකේදී symbol ඉවත් කරන්න
  String _formatPrice(dynamic price, {bool withSymbol = true}) {
    return _currencyService.format(
      price: price,
      currencyCode: _salonCurrencyCode,
      withSymbol: withSymbol,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  /// ✅ try-catch around Future.wait
  Future<void> _initialize() async {
    try {
      await Future.wait([_initializeTimezone(), _checkEmployeeStatus()]);
    } catch (e) {
      debugPrint('❌ Init error (non-critical): $e');
    }

    if (_isActive) {
      await _loadAssignedSalons();
      await _loadStaffAccess();
      await _loadData();
      _setupNotificationListeners();
    }

    debugPrint('🔄 EmployeeDashboard initState completed');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      customerdashboardRouteObs.subscribe(this, route);
    }
    // ✅ FIX: Defer setState to next frame (avoid setState-during-build)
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
    if (state == AppLifecycleState.resumed && _isActive) {
      debugPrint('🔄 Employee dashboard resumed - refreshing notification count');
      _loadNotificationCount();
      // owner may have changed the package meanwhile
      _loadStaffAccess();
      _syncPermissionState();
    }
  }

  void _checkScreenSize() {
    if (!mounted) return;
    final size = MediaQuery.sizeOf(context);
    final isLarge = size.width > 800;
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
  void dispose() {
    customerdashboardRouteObs.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    _onMessageSub?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didPopNext() {
    debugPrint('🔄 Returning to EmployeeDashboard - Auto refresh');
    if (!mounted || !_isActive) return;

    // Notification count එක side menu එකේ වගේම refresh
    _loadNotificationCount();

    if (_isReloading) return;
    _isReloading = true;
    () async {
      try {
        await _loadAssignedSalons();
        await _loadStaffAccess();
        await _loadData(showLoading: false);
      } finally {
        _isReloading = false;
      }
    }();
  }

  // ==================== STAFF ACCESS (cashier / admin) ====================

  /// Desk-only = the selected salon lists me as cashier/admin only
  /// (takes_appointments = false). Such a person sees ONLY the staff tools:
  /// no rating, stats, quick actions, schedule or performance.
  bool get _isDeskOnly {
    if (_selectedSalonId == null) return false;
    for (final s in _assignedSalons) {
      if (s['id'] == _selectedSalonId) {
        return s['takes_appointments'] == false;
      }
    }
    return false;
  }

  /// barber | cashier | admin, as listed in salon_barbers for the selected salon
  String get _myRoleInSelectedSalon {
    for (final s in _assignedSalons) {
      if (s['id'] == _selectedSalonId) {
        return s['staff_role']?.toString() ?? 'barber';
      }
    }
    return 'barber';
  }

  /// Staff tools card (Book / VIP + owner-screen tiles, locked or open by
  /// the owner's package). Renders nothing for a plain barber.
  /// A cashier / admin whose access did not arrive gets the fallback below.
  Widget _buildStaffTools({double topMargin = 8}) {
    return Consumer<StaffAccessProvider>(
      builder: (context, staff, _) {
        final salons = staff.staffSalons
            .where((s) => s.salonId.toString() == _selectedSalonId)
            .toList();
        // The OWNER of this salon is also listed here as cashier / admin
        // (salon_barbers). The server returns an owner row, not a staff row,
        // so use it: the owner gets everything the package allows.
        if (salons.isEmpty && _myRoleInSelectedSalon != 'barber') {
          final id = int.tryParse(_selectedSalonId ?? '');
          final own = id == null ? null : staff.forSalon(id);
          if (own != null && own.isOwner) salons.add(own);
        }
        if (salons.isEmpty) {
          return _buildStaffToolsFallback(staff, topMargin);
        }
        return StaffToolsSection(
          key: ValueKey('staff_tools_${salons.first.salonId}'),
          salons: salons,
          topMargin: topMargin,
          onBooked: () => _loadData(showLoading: false),
        );
      },
    );
  }

  /// salon_barbers says I am cashier / admin but the server access list has
  /// nothing for this salon: still show the staff section (tiles locked,
  /// Book / VIP open) and say why above it, with a retry.
  Widget _buildStaffToolsFallback(StaffAccessProvider staff, double topMargin) {
    var role = 'barber';
    for (final s in _assignedSalons) {
      if (s['id'] == _selectedSalonId) {
        role = s['staff_role']?.toString() ?? 'barber';
      }
    }
    final salonId = int.tryParse(_selectedSalonId ?? '');
    // plain barber: default dashboard only
    if (salonId == null || (role != 'cashier' && role != 'admin')) {
      return const SizedBox.shrink();
    }
    // first load still running
    if (!staff.loaded && staff.error == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(
          child: CircularProgressIndicator(color: AppTheme.primary),
        ),
      );
    }

    final received = staff.salons
        .map(
          (s) => '${s.salonId}:${s.isOwner ? 'owner' : 'staff'}/${s.staffRole}',
        )
        .join(', ');
    final reason = staff.error ??
        'No staff access received for business $salonId. '
            'Received: [${received.isEmpty ? 'nothing' : received}]';

    return Column(
      children: [
        Container(
          width: double.infinity,
          margin: EdgeInsets.fromLTRB(16, topMargin, 16, 8),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The business package could not be checked',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              SelectableText(reason, style: const TextStyle(fontSize: 12)),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _loadStaffAccess,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
        StaffToolsSection(
          key: ValueKey('staff_tools_fallback_$salonId'),
          salons: [
            SalonAccess.fallback(
              salonId: salonId,
              salonName: _selectedSalonName,
              staffRole: role,
            ),
          ],
          topMargin: 0,
          onBooked: () => _loadData(showLoading: false),
        ),
      ],
    );
  }

  // ==================== PLAN BADGE (owner's package) ====================

  /// Icon-only badge like the owner dashboard. It shows the package of the
  /// OWNER of the currently selected salon; its colour follows the package
  /// (Platinum amber, Gold orange, Silver blue-grey, Bronze/free brown).
  Widget _buildPlanBadge() {
    return Consumer<StaffAccessProvider>(
      builder: (context, staff, _) {
        final id = int.tryParse(_selectedSalonId ?? '');
        final access = id == null ? null : staff.forSalon(id);
        if (access == null) return const SizedBox.shrink();

        final plan = access.plan.toLowerCase();
        final Color badgeColor = plan == 'platinum'
            ? Colors.amber
            : plan == 'gold'
                ? Colors.orange
                : plan == 'silver'
                    ? Colors.blueGrey
                    : Colors.brown;
        final planName = plan.isEmpty
            ? 'Bronze'
            : plan[0].toUpperCase() + plan.substring(1);

        return IconButton(
          icon: Icon(Icons.workspace_premium, color: badgeColor),
          tooltip: '$planName Plan',
          splashRadius: 24,
          iconSize: 24,
          onPressed: () {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(
                    '${_selectedSalonName.isNotEmpty ? _selectedSalonName : 'This business'}'
                    ' is on the $planName plan (set by the business owner).',
                  ),
                  duration: const Duration(seconds: 3),
                ),
              );
          },
        );
      },
    );
  }

  /// Reloads which extra permissions (if any) this employee has per salon.
  /// The server checks the salon owner's live plan, so a plan change shows
  /// up here after the next refresh.
  Future<void> _loadStaffAccess() async {
    if (!mounted) return;
    try {
      await context.read<StaffAccessProvider>().load();
    } catch (e) {
      debugPrint('⚠️ Staff access load failed (non-critical): $e');
    }
  }

  // ==================== TIMEZONE INITIALIZATION ====================

  /// ✅ FIXED: Removed unused user-timezone tracking.
  /// Dashboard uses SALON timezone only (design: salon = SSOT).
  Future<void> _initializeTimezone() async {
    await TimezoneService.initialize();

    if (!mounted) return;
    setState(() {
      _isTimezoneLoaded = true;
    });

    debugPrint('✅ Timezone service initialized');
  }

  // ==================== UTC TO LOCAL CONVERSION ====================

  String _utcToSalonTime(String utcTime, {DateTime? appointmentDate}) {
    if (utcTime.isEmpty) return '--:--';
    try {
      final tz = _salonTimezone.isNotEmpty ? _salonTimezone : 'Asia/Colombo';

      if (appointmentDate != null) {
        return TimezoneService.utcToLocalTimeForDateWithTimezone(
          utcTime,
          appointmentDate,
          tz,
        );
      }
      return TimezoneService.utcToLocalTimeForDateWithTimezone(
        utcTime,
        DateTime(2024, 1, 1),
        tz,
      );
    } catch (e) {
      debugPrint('Error converting UTC to salon time: $e');
      return _formatTimeString(utcTime);
    }
  }

  String _formatTimeString(String timeStr) {
    try {
      final parts = timeStr.split(':');
      final hour = int.parse(parts[0]);
      final minute = int.parse(parts[1]);
      final period = hour >= 12 ? 'PM' : 'AM';
      final displayHour = hour % 12 == 0 ? 12 : hour % 12;
      return '$displayHour:${minute.toString().padLeft(2, '0')} $period';
    } catch (e) {
      return timeStr;
    }
  }

  String _formatDateDisplay(String dateStr) {
    try {
      final date = DateTime.parse(dateStr);
      final now = _salonToday;

      if (date.year == now.year &&
          date.month == now.month &&
          date.day == now.day) {
        return 'Today';
      }

      final tomorrow = now.add(const Duration(days: 1));
      if (date.year == tomorrow.year &&
          date.month == tomorrow.month &&
          date.day == tomorrow.day) {
        return 'Tomorrow';
      }

      final dayDiff = date.difference(now).inDays;
      if (dayDiff <= 7 && dayDiff >= 0) {
        final weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
        return weekdays[date.weekday - 1];
      }

      return '${date.day}/${date.month}';
    } catch (e) {
      return dateStr;
    }
  }

  String _getMonthName() {
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return months[_salonToday.month - 1];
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
        screen: 'employee_dashboard',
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
                maxLines: 2,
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
                  crossAxisAlignment: CrossAxisAlignment.start,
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
    await _permissionManager.markPermissionShown('employee_dashboard');
  }

  // ==================== LOAD NOTIFICATION COUNT ====================

  Future<void> _loadNotificationCount() async {
    if (_employeeId.isEmpty) return;

    try {
      // ✅ Side menu එකේ වගේම — no guard, no cache
      final count = await _notificationService.getUnreadCountWithRole(
        userId: _employeeId,
        role: 'barber',
      );

      if (!mounted) return;
      setState(() => _unreadNotificationCount = count);
      debugPrint('✅ Unread notifications (barber): $count');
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

  // ==================== PROFILE IMAGE ====================

  Widget _buildProfileImage() {
    final hasImage = _employeeAvatar.isNotEmpty;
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
          backgroundImage: hasImage ? NetworkImage(_employeeAvatar) : null,
          onBackgroundImageError: hasImage
              ? (exception, stackTrace) {
                  debugPrint('⚠️ Failed to load avatar image: $exception');
                }
              : null,
          child: !hasImage
              ? Text(
                  _employeeName.isNotEmpty
                      ? _employeeName[0].toUpperCase()
                      : '?',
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

  // ==================== LOAD EMPLOYEE DATA ====================

  Future<void> _checkEmployeeStatus() async {
    try {
      final currentUser = supabase.auth.currentUser;
      if (currentUser == null) {
        if (mounted) setState(() => _isActive = false);
        return;
      }

      _employeeId = currentUser.id;
      _employeeEmail = currentUser.email ?? '';

      final userRolesResponse = await supabase
          .from('user_roles')
          .select('''
          role_id,
          status,
          roles!inner (
            id,
            name
          )
        ''')
          .eq('user_id', _employeeId);

      if (!mounted) return;

      bool isActiveBarber = false;
      String? roleStatus;
      for (var role in userRolesResponse) {
        final roleData = role['roles'] as Map?;
        final status = role['status'] as String? ?? 'active';
        if (roleData != null && roleData['name'] == 'barber') {
          roleStatus = status;
          if (status == 'active') {
            isActiveBarber = true;
          }
          break;
        }
      }

      if (!isActiveBarber && roleStatus != null) {
        String message = 'Your employee account is ';
        switch (roleStatus) {
          case 'inactive':
            message += 'deactivated.';
            break;
          case 'scheduled_for_deletion':
            message += 'scheduled for deletion.';
            break;
          case 'deleted':
            message += 'deleted.';
            break;
          default:
            message += 'not active.';
        }
        if (mounted) {
          setState(() {
            _isActive = false;
            _inactiveReason = '$message Please contact support.';
          });
        }
        return;
      }

      if (!isActiveBarber) {
        final profile = await SessionManager.getProfileByEmail(_employeeEmail);
        if (profile != null) {
          final roles = profile['roles'] as List? ?? [];
          if (roles.contains('barber')) {
            isActiveBarber = true;
          }
        }

        if (!isActiveBarber) {
          if (mounted) {
            setState(() {
              _isActive = false;
              _inactiveReason =
                  'You do not have an employee role. Please contact support.';
            });
          }
          return;
        }
      }

      final profileResponse = await supabase
          .from('profiles')
          .select('full_name, email, avatar_url, is_active, is_blocked')
          .eq('id', _employeeId)
          .maybeSingle();

      if (!mounted) return;

      if (profileResponse != null) {
        if (profileResponse['is_blocked'] == true) {
          if (mounted) {
            setState(() {
              _isActive = false;
              _inactiveReason =
                  'Your account has been blocked. Please contact support.';
            });
          }
          return;
        }

        if (profileResponse['is_active'] == false) {
          if (mounted) {
            setState(() {
              _isActive = false;
              _inactiveReason =
                  'Your profile is inactive. Please contact support.';
            });
          }
          return;
        }

        if (mounted) {
          setState(() {
            _employeeName =
                profileResponse['full_name'] ??
                currentUser.email?.split('@').first ??
                'Employee';
            if (profileResponse['email'] != null &&
                profileResponse['email'].toString().isNotEmpty) {
              _employeeEmail = profileResponse['email'].toString();
            }
            _employeeAvatar = profileResponse['avatar_url'] ?? '';
          });
        }
      } else {
        final profile = await SessionManager.getProfileByEmail(_employeeEmail);
        if (profile != null && mounted) {
          setState(() {
            _employeeName = profile['name'] ?? _employeeEmail.split('@').first;
            _employeeAvatar = profile['avatar'] ?? '';
          });
        }
      }

      if (mounted) setState(() => _isActive = true);
    } catch (e) {
      debugPrint('❌ Error checking employee status: $e');

      try {
        final email = await SessionManager.getCurrentUserEmail();
        if (email != null) {
          final profile = await SessionManager.getProfileByEmail(email);
          if (profile != null) {
            if (mounted) {
              setState(() {
                _employeeEmail = email;
                _employeeName = profile['name'] ?? email.split('@').first;
                _employeeAvatar = profile['avatar'] ?? '';
                _isActive = true;
              });
            }
            return;
          }
        }
      } catch (fallbackError) {
        debugPrint('❌ Fallback also failed: $fallbackError');
      }
      if (mounted) setState(() => _isActive = true);
    } finally {
      if (mounted && _isCheckingStatus) {
        setState(() => _isCheckingStatus = false);
      }
    }
  }

  // ==================== LOAD ASSIGNED SALONS ====================

  /// ✅ FIXED: All state updates happen inside ONE setState at the end
  Future<void> _loadAssignedSalons() async {
    try {
      final response = await supabase
          .from('salon_barbers')
          .select('''
            id,
            salon_id,
            status,
            takes_appointments,
            staff_role,
            salons!salon_id (
              id,
              name,
              address,
              phone,
              logo_url,
              cover_url,
              open_time,
              close_time,
              is_active,
              currency_code,
              timezone
            )
          ''')
          .eq('barber_id', _employeeId)
          .eq('status', 'active');

      if (!mounted) return;

      final List<Map<String, dynamic>> salons = [];

      for (var item in response) {
        final salonData = item['salons'] as Map?;
        if (salonData != null) {
          final salon = {
            'id': salonData['id'].toString(),
            'name': salonData['name'],
            'address': salonData['address'],
            'phone': salonData['phone'],
            'logo_url': salonData['logo_url'],
            'cover_url': salonData['cover_url'],
            'open_time': salonData['open_time'],
            'close_time': salonData['close_time'],
            'is_active': salonData['is_active'],
            'currency_code': salonData['currency_code'],
            'timezone': salonData['timezone'],
            'barber_salon_id': item['id'],
            // false = desk-only (cashier / admin who takes no appointments)
            'takes_appointments': item['takes_appointments'] != false,
            // barber | cashier | admin
            'staff_role': item['staff_role']?.toString() ?? 'barber',
          };
          salons.add(salon);
        }
      }

      // ✅ Compute new local values BEFORE setState
      String? newSelectedSalonId = _selectedSalonId;
      String newSelectedSalonName = _selectedSalonName;
      String newCurrencyCode = _salonCurrencyCode;
      String newTimezone = _salonTimezone;

      // Validate previously selected salon still exists
      if (newSelectedSalonId != null) {
        final stillExists = salons.any((s) => s['id'] == newSelectedSalonId);
        if (!stillExists) {
          debugPrint(
            '⚠️ Previously selected salon no longer available — resetting',
          );
          newSelectedSalonId = null;
          newSelectedSalonName = '';
        }
      }

      if (newSelectedSalonId == null && salons.isNotEmpty) {
        // Pick default
        final firstActive = salons.firstWhere(
          (s) => s['is_active'] == true,
          orElse: () => salons.first,
        );
        newSelectedSalonId = firstActive['id'] as String;
        newSelectedSalonName = firstActive['name']?.toString() ?? '';
        newCurrencyCode = firstActive['currency_code'] as String? ?? 'LKR';
        final tz = firstActive['timezone'] as String?;
        if (tz != null && tz.isNotEmpty) {
          newTimezone = tz;
        }
      } else if (newSelectedSalonId != null) {
        // Refresh selected salon's info
        final selected = salons.firstWhere(
          (s) => s['id'] == newSelectedSalonId,
          orElse: () => {},
        );
        if (selected.isNotEmpty) {
          newSelectedSalonName = selected['name']?.toString() ?? '';
          newCurrencyCode = selected['currency_code'] as String? ?? 'LKR';
          final tz = selected['timezone'] as String?;
          if (tz != null && tz.isNotEmpty) {
            newTimezone = tz;
          }
        }
      }

      // Save to session
      if (newSelectedSalonId != null) {
        await SessionManager.saveSalonId(newSelectedSalonId);
      }
      if (newSelectedSalonName.isNotEmpty) {
        await SessionManager.saveSalonName(newSelectedSalonName);
      }

      if (!mounted) return;
      // ✅ FIX: ONE setState with ALL state changes
      setState(() {
        _assignedSalons = salons;
        _selectedSalonId = newSelectedSalonId;
        _selectedSalonName = newSelectedSalonName;
        _salonCurrencyCode = newCurrencyCode;
        _salonTimezone = newTimezone;
      });
    } catch (e) {
      debugPrint('❌ Error loading assigned salons: $e');
    }
  }

  // ==================== SALON SELECTION ====================

  Future<void> _selectSalon(String salonId) async {
    if (_isLoading) return;

    setState(() {
      _selectedSalonId = salonId;
      final selected = _assignedSalons.firstWhere(
        (s) => s['id'] == salonId,
        orElse: () => {},
      );
      _selectedSalonName = selected['name']?.toString() ?? '';

      if (selected.isNotEmpty) {
        _salonCurrencyCode = selected['currency_code'] as String? ?? 'LKR';
        final tz = selected['timezone'] as String?;
        if (tz != null && tz.isNotEmpty) {
          _salonTimezone = tz;
        }
      }
    });

    await SessionManager.saveSalonId(_selectedSalonId!);
    if (_selectedSalonName.isNotEmpty) {
      await SessionManager.saveSalonName(_selectedSalonName);
    }

    await _loadDataForSelectedSalon();
  }

  Future<void> _loadDataForSelectedSalon() async {
    if (_selectedSalonId == null) return;

    setState(() => _isLoading = true);

    try {
      await _loadAppointments();
      await _loadStatistics();

      if (mounted) {
        setState(() => _isLoading = false);
      }
    } catch (e) {
      debugPrint('❌ Error loading data for salon: $e');
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  // ==================== LOAD DASHBOARD DATA ====================

  /// ✅ FIXED: `showLoading` param — silent refresh on didPopNext
  Future<void> _loadData({bool showLoading = true}) async {
    if (!mounted) return;
    if (showLoading) setState(() => _isLoading = true);

    try {
      final hasPermission = await _notificationService.hasPermission();
      if (!mounted) return;

      setState(() {
        _hasPermission = hasPermission;
      });

      if (!hasPermission) {
        // Card only. No automatic dialogs on load.
        final shouldShow = await _permissionManager.shouldShowPermissionCard(
          screen: 'employee_dashboard',
          action: null,
        );
        if (!mounted) return;
        setState(() => _showPermissionCard = shouldShow);
      } else {
        setState(() => _showPermissionCard = false);
      }

      if (_employeeId.isNotEmpty) {
        await _loadAppointments();
        await _loadStatistics();
        await _loadNotificationCount();
      }

      if (mounted && showLoading) {
        setState(() => _isLoading = false);
      }
    } catch (e) {
      debugPrint('❌ Error loading employee data: $e');
      if (mounted) {
        if (showLoading) setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error loading data: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // =====================================================
  // LOAD APPOINTMENTS
  // ✅ FIXED: On-time % uses `delay_minutes` (was completion %)
  // =====================================================
  Future<void> _loadAppointments() async {
    try {
      final salonId = _selectedSalonId;

      if (salonId == null) {
        if (!mounted) return;
        setState(() {
          _todaysAppointmentsList = [];
          _todaysAppointments = 0;
          _completedToday = 0;
          _noShowToday = 0;
          _onTimePercentage = 0;
          _todayEarnings = 0;
        });
        return;
      }

      final salonIdInt = int.parse(salonId);

      final today = _salonToday;
      final todayStr = DateFormat('yyyy-MM-dd').format(today);
      final futureDate = today.add(const Duration(days: 30));
      final futureStr = DateFormat('yyyy-MM-dd').format(futureDate);

      final response = await supabase
          .from('appointments')
          .select('''
            id,
            booking_number,
            customer_id,
            child_name,
            appointment_date,
            start_time,
            end_time,
            actual_start_time,
            actual_end_time,
            delay_minutes,
            status,
            price,
            original_price,
            discount_amount,
            extra_charge,
            salon_id,
            queue_number,
            queue_token,
            is_vip,
            salons!inner (
              id,
              name
            ),
            appointment_services (
              id,
              service_id,
              variant_id,
              service_name,
              variant_label,
              duration,
              original_price,
              discount_amount,
              final_price
            ),
            profiles!appointments_customer_id_fkey (
              full_name,
              email,
              phone
            )
          ''')
          .eq('barber_id', _employeeId)
          .eq('salon_id', salonIdInt)
          .gte('appointment_date', todayStr)
          .lte('appointment_date', futureStr)
          .neq('status', 'cancelled')
          .neq('status', 'reassigned')
          .neq('status', 'moved')
          .neq('status', 'waiting_list')
          .order('appointment_date', ascending: true)
          .order('start_time', ascending: true);

      if (!mounted) return;

      final List<Map<String, dynamic>> allAppointments = [];

      int todayTotal = 0;
      int todayCompleted = 0;
      int todayNoShow = 0;
      double todayEarnings = 0;
      int onTimeCount = 0;

      for (var apt in response) {
        final customer = apt['profiles'] as Map?;
        final salon = apt['salons'] as Map?;

        final status = apt['status'] as String? ?? 'pending';
        final aptDateStr = apt['appointment_date'] as String;
        final isToday = aptDateStr == todayStr;

        double price = (apt['price'] as num?)?.toDouble() ?? 0.0;
        final servicesList = (apt['appointment_services'] as List?) ?? [];
        if (price <= 0 && servicesList.isNotEmpty) {
          price = servicesList.fold<double>(
            0.0,
            (acc, s) => acc + ((s['final_price'] as num?)?.toDouble() ?? 0.0),
          );
        }

        String serviceName = 'No services';
        int totalDuration = 30;
        if (servicesList.isNotEmpty) {
          final names = servicesList
              .map((s) => s['service_name']?.toString() ?? 'Service')
              .toList();
          serviceName = names.length == 1
              ? names.first
              : '${names.first} +${names.length - 1} more';
          totalDuration = servicesList.fold<int>(
            0,
            (acc, s) => acc + ((s['duration'] as num?)?.toInt() ?? 30),
          );
        }

        DateTime? aptDate;
        try {
          aptDate = DateTime.parse(aptDateStr);
        } catch (_) {}

        final startTimeLocal = _utcToSalonTime(
          apt['start_time'] as String? ?? '',
          appointmentDate: aptDate,
        );
        final endTimeLocal = _utcToSalonTime(
          apt['end_time'] as String? ?? '',
          appointmentDate: aptDate,
        );

        if (isToday) {
          todayTotal++;

          if (status == 'completed') {
            todayCompleted++;
            todayEarnings += price;

            // ✅ FIX: On-time = delay <= 10 minutes
            //    delay_minutes computed by `adjust_queue_on_appointment_end()`.
            final delay = (apt['delay_minutes'] as num?)?.toInt() ?? 0;
            if (delay <= 10) {
              onTimeCount++;
            }
          } else if (status == 'no_show') {
            todayNoShow++;
          }
        }

        allAppointments.add({
          'id': apt['id'],
          'booking_number': apt['booking_number'],
          // walk-in bookings have no account: the typed name is in child_name
          'customer_name': customer?['full_name'] ??
              apt['child_name'] ??
              'Unknown Customer',
          'customer_phone': customer?['phone'] ?? '',
          'service_name': serviceName,
          'salon_name': salon?['name'] ?? 'Unknown Business',
          'appointment_date': aptDateStr,
          'is_today': isToday,
          'display_date': _formatDateDisplay(aptDateStr),
          'start_time': startTimeLocal,
          'end_time': endTimeLocal,
          'status': status,
          'price': price,
          'duration': totalDuration,
          'is_vip': apt['is_vip'] ?? false,
          'queue_number': apt['queue_number'],
          'queue_token': apt['queue_token'],
        });
      }

      // ✅ FIXED: On-time % = on-time count / completed count
      int onTimePercentage = 0;
      if (todayCompleted > 0) {
        onTimePercentage = ((onTimeCount / todayCompleted) * 100).round();
      }

      if (!mounted) return;
      setState(() {
        _todaysAppointmentsList = allAppointments;
        _todaysAppointments = todayTotal;
        _completedToday = todayCompleted;
        _noShowToday = todayNoShow;
        _onTimePercentage = onTimePercentage;
        _todayEarnings = todayEarnings;
      });
    } catch (e) {
      debugPrint('❌ Error loading appointments: $e');
      if (!mounted) return;
      setState(() {
        _todaysAppointmentsList = [];
        _todaysAppointments = 0;
        _completedToday = 0;
        _noShowToday = 0;
        _onTimePercentage = 0;
        _todayEarnings = 0;
      });
    }
  }

  // =====================================================
  // ✅ LOAD STATISTICS
  // =====================================================
  Future<void> _loadStatistics() async {
    try {
      final salonId = _selectedSalonId;

      if (salonId == null) {
        if (!mounted) return;
        setState(() {
          _totalCustomers = 0;
          _monthlyEarnings = 0;
          _rating = 0.0;
        });
        return;
      }

      final salonIdInt = int.parse(salonId);

      // ===== Total unique customers =====
      final customersResponse = await supabase
          .from('appointments')
          .select('customer_id')
          .eq('barber_id', _employeeId)
          .eq('status', 'completed')
          .eq('salon_id', salonIdInt);

      if (!mounted) return;

      final uniqueCustomers = customersResponse
          .map((a) => a['customer_id'])
          .whereType<String>()
          .toSet()
          .length;

      // ===== Monthly earnings =====
      final salonToday = _salonToday;
      final firstDayOfMonth = DateTime(salonToday.year, salonToday.month, 1);
      final firstDayStr = DateFormat('yyyy-MM-dd').format(firstDayOfMonth);

      final lastDayOfMonth = DateTime(salonToday.year, salonToday.month + 1, 0);
      final lastDayStr = DateFormat('yyyy-MM-dd').format(lastDayOfMonth);

      final monthlyResponse = await supabase
          .from('appointments')
          .select('''
            price,
            appointment_services (
              final_price
            )
          ''')
          .eq('barber_id', _employeeId)
          .eq('status', 'completed')
          .eq('salon_id', salonIdInt)
          .gte('appointment_date', firstDayStr)
          .lte('appointment_date', lastDayStr);

      if (!mounted) return;

      double monthlyTotal = 0;
      for (var apt in monthlyResponse) {
        double price = (apt['price'] as num?)?.toDouble() ?? 0.0;
        if (price <= 0) {
          final servicesList = (apt['appointment_services'] as List?) ?? [];
          price = servicesList.fold<double>(
            0.0,
            (acc, s) => acc + ((s['final_price'] as num?)?.toDouble() ?? 0.0),
          );
        }
        monthlyTotal += price;
      }

      // ===== Rating =====
      final reviewsResponse = await supabase
          .from('reviews')
          .select('overall_rating')
          .eq('barber_id', _employeeId)
          .eq('salon_id', salonIdInt)
          .eq('status', 'published');

      if (!mounted) return;

      double avgRating = 0.0;
      if (reviewsResponse.isNotEmpty) {
        double totalRating = 0;
        for (var review in reviewsResponse) {
          totalRating += (review['overall_rating'] as num?)?.toDouble() ?? 0;
        }
        avgRating = totalRating / reviewsResponse.length;
      }

      if (!mounted) return;
      setState(() {
        _totalCustomers = uniqueCustomers;
        _monthlyEarnings = monthlyTotal;
        _rating = avgRating;
      });
    } catch (e) {
      debugPrint('❌ Error loading statistics: $e');
      if (!mounted) return;
      setState(() {
        _totalCustomers = 0;
        _monthlyEarnings = 0;
        _rating = 0.0;
      });
    }
  }

  // ==================== NOTIFICATION SETUP ====================

  void _setupNotificationListeners() {
    try {
      _onMessageSub?.cancel();
      _onMessageSub = FirebaseMessaging.onMessage.listen((
        RemoteMessage message,
      ) {
        if (!mounted) return;

        if (message.data['type'] == 'new_booking_assigned') {
          _showNewAssignmentAlert(message);
          _loadData(showLoading: false);
        } else if (message.data['type'] == 'booking_reminder') {
          _showReminderAlert(message);
          _loadNotificationCount();
        } else {
          // any other foreground message → keep the badge in sync
          _loadNotificationCount();
        }
      });
    } catch (e) {
      debugPrint('❌ Error setting up notification listeners: $e');
    }
  }

  void _showNewAssignmentAlert(RemoteMessage message) {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.blue.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.assignment_add, color: Colors.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'New Booking Assigned!',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: isDark ? Colors.white : Colors.black87),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              message.notification?.title ?? 'New Appointment',
              style: TextStyle(color: isDark ? Colors.white : Colors.black87),
            ),
            const SizedBox(height: 8),
            Text(
              message.notification?.body ?? 'You have a new booking assigned',
              style: TextStyle(
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _viewMyAppointments();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('View'),
          ),
        ],
      ),
    );
  }

  void _showReminderAlert(RemoteMessage message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.access_time, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message.notification?.body ?? 'Upcoming appointment',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
        backgroundColor: Colors.blue,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'View',
          textColor: Colors.white,
          onPressed: _viewMyAppointments,
        ),
      ),
    );
  }

  // ==================== NAVIGATION ====================
  // (No permission check here anymore - buttons ALWAYS work,
  //  whether the notification banner is visible or not.)

  void _viewMySchedule() {
    if (!mounted) return;
    if (_selectedSalonId != null) {
      context.push('/barber/schedule?salonId=$_selectedSalonId');
    } else {
      context.push('/barber/schedule');
    }
  }

  void _viewMyAppointments() {
    if (!mounted) return;
    if (_selectedSalonId != null) {
      context.push('/barber/appointments?salonId=$_selectedSalonId');
    } else {
      context.push('/barber/appointments');
    }
  }

  void _viewMyReviews() {
    if (!mounted) return;
    if (_selectedSalonId != null) {
      context.push('/barber/reviews?salonId=$_selectedSalonId');
    } else {
      context.push('/barber/reviews');
    }
  }

  void _viewMyCustomers() {
    if (!mounted) return;
    if (_selectedSalonId != null) {
      context.push('/barber/customers?salonId=$_selectedSalonId');
    } else {
      context.push('/barber/customers');
    }
  }

  void _viewTodayEarnings() {
    if (!mounted) return;
    if (_selectedSalonId != null) {
      context.push('/barber/revenue?salonId=$_selectedSalonId');
    } else {
      context.push('/barber/revenue');
    }
  }

  void _viewUpcomingAppointments() {
    if (!mounted) return;
    if (_selectedSalonId != null) {
      context.push('/barber/appointments?salonId=$_selectedSalonId');
    } else {
      context.push('/barber/appointments');
    }
  }

  /// ✅ Refreshes the unread count as soon as we come back
  /// (didPopNext also refreshes everything; this is the explicit safety net)
  Future<void> _viewNotifications() async {
    if (!mounted) return;
    await context.push('/notifications?role=barber');
    if (mounted) await _loadNotificationCount();
  }

  void _viewBookingDetails(String customerName) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Viewing $customerName\'s booking'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  // ==================== SALON SELECTOR DIALOG ====================

  Future<void> _showSalonSelectorDialog() async {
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
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        child: SingleChildScrollView(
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
              ..._assignedSalons.map((salon) {
                final isSelected = salon['id'] == _selectedSalonId;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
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
                            color: isSelected ? Colors.white : Colors.grey[600],
                            size: 20,
                          )
                        : null,
                  ),
                  title: Text(
                    salon['name'] ?? 'Unknown Business',
                    maxLines: 1,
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
                      ? const Icon(Icons.check_circle, color: AppTheme.primary)
                      : null,
                  onTap: () {
                    Navigator.pop(context);
                    _selectSalon(salon['id'] as String);
                  },
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  // ============================================================
  // ✅ SALON SELECTOR CHIP — Center chip below AppBar (in body top)
  //  - Logo + name tap -> salon profile
  //  - Arrow tap       -> switch business (2+ businesses)
  // ============================================================

  /// Same rule as the staff tools: cashier / admin (or the owner) can book.
  ({bool book, bool vip}) _staffBookingRights() {
    final salonId = int.tryParse(_selectedSalonId ?? '');
    if (salonId == null) return (book: false, vip: false);

    final staff = context.read<StaffAccessProvider>();
    SalonAccess? access;
    for (final s in staff.staffSalons) {
      if (s.salonId.toString() == _selectedSalonId) {
        access = s;
        break;
      }
    }

    if (access == null) {
      final role = _myRoleInSelectedSalon;
      if (role == 'barber') return (book: false, vip: false);
      final own = staff.forSalon(salonId);
      access = own != null && own.isOwner
          ? own
          : SalonAccess.fallback(
              salonId: salonId,
              salonName: _selectedSalonName,
              staffRole: role,
            );
    }

    return (
      book: access.can('book') || access.isLocked('book'),
      vip: access.can('vip_book') || access.isLocked('vip_book'),
    );
  }

  void _navigateToSalonProfile() {
    if (!mounted) return;
    final salon = _assignedSalons.firstWhere(
      (s) => s['id'] == _selectedSalonId,
      orElse: () => <String, dynamic>{},
    );
    final salonId = int.tryParse(_selectedSalonId ?? '');
    if (salon.isEmpty || salonId == null) return;

    final rights = _staffBookingRights();

    context.push(
      '/customer/salon-profile',
      extra: <String, dynamic>{
        'id': salonId,
        for (final key in const [
          'name',
          'address',
          'phone',
          'logo_url',
          'cover_url',
          'open_time',
          'close_time',
          'timezone',
          'currency_code',
        ])
          key: salon[key],
        'staff_view': true,
        'can_book': rights.book,
        'can_vip': rights.vip,
      },
    );
  }

  Widget _buildSalonSelectorChip({bool compact = false}) {
    if (_assignedSalons.isEmpty) return const SizedBox.shrink();

    final isDark = context.isDarkMode;
    final hasMultipleSalons = _assignedSalons.length > 1;

    if (!hasMultipleSalons) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 4 : 8),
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
                  _selectedSalonName.isNotEmpty
                      ? _selectedSalonName
                      : 'Business',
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
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 4 : 8),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.7,
          ),
          child: Material(
            color: AppTheme.primary.withValues(alpha: isDark ? 0.15 : 0.08),
            shape: StadiumBorder(
              side: BorderSide(
                color: AppTheme.primary.withValues(alpha: 0.3),
              ),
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
                              _selectedSalonName.isNotEmpty
                                  ? _selectedSalonName
                                  : 'Business',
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

  /// Logo of the selected business, same size as the profile image.
  /// Shows the store icon when there is no logo or it fails to load.
  Widget _buildSalonLogo() {
    final salon = _assignedSalons.firstWhere(
      (s) => s['id'] == _selectedSalonId,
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
              debugPrint('⚠️ Failed to load business logo: $exception');
            }
          : null,
      child: const Icon(Icons.store, size: 18, color: AppTheme.primary),
    );
  }

  // ==================== UI BUILDERS ====================

  Widget _buildQuickAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    final isDark = context.isDarkMode;
    final subtitle = _getQuickActionSubtitle(label);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white : color,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (subtitle.isNotEmpty)
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  color: isDark ? Colors.white60 : Colors.grey[600],
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _getQuickActionSubtitle(String label) {
    switch (label) {
      case 'My Schedule':
        return 'View work schedule';
      case 'My Appointments':
        return 'View bookings';
      case 'My Reviews':
        return 'View ratings';
      default:
        return '';
    }
  }

  Widget _buildPerformanceItem({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    final isDark = context.isDarkMode;

    return Column(
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : color,
            ),
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: isDark ? Colors.white60 : Colors.grey[600],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildRatingCard() {
    return GestureDetector(
      onTap: _viewMyReviews,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              Colors.amber.withValues(alpha: 0.1),
              Colors.orange.withValues(alpha: 0.1),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final showTrend = constraints.maxWidth >= 280;

            return Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.star, color: Colors.amber, size: 28),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Your Rating',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: Colors.grey),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              _rating > 0 ? _rating.toStringAsFixed(1) : '0.0',
                              style: const TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                                color: Colors.amber,
                              ),
                            ),
                            const SizedBox(width: 4),
                            const Text(
                              '/ 5.0',
                              style: TextStyle(
                                fontSize: 16,
                                color: Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (showTrend) ...[
                  const SizedBox(width: 8),
                  const Icon(
                    Icons.chevron_right,
                    color: Colors.amber,
                    size: 24,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  // =====================================================
  // ✅ Stats cards
  // =====================================================
  Widget _buildStatsSection() {
    final todaysCard = DashboardStatCard(
      title: "Today's",
      value: '$_todaysAppointments',
      icon: Icons.calendar_today,
      color: Colors.blue,
      subtitle: '$_completedToday completed',
      onTap: _viewMyAppointments,
    );

    final earningsCard = DashboardStatCard(
      title: 'Earnings',
      value: _formatPrice(_todayEarnings, withSymbol: false),
      // ✅ FIXED: explicit list → icon or text
      icon: _useCurrencyText
          ? null
          : _currencyService.getIcon(_salonCurrencyCode),
      iconText: _useCurrencyText ? _salonCurrencySymbol : null,
      color: Colors.green,
      subtitle:
          '${_getMonthName()}: ${_formatPrice(_monthlyEarnings, withSymbol: false)}',
      onTap: _viewTodayEarnings,
    );

    if (_isTablet) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: todaysCard),
            const SizedBox(width: 12),
            Expanded(child: earningsCard),
            const SizedBox(width: 12),
            Expanded(
              child: DashboardStatCard(
                title: 'Total Customers',
                value: '$_totalCustomers',
                icon: Icons.people,
                color: Colors.teal,
                subtitle: 'All time',
                onTap: _viewMyCustomers,
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isVeryNarrow = constraints.maxWidth < 340;

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: isVeryNarrow
                  ? Column(
                      children: [
                        todaysCard,
                        const SizedBox(height: 12),
                        earningsCard,
                      ],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: todaysCard),
                        const SizedBox(width: 12),
                        Expanded(child: earningsCard),
                      ],
                    ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DashboardStatCard(
                title: 'Total Customers Served',
                value: '$_totalCustomers',
                icon: Icons.people,
                color: Colors.teal,
                fullWidth: true,
                subtitle: 'All time',
                onTap: _viewMyCustomers,
              ),
            ),
          ],
        );
      },
    );
  }

  // =====================================================
  // BUILD METHOD
  // =====================================================
  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWeb = screenWidth > 800;
    final isDark = context.isDarkMode;

    if (screenWidth < 240) {
      return const SizedBox.shrink();
    }

    if (!_isTimezoneLoaded || _isCheckingStatus) {
      return Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          title: const Text('Employee Dashboard'),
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
        ),
        drawer: SideMenu(
          userRole: 'barber',
          userName: _employeeName,
          userEmail: _employeeEmail,
          profileImageUrl: _employeeAvatar.isNotEmpty ? _employeeAvatar : null,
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
          userRole: 'barber',
          userName: _employeeName,
          userEmail: _employeeEmail,
          profileImageUrl: _employeeAvatar.isNotEmpty ? _employeeAvatar : null,
          onMenuItemSelected: () {},
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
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
                  _inactiveReason,
                  style: TextStyle(fontSize: 14, color: Colors.grey[500]),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () async {
                    setState(() => _isCheckingStatus = true);
                    await _checkEmployeeStatus();
                    if (_isActive) {
                      await _loadAssignedSalons();
                      await _loadStaffAccess();
                      await _loadData();
                      _setupNotificationListeners();
                    }
                  },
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
        ),
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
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
      drawer: SideMenu(
        userRole: 'barber',
        userName: _employeeName,
        userEmail: _employeeEmail,
        profileImageUrl: _employeeAvatar.isNotEmpty ? _employeeAvatar : null,
        selectedSalonId: _selectedSalonId,
        onMenuItemSelected: () => _loadData(),
        onSalonChanged: (String salonId) {
          _selectSalon(salonId);
        },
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
          child: _buildDashboardContent(),
        ),
      ),
    );
  }

  Widget _buildDashboardContent() {
    final isDark = context.isDarkMode;
    final todayList = _todaysAppointmentsList
        .where((a) => a['is_today'] == true)
        .toList();

    return Column(
      children: [
        // ✅ Compact notification banner (very top of the dashboard,
        //    shown for desk-only staff as well)
        if (_showPermissionCard && !_hasPermission)
          PermissionCard(
            onEnable: _enableNotifications,
            onNotNow: _handleNotNow,
            title: 'Turn on notifications',
            message: 'Get instant alerts for new bookings and reminders.',
            compact: true,
            isLoading: _isRequestingPermission,
          ),

        // ✅ Salon selector chip — CENTERED at top of body
        if (_assignedSalons.isNotEmpty)
          _buildSalonSelectorChip(compact: _isDeskOnly),

        // ✅ Desk-only (cashier / admin without appointments): ONLY the
        //    staff tools are shown, nothing else.
        if (_isDeskOnly) ...[
          _buildStaffTools(topMargin: 0),
          const SizedBox(height: 12),
        ] else ...[
          const SizedBox(height: 8),

          _buildRatingCard(),
          const SizedBox(height: 16),

          _buildStatsSection(),
          const SizedBox(height: 16),

          const SectionHeader(title: 'Quick Actions', actionText: ''),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: _buildQuickAction(
                    icon: Icons.schedule_outlined,
                    label: 'My Schedule',
                    color: Colors.blue,
                    onTap: _viewMySchedule,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildQuickAction(
                    icon: Icons.calendar_month_outlined,
                    label: 'My Appointments',
                    color: Colors.purple,
                    onTap: _viewMyAppointments,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildQuickAction(
                    icon: Icons.star_outline,
                    label: 'My Reviews',
                    color: Colors.amber,
                    onTap: _viewMyReviews,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    "Today's Schedule",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: _viewUpcomingAppointments,
                  child: Text(
                    'View All',
                    maxLines: 1,
                    style: TextStyle(
                      color: AppTheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: todayList.isEmpty
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(32),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF1E1E1E) : Colors.grey[50],
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isDark ? Colors.white12 : Colors.grey[200]!,
                      ),
                    ),
                    child: Center(
                      child: Text(
                        'No appointments today',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: isDark ? Colors.white60 : Colors.grey,
                        ),
                      ),
                    ),
                  )
                : Column(
                    children: todayList.map((apt) {
                      Color statusColor;
                      switch (apt['status']) {
                        case 'completed':
                          statusColor = Colors.green;
                          break;
                        case 'confirmed':
                          statusColor = Colors.blue;
                          break;
                        case 'cancelled':
                          statusColor = Colors.red;
                          break;
                        case 'no_show':
                          statusColor = Colors.red;
                          break;
                        default:
                          statusColor = Colors.orange;
                      }
                      return BookingTile(
                        customerName: apt['customer_name'],
                        serviceName: apt['service_name'],
                        time: apt['start_time'],
                        status: apt['status'],
                        statusColor: statusColor,
                        barberName: 'You',
                        formattedPrice: _formatPrice(apt['price']),
                        salonName: apt['salon_name'],
                        isVip: apt['is_vip'] ?? false,
                        queueNumber: apt['queue_number'],
                        queueToken: apt['queue_token'],
                        showActions: apt['status'] != 'completed',
                        onTap: () => _viewBookingDetails(apt['customer_name']),
                      );
                    }).toList(),
                  ),
          ),
          const SizedBox(height: 16),

          // ✅ STAFF TOOLS (cashier / admin who ALSO takes appointments):
          //    placed right after Today's Schedule. Plain barbers see nothing.
          _buildStaffTools(),

          Container(
            width: double.infinity,
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E1E1E) : Colors.grey[50],
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: isDark ? Colors.white12 : Colors.grey[200]!,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Today's Performance",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _buildPerformanceItem(
                        label: 'Completed',
                        value: '$_completedToday',
                        icon: Icons.check_circle,
                        color: Colors.green,
                      ),
                    ),
                    Expanded(
                      child: _buildPerformanceItem(
                        label: 'No-show',
                        value: '$_noShowToday',
                        icon: Icons.cancel,
                        color: Colors.red,
                      ),
                    ),
                    Expanded(
                      child: _buildPerformanceItem(
                        label: 'On Time',
                        value: '$_onTimePercentage%',
                        icon: Icons.timer,
                        color: Colors.blue,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ], // end of barber (takes appointments) content
      ],
    );
  }
}