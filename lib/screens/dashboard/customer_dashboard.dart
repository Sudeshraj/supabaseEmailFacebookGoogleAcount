import 'dart:async';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_application_1/observers/route_observers.dart';
import 'package:flutter_application_1/screens/customer/salon_search_screen.dart';
import 'package:flutter_application_1/screens/subscription/providers/customer_pro_provider.dart';
import 'package:flutter_application_1/services/permission_manager.dart';
import 'package:flutter_application_1/services/notification_service.dart';
import 'package:flutter_application_1/services/permission_service.dart';
import 'package:flutter_application_1/services/currency_service.dart';
import 'package:flutter_application_1/services/currency_settings_service.dart'; // ✅ NEW
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/services/ad_service.dart';
import 'package:flutter_application_1/widgets/ad_banner.dart';
import 'package:flutter_application_1/widgets/offer_rules_ui.dart';
import 'package:flutter_application_1/widgets/review_safety.dart';
import 'package:flutter_application_1/widgets/permission_card.dart';
import 'package:flutter_application_1/widgets/side_menu.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_platform/universal_platform.dart';
import '../../services/timezone_service.dart';
import '../../extensions/context_extensions.dart';

class CustomerDashboard extends StatefulWidget {
  const CustomerDashboard({super.key});

  @override
  State<CustomerDashboard> createState() => _CustomerDashboardState();
}

class _CustomerDashboardState extends State<CustomerDashboard>
    with
        WidgetsBindingObserver,
        AutomaticKeepAliveClientMixin,
        SingleTickerProviderStateMixin,
        RouteAware {
  bool _drawerOpen = false; // web ad is hidden under the drawer
  @override
  bool get wantKeepAlive => true;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  final NotificationService _notificationService = NotificationService();
  final PermissionService _permissionService = PermissionService();
  final PermissionManager _permissionManager = PermissionManager();
  final CurrencyService _currencyService = CurrencyService.instance;
  final CurrencySettingsService _currencySettings =
      CurrencySettingsService.instance; // ✅ NEW
  final supabase = Supabase.instance.client;

  bool _hasPermission = false;
  bool _showPermissionCard = false;
  bool _isRequestingPermission = false; // ✅ NEW: browser/system prompt open
  bool _isLoading = true;
  bool _isActive = false;
  bool _statusCheckFailed = false; // network error, NOT inactive
  bool _isCheckingStatus = true;

  // Customer Data
  String _customerName = 'Guest User';
  String _customerEmail = '';
  String? _customerImage;

  // Booking Statistics
  int _upcomingBookings = 0;
  int pendingBookings = 0;
  int _completedBookings = 0;
  int _cancelledBookings = 0;
  double _totalSpent = 0.0; // ✅ double
  int _loyaltyPoints = 0;

  // ✅ Salon-specific loyalty summary
  int _loyaltySalonCount = 0;

  // ✅ USER timezone + currency
  static const String _kDefaultTimezone = 'Asia/Colombo';
  String _userTimezone = _kDefaultTimezone;
  String _userCurrencyCode = 'LKR';

  String get _userCurrencySymbol =>
      _currencyService.getSymbol(_userCurrencyCode);

  // VIP Bookings
  int _vipBookings = 0;
  int _pendingVipBookings = 0;

  // Favorite Barbers
  List<Map<String, dynamic>> _favoriteBarbers = [];

  // Special Offers
  List<Map<String, dynamic>> _offers = [];

  final Set<int> _claimingOfferIds = {};

  // Followed Salons
  List<Map<String, dynamic>> _followedSalons = [];
  bool _isLoadingSalons = false;

  // Notification Unread Count
  int _unreadNotificationCount = 0;

  // Timezone Variables
  bool _isTimezoneLoaded = false;

  // Search State
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  List<Map<String, dynamic>> _searchResults = [];
  bool _isSearching = false;
  OverlayEntry? _searchOverlay;
  Timer? _searchDebounce;
  int _searchSeq = 0; // ignores out-of-date search responses
  String _lastQuery = '';

  final List<StreamSubscription<dynamic>> _messagingSubs = [];

  final LayerLink _searchLayerLink = LayerLink();
  final GlobalKey _searchFieldKey = GlobalKey();

  // Pulse animation
  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseAnim;

  // Responsive variables
  bool _isLargeScreen = false;
  bool _isTablet = false;
  bool _isWeb = false;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(
      begin: 1.0,
      end: 1.04,
    ).animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));

    // ✅ FIX: build phase eka iwara wela passe load karanna
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _initializeAsync();
    });

    _setupNotificationListeners();
    _searchController.addListener(_onSearchTextChanged);
    debugPrint('🔄 CustomerDashboard initState completed');
  }

  Future<void> _initializeAsync() async {
    if (!mounted) return;
    unawaited(context.read<CustomerProProvider>().load());
    await _initializeTimezoneAndCurrency();
    if (!mounted) return;
    await _loadCustomerData();
    if (!mounted) return;
    await _loadDashboardData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      customerdashboardRouteObs.subscribe(this, route);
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
      debugPrint('🔄 App resumed - refreshing notification count');
      _loadUnreadCount();
      _checkCustomerStatus();
      _syncPermissionState();
    }
  }

  @override
  void dispose() {
    customerdashboardRouteObs.unsubscribe(this);
    _searchDebounce?.cancel();
    for (final sub in _messagingSubs) {
      sub.cancel();
    }
    _pulseCtrl.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    _removeSearchOverlay();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didPushNext() {
    // another screen opened on top: close the search dropdown
    _searchDebounce?.cancel();
    _searchSeq++;
    _isSearching = false;
    _removeSearchOverlay();
  }

  @override
  void didPopNext() {
    if (mounted) {
      _loadDashboardData();
      _loadUnreadCount();
      // bought Pro on the child screen -> the banner goes away
      AdService.instance.refresh();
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

  // ============================================================
  // ✅ FIX #3: Timezone + Currency (currency from DB)
  // ============================================================
  Future<void> _initializeTimezoneAndCurrency() async {
    await TimezoneService.initialize();

    final currentTimezone = TimezoneService.getCurrentTimezone();
    if (currentTimezone.isEmpty) {
      await TimezoneService.setTimezone(_kDefaultTimezone);
      _userTimezone = _kDefaultTimezone;
    } else {
      _userTimezone = currentTimezone;
    }

    // ✅ Load currency from DB (profiles.preferred_currency)
    try {
      _userCurrencyCode = await _currencySettings.getUserCurrency();
    } catch (e) {
      debugPrint('⚠️ Failed to load user currency: $e');
      _userCurrencyCode = TimezoneService.getCurrencyForTimezone(_userTimezone);
    }

    if (!mounted) return;
    setState(() {
      _isTimezoneLoaded = true;
    });

    debugPrint(
      '✅ Dashboard initialized: TZ=$_userTimezone, Currency=$_userCurrencyCode',
    );
  }

  // ============================================================
  // CHECK CUSTOMER STATUS
  // ============================================================
  Future<void> _checkCustomerStatus() async {
    try {
      _statusCheckFailed = false;
      final user = supabase.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() => _isActive = false);
        return;
      }

      final roleCheck = await supabase
          .from('user_roles')
          .select('status, roles!inner(name)')
          .eq('user_id', user.id)
          .eq('roles.name', 'customer')
          .maybeSingle();

      if (!mounted) return;

      if (roleCheck == null || roleCheck['status'] != 'active') {
        setState(() => _isActive = false);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Your customer profile is not active. Please contact support.',
              ),
              backgroundColor: Colors.orange,
              duration: Duration(seconds: 4),
            ),
          );
        }
        return;
      }

      final profileCheck = await supabase
          .from('profiles')
          .select('is_active, is_blocked')
          .eq('id', user.id)
          .maybeSingle();

      if (!mounted) return;

      if (profileCheck != null) {
        if (profileCheck['is_blocked'] == true) {
          setState(() => _isActive = false);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Your account has been blocked. Please contact support.',
                ),
                backgroundColor: Colors.red,
                duration: Duration(seconds: 4),
              ),
            );
          }
          return;
        }
        if (profileCheck['is_active'] == false) {
          setState(() => _isActive = false);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Your profile is inactive. Please contact support.',
                ),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 4),
              ),
            );
          }
          return;
        }
      }

      if (mounted) setState(() => _isActive = true);
    } catch (e) {
      debugPrint('❌ Error checking customer status: $e');
      // keep the current status; an already-active user stays on the dashboard
      if (mounted) setState(() => _statusCheckFailed = true);
    } finally {
      if (mounted && _isCheckingStatus) {
        setState(() => _isCheckingStatus = false);
      }
    }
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
        screen: 'customer_dashboard',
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
    await _permissionManager.markPermissionShown('customer_dashboard');
  }

  // ============================================================
  // ✅ Build extra payload for a SPECIFIC offer
  // ============================================================
  Future<Map<String, dynamic>> _buildBookingExtraWithOffer(
    Map<String, dynamic> offer,
  ) async {
    Map<String, dynamic>? offerSalon;
    List<Map<String, dynamic>> preselectedServices = [];

    try {
      final offerSalonId = offer['salon_id'] as int?;
      final offerId = offer['id'] as int?;
      if (offerId == null) return {};

      debugPrint('🎁 Building extra for offer: ${offer['title']}');

      if (offerSalonId != null) {
        try {
          final salonResp = await supabase
              .from('salons')
              .select(
                'id, name, address, logo_url, open_time, close_time, phone, '
                'currency_code, currency_symbol, timezone',
              )
              .eq('id', offerSalonId)
              .maybeSingle();

          if (salonResp != null) {
            offerSalon = Map<String, dynamic>.from(salonResp);
            offerSalon['id'] = offerSalonId;
          }
        } catch (e) {
          debugPrint('⚠️ Failed to load offer salon: $e');
        }
      }

      List<Map<String, dynamic>> offerServiceRows = [];
      try {
        final offerServicesResp = await supabase
            .from('offer_services')
            .select('service_id, variant_id')
            .eq('offer_id', offerId);

        for (var row in offerServicesResp) {
          offerServiceRows.add({
            'service_id': row['service_id'] as int?,
            'variant_id': row['variant_id'] as int?,
          });
        }
      } catch (e) {
        debugPrint('⚠️ Failed to load offer services: $e');
      }

      if (offerServiceRows.isNotEmpty) {
        final variantRows = offerServiceRows
            .where((r) => r['variant_id'] != null && r['service_id'] != null)
            .toList();

        if (variantRows.isNotEmpty) {
          for (final row in variantRows) {
            preselectedServices.add({
              'service_id': row['service_id'],
              'variant_id': row['variant_id'],
            });
          }
          debugPrint(
            '🎯 Preselected (variant-level): ${variantRows.length} services',
          );
        } else {
          final serviceRows = offerServiceRows
              .where((r) => r['service_id'] != null)
              .toList();

          for (final row in serviceRows) {
            final sid = row['service_id'] as int;
            try {
              final variantsResp = await supabase
                  .from('service_variants')
                  .select('id')
                  .eq('service_id', sid)
                  .eq('is_active', true)
                  .order('id', ascending: true)
                  .limit(1);

              if (variantsResp.isNotEmpty) {
                preselectedServices.add({
                  'service_id': sid,
                  'variant_id': variantsResp.first['id'] as int,
                });
              }
            } catch (e) {
              debugPrint('⚠️ Failed to load variant for service $sid: $e');
            }
          }
          debugPrint(
            '🎯 Preselected (service-level → first variant): '
            '${preselectedServices.length} services',
          );
        }
      } else {
        debugPrint(
          '🎯 Offer applies to all services — user will pick at booking flow',
        );
      }
    } catch (e) {
      debugPrint('⚠️ Error building booking extra: $e');
    }

    if (offerSalon != null) {
      final salonWithExtras = Map<String, dynamic>.from(offerSalon);
      if (preselectedServices.isNotEmpty) {
        salonWithExtras['preselected_services'] = preselectedServices;
      }
      salonWithExtras['offer'] = offer;
      salonWithExtras['skip_to_date'] = false;
      return salonWithExtras;
    }

    return {
      'offer': offer,
      if (preselectedServices.isNotEmpty)
        'preselected_services': preselectedServices,
      'skip_to_date': false,
    };
  }

  // ============================================================
  // BOOKING NAVIGATION
  // (No permission check here anymore - buttons ALWAYS work,
  //  whether the notification banner is visible or not.)
  // ============================================================
  Future<void> _bookAppointment() async {
    if (!mounted) return;
    final result = await context.push('/customer/booking-flow');
    if (result == true && mounted) {
      debugPrint('✅ Returned from booking flow — refreshing dashboard');
      _loadDashboardData();
    }
  }

  Future<void> _createVipBooking() async {
    if (!mounted) return;

    final result = await context.push('/customer/vip-booking');
    if (result == true && mounted) {
      debugPrint('✅ Returned from VIP booking — refreshing dashboard');
      _loadDashboardData();
    }
  }

  Future<void> _bookAppointmentWithOffer(Map<String, dynamic> offer) async {
    final extra = await _buildBookingExtraWithOffer(offer);
    if (!mounted) return;

    final result = await context.push(
      '/customer/booking-flow',
      extra: extra.isEmpty ? null : extra,
    );

    if (result == true && mounted) {
      debugPrint('✅ Returned from booking flow — refreshing dashboard');
      _loadDashboardData();
    }
  }

  Future<void> _createVipBookingWithOffer(Map<String, dynamic> offer) async {
    final extra = await _buildBookingExtraWithOffer(offer);
    if (!mounted) return;

    final result = await context.push(
      '/customer/vip-booking',
      extra: extra.isEmpty ? null : extra,
    );

    if (result == true && mounted) {
      debugPrint('✅ Returned from VIP booking — refreshing dashboard');
      _loadDashboardData();
    }
  }

  Future<void> _viewAllOffers() async {
    if (!mounted) return;
    final result = await context.push('/customer/offers');
    if (result == true && mounted) {
      _loadDashboardData();
    }
  }

  Future<void> _viewNotifications() async {
    if (!mounted) return;
    final result = await context.push('/notifications?role=customer');

    // ✅ Side menu එකේ වගේම live fetch
    await _loadUnreadCount();

    if (result == true) {
      _loadDashboardData();
    }
  }

  void _viewLoyaltyProgram() {
    context.push('/customer/loyalty');
  }

  void _viewFavoriteBarbers() {
    context.push('/customer/favorites');
  }

  void _navigateToProfile() {
    context.push('/profile');
  }

  void _viewMyBookings() {
    context.push('/customer/my-bookings');
  }

  void _viewVipBookings() {
    context.push('/customer/my-bookings');
  }

  // ============================================================
  // ✅ FIX #4, #5, #6: Load Dashboard (refresh currency + correct conversion + skip null)
  // ============================================================
  Future<void> _loadDashboardData() async {
    if (!mounted) return;
    setState(() => _isLoading = true);

    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      // ✅ FIX #4: Refresh currency from DB
      try {
        _userCurrencyCode = await _currencySettings.getUserCurrency();
      } catch (e) {
        debugPrint('⚠️ Failed to refresh currency: $e');
      }

      await _checkCustomerStatus();
      if (!_isActive) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      await _loadFollowedSalons(user.id);

      final appointments = await supabase
          .from('appointments')
          .select('''
            id,
            booking_number,
            appointment_date,
            start_time,
            end_time,
            status,
            is_vip,
            vip_booking_id,
            price,
            original_price,
            discount_amount,
            extra_charge,
            currency_code,
            exchange_rate_at_booking,
            queue_number,
            queue_token,
            barber_id,
            customer_id,
            salon_id,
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
            )
          ''')
          .eq('customer_id', user.id)
          .order('appointment_date', ascending: false);

      int upcoming = 0;
      int pending = 0;
      int completed = 0;
      int cancelled = 0;
      int vip = 0;
      int pendingVip = 0;
      double totalSpent = 0.0;

      for (var apt in appointments) {
        final status = apt['status'] as String;
        final isVip = apt['is_vip'] == true;

        double price = (apt['price'] as num?)?.toDouble() ?? 0.0;
        if (price <= 0) {
          final servicesList = (apt['appointment_services'] as List?) ?? [];
          price = servicesList.fold<double>(
            0.0,
            (acc, s) => acc + ((s['final_price'] as num?)?.toDouble() ?? 0.0),
          );
        }

        if (status == 'confirmed' || status == 'pending') {
          final dateStr = apt['appointment_date'] as String;
          final date = DateTime.parse(dateStr);
          if (date.isAfter(DateTime.now().subtract(const Duration(days: 1)))) {
            upcoming++;
          }
        }

        if (status == 'pending') pending++;
        if (status == 'completed') {
          completed++;

          // ✅ FIX #5 & #6: correct conversion + skip on null
          final aptCurrency = apt['currency_code'] as String?;
          final exchangeRate = (apt['exchange_rate_at_booking'] as num?)
              ?.toDouble();

          if (aptCurrency == null || aptCurrency == _userCurrencyCode) {
            // Same currency — direct
            totalSpent += price;
          } else if (exchangeRate != null && exchangeRate > 0) {
            // ✅ rate = 1 salon_currency = N user_currency
            // Example: 1 LKR = 0.0030 USD → 15000 LKR × 0.0030 = $45
            totalSpent += price * exchangeRate;
          } else {
            // ✅ Old booking without rate — skip
            debugPrint(
              '⚠️ Booking ${apt['id']} skipped: '
              '$aptCurrency → $_userCurrencyCode, no rate',
            );
          }
        }
        if (status == 'cancelled') cancelled++;

        if (isVip) {
          vip++;
          if (status == 'pending') pendingVip++;
        }
      }

      final favoriteBarbers = await _getFavoriteBarbers(user.id);
      final offers = await _loadOffersFromDatabase();

      int loyaltyPoints = 0;
      int loyaltySalonCount = 0;

      try {
        final loyaltySummary = await supabase.rpc(
          'get_global_loyalty_summary',
          params: {'p_customer_id': user.id},
        );

        if (loyaltySummary is Map) {
          loyaltyPoints =
              (loyaltySummary['total_current_points'] as num?)?.toInt() ?? 0;
          loyaltySalonCount =
              (loyaltySummary['salon_count'] as num?)?.toInt() ?? 0;
        }
      } catch (e) {
        debugPrint('⚠️ Failed to load loyalty summary: $e');
        // keep the last known values; never invent points
        loyaltyPoints = _loyaltyPoints;
        loyaltySalonCount = _loyaltySalonCount;
      }

      await _loadUnreadCount();

      if (!mounted) return;
      setState(() {
        _upcomingBookings = upcoming;
        pendingBookings = pending;
        _completedBookings = completed;
        _cancelledBookings = cancelled;
        _vipBookings = vip;
        _pendingVipBookings = pendingVip;
        _totalSpent = totalSpent;
        _loyaltyPoints = loyaltyPoints;
        _loyaltySalonCount = loyaltySalonCount;
        _favoriteBarbers = favoriteBarbers;
        _offers = offers;
      });

      final hasPermission = await _notificationService.hasPermission();
      if (!mounted) return;

      setState(() {
        _hasPermission = hasPermission;
      });

      if (!hasPermission) {
        // Card only. No automatic dialogs on load.
        final shouldShow = await _permissionManager.shouldShowPermissionCard(
          screen: 'customer_dashboard',
          action: null,
        );
        if (!mounted) return;
        setState(() => _showPermissionCard = shouldShow);
      } else {
        setState(() => _showPermissionCard = false);
      }

      debugPrint(
        '✅ Dashboard loaded: $upcoming upcoming, ${offers.length} offers, '
        '$_loyaltyPoints pts across $_loyaltySalonCount salons',
      );
    } catch (e) {
      debugPrint('❌ Error loading dashboard data: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ============================================================
  // ✅ Batch query for favorite barbers
  // ============================================================
  Future<List<Map<String, dynamic>>> _getFavoriteBarbers(
    String customerId,
  ) async {
    try {
      final response = await supabase
          .from('appointments')
          .select('''
            barber_id,
            barber_profile:profiles!appointments_barber_id_fkey (
              full_name,
              avatar_url
            )
          ''')
          .eq('customer_id', customerId)
          .eq('status', 'completed');

      final Map<String, Map<String, dynamic>> barberCount = {};
      for (var apt in response) {
        final barberId = apt['barber_id'] as String?;
        if (barberId == null) continue;

        final barberData = apt['barber_profile'] as Map?;

        if (!barberCount.containsKey(barberId)) {
          barberCount[barberId] = {
            'id': barberId,
            'name': barberData?['full_name'] ?? 'Unknown',
            'avatar': barberData?['avatar_url'],
            'count': 0,
          };
        }
        barberCount[barberId]!['count'] =
            (barberCount[barberId]!['count'] as int) + 1;
      }

      List<Map<String, dynamic>> barbers = barberCount.values.toList();
      barbers.sort((a, b) => (b['count'] as int).compareTo(a['count'] as int));

      final topBarbers = barbers.take(5).toList();
      if (topBarbers.isEmpty) return [];

      final barberIds = topBarbers.map((b) => b['id'] as String).toList();

      final reviewsResult = await supabase
          .from('reviews')
          .select('barber_id, overall_rating')
          .inFilter('barber_id', barberIds)
          .eq('status', 'published')
          .limit(500);

      final Map<String, List<double>> ratingsByBarber = {};
      for (var review in reviewsResult) {
        final bid = review['barber_id'] as String?;
        if (bid == null) continue;
        final rating = (review['overall_rating'] as num?)?.toDouble() ?? 0;
        ratingsByBarber.putIfAbsent(bid, () => []).add(rating);
      }

      for (var barber in topBarbers) {
        final ratings = ratingsByBarber[barber['id']] ?? [];
        if (ratings.isEmpty) {
          barber['rating'] = null; // no reviews yet
        } else {
          final avg = ratings.reduce((a, b) => a + b) / ratings.length;
          barber['rating'] = avg;
        }
      }

      return topBarbers;
    } catch (e) {
      debugPrint('❌ Error getting favorite barbers: $e');
      return [];
    }
  }

  void _setupNotificationListeners() {
    try {
      _messagingSubs.add(
        FirebaseMessaging.onMessage.listen((RemoteMessage message) {
          debugPrint('📨 New foreground message received: ${message.data}');
          _loadUnreadCount();

          final type = message.data['type'];
          if (type == 'booking_confirmed' || type == 'vip_approved') {
            _loadDashboardData();
          }
        }),
      );

      _messagingSubs.add(
        FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
          debugPrint('📱 App opened from notification tap');
          _loadUnreadCount();
          _handleNotificationTap(message);
        }),
      );

      FirebaseMessaging.instance.getInitialMessage().then((message) {
        if (message != null && mounted) {
          debugPrint('📱 App launched from terminated state with notification');
          _loadUnreadCount();
          _handleNotificationTap(message);
        }
      });

      // FID flow: onRegistered replaces the deprecated onTokenRefresh.
      // (Saving the id to Supabase is done by NotificationService - this
      // listener only logs.)
      _messagingSubs.add(
        FirebaseMessaging.instance.onRegistered.listen((String installationId) {
          debugPrint('🔄 FCM registration refreshed');
        }),
      );
    } catch (e) {
      debugPrint('❌ Error setting up notification listeners: $e');
    }
  }

  void _handleNotificationTap(RemoteMessage message) {
    try {
      final type = message.data['type'];
      final bookingId = message.data['booking_id'];

      debugPrint('🔔 Notification tapped - Type: $type, BookingId: $bookingId');

      if (type == 'booking_confirmed' || type == 'booking_update') {
        if (bookingId != null && mounted) {
          context.push('/customer/booking-details', extra: bookingId);
        } else {
          _viewMyBookings();
        }
      } else if (type == 'vip_approved' || type == 'vip_update') {
        _viewVipBookings();
      } else if (type == 'offer') {
        _viewAllOffers();
      } else {
        _viewNotifications();
      }
    } catch (e) {
      debugPrint('❌ Error handling notification tap: $e');
      _viewNotifications();
    }
  }

  // ============================================================
  // ✅ LOAD OFFERS
  // ============================================================
  Future<List<Map<String, dynamic>>> _loadOffersFromDatabase() async {
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return [];

      final followedSalonsResult = await supabase
          .from('salon_followers')
          .select('salon_id')
          .eq('customer_id', user.id);

      if (followedSalonsResult.isEmpty) {
        debugPrint('📭 No followed salons found, no offers to show');
        return [];
      }

      final List<int> followedSalonIds = [];
      for (var item in followedSalonsResult) {
        followedSalonIds.add(item['salon_id'] as int);
      }

      // loose lower bound only: the exact salon-timezone check is done per
      // offer on the card (offerClaimBlock). Happy-hour offers must be listed
      // before their appointment dates start, so there is NO valid_from filter.
      final looseToday = DateTime.now()
          .toUtc()
          .subtract(const Duration(days: 1))
          .toIso8601String()
          .split('T')[0];

      final result = await supabase
          .from('offers')
          .select('''
            id,
            title,
            description,
            discount_type,
            discount_value,
            points_required,
            valid_from,
            valid_to,
            image_url,
            usage_limit,
            used_count,
            $kOfferRuleColumns,
            salon_id,
            salons:salons!offers_salon_id_fkey (
              id,
              name,
              logo_url,
              address,
              currency_code,
              currency_symbol,
              timezone
            ),
            offer_services (
              service_id,
              variant_id,
              services:service_id (id, name),
              service_variants:variant_id (id, salon_gender_id, salon_age_category_id)
            )
          ''')
          .inFilter('salon_id', followedSalonIds)
          .eq('is_active', true)
          .gte('valid_to', looseToday)
          .order('created_at', ascending: false)
          .limit(20);

      if (result.isEmpty) return [];

      final offerIds = result.map<int>((o) => o['id'] as int).toList();
      Map<int, String> claimStatus = {};
      try {
        final claims = await supabase
            .from('customer_offers')
            .select('offer_id, status')
            .eq('customer_id', user.id)
            .inFilter('offer_id', offerIds);

        for (var claim in claims) {
          claimStatus[claim['offer_id'] as int] = claim['status'] as String;
        }
      } catch (e) {
        debugPrint('Error loading claims: $e');
      }

      final genderIds = <int>{};
      final ageIds = <int>{};
      for (final o in result) {
        final svcList = o['offer_services'] as List? ?? [];
        for (final os in svcList) {
          final variant = os['service_variants'];
          if (variant != null) {
            final gid = variant['salon_gender_id'] as int?;
            final aid = variant['salon_age_category_id'] as int?;
            if (gid != null) genderIds.add(gid);
            if (aid != null) ageIds.add(aid);
          }
        }
      }

      final Map<int, String> genderMap = {};
      if (genderIds.isNotEmpty) {
        final genders = await supabase
            .from('salon_genders')
            .select('id, display_name')
            .inFilter('id', genderIds.toList());
        for (var g in genders) {
          genderMap[g['id'] as int] = g['display_name']?.toString() ?? '';
        }
      }

      final Map<int, String> ageMap = {};
      if (ageIds.isNotEmpty) {
        final ages = await supabase
            .from('salon_age_categories')
            .select('id, display_name')
            .inFilter('id', ageIds.toList());
        for (var a in ages) {
          ageMap[a['id'] as int] = a['display_name']?.toString() ?? '';
        }
      }

      final enriched = result.map<Map<String, dynamic>>((o) {
        final offer = Map<String, dynamic>.from(o);
        final svcList = (offer['offer_services'] as List? ?? []);
        final scopeParts = <String>[];

        for (final os in svcList) {
          final service = os['services'];
          final variant = os['service_variants'];
          final serviceName = service?['name']?.toString() ?? 'Service';

          if (variant == null) {
            scopeParts.add(serviceName);
          } else {
            final gid = variant['salon_gender_id'] as int?;
            final aid = variant['salon_age_category_id'] as int?;
            final gender = gid != null ? (genderMap[gid] ?? '') : '';
            final age = aid != null ? (ageMap[aid] ?? '') : '';
            final labelParts = <String>[];
            if (gender.isNotEmpty) labelParts.add(gender);
            if (age.isNotEmpty) labelParts.add(age);
            final vLabel = labelParts.isEmpty
                ? 'Standard'
                : labelParts.join(' ');
            scopeParts.add('$serviceName · $vLabel');
          }
        }

        offer['scope_summary'] = scopeParts.isEmpty
            ? 'All services'
            : scopeParts.join(', ');
        offer['claim_status'] = claimStatus[offer['id'] as int];
        return offer;
      }).toList();

      debugPrint('✅ Loaded ${enriched.length} offers from followed salons');
      return enriched;
    } catch (e) {
      debugPrint('❌ Error loading offers from followed salons: $e');
    }

    return [];
  }

  Future<void> _loadFollowedSalons(String userId) async {
    try {
      setState(() => _isLoadingSalons = true);

      final result = await supabase.rpc(
        'get_followed_salons_with_counts',
        params: {'p_customer_id': userId},
      );

      if (!mounted) return;

      if (result != null && result.isNotEmpty) {
        final List<Map<String, dynamic>> salons = [];

        for (final salon in result) {
          salons.add({
            'id': salon['id'],
            'name': salon['name'] ?? 'Business',
            'logo_url': salon['logo_url'],
            'address': salon['address'] ?? 'Address not available',
            'phone': salon['phone'] ?? '',
            'open_time': salon['open_time'] ?? '09:00:00',
            'close_time': salon['close_time'] ?? '18:00:00',
            'follower_count': salon['follower_count'] ?? 0,
            'booking_count': salon['booking_count'] ?? 0,
          });
        }

        if (mounted) {
          setState(() {
            _followedSalons = salons;
          });
        }
      } else {
        if (mounted) {
          setState(() {
            _followedSalons = [];
          });
        }
      }
    } catch (e) {
      debugPrint('❌ Error loading followed salons: $e');
      if (mounted) {
        setState(() {
          _followedSalons = [];
        });
      }
    } finally {
      if (mounted) setState(() => _isLoadingSalons = false);
    }
  }

  Future<void> _loadUnreadCount() async {
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return;

      final count = await _notificationService.getUnreadCountWithRole(
        userId: user.id,
        role: 'customer',
      );

      if (!mounted) return;
      setState(() => _unreadNotificationCount = count);
      debugPrint('✅ Unread notifications (customer): $count');
    } catch (e) {
      debugPrint('❌ Error loading unread count: $e');
    }
  }

  // ============================================================
  // ✅ APPLY OFFER
  // ============================================================
  void _showSnackBar(String message, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _applyOffer(Map<String, dynamic> offer) async {
    final offerId = offer['id'] as int;

    if (_claimingOfferIds.contains(offerId)) return;

    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        if (mounted) {
          _showSnackBar('Please login to apply offers', Colors.orange);
          context.push('/login');
        }
        return;
      }

      final customerCheck = await supabase
          .from('user_roles')
          .select('status, roles!inner(name)')
          .eq('user_id', user.id)
          .eq('roles.name', 'customer')
          .maybeSingle();

      if (customerCheck == null || customerCheck['status'] != 'active') {
        if (mounted) {
          _showSnackBar(
            'Your account is not active. Please contact support.',
            Colors.red,
          );
        }
        return;
      }

      final profileCheck = await supabase
          .from('profiles')
          .select('is_active, is_blocked')
          .eq('id', user.id)
          .maybeSingle();

      if (profileCheck != null) {
        if (profileCheck['is_blocked'] == true) {
          if (mounted) {
            _showSnackBar(
              'Your account has been blocked. Please contact support.',
              Colors.red,
            );
          }
          return;
        }
        if (profileCheck['is_active'] == false) {
          if (mounted) {
            _showSnackBar(
              'Your profile is inactive. Please contact support.',
              Colors.red,
            );
          }
          return;
        }
      }

      // expired / not started / fully used (salon timezone)
      final salonTz = (offer['salons'] as Map?)?['timezone']?.toString();
      final block = offerClaimBlock(offer, offerSalonToday(salonTz));
      if (block != null) {
        if (mounted) _showSnackBar(block.message, Colors.red);
        return;
      }

      final claimStatus = offer['claim_status'];
      if (claimStatus == 'active') {
        if (mounted) {
          _showSnackBar('You have already applied this offer', Colors.orange);
        }
        return;
      }
      if (claimStatus == 'used') {
        if (mounted) {
          _showSnackBar('You have already used this offer', Colors.red);
        }
        return;
      }

      final pointsRequired = (offer['points_required'] as num?)?.toInt() ?? 0;
      final offerSalonId = offer['salon_id'] as int?;

      if (pointsRequired > 0 && offerSalonId != null) {
        try {
          final loyaltyResult = await supabase.rpc(
            'get_customer_loyalty_for_salon',
            params: {'p_customer_id': user.id, 'p_salon_id': offerSalonId},
          );

          final userPoints = (loyaltyResult is Map)
              ? (loyaltyResult['current_points'] as num?)?.toInt() ?? 0
              : 0;

          if (userPoints < pointsRequired) {
            if (mounted) {
              _showSnackBar(
                'You need $pointsRequired points at this business to apply',
                Colors.orange,
              );
            }
            return;
          }
        } catch (e) {
          debugPrint('⚠️ Error checking salon loyalty: $e');
        }
      }

      if (!mounted) return;

      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext dialogContext) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Row(
            children: [
              Text(
                _getDiscountIcon(offer['discount_type']),
                style: const TextStyle(fontSize: 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  offer['title'],
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(offer['description'] ?? ''),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _getDiscountColor(
                    offer['discount_type'],
                  ).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: Text(
                    _getDiscountText(offer),
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: _getDiscountColor(offer['discount_type']),
                    ),
                  ),
                ),
              ),
              if ((offer['scope_summary'] ?? '').toString().isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  'Scope: ${offer['scope_summary']}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
              ],
              if (pointsRequired > 0) ...[
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.star, color: Colors.amber, size: 20),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Requires $pointsRequired points at this business',
                        style: const TextStyle(fontSize: 14),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (mounted) Navigator.pop(dialogContext, false);
              },
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (mounted) Navigator.pop(dialogContext, true);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('Apply Offer'),
            ),
          ],
        ),
      );

      if (!mounted) return;
      if (confirmed != true) return;

      setState(() => _claimingOfferIds.add(offerId));

      final response = await supabase.rpc(
        'claim_offer',
        params: {'p_offer_id': offerId},
      );

      if (!mounted) return;
      setState(() => _claimingOfferIds.remove(offerId));

      final result = response is Map ? response : <String, dynamic>{};
      if (result['success'] == true) {
        _showSnackBar(
          '✅ "${offer['title']}" applied! Tap "Book Now" or "VIP" to use it.',
          Colors.green,
        );
        await _loadDashboardData();
      } else {
        final msg = (result['message'] ?? 'Failed to apply offer').toString();
        _showSnackBar(msg, Colors.red);
        await _loadDashboardData();
      }
    } catch (e, stackTrace) {
      debugPrint('❌ Error applying offer: $e');
      debugPrint('   Stack: $stackTrace');
      if (mounted) {
        setState(() => _claimingOfferIds.remove(offerId));
        _showSnackBar('Error applying offer. Please try again.', Colors.red);
      }
    }
  }

  String _getDiscountText(Map<String, dynamic> offer) {
    final salonData = offer['salons'] as Map?;
    final offerCurrencyCode = salonData?['currency_code']?.toString();

    final offerSymbol =
        (offerCurrencyCode != null && offerCurrencyCode.isNotEmpty)
        ? _currencyService.getSymbol(offerCurrencyCode)
        : _userCurrencySymbol;

    if (offer['discount_type'] == 'percentage') {
      return '${offer['discount_value']}% OFF';
    } else if (offer['discount_type'] == 'fixed') {
      return '$offerSymbol${offer['discount_value']} OFF';
    } else {
      return 'FREE SERVICE';
    }
  }

  Color _getOfferColor(int index) {
    final colors = [
      AppTheme.primary,
      Colors.purple.shade400,
      Colors.blue.shade400,
      Colors.green.shade400,
      Colors.orange.shade400,
    ];
    return colors[index % colors.length];
  }

  String _getDiscountIcon(String? discountType) {
    switch (discountType) {
      case 'percentage':
        return '💰';
      case 'fixed':
        return '💵';
      case 'free_service':
        return '🎁';
      default:
        return '🏷️';
    }
  }

  Color _getDiscountColor(String? discountType) {
    switch (discountType) {
      case 'percentage':
        return AppTheme.primary;
      case 'fixed':
        return Colors.green.shade600;
      case 'free_service':
        return Colors.purple.shade600;
      default:
        return Colors.orange.shade600;
    }
  }

  // ============================================================
  // DATE HELPERS
  // ============================================================
  String _convertUtcToUserTime(String? utcTime, DateTime referenceDate) {
    if (utcTime == null || utcTime.isEmpty) return '--:--';
    try {
      String timeStr = utcTime;
      if (timeStr.length > 5) timeStr = timeStr.substring(0, 5);

      return TimezoneService.utcToLocalTimeForDateWithTimezone(
        timeStr,
        referenceDate,
        _userTimezone,
      );
    } catch (e) {
      debugPrint('Error converting time: $e');
      return utcTime.length > 5 ? utcTime.substring(0, 5) : utcTime;
    }
  }

  // ✅ Option B: used in _buildSearchResultTile
  String _getFormattedSalonHours(Map<String, dynamic> salon) {
    final openTimeUtc = salon['open_time']?.toString() ?? '09:00:00';
    final closeTimeUtc = salon['close_time']?.toString() ?? '18:00:00';

    final referenceDate = DateTime(2024, 1, 1);

    final openLocal = _convertUtcToUserTime(openTimeUtc, referenceDate);
    final closeLocal = _convertUtcToUserTime(closeTimeUtc, referenceDate);

    return '$openLocal - $closeLocal';
  }

  Future<void> _loadCustomerData() async {
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return;

      _customerEmail = user.email ?? '';

      final profile = await supabase
          .from('profiles')
          .select('full_name, avatar_url')
          .eq('id', user.id)
          .maybeSingle();

      if (!mounted) return;

      if (profile != null) {
        setState(() {
          _customerName =
              profile['full_name'] ??
              user.email?.split('@').first ??
              'Guest User';
          _customerImage = profile['avatar_url'];
        });
      } else {
        setState(() {
          _customerName = user.email?.split('@').first ?? 'Guest User';
        });
      }
    } catch (e) {
      debugPrint('❌ Error loading customer data: $e');
    }
  }

  void _onSearchTextChanged() {
    final query = _searchController.text.trim();
    if (query == _lastQuery) return; // cursor / selection change only
    _lastQuery = query;
    if (query.isEmpty) {
      _hideSearchResults();
    } else {
      _startSearch(query);
    }
  }

  void _startSearch(String query) {
    _searchDebounce?.cancel();
    _searchSeq++;
    setState(() {
      _isSearching = true;
      _searchResults = [];
    });
    _showSearchOverlay();
    _searchDebounce = Timer(
      const Duration(milliseconds: 300),
      () => _searchSalons(query),
    );
  }

  Future<void> _searchSalons(String query) async {
    if (!mounted) return;
    final seq = _searchSeq;

    try {
      final results = await supabase
          .from('salons')
          .select('''
            id, 
            name, 
            address, 
            open_time, 
            close_time, 
            logo_url,
            cover_url,
            phone,
            email,
            description,
            currency_code,
            currency_symbol,
            timezone,
            is_active
          ''')
          .ilike('name', '%$query%')
          .eq('is_active', true)
          .eq('review_status', 'approved')
          .limit(10);

      final blockedSalonIds = await loadBlockedSalonIds();

      if (!mounted || seq != _searchSeq) return;

      setState(() {
        _searchResults = List<Map<String, dynamic>>.from(
          results,
        ).where((s) => !blockedSalonIds.contains(s['id'])).toList();
        _isSearching = false;
      });

      _showSearchOverlay();
    } catch (e) {
      debugPrint('❌ Search error: $e');
      if (!mounted || seq != _searchSeq) return;
      setState(() => _isSearching = false);
      _showSearchOverlay();
    }
  }

  void _showSearchOverlay() {
    _removeSearchOverlay();

    final box =
        _searchFieldKey.currentContext?.findRenderObject() as RenderBox?;
    final fieldWidth =
        box?.size.width ?? (MediaQuery.of(context).size.width - 32);

    _searchOverlay = OverlayEntry(
      builder: (overlayContext) {
        final maxHeight = (MediaQuery.of(overlayContext).size.height * 0.4)
            .clamp(120.0, 320.0);

        return Positioned(
          width: fieldWidth,
          child: CompositedTransformFollower(
            link: _searchLayerLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: const Offset(0, 6),
            child: Material(
              elevation: 6,
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                constraints: BoxConstraints(maxHeight: maxHeight),
                decoration: BoxDecoration(
                  color: overlayContext.cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: overlayContext.dividerColor),
                ),
                clipBehavior: Clip.antiAlias,
                child: _isSearching
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                      )
                    : _searchResults.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Center(
                          child: Text(
                            'No businesses found',
                            style: TextStyle(color: overlayContext.textColor),
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: EdgeInsets.zero,
                        physics: const ClampingScrollPhysics(),
                        itemCount: _searchResults.length,
                        itemBuilder: (_, index) =>
                            _buildSearchResultTile(_searchResults[index]),
                      ),
              ),
            ),
          ),
        );
      },
    );

    Overlay.of(context).insert(_searchOverlay!);
  }

  // ✅ Option B: _getFormattedSalonHours used here
  Widget _buildSearchResultTile(Map<String, dynamic> salon) {
    return InkWell(
      onTap: () {
        _hideSearchResults();
        _searchController.clear();
        _navigateToSalonProfile(salon);
      },
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Colors.grey[200]!)),
        ),
        child: Row(
          children: [
            Container(
              width: 45,
              height: 45,
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: salon['logo_url'] != null
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.network(
                        salon['logo_url'],
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) => Center(
                          child: Text(
                            salon['name']?.substring(0, 1) ?? 'B',
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.primary,
                            ),
                          ),
                        ),
                      ),
                    )
                  : Center(
                      child: Text(
                        salon['name']?.substring(0, 1) ?? 'B',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.primary,
                        ),
                      ),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    salon['name'] ?? 'Business',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: context.textColor,
                    ),
                  ),
                  const SizedBox(height: 2),
                  if (salon['address'] != null)
                    Text(
                      salon['address'],
                      style: TextStyle(
                        fontSize: 12,
                        color: context.secondaryTextColor,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  const SizedBox(height: 2),
                  // ✅ Option B: use _getFormattedSalonHours
                  Row(
                    children: [
                      Icon(
                        Icons.access_time,
                        size: 10,
                        color: context.secondaryTextColor,
                      ),
                      const SizedBox(width: 2),
                      Flexible(
                        child: Text(
                          _getFormattedSalonHours(salon),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: context.secondaryTextColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.chevron_right, size: 14, color: AppTheme.primary),
                  SizedBox(width: 2),
                  Text(
                    'View',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppTheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _hideSearchResults() {
    _searchDebounce?.cancel();
    _searchSeq++;
    _isSearching = false;
    if (_searchOverlay != null) {
      _searchOverlay!.remove();
      _searchOverlay = null;
    }
    if (mounted) {
      setState(() {
        _searchResults = [];
      });
    }
  }

  void _removeSearchOverlay() {
    if (_searchOverlay != null) {
      _searchOverlay!.remove();
      _searchOverlay = null;
    }
  }

  /// Search & filter screen. The text already typed is carried over.
  Future<void> _openSearchFilters() async {
    final query = _searchController.text.trim();
    _searchFocusNode.unfocus();
    _hideSearchResults();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            SalonSearchScreen(userTimezone: _userTimezone, initialQuery: query),
      ),
    );
    if (mounted) _loadDashboardData();
  }

  Widget _buildFilterButton() {
    return IconButton(
      tooltip: 'Search & filter',
      icon: const Icon(Icons.tune, color: AppTheme.primary),
      style: IconButton.styleFrom(
        backgroundColor: AppTheme.primary.withValues(alpha: 0.12),
        fixedSize: const Size(48, 48),
      ),
      onPressed: _openSearchFilters,
    );
  }

  Future<void> _navigateToSalonProfile(Map<String, dynamic> salon) async {
    debugPrint('🎯 Navigating to salon profile: ${salon['name']}');
    await context.push('/customer/salon-profile', extra: salon);
    if (mounted) {
      debugPrint('✅ Returned from salon profile - refreshing dashboard');
      _loadDashboardData();
    }
  }

  // ============================================================
  // UI WIDGETS
  // ============================================================

  Widget _buildResponsiveBookButton() {
    return ElevatedButton.icon(
      onPressed: _bookAppointment,
      icon: const Icon(Icons.calendar_today, size: 18, color: Colors.white),
      label: const Text(
        'Book Now',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 0,
      ),
    );
  }

  Widget _buildResponsiveVipButton() {
    return OutlinedButton.icon(
      onPressed: _createVipBooking,
      icon: const Icon(Icons.star, size: 18, color: Colors.amber),
      label: const Text(
        'VIP Booking',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Colors.amber,
        ),
      ),
      style: OutlinedButton.styleFrom(
        side: const BorderSide(color: Colors.amber, width: 1.5),
        padding: const EdgeInsets.symmetric(vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  Widget _buildResponsiveStatCards() {
    if (_isTablet) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: _isLargeScreen ? 4 : 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: 1.2,
          children: [
            _buildStatCard(
              'Upcoming',
              '$_upcomingBookings',
              Icons.calendar_today,
              Colors.blue,
              _viewMyBookings,
            ),
            _buildStatCard(
              'VIP',
              '$_vipBookings',
              Icons.star,
              Colors.amber,
              _viewVipBookings,
            ),
            _buildStatCard(
              'Points',
              '$_loyaltyPoints',
              Icons.card_giftcard,
              Colors.green,
              _viewLoyaltyProgram,
              subtitle: _loyaltySalonCount > 0
                  ? '$_loyaltySalonCount businesses'
                  : null,
            ),
            _buildStatCard(
              'Completed',
              '$_completedBookings',
              Icons.check_circle,
              Colors.purple,
              _viewMyBookings,
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: _buildStatCard(
              'Upcoming',
              '$_upcomingBookings',
              Icons.calendar_today,
              Colors.blue,
              _viewMyBookings,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _buildStatCard(
              'VIP',
              '$_vipBookings',
              Icons.star,
              Colors.amber,
              _viewVipBookings,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _buildStatCard(
              'Points',
              '$_loyaltyPoints',
              Icons.card_giftcard,
              Colors.green,
              _viewLoyaltyProgram,
              subtitle: _loyaltySalonCount > 0
                  ? '$_loyaltySalonCount businesses'
                  : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatCard(
    String title,
    String value,
    IconData icon,
    Color color,
    VoidCallback onTap, {
    String? subtitle,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.2)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            Text(
              title,
              style: TextStyle(fontSize: 11, color: Colors.grey[600]),
              textAlign: TextAlign.center,
            ),
            if (subtitle != null)
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 9,
                  color: Colors.grey[500],
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHorizontalSalonCard(Map<String, dynamic> salon) {
    final isDark = context.isDarkMode;
    final hasLogo =
        salon['logo_url'] != null && salon['logo_url'].toString().isNotEmpty;

    return GestureDetector(
      onTap: () => _navigateToSalonProfile(salon),
      child: Container(
        width: _isTablet ? 200 : 160,
        margin: const EdgeInsets.only(right: 12),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.1),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
          border: Border.all(
            color: isDark ? Colors.grey[700]! : Colors.grey[100]!,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                ClipRRect(
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(16),
                    topRight: Radius.circular(16),
                  ),
                  child: hasLogo
                      ? Image.network(
                          salon['logo_url'],
                          height: _isTablet ? 130 : 100,
                          width: double.infinity,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) =>
                              Container(
                                height: _isTablet ? 130 : 100,
                                color: AppTheme.primary.withValues(alpha: 0.1),
                                child: Center(
                                  child: Text(
                                    salon['name'][0].toUpperCase(),
                                    style: const TextStyle(
                                      fontSize: 40,
                                      fontWeight: FontWeight.bold,
                                      color: AppTheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                        )
                      : Container(
                          height: _isTablet ? 130 : 100,
                          color: AppTheme.primary.withValues(alpha: 0.1),
                          child: Center(
                            child: Text(
                              salon['name'][0].toUpperCase(),
                              style: const TextStyle(
                                fontSize: 40,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.primary,
                              ),
                            ),
                          ),
                        ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.people, size: 10, color: Colors.white),
                        const SizedBox(width: 4),
                        Text(
                          '${salon['follower_count']}',
                          style: const TextStyle(
                            fontSize: 10,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          salon['name'],
                          style: TextStyle(
                            fontSize: _isTablet ? 16 : 14,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(
                              Icons.location_on,
                              size: 10,
                              color: isDark ? Colors.white60 : Colors.grey[400],
                            ),
                            const SizedBox(width: 2),
                            Expanded(
                              child: Text(
                                salon['address'],
                                style: TextStyle(
                                  fontSize: _isTablet ? 11 : 10,
                                  color: isDark
                                      ? Colors.white60
                                      : Colors.grey[500],
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.green.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.event_available,
                                size: 8,
                                color: Colors.green[700],
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '${salon['booking_count']}',
                                style: TextStyle(
                                  fontSize: _isTablet ? 11 : 9,
                                  color: Colors.green[700],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: AppTheme.primary.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.arrow_forward_ios,
                            size: 12,
                            color: AppTheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFollowedSalonsSection() {
    final isDark = context.isDarkMode;

    if (_isLoadingSalons) {
      return Container(
        height: _isTablet ? 250 : 210,
        padding: const EdgeInsets.all(24),
        child: const Center(
          child: SizedBox(
            width: 32,
            height: 32,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: AppTheme.primary,
            ),
          ),
        ),
      );
    }

    if (_followedSalons.isEmpty) {
      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E1E) : Colors.grey[50],
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isDark ? Colors.grey[700]! : Colors.grey[200]!,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.primary.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.store_outlined,
                size: 48,
                color: AppTheme.primary.withValues(alpha: 0.5),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              'No Followed Businesses',
              style: TextStyle(
                fontSize: _isTablet ? 20 : 18,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.grey[700],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Follow your favorite businesses to see them here',
              style: TextStyle(
                fontSize: _isTablet ? 16 : 14,
                color: isDark ? Colors.white60 : Colors.grey[500],
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Container(
                width: 4,
                height: 20,
                decoration: const BoxDecoration(
                  color: AppTheme.primary,
                  borderRadius: BorderRadius.horizontal(
                    right: Radius.circular(4),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'My Businesses',
                style: TextStyle(
                  fontSize: _isTablet ? 20 : 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: _isTablet ? 250 : 210,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _followedSalons.length,
            physics: const BouncingScrollPhysics(),
            itemBuilder: (context, index) =>
                _buildHorizontalSalonCard(_followedSalons[index]),
          ),
        ),
      ],
    );
  }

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

  Widget _buildProButton() {
    return Consumer<CustomerProProvider>(
      builder: (context, pro, _) {
        final isPro = pro.isPro;
        return IconButton(
          icon: Icon(
            isPro ? Icons.workspace_premium : Icons.workspace_premium_outlined,
            color: isPro ? Colors.amber : Colors.white,
          ),
          onPressed: () => context.push('/customer/pro'),
          tooltip: isPro ? 'Pro Member' : 'Upgrade to Pro',
        );
      },
    );
  }

  Widget _buildOffersButton() {
    return IconButton(
      icon: const Icon(Icons.local_offer_outlined, color: Colors.white),
      onPressed: _viewAllOffers,
      tooltip: 'Offers',
    );
  }

  Widget _buildNotificationIcon() {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          icon: const Icon(Icons.notifications_outlined, color: Colors.white),
          onPressed: () {
            debugPrint('🔔 Notification icon clicked!');
            _viewNotifications();
          },
          tooltip: 'Notifications',
          splashRadius: 24,
          iconSize: 24,
        ),
        if (_unreadNotificationCount > 0)
          Positioned(
            right: 8,
            top: 8,
            child: GestureDetector(
              onTap: () {
                debugPrint('🔔 Notification badge clicked!');
                _viewNotifications();
              },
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

  Widget _buildProfilePhoto() {
    final hasImage = _customerImage != null && _customerImage!.isNotEmpty;

    return GestureDetector(
      onTap: _navigateToProfile,
      child: Container(
        margin: const EdgeInsets.only(right: 8),
        child: CircleAvatar(
          radius: 20,
          backgroundColor: Colors.white.withValues(alpha: 0.2),
          backgroundImage: hasImage ? NetworkImage(_customerImage!) : null,
          onBackgroundImageError: hasImage
              ? (exception, stackTrace) {
                  debugPrint('⚠️ Failed to load avatar image: $exception');
                }
              : null,
          child: !hasImage
              ? Text(
                  _customerName.isNotEmpty
                      ? _customerName[0].toUpperCase()
                      : 'U',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                )
              : null,
        ),
      ),
    );
  }

  // ✅ FIX #7: Activity Summary — tablet has Total Spent
  Widget _buildActivitySummaryCard() {
    final isDark = context.isDarkMode;

    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.primary.withValues(alpha: 0.05),
            isDark ? const Color(0xFF1E1E1E) : Colors.white,
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.primary.withValues(alpha: 0.1)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.analytics,
                  color: AppTheme.primary,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                'Activity Summary',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (_isTablet)
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: _isLargeScreen ? 4 : 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 1.5,
              children: [
                _buildActivityItem(
                  icon: Icons.check_circle,
                  label: 'Completed',
                  value: '$_completedBookings',
                  color: Colors.green,
                ),
                _buildActivityItem(
                  icon: Icons.cancel,
                  label: 'Cancelled',
                  value: '$_cancelledBookings',
                  color: Colors.red,
                ),
                _buildActivityItem(
                  icon: Icons.star,
                  label: 'VIP',
                  value: '$_vipBookings',
                  color: Colors.amber,
                ),
                // ✅ FIX #7: Total Spent in tablet view
                _buildActivityItem(
                  icon: Icons.payments,
                  label: 'Total Spent',
                  value: _currencyService.format(
                    price: _totalSpent,
                    currencyCode: _userCurrencyCode,
                    withSymbol: true,
                  ),
                  color: Colors.purple,
                ),
              ],
            )
          else
            Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _buildActivityItem(
                        icon: Icons.check_circle,
                        label: 'Completed',
                        value: '$_completedBookings',
                        color: Colors.green,
                      ),
                    ),
                    Expanded(
                      child: _buildActivityItem(
                        icon: Icons.cancel,
                        label: 'Cancelled',
                        value: '$_cancelledBookings',
                        color: Colors.red,
                      ),
                    ),
                    Expanded(
                      child: _buildActivityItem(
                        icon: Icons.star,
                        label: 'VIP',
                        value: '$_vipBookings',
                        color: Colors.amber,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(
                  color: isDark ? Colors.white12 : Colors.grey[200],
                  height: 1,
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _buildActivityItem(
                        icon: Icons.payments,
                        label: 'Total Spent',
                        value: _currencyService.format(
                          price: _totalSpent,
                          currencyCode: _userCurrencyCode,
                          withSymbol: true,
                        ),
                        color: Colors.purple,
                      ),
                    ),
                    Expanded(
                      child: _buildActivityItem(
                        icon: Icons.card_giftcard,
                        label: 'Points',
                        value: '$_loyaltyPoints',
                        color: Colors.blue,
                      ),
                    ),
                    Expanded(
                      child: _buildActivityItem(
                        icon: Icons.calendar_today,
                        label: 'Upcoming',
                        value: '$_upcomingBookings',
                        color: Colors.orange,
                      ),
                    ),
                  ],
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildActivityItem({
    required IconData icon,
    required String label,
    required String value,
    required Color color,
  }) {
    final isDark = context.isDarkMode;

    return Column(
      children: [
        Icon(icon, color: color, size: _isTablet ? 28 : 22),
        const SizedBox(height: 6),
        Text(
          value,
          style: TextStyle(
            fontSize: _isTablet ? 22 : 18,
            fontWeight: FontWeight.bold,
            color: isDark ? Colors.white : color,
          ),
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: _isTablet ? 12 : 11,
            color: isDark ? Colors.white60 : Colors.grey[500],
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  // ============================================================
  // ✅ OFFER CARD
  // ============================================================
  Widget _buildFacebookStyleOfferPost(
    Map<String, dynamic> offer,
    int index, {
    bool inGrid = false,
  }) {
    final isDark = context.isDarkMode;
    final color = _getOfferColor(index);

    final salonData = offer['salons'] as Map?;
    final salonName = (salonData?['name'] as String?) ?? 'Special Offer';

    final salonToday = offerSalonToday(salonData?['timezone']?.toString());
    final daysLeft = offerDaysLeft(offer, salonToday) ?? 0;
    final isExpired = daysLeft < 0; // the last valid day (0) is still valid
    final claimBlock = offerClaimBlock(offer, salonToday);
    final symbolFromSalon = salonData?['currency_symbol']?.toString();
    final panelSymbol = (symbolFromSalon != null && symbolFromSalon.isNotEmpty)
        ? symbolFromSalon
        : _userCurrencySymbol;
    final points = (offer['points_required'] as num?)?.toInt() ?? 0;
    final description = (offer['description'] as String?) ?? '';
    final scopeSummary = offer['scope_summary']?.toString() ?? '';

    final rawIcon = (offer['image_url'] as String?) ?? '';
    final emoji = (rawIcon.isNotEmpty && !rawIcon.startsWith('http'))
        ? rawIcon
        : _getDiscountIcon(offer['discount_type']);

    final offerId = offer['id'] as int?;
    final isClaimed = offer['claim_status'] == 'active';
    final isUsed = offer['claim_status'] == 'used';
    final isClaiming = offerId != null && _claimingOfferIds.contains(offerId);

    final secondaryColor = isDark ? Colors.white60 : Colors.grey[600];

    final String buttonLabel;
    final bool buttonEnabled;
    if (isUsed) {
      buttonLabel = 'Used';
      buttonEnabled = false;
    } else if (isClaimed) {
      buttonLabel = 'Applied';
      buttonEnabled = false;
    } else if (isClaiming) {
      buttonLabel = 'Applying...';
      buttonEnabled = false;
    } else if (claimBlock != null) {
      buttonLabel = claimBlock.shortLabel;
      buttonEnabled = false;
    } else {
      buttonLabel = 'Apply Offer';
      buttonEnabled = true;
    }

    final card = Container(
      margin: inGrid
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? [color.withValues(alpha: 0.15), const Color(0xFF1E1E1E)]
              : [color.withValues(alpha: 0.1), Colors.white],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isClaimed || isUsed
              ? Colors.green.shade400
              : color.withValues(alpha: 0.3),
          width: isClaimed || isUsed ? 1.5 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(
                    child: Text(emoji, style: const TextStyle(fontSize: 28)),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        offer['title'] ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : color,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        salonName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: secondaryColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              _getDiscountText(offer),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: color,
                              ),
                            ),
                          ),
                          if (isClaimed || isUsed)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: (isUsed ? Colors.grey : Colors.green)
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    isUsed
                                        ? Icons.check_circle
                                        : Icons.bookmark,
                                    size: 12,
                                    color: isUsed
                                        ? Colors.grey.shade700
                                        : Colors.green.shade600,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    isUsed ? 'Used' : 'Applied',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: isUsed
                                          ? Colors.grey.shade700
                                          : Colors.green.shade600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: secondaryColor),
              ),
            ],
            if (scopeSummary.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.miscellaneous_services, size: 11, color: color),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        scopeSummary,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: color,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            OfferRulesPanel(
              offer: offer,
              color: color,
              currencySymbol: panelSymbol,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (points > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.star, color: Colors.amber, size: 12),
                        const SizedBox(width: 2),
                        Text(
                          '$points pts',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: context.textColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: daysLeft <= 3
                        ? Colors.red.withValues(alpha: 0.1)
                        : (isDark
                              ? Colors.white10
                              : Colors.grey.withValues(alpha: 0.1)),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.access_time,
                        size: 10,
                        color: daysLeft <= 3 ? Colors.red : secondaryColor,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        isExpired
                            ? 'Expired'
                            : (daysLeft == 0
                                  ? 'Last day'
                                  : '$daysLeft days left'),
                        style: TextStyle(
                          fontSize: 12,
                          color: daysLeft <= 3 ? Colors.red : secondaryColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 36,
              child: isClaimed || isUsed
                  ? Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            onPressed: isUsed
                                ? null
                                : () => _bookAppointmentWithOffer(offer),
                            icon: const Icon(Icons.calendar_today, size: 14),
                            label: const Text(
                              'Book Now',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primary,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: isDark
                                  ? Colors.grey[800]
                                  : Colors.grey[300],
                              disabledForegroundColor: isDark
                                  ? Colors.white38
                                  : Colors.grey[600],
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: isUsed
                                ? null
                                : () => _createVipBookingWithOffer(offer),
                            icon: const Icon(
                              Icons.star,
                              size: 14,
                              color: Colors.amber,
                            ),
                            label: const Text(
                              'VIP',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.amber,
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(
                                color: Colors.amber,
                                width: 1.4,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: buttonEnabled
                            ? () => _applyOffer(offer)
                            : null,
                        icon: isClaiming
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.local_offer, size: 15),
                        label: Text(
                          buttonLabel,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: color,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          disabledBackgroundColor: isDark
                              ? Colors.grey[800]
                              : Colors.grey[300],
                          disabledForegroundColor: isDark
                              ? Colors.white38
                              : Colors.grey[600],
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );

    if (!isClaimed &&
        !isUsed &&
        !isExpired &&
        !isClaiming &&
        claimBlock == null) {
      return ScaleTransition(scale: _pulseAnim, child: card);
    }
    return card;
  }

  // ============================================================
  // MAIN BUILD
  // ============================================================
  @override
  Widget build(BuildContext context) {
    super.build(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final bool isWeb = screenWidth > 800;

    if (!_isTimezoneLoaded || _isCheckingStatus) {
      return Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: isWeb,
          leading: Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openDrawer(),
              tooltip: 'Menu',
              iconSize: 28,
            ),
          ),
          title: null,
          actions: _safeActions([_buildProfilePhoto()]),
        ),
        drawer: SideMenu(
          userRole: 'customer',
          userName: _customerName,
          userEmail: _customerEmail,
          profileImageUrl: _customerImage,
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

    if (!_isActive && _statusCheckFailed) {
      return Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.wifi_off, size: 64, color: Colors.grey[400]),
              const SizedBox(height: 16),
              const Text(
                'Could not load your dashboard.\nCheck your connection and try again.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _isLoading ? null : _loadDashboardData,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                ),
                child: Text(_isLoading ? 'Loading...' : 'Retry'),
              ),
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
          actions: _safeActions([_buildProfilePhoto()]),
        ),
        drawer: SideMenu(
          userRole: 'customer',
          userName: _customerName,
          userEmail: _customerEmail,
          profileImageUrl: _customerImage,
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
                'Your customer profile is not active.\nPlease contact support for assistance.',
                style: TextStyle(fontSize: 14, color: Colors.grey[500]),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _loadDashboardData,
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
          _buildProButton(),
          _buildOffersButton(),
          _buildNotificationIcon(),
          _buildProfilePhoto(),
        ]),
      ),
      onDrawerChanged: (open) => setState(() => _drawerOpen = open),
      drawer: SideMenu(
        userRole: 'customer',
        userName: _customerName,
        userEmail: _customerEmail,
        profileImageUrl: _customerImage,
        onMenuItemSelected: () {},
      ),
      body: SafeArea(child: isWeb ? _buildWebLayout() : _buildMobileLayout()),
      bottomNavigationBar: AdBanner(
        audience: AdAudience.customer,
        covered: _drawerOpen,
      ),
    );
  }

  /// ✅ FIX: Scrollbar + RefreshIndicator + ScrollView now span the FULL
  /// screen width, so the scrollbar sits at the far-right edge of the screen.
  /// The 1200px max-width centering is applied INSIDE the scroll view, so the
  /// content layout looks exactly the same as before.
  Widget _buildWebLayout() {
    if (_isLoading && _followedSalons.isEmpty && _offers.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.primary),
      );
    }

    return Scrollbar(
      controller: _scrollController,
      thumbVisibility: true,
      trackVisibility: true,
      thickness: 8.0,
      radius: const Radius.circular(10),
      scrollbarOrientation: ScrollbarOrientation.right,
      child: RefreshIndicator(
        onRefresh: _loadDashboardData,
        color: AppTheme.primary,
        child: SingleChildScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Container(
                      margin: const EdgeInsets.only(bottom: 20),
                      child: Row(
                        children: [
                          Expanded(
                            child: CompositedTransformTarget(
                              link: _searchLayerLink,
                              child: Container(
                                key: _searchFieldKey,
                                decoration: BoxDecoration(
                                  color: context.isDarkMode
                                      ? Colors.white.withValues(alpha: 0.08)
                                      : Colors.grey.shade100,
                                  borderRadius: BorderRadius.circular(30),
                                  border: Border.all(
                                    color: context.dividerColor,
                                  ),
                                ),
                                child: TextField(
                                  controller: _searchController,
                                  focusNode: _searchFocusNode,
                                  style: TextStyle(color: context.textColor),
                                  decoration: InputDecoration(
                                    hintText: '🔍 Search for businesses...',
                                    hintStyle: TextStyle(
                                      color: context.secondaryTextColor,
                                    ),
                                    prefixIcon: Icon(
                                      Icons.search,
                                      color: context.secondaryTextColor,
                                    ),
                                    suffixIcon:
                                        _searchController.text.isNotEmpty
                                        ? GestureDetector(
                                            onTap: () {
                                              _searchController.clear();
                                              _hideSearchResults();
                                            },
                                            child: Icon(
                                              Icons.close,
                                              color: context.secondaryTextColor,
                                            ),
                                          )
                                        : null,
                                    border: InputBorder.none,
                                    contentPadding: const EdgeInsets.symmetric(
                                      vertical: 14,
                                      horizontal: 8,
                                    ),
                                  ),
                                  onTap: () {
                                    final query = _searchController.text.trim();
                                    if (query.isNotEmpty &&
                                        _searchOverlay == null) {
                                      _startSearch(query);
                                    }
                                  },
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _buildFilterButton(),
                        ],
                      ),
                    ),
                    _buildDashboardContent(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileLayout() {
    return Column(
      children: [
        Container(
          color: context.backgroundColor,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: CompositedTransformTarget(
                  link: _searchLayerLink,
                  child: Container(
                    key: _searchFieldKey,
                    decoration: BoxDecoration(
                      color: context.isDarkMode
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(30),
                      border: Border.all(color: context.dividerColor),
                    ),
                    child: TextField(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      style: TextStyle(color: context.textColor),
                      decoration: InputDecoration(
                        hintText: '🔍 Search for businesses...',
                        hintStyle: TextStyle(color: context.secondaryTextColor),
                        prefixIcon: Icon(
                          Icons.search,
                          color: context.secondaryTextColor,
                        ),
                        suffixIcon: _searchController.text.isNotEmpty
                            ? GestureDetector(
                                onTap: () {
                                  _searchController.clear();
                                  _hideSearchResults();
                                },
                                child: Icon(
                                  Icons.close,
                                  color: context.secondaryTextColor,
                                ),
                              )
                            : null,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 12,
                        ),
                      ),
                      onTap: () {
                        final query = _searchController.text.trim();
                        if (query.isNotEmpty && _searchOverlay == null) {
                          _startSearch(query);
                        }
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _buildFilterButton(),
            ],
          ),
        ),
        Expanded(
          child: GestureDetector(
            onTap: () {
              _searchFocusNode.unfocus();
              _hideSearchResults();
            },
            child: _isLoading && _followedSalons.isEmpty && _offers.isEmpty
                ? const Center(
                    child: CircularProgressIndicator(color: AppTheme.primary),
                  )
                : RefreshIndicator(
                    onRefresh: _loadDashboardData,
                    color: AppTheme.primary,
                    child: SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.zero,
                      child: _buildDashboardContent(),
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildDashboardContent() {
    final isDark = context.isDarkMode;

    return Column(
      children: [
        // ✅ Compact notification banner (very top of the dashboard)
        if (_showPermissionCard && !_hasPermission)
          PermissionCard(
            onEnable: _enableNotifications,
            onNotNow: _handleNotNow,
            title: 'Turn on notifications',
            message:
                'Get instant updates for your bookings, VIP approvals and offers.',
            compact: true,
            isLoading: _isRequestingPermission,
          ),
        const SizedBox(height: 8),
        _buildFollowedSalonsSection(),
        const SizedBox(height: 20),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _isTablet
              ? Row(
                  children: [
                    Expanded(child: _buildResponsiveBookButton()),
                    const SizedBox(width: 12),
                    Expanded(child: _buildResponsiveVipButton()),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _viewAllOffers,
                        icon: const Icon(
                          Icons.local_offer,
                          size: 18,
                          color: Colors.white,
                        ),
                        label: const Text(
                          'Offers',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.orange,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          elevation: 0,
                        ),
                      ),
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: _buildResponsiveBookButton()),
                    const SizedBox(width: 12),
                    Expanded(child: _buildResponsiveVipButton()),
                  ],
                ),
        ),
        const SizedBox(height: 20),
        _buildResponsiveStatCards(),
        const SizedBox(height: 20),
        if (_pendingVipBookings > 0)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Colors.amber.shade300, Colors.amber.shade600],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.star, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'VIP Request Pending',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        '$_pendingVipBookings VIP booking${_pendingVipBookings != 1 ? 's' : ''} waiting for approval',
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.white.withValues(alpha: 0.9),
                        ),
                      ),
                    ],
                  ),
                ),
                ElevatedButton(
                  onPressed: _viewVipBookings,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.amber.shade700,
                  ),
                  child: const Text('View'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        if (_offers.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 20,
                  decoration: const BoxDecoration(
                    color: AppTheme.primary,
                    borderRadius: BorderRadius.horizontal(
                      right: Radius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Latest Offers',
                  style: TextStyle(
                    fontSize: _isTablet ? 20 : 18,
                    fontWeight: FontWeight.bold,
                    color: context.textColor,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _viewAllOffers,
                  child: const Text('View All >'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _isWeb
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _offers.length,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          crossAxisSpacing: 16,
                          mainAxisSpacing: 16,
                          mainAxisExtent: 400,
                        ),
                    itemBuilder: (context, index) =>
                        _buildFacebookStyleOfferPost(
                          _offers[index],
                          index,
                          inGrid: true,
                        ),
                  ),
                )
              : Column(
                  children: _offers
                      .asMap()
                      .entries
                      .map((e) => _buildFacebookStyleOfferPost(e.value, e.key))
                      .toList(),
                ),
        ],
        if (_favoriteBarbers.isNotEmpty) ...[
          const SizedBox(height: 20),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Container(
                  width: 4,
                  height: 20,
                  decoration: const BoxDecoration(
                    color: AppTheme.primary,
                    borderRadius: BorderRadius.horizontal(
                      right: Radius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Favorite Employees',
                  style: TextStyle(
                    fontSize: _isTablet ? 20 : 18,
                    fontWeight: FontWeight.bold,
                    color: context.textColor,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _viewFavoriteBarbers,
                  child: const Text('View All >'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: _isTablet ? 250 : 200,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _favoriteBarbers.length,
              itemBuilder: (context, index) {
                final barber = _favoriteBarbers[index];
                return Container(
                  width: _isTablet ? 200 : 160,
                  margin: const EdgeInsets.only(right: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isDark ? Colors.grey[700]! : Colors.grey.shade200,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.1),
                        blurRadius: 4,
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      CircleAvatar(
                        radius: _isTablet ? 40 : 35,
                        backgroundColor: AppTheme.primary.withValues(
                          alpha: 0.1,
                        ),
                        backgroundImage: barber['avatar'] != null
                            ? NetworkImage(barber['avatar'])
                            : null,
                        child: barber['avatar'] == null
                            ? Text(
                                barber['name'][0].toUpperCase(),
                                style: TextStyle(
                                  fontSize: _isTablet ? 32 : 28,
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.primary,
                                ),
                              )
                            : null,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        barber['name'],
                        style: TextStyle(
                          fontSize: _isTablet ? 18 : 16,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.star, color: Colors.amber, size: 14),
                          const SizedBox(width: 2),
                          Text(
                            barber['rating']?.toStringAsFixed(1) ?? 'New',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '(${barber['count']} visits)',
                            style: TextStyle(
                              fontSize: 10,
                              color: isDark ? Colors.white60 : Colors.grey[500],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: _bookAppointment,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.primary,
                            side: const BorderSide(color: AppTheme.primary),
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: const Text(
                            'Book',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 4),
        _buildActivitySummaryCard(),
        const SizedBox(height: 20),
      ],
    );
  }
}
