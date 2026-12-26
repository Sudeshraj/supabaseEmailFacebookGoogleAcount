import 'package:flutter/material.dart';
import 'package:flutter_application_1/services/permission_manager.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_platform/universal_platform.dart';
import '../../services/notification_service.dart';
import '../../services/permission_service.dart';
import '../../services/timezone_service.dart';
import '../../widgets/permission_card.dart';
import '../../extensions/context_extensions.dart';
import '../../theme/app_theme.dart';

class NotificationScreen extends StatefulWidget {
  final String? role;

  const NotificationScreen({super.key, this.role = 'customer'});

  @override
  State<NotificationScreen> createState() => _NotificationScreenState();
}

class _NotificationScreenState extends State<NotificationScreen> {
  final NotificationService _notificationService = NotificationService();
  final PermissionService _permissionService = PermissionService();
  final PermissionManager _permissionManager = PermissionManager();
  final supabase = Supabase.instance.client;

  List<Map<String, dynamic>> _notifications = [];
  bool _isLoading = true;
  bool _hasError = false;
  String _errorMessage = '';
  String _selectedFilter = 'all';

  bool _hasPermission = false;
  bool _showPermissionCard = false;

  bool _isLoadingMore = false;
  bool _hasMore = true;
  static const int _pageSize = 20;

  // Stale-response guard: every (re)load gets a new number, older
  // responses are ignored.
  int _loadSeq = 0;

  // How many times the "read" filter auto-loaded more pages in a row.
  int _fillTries = 0;

  // true once anything changed (read / deleted / cleared). The previous
  // screen gets `true` when this screen closes, so its badge can refresh.
  bool _changed = false;

  // Guards against double taps.
  bool _bulkBusy = false;
  bool _navigating = false;

  final ScrollController _scrollController = ScrollController();

  bool _isTimezoneLoaded = false;

  /// Role with a safe default (the widget's role can be null).
  String get _role => widget.role ?? 'customer';

  @override
  void initState() {
    super.initState();
    _initializeTimezone();
    _checkPermission();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // ============================================
  // SMALL HELPERS
  // ============================================

  int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  void _snack(String text, {Color? color, int seconds = 3}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: color,
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: seconds),
        ),
      );
  }

  void _markChanged() {
    if (_changed || !mounted) return;
    setState(() => _changed = true);
  }

  void _goBack() {
    final nav = Navigator.of(context);
    if (_changed && nav.canPop()) {
      nav.pop(true);
    } else {
      nav.maybePop();
    }
  }

  // ============================================
  // PERMISSION CHECK
  // ============================================

  Future<void> _checkPermission() async {
    try {
      _hasPermission = await _notificationService.hasPermission();

      if (!_hasPermission) {
        _showPermissionCard = await _permissionManager.shouldShowPermissionCard(
          screen: 'notifications',
          action: 'notification',
        );

        if (UniversalPlatform.isWeb && _showPermissionCard) {
          final status = await _notificationService.getWebPermissionStatus();
          if (status == 'denied') {
            _showPermissionCard = false;
            if (mounted) {
              _showWebPermissionHelp();
            }
          }
        }
      } else {
        _showPermissionCard = false;
      }
    } catch (e) {
      debugPrint('❌ Permission check failed: $e');
      _showPermissionCard = false;
    }

    if (mounted) setState(() {});
  }

  Future<void> _enableNotifications({String? action}) async {
    if (!mounted) return;
    setState(() => _showPermissionCard = false);

    try {
      final bool isWeb = UniversalPlatform.isWeb;

      if (isWeb) {
        final status = await _notificationService.getWebPermissionStatus();
        if (status == 'denied') {
          if (mounted) {
            _showWebPermissionHelp();
          }
          return;
        }
      }

      final canAsk = await _permissionManager.canAskSystemPermission();
      if (!canAsk) {
        if (mounted) {
          _showSettingsDialog();
        }
        return;
      }

      if (!mounted) return;

      await _permissionService.requestPermissionAtAction(
        context: context,
        action: action ?? 'notifications',
        customTitle: _permissionManager.getPermissionCardTitle(action: action),
        customMessage: _permissionManager.getPermissionCardMessage(
          action: action,
        ),
        onGranted: () async {
          debugPrint('✅ Permission granted callback');
          await _permissionManager.markPermissionGranted();

          if (mounted) {
            setState(() {
              _hasPermission = true;
              _showPermissionCard = false;
            });

            _snack(
              isWeb
                  ? '✅ Notifications enabled in browser!'
                  : '✅ Notifications enabled!',
              color: Colors.green,
            );

            await _loadNotifications(showLoader: false);
          }
        },
        onDenied: () async {
          debugPrint('❌ Permission denied callback');
          await _permissionManager.markPermissionDenied(permanent: false);

          _snack(
            isWeb
                ? 'You can enable notifications later from browser settings'
                : 'You can enable later from settings',
            color: Colors.orange,
          );
        },
      );
    } catch (e) {
      debugPrint('❌ Error enabling notifications: $e');
      _snack(
        'Could not enable notifications. Please try again.',
        color: Colors.red,
      );
    }
  }

  void _showWebPermissionHelp() {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: const Row(
          children: [
            Text('🌐'),
            SizedBox(width: 8),
            Expanded(child: Text('Browser Notification Settings')),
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
              const SizedBox(height: 8),
              _buildWebStep('4', 'Refresh the page'),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.amber.shade200),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: Colors.amber.shade700),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Once enabled, you\'ll receive notifications even when the tab is not active',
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
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Later'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(dialogContext);
              _permissionService.refreshWebPage();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.refresh),
            label: const Text('Refresh Page'),
          ),
        ],
      ),
    );
  }

  Widget _buildWebStep(String number, String text) {
    final isDark = context.isDarkMode;

    return Row(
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
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppTheme.primary,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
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

  void _showSettingsDialog() {
    if (!mounted) return;
    final isDark = context.isDarkMode;

    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        title: const Text('🔔 Notifications Disabled'),
        content: const Text(
          'To enable notifications, please go to your device settings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _permissionService.openAppSettings();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }

  Future<void> _handleNotNow() async {
    if (mounted) setState(() => _showPermissionCard = false);
    try {
      await _permissionManager.markPermissionShown('notifications');
    } catch (e) {
      debugPrint('❌ markPermissionShown failed: $e');
    }
  }

  // ============================================
  // TIMEZONE INITIALIZATION
  // ============================================

  Future<void> _initializeTimezone() async {
    try {
      await TimezoneService.initialize();

      final prefs = await SharedPreferences.getInstance();
      final userTimezone =
          prefs.getString('cached_timezone') ??
          TimezoneService.getCurrentTimezone();
      await TimezoneService.setTimezone(userTimezone);
    } catch (e) {
      // Not fatal: times fall back to the device timezone.
      debugPrint('⚠️ Timezone init failed: $e');
    }

    if (!mounted) return;
    setState(() => _isTimezoneLoaded = true);

    await _loadNotifications();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 200) {
      _loadMoreNotifications();
    }
  }

  // ============================================
  // TIME FORMATTING
  // ============================================

  /// Parses a DB timestamp as UTC (a value without any timezone marker is
  /// treated as UTC, not as device-local time).
  DateTime? _parseUtc(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final hasZone =
        s.endsWith('Z') || RegExp(r'[+-]\d{2}(:?\d{2})?$').hasMatch(s);
    return DateTime.tryParse(hasZone ? s : '${s}Z')?.toUtc();
  }

  String _formatTime(dynamic createdAt) {
    final utc = _parseUtc(createdAt?.toString() ?? '');
    if (utc == null) return '';

    // Relative time is an absolute difference between two instants, so it
    // is correct in every timezone.
    final difference = DateTime.now().toUtc().difference(utc);

    if (difference.inDays > 7) {
      DateTime shown;
      try {
        shown = TimezoneService.utcToLocalDateTimeForDate(
          '${utc.hour.toString().padLeft(2, '0')}:${utc.minute.toString().padLeft(2, '0')}:00',
          utc,
        );
      } catch (e) {
        debugPrint('Error formatting time: $e');
        shown = utc.toLocal();
      }
      return DateFormat('MMM dd, yyyy').format(shown);
    } else if (difference.inDays > 0) {
      return '${difference.inDays}d ago';
    } else if (difference.inHours > 0) {
      return '${difference.inHours}h ago';
    } else if (difference.inMinutes > 0) {
      return '${difference.inMinutes}m ago';
    }
    return 'Just now';
  }

  // ============================================
  // LOAD NOTIFICATIONS
  // ============================================

  /// [showLoader] false = silent refresh: the current list stays on screen
  /// and only a snackbar is shown if the refresh fails.
  Future<bool> _loadNotifications({bool showLoader = true}) async {
    if (!mounted) return false;

    final seq = ++_loadSeq;
    final filter = _selectedFilter;
    _fillTries = 0;

    if (showLoader) {
      setState(() {
        _isLoading = true;
        _hasError = false;
        _hasMore = true;
        _isLoadingMore = false;
      });
    }

    try {
      final user = supabase.auth.currentUser;

      if (user == null) {
        if (!mounted || seq != _loadSeq) return false;
        setState(() {
          _hasError = true;
          _errorMessage = 'Please login to view notifications';
          _isLoading = false;
        });
        return false;
      }

      final result = await _notificationService.getNotificationsWithRole(
        userId: user.id,
        role: _role,
        limit: _pageSize,
        unreadOnly: filter == 'unread',
      );

      if (!mounted || seq != _loadSeq) return false;
      setState(() {
        _notifications = List<Map<String, dynamic>>.of(result);
        _isLoading = false;
        _hasError = false;
        _isLoadingMore = false;
        _hasMore = result.length >= _pageSize;
      });
      _maybeFill();
      return true;
    } catch (e) {
      debugPrint('❌ Error loading notifications: $e');
      if (!mounted || seq != _loadSeq) return false;

      if (_notifications.isNotEmpty && !showLoader) {
        // Keep what the user already sees.
        setState(() => _isLoading = false);
        _snack(
          'Could not refresh notifications. Please try again.',
          color: Colors.orange,
        );
      } else {
        setState(() {
          _hasError = true;
          _errorMessage =
              'Could not load notifications. Please check your connection and try again.';
          _isLoading = false;
        });
      }
      return false;
    }
  }

  Future<void> _loadMoreNotifications() async {
    if (_isLoadingMore || !_hasMore || _isLoading || _hasError || !mounted) {
      return;
    }

    final user = supabase.auth.currentUser;
    if (user == null) return;

    final seq = _loadSeq;
    final filter = _selectedFilter;

    setState(() => _isLoadingMore = true);

    try {
      final limit = _notifications.length + _pageSize;

      final all = await _notificationService.getNotificationsWithRole(
        userId: user.id,
        role: _role,
        limit: limit,
        unreadOnly: filter == 'unread',
      );

      // Filter changed / list reloaded while waiting -> drop this response.
      if (!mounted || seq != _loadSeq) return;

      // De-duplicate by id (never trust positions: items may have been read
      // or deleted locally while this request was running).
      final known = _notifications.map((n) => n['id']).toSet();
      final fresh = all.where((n) => !known.contains(n['id'])).toList();

      setState(() {
        _notifications.addAll(fresh);
        _hasMore = all.length >= limit && fresh.isNotEmpty;
      });
    } catch (e) {
      debugPrint('Error loading more: $e');
    } finally {
      if (mounted) {
        setState(() => _isLoadingMore = false);
        _maybeFill();
      }
    }
  }

  /// The "Read" filter is applied on this device, so a page of 20 can contain
  /// only a few read items. Keep loading (max 5 pages) until the list has
  /// enough to scroll, otherwise "load more" could never be triggered.
  void _maybeFill() {
    if (!mounted ||
        _selectedFilter != 'read' ||
        !_hasMore ||
        _isLoading ||
        _isLoadingMore ||
        _hasError) {
      return;
    }
    if (_filteredNotifications.length >= 10 || _fillTries >= 5) return;
    _fillTries++;
    _loadMoreNotifications();
  }

  Future<void> _refreshNotifications() async {
    await _loadNotifications(showLoader: false);
  }

  List<Map<String, dynamic>> get _filteredNotifications {
    if (_selectedFilter == 'unread') {
      return _notifications.where((n) => n['is_read'] == false).toList();
    } else if (_selectedFilter == 'read') {
      return _notifications.where((n) => n['is_read'] == true).toList();
    }
    return _notifications;
  }

  // The web-only Scrollbar needs an actual Scrollable (ListView) attached to
  // _scrollController before it can paint. Loading / error / empty states
  // have no ListView, so the Scrollbar is only used when a real list exists.
  bool get _hasScrollableList =>
      !_isLoading && !_hasError && _filteredNotifications.isNotEmpty;

  // ============================================
  // ACTIONS
  // ============================================

  Future<bool> _markAsRead(int id) async {
    try {
      final success = await _notificationService.markAsRead(id);

      if (success && mounted) {
        setState(() {
          final index = _notifications.indexWhere((n) => n['id'] == id);
          if (index != -1) {
            _notifications[index]['is_read'] = true;
          }
        });
        _markChanged();
      }
      return success;
    } catch (e) {
      debugPrint('❌ markAsRead failed: $e');
      return false;
    }
  }

  Future<void> _markAllAsRead() async {
    if (_bulkBusy) return;
    final user = supabase.auth.currentUser;
    if (user == null) return;

    _bulkBusy = true;
    try {
      final success = await _notificationService.markAllAsRead(user.id);

      if (!mounted) return;

      if (success) {
        setState(() {
          for (final notification in _notifications) {
            notification['is_read'] = true;
          }
        });

        _snack(
          'All notifications marked as read',
          color: Colors.green,
          seconds: 2,
        );

        Navigator.of(context).pop(true);
      } else {
        _snack(
          'Could not mark notifications as read. Please try again.',
          color: Colors.red,
        );
      }
    } catch (e) {
      debugPrint('❌ markAllAsRead failed: $e');
      _snack(
        'Could not mark notifications as read. Please try again.',
        color: Colors.red,
      );
    } finally {
      _bulkBusy = false;
    }
  }

  Future<void> _clearAll() async {
    final user = supabase.auth.currentUser;
    if (user == null || !mounted || _bulkBusy) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: context.backgroundColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Clear All Notifications',
          style: context.titleLarge.copyWith(color: context.textColor),
        ),
        content: Text(
          'Are you sure you want to clear all notifications? This action cannot be undone.',
          style: context.bodyMedium.copyWith(color: context.textColor),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Clear All'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    _bulkBusy = true;
    try {
      final success = await _notificationService.clearAllNotifications(user.id);
      if (!mounted) return;

      if (success) {
        setState(() => _notifications = []);
        Navigator.of(context).pop(true);
      } else {
        _snack(
          'Could not clear notifications. Please try again.',
          color: Colors.red,
        );
      }
    } catch (e) {
      debugPrint('❌ clearAll failed: $e');
      _snack(
        'Could not clear notifications. Please try again.',
        color: Colors.red,
      );
    } finally {
      _bulkBusy = false;
    }
  }

  /// Called from Dismissible.onDismissed. The item is removed from the list
  /// IMMEDIATELY (a dismissed Dismissible must not stay in the widget tree),
  /// and put back if the server delete fails.
  Future<void> _deleteNotification(Map<String, dynamic> notification) async {
    final index = _notifications.indexWhere(
      (n) => n['id'] == notification['id'],
    );
    if (index == -1) return;

    final id = _asInt(notification['id']);

    setState(() => _notifications.removeAt(index));

    var success = false;
    if (id != null) {
      try {
        success = await _notificationService.deleteNotification(id);
      } catch (e) {
        debugPrint('❌ deleteNotification failed: $e');
      }
    }

    if (!mounted) return;

    if (success) {
      _markChanged();
      _snack('Notification deleted', color: Colors.grey, seconds: 1);
    } else {
      setState(() {
        final at = index > _notifications.length
            ? _notifications.length
            : index;
        _notifications.insert(at, notification);
      });
      _snack(
        'Could not delete the notification. Please try again.',
        color: Colors.red,
      );
    }
  }

  // ============================================
  // NAVIGATION
  // ============================================

  Map<String, dynamic>? _dataOf(Map<String, dynamic> notification) {
    final d = notification['data'];
    if (d is Map) {
      try {
        return Map<String, dynamic>.from(d);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  String _seg(dynamic id) => Uri.encodeComponent(id.toString());

  /// Where a notification should take the user. `replace` = context.go.
  ({String path, bool replace}) _targetFor(Map<String, dynamic> notification) {
    final type = notification['type']?.toString();
    final data = _dataOf(notification);
    final role = _role;

    String push(String p) => p;

    if (role == 'barber') {
      if (type == 'new_booking_assigned' || type == 'booking_reminder') {
        final id = data?['appointmentId'] ?? data?['bookingId'];
        return (
          path: id != null
              ? '/barber/appointment/${_seg(id)}'
              : '/barber/appointments',
          replace: false,
        );
      } else if (type == 'appointment_cancelled') {
        return (path: '/barber/appointments', replace: false);
      } else if (type == 'appointment_reassigned') {
        final id = data?['appointmentId'];
        return (
          path: id != null
              ? '/barber/appointment/${_seg(id)}'
              : '/barber/appointments',
          replace: false,
        );
      } else if (type == 'leave_status_update') {
        return (path: '/barber/leaves', replace: false);
      }
      return (path: '/barber/dashboard', replace: false);
    }

    if (role == 'owner') {
      if (type == 'new_leave_request') {
        return (path: '/owner/leaves', replace: false);
      } else if (type == 'new_follower') {
        return (path: '/owner/salon', replace: false);
      } else if (type == 'new_review') {
        return (path: '/owner/reviews', replace: false);
      } else if (type == 'new_booking') {
        return (path: '/owner/bookings', replace: false);
      } else if (type == 'low_stock') {
        return (path: '/owner/inventory', replace: false);
      } else if (type == 'daily_summary') {
        return (path: push('/owner'), replace: false);
      } else if (type != null &&
          (type.startsWith('subscription_') ||
              type == 'salon_limit_exceeded')) {
        // plan events -> owner dashboard (subscription tile is there)
        return (path: '/owner', replace: true);
      }
      return (path: '/owner', replace: false);
    }

    // customer
    if (type != null && type.startsWith('customer_pro_')) {
      return (path: '/customer/pro', replace: false);
    } else if (type == 'appointment_confirmed' || type == 'booking_confirmed') {
      final id = data?['appointment_id'] ?? data?['bookingId'];
      return (
        path: id != null
            ? '/customer/booking/${_seg(id)}'
            : '/customer/my-bookings',
        replace: false,
      );
    } else if (type == 'vip_approved' ||
        type == 'vip_pending' ||
        type == 'vip_rejected') {
      return (path: '/customer/vip-bookings', replace: false);
    } else if (type == 'special_offer') {
      return (path: '/customer/offers', replace: false);
    } else if (type == 'booking_reminder' || type == 'next_appointment_alert') {
      return (path: '/customer/my-bookings', replace: false);
    } else if (type == 'appointment_cancelled' ||
        type == 'appointment_moved' ||
        type == 'appointment_reassigned') {
      final id = data?['appointmentId'];
      return (
        path: id != null
            ? '/customer/booking/${_seg(id)}'
            : '/customer/my-bookings',
        replace: false,
      );
    } else if (type == 'overflow_warning') {
      return (path: '/customer/my-bookings', replace: false);
    } else if (type == 'review_reminder') {
      return (path: '/customer/reviews', replace: false);
    } else if (type == 'loyalty_points') {
      return (path: '/customer/loyalty', replace: false);
    } else if (type == 'waiting_list_available') {
      return (path: '/customer/waiting-list', replace: false);
    }

    // Unknown type: only app-internal paths are followed.
    final actionUrl = notification['action_url']?.toString().trim() ?? '';
    if (actionUrl.startsWith('/') && !actionUrl.startsWith('//')) {
      return (path: actionUrl, replace: false);
    }
    return (path: '/customer/my-bookings', replace: false);
  }

  Future<void> _handleNotificationTap(Map<String, dynamic> notification) async {
    if (_navigating) return;
    _navigating = true;

    try {
      final notificationId = _asInt(notification['id']);
      final wasUnread = notification['is_read'] == false;

      if (wasUnread && notificationId != null) {
        await _markAsRead(notificationId);
      }

      if (!mounted) return;

      final target = _targetFor(notification);

      try {
        if (target.replace) {
          context.go(target.path);
          return;
        }
        await context.push(target.path);
      } catch (e) {
        debugPrint('❌ Notification navigation failed: $e');
        _snack('Could not open this notification.', color: Colors.red);
        return;
      }

      if (mounted && wasUnread) {
        Navigator.of(context).pop(true);
      }
    } finally {
      _navigating = false;
    }
  }

  // ============================================
  // UI HELPERS
  // ============================================

  String _getTitle() {
    switch (_role) {
      case 'barber':
        return 'Employee Notifications';
      case 'owner':
        return 'Business Owner Notifications';
      default:
        return 'Notifications';
    }
  }

  Color _getAppBarColor() {
    switch (_role) {
      case 'barber':
        return Colors.blue;
      case 'owner':
        return Colors.purple;
      default:
        return AppTheme.primary;
    }
  }

  /// 'approved' | 'rejected' | 'other' for leave_status_update notifications.
  String _leaveStatus(Map<String, dynamic> n) {
    final data = _dataOf(n);
    final text =
        '${data?['status'] ?? ''} ${n['title'] ?? ''} ${n['body'] ?? ''}'
            .toLowerCase();
    if (text.contains('approv')) return 'approved';
    if (text.contains('reject') ||
        text.contains('declin') ||
        text.contains('denied')) {
      return 'rejected';
    }
    return 'other';
  }

  IconData _getNotificationIcon(Map<String, dynamic> n) {
    final type = n['type']?.toString();
    switch (type) {
      case 'appointment_confirmed':
      case 'booking_confirmed':
        return Icons.check_circle;
      case 'vip_approved':
        return Icons.star;
      case 'vip_pending':
        return Icons.hourglass_empty;
      case 'vip_rejected':
        return Icons.star_border;
      case 'special_offer':
        return Icons.local_offer;
      case 'booking_reminder':
        return Icons.alarm;
      case 'next_appointment_alert':
        return Icons.notifications_active;
      case 'appointment_cancelled':
        return Icons.cancel;
      case 'appointment_moved':
        return Icons.update;
      case 'appointment_reassigned':
        return Icons.swap_horiz;
      case 'overflow_warning':
        return Icons.warning_amber;
      case 'review_reminder':
        return Icons.rate_review;
      case 'loyalty_points':
        return Icons.loyalty;
      case 'new_booking_assigned':
        return Icons.assignment_add;
      case 'new_leave_request':
        return Icons.event_busy;
      case 'leave_status_update':
        switch (_leaveStatus(n)) {
          case 'approved':
            return Icons.check_circle;
          case 'rejected':
            return Icons.cancel;
          default:
            return Icons.event_available;
        }
      case 'new_follower':
        return Icons.person_add;
      case 'new_review':
        return Icons.star;
      case 'new_booking':
        return Icons.calendar_today;
      case 'low_stock':
        return Icons.inventory;
      case 'daily_summary':
        return Icons.analytics;
      case 'subscription_activated':
      case 'customer_pro_activated':
        return Icons.workspace_premium;
      case 'subscription_expiring':
      case 'customer_pro_expiring':
        return Icons.hourglass_bottom;
      case 'subscription_expired':
      case 'customer_pro_expired':
        return Icons.timer_off;
      case 'subscription_revoked':
      case 'customer_pro_revoked':
        return Icons.money_off;
      case 'subscription_payment_issue':
      case 'customer_pro_payment_issue':
        return Icons.credit_card_off;
      case 'salon_limit_exceeded':
        return Icons.store;
      default:
        return Icons.notifications;
    }
  }

  Color _getNotificationColor(Map<String, dynamic> n) {
    final type = n['type']?.toString();
    switch (type) {
      case 'appointment_confirmed':
      case 'booking_confirmed':
        return Colors.green;
      case 'vip_approved':
        return Colors.amber;
      case 'vip_pending':
        return Colors.orange;
      case 'vip_rejected':
        return Colors.red;
      case 'special_offer':
        return AppTheme.primary;
      case 'booking_reminder':
        return Colors.blue;
      case 'next_appointment_alert':
        return Colors.orange;
      case 'appointment_cancelled':
        return Colors.red;
      case 'appointment_moved':
      case 'appointment_reassigned':
        return Colors.blue;
      case 'overflow_warning':
        return Colors.orange;
      case 'review_reminder':
        return Colors.amber;
      case 'loyalty_points':
        return Colors.teal;
      case 'new_booking_assigned':
        return Colors.purple;
      case 'new_leave_request':
        return Colors.indigo;
      case 'leave_status_update':
        switch (_leaveStatus(n)) {
          case 'approved':
            return Colors.green;
          case 'rejected':
            return Colors.red;
          default:
            return Colors.orange;
        }
      case 'new_follower':
        return Colors.teal;
      case 'new_review':
        return Colors.amber;
      case 'new_booking':
        return Colors.blue;
      case 'low_stock':
        return Colors.red;
      case 'daily_summary':
        return Colors.cyan;
      case 'subscription_activated':
      case 'customer_pro_activated':
        return Colors.green;
      case 'subscription_expiring':
      case 'customer_pro_expiring':
      case 'subscription_payment_issue':
      case 'customer_pro_payment_issue':
      case 'salon_limit_exceeded':
        return Colors.orange;
      case 'subscription_expired':
      case 'customer_pro_expired':
      case 'subscription_revoked':
      case 'customer_pro_revoked':
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  String _getEmptyMessage() {
    if (_selectedFilter == 'unread') {
      return 'No unread notifications';
    } else if (_selectedFilter == 'read') {
      return 'No read notifications';
    }
    return 'No notifications yet';
  }

  String _getEmptySubMessage() {
    switch (_role) {
      case 'barber':
        return 'You will see notifications about new bookings and schedule updates here';
      case 'owner':
        return 'You will see notifications about business activity, reviews, and requests here';
      default:
        return 'When you get notifications, they will appear here';
    }
  }

  // ============================================
  // SAFE CENTERED CONTENT (no RenderFlex overflow)
  // ============================================
  // Loading / error / empty states are scrollable: if there is enough room
  // the content is centered, otherwise it scrolls instead of overflowing.
  // Always-scrollable so pull-to-refresh also works on these states.
  Widget _safeCenteredContent(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : 0,
            ),
            child: Center(child: child),
          ),
        );
      },
    );
  }

  // ============================================
  // MAIN BUILD
  // ============================================

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isWeb = MediaQuery.sizeOf(context).width > 800;

    final unreadCount = _notifications
        .where((n) => n['is_read'] == false)
        .length;

    return PopScope(
      // When something changed, the system back button also returns `true`
      // so the previous screen can refresh its badge.
      canPop: !_changed,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Navigator.of(context).pop(true);
      },
      child: Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.grey[50],
        appBar: AppBar(
          title: Row(
            children: [
              Flexible(
                child: Text(
                  _getTitle(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ),
              if (unreadCount > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.red,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '$unreadCount',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ],
          ),
          backgroundColor: _getAppBarColor(),
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: isWeb,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: _goBack,
            tooltip: 'Back',
          ),
          actions: [
            if (_notifications.isNotEmpty)
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, color: Colors.white),
                onSelected: (value) {
                  if (value == 'mark_all_read') {
                    _markAllAsRead();
                  } else if (value == 'clear_all') {
                    _clearAll();
                  }
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(
                    value: 'mark_all_read',
                    child: Row(
                      children: [
                        Icon(Icons.done_all, size: 20),
                        SizedBox(width: 12),
                        Text('Mark all as read'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'clear_all',
                    child: Row(
                      children: [
                        Icon(Icons.delete_sweep, size: 20, color: Colors.red),
                        SizedBox(width: 12),
                        Text('Clear all', style: TextStyle(color: Colors.red)),
                      ],
                    ),
                  ),
                ],
              ),
          ],
        ),
        body: SafeArea(
          child: !_isTimezoneLoaded
              ? _safeCenteredContent(
                  const Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(color: AppTheme.primary),
                      SizedBox(height: 16),
                      Text('Loading...'),
                    ],
                  ),
                )
              : _buildBody(isDark, isWeb),
        ),
      ),
    );
  }

  // ============================================
  // BODY (shared by web + mobile)
  // ============================================

  Widget _buildBody(bool isDark, bool isWeb) {
    final list = _buildNotificationList(isDark, controller: _scrollController);

    final content = Column(
      children: [
        // Permission Card
        if (_showPermissionCard && !_hasPermission)
          PermissionCard(
            onEnable: () => _enableNotifications(action: 'notification'),
            onNotNow: _handleNotNow,
            title: _permissionManager.getPermissionCardTitle(
              action: 'notification',
            ),
            message: _permissionManager.getPermissionCardMessage(
              action: 'notification',
            ),
            compact: true,
            iconEmoji: _permissionManager.getPermissionCardIcon(
              action: 'notification',
            ),
          ),

        _buildFilterBar(isDark),

        Expanded(
          child: RefreshIndicator(
            onRefresh: _refreshNotifications,
            color: _getAppBarColor(),
            child: (isWeb && _hasScrollableList)
                ? Scrollbar(
                    controller: _scrollController,
                    thumbVisibility: true,
                    trackVisibility: true,
                    thickness: 8.0,
                    radius: const Radius.circular(10),
                    scrollbarOrientation: ScrollbarOrientation.right,
                    child: list,
                  )
                : list,
          ),
        ),
      ],
    );

    if (!isWeb) return content;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 800),
        child: content,
      ),
    );
  }

  Widget _buildFilterBar(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isDark ? Colors.grey[800]! : Colors.grey[200]!,
          ),
        ),
      ),
      child: Row(
        children: [
          _buildFilterChip('All', 'all', isDark),
          const SizedBox(width: 8),
          _buildFilterChip('Unread', 'unread', isDark),
          const SizedBox(width: 8),
          _buildFilterChip('Read', 'read', isDark),
          const Spacer(),
          if (!_isLoading &&
              !_hasError &&
              _filteredNotifications.isEmpty &&
              _selectedFilter != 'all')
            Text(
              'No results',
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white70 : Colors.grey[500],
              ),
            ),
        ],
      ),
    );
  }

  // ============================================
  // NOTIFICATION LIST
  // ============================================

  Widget _buildNotificationList(
    bool isDark, {
    required ScrollController controller,
  }) {
    if (_isLoading) {
      return _safeCenteredContent(
        const Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: AppTheme.primary),
            SizedBox(height: 16),
            Text('Loading notifications...'),
          ],
        ),
      );
    }

    if (_hasError) {
      return _safeCenteredContent(
        Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline,
              size: 64,
              color: isDark ? Colors.white70 : Colors.grey[400],
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                _errorMessage,
                style: TextStyle(
                  color: isDark ? Colors.white60 : Colors.grey[600],
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => _loadNotifications(),
              style: ElevatedButton.styleFrom(
                backgroundColor: _getAppBarColor(),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('Try Again'),
            ),
          ],
        ),
      );
    }

    if (_notifications.isEmpty) {
      return _safeCenteredContent(
        Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: _getAppBarColor().withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.notifications_none,
                size: 64,
                color: _getAppBarColor().withValues(alpha: 0.5),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              _getEmptyMessage(),
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.grey[700],
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                _getEmptySubMessage(),
                style: TextStyle(
                  fontSize: 14,
                  color: isDark ? Colors.white70 : Colors.grey[500],
                ),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      );
    }

    final items = _filteredNotifications;

    if (items.isEmpty) {
      // e.g. "Read" filter while the loaded pages are still all unread.
      if (_isLoadingMore || (_hasMore && _selectedFilter == 'read')) {
        return _safeCenteredContent(
          const CircularProgressIndicator(color: AppTheme.primary),
        );
      }
      return _safeCenteredContent(
        Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.filter_alt_off,
              size: 48,
              color: isDark ? Colors.white70 : Colors.grey[400],
            ),
            const SizedBox(height: 12),
            Text(
              _selectedFilter == 'unread'
                  ? 'No unread notifications'
                  : 'No read notifications',
              style: TextStyle(
                color: isDark ? Colors.white70 : Colors.grey[500],
              ),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      controller: controller,
      // Always scrollable so pull-to-refresh works even with few items.
      physics: const AlwaysScrollableScrollPhysics(
        parent: BouncingScrollPhysics(),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: items.length + (_isLoadingMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == items.length) {
          return const Padding(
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
          );
        }

        final notification = items[index];
        final isUnread = notification['is_read'] == false;
        final icon = _getNotificationIcon(notification);
        final iconColor = _getNotificationColor(notification);
        final timeAgo = _formatTime(notification['created_at']);
        final title = (notification['title'] ?? 'Notification').toString();
        final body = (notification['body'] ?? '').toString();

        return Dismissible(
          key: ValueKey('notification_${notification['id']}'),
          direction: DismissDirection.endToStart,
          background: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            decoration: BoxDecoration(
              color: Colors.red,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.delete, color: Colors.white),
          ),
          onDismissed: (direction) => _deleteNotification(notification),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _handleNotificationTap(notification),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: isUnread
                        ? _getAppBarColor().withValues(alpha: 0.08)
                        : (isDark ? const Color(0xFF2A2A2A) : Colors.white),
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.2 : 0.05,
                        ),
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ],
                    border: isUnread
                        ? Border.all(
                            color: _getAppBarColor().withValues(alpha: 0.3),
                            width: 1.5,
                          )
                        : null,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: iconColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(icon, color: iconColor, size: 24),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: isUnread
                                          ? FontWeight.bold
                                          : FontWeight.w500,
                                      color: isDark
                                          ? Colors.white
                                          : Colors.grey[800],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  timeAgo,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isDark
                                        ? Colors.white70
                                        : Colors.grey[500],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              body,
                              style: TextStyle(
                                fontSize: 13,
                                color: isDark
                                    ? Colors.white60
                                    : Colors.grey[600],
                                height: 1.3,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (isUnread)
                        Container(
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(top: 4, left: 8),
                          decoration: const BoxDecoration(
                            color: AppTheme.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ============================================
  // FILTER CHIP
  // ============================================

  Widget _buildFilterChip(String label, String value, bool isDark) {
    final isSelected = _selectedFilter == value;
    final appBarColor = _getAppBarColor();

    return FilterChip(
      label: Text(
        label,
        style: TextStyle(
          color: isSelected
              ? appBarColor
              : (isDark ? Colors.white60 : Colors.grey[600]),
          fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
      selected: isSelected,
      onSelected: (selected) {
        if (value == _selectedFilter) return;

        // "Unread" is filtered on the server, "All"/"Read" on the device:
        // only switching to/from "Unread" needs a new request.
        final needsReload = value == 'unread' || _selectedFilter == 'unread';

        setState(() => _selectedFilter = value);

        if (needsReload) {
          _loadNotifications();
        } else {
          _fillTries = 0;
          _maybeFill();
        }
      },
      selectedColor: appBarColor.withValues(alpha: 0.1),
      checkmarkColor: appBarColor,
      backgroundColor: isDark ? const Color(0xFF2A2A2A) : Colors.white,
      shape: StadiumBorder(
        side: BorderSide(
          color: isSelected
              ? appBarColor
              : (isDark ? Colors.grey[700]! : Colors.grey[300]!),
        ),
      ),
    );
  }
}
