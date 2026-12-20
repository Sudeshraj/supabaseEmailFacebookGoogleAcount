import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../alertBox/show_custom_alert.dart';
import '../../services/timezone_service.dart';
import '../../extensions/context_extensions.dart';
import '../../theme/app_theme.dart';

class SalonHolidaysScreen extends StatefulWidget {
  final int salonId;
  final String salonName;

  const SalonHolidaysScreen({
    super.key,
    required this.salonId,
    required this.salonName,
  });

  @override
  State<SalonHolidaysScreen> createState() => _SalonHolidaysScreenState();
}

class _SalonHolidaysScreenState extends State<SalonHolidaysScreen> {
  // ✅ Default salon timezone (DB default — NOT user timezone!)
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';

  final supabase = Supabase.instance.client;

  List<Map<String, dynamic>> _holidays = [];
  bool _isLoading = true;
  bool _isDeleting = false;
  bool _loadError = false;
  int _loadSeq = 0;
  final Set<int> _selectedForDelete = {};
  bool _isSelectMode = false;

  // ==================== ✅ TIMEZONE ====================
  // ✅ Salon timezone used ONLY for "today" reference (date-picker bounds)
  // Holiday dates themselves are timezone-agnostic (DATE column)
  String _userTimezone = '';
  String _salonTimezone = _kDefaultSalonTimezone;
  bool _isTimezoneLoaded = false;

  // ✅ Salon "today" — used for date picker bounds and past/future checks
  DateTime get _salonToday {
    final tz = _salonTimezone.isNotEmpty
        ? _salonTimezone
        : _kDefaultSalonTimezone;
    try {
      final now = TimezoneService.getNowInTimezone(tz);
      return DateTime(now.year, now.month, now.day);
    } catch (e) {
      debugPrint('❌ Error getting salon now: $e');
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
  }

  // ✅ Web Scroll Controller
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _initializeWithTimezone();
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // ==================== ✅ TIMEZONE INITIALIZATION ====================

  Future<void> _initializeWithTimezone() async {
    await TimezoneService.initialize();

    final prefs = await SharedPreferences.getInstance();

    // ✅ User timezone (for "today" reference on user's side)
    _userTimezone = prefs.getString(TimezoneService.kUserTimezone) ??
        TimezoneService.getCurrentTimezone();

    if (_userTimezone.isEmpty) {
      _userTimezone = _kDefaultSalonTimezone;
    }

    // ✅ Load salon timezone from DB
    await _loadSalonTimezone();

    if (!mounted) return;

    setState(() {
      _isTimezoneLoaded = true;
    });

    await _loadHolidays();
  }

  Future<void> _loadSalonTimezone() async {
    // ✅ Salon default fallback (NOT user timezone)
    _salonTimezone = _kDefaultSalonTimezone;

    try {
      final response = await supabase
          .from('salons')
          .select('timezone')
          .eq('id', widget.salonId)
          .maybeSingle();

      if (response != null) {
        final timezone = response['timezone'] as String?;
        if (timezone != null && timezone.isNotEmpty) {
          _salonTimezone = timezone;
        } else {
          debugPrint(
            '⚠️ Salon TZ empty → default: $_kDefaultSalonTimezone',
          );
        }
      }
    } catch (e) {
      debugPrint('❌ Error loading salon timezone: $e');
      _salonTimezone = _kDefaultSalonTimezone;
    }
  }

  // ==================== ✅ DATE HELPERS ====================
  // ✅ FIX: holiday_date is a DATE column (no timezone info).
  // Do NOT apply any timezone conversion. Simply parse the calendar date.

  /// ✅ Parse a DATE column value — returns date at 00:00 local, no TZ shift
  DateTime _parseDateOnly(String dateStr) {
    try {
      final parsed = DateTime.parse(dateStr);
      return DateTime(parsed.year, parsed.month, parsed.day);
    } catch (e) {
      debugPrint('❌ Error parsing date: $e');
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
  }

  String _formatDateForDisplay(String dateStr) {
    try {
      final date = _parseDateOnly(dateStr);
      return DateFormat('EEEE, MMM d, yyyy').format(date);
    } catch (e) {
      debugPrint('❌ Error formatting date: $e');
      return dateStr;
    }
  }

  bool _isPastHoliday(String dateStr) {
    try {
      final date = _parseDateOnly(dateStr);
      return date.isBefore(_salonToday);
    } catch (e) {
      debugPrint('❌ Error checking past holiday: $e');
      return false;
    }
  }

  // ==================== ✅ TIMEZONE DISPLAY HELPERS ====================

  String _getSalonTimezoneDisplay() {
    final tz = _salonTimezone.isNotEmpty
        ? _salonTimezone
        : _kDefaultSalonTimezone;
    return TimezoneService.getFullTimezoneDisplayFor(tz);
  }

  // ==================== LOAD HOLIDAYS ====================

  Future<void> _loadHolidays({bool showLoader = true}) async {
    if (!_isTimezoneLoaded) return;
    if (!mounted) return;

    final seq = ++_loadSeq;
    setState(() {
      if (showLoader) _isLoading = true;
      _loadError = false;
    });

    try {
      final response = await supabase
          .from('salon_holidays')
          .select()
          .eq('salon_id', widget.salonId)
          .order('holiday_date', ascending: false);

      if (!mounted || seq != _loadSeq) return;
      final list = List<Map<String, dynamic>>.from(response);
      setState(() {
        _holidays = list;
        _isLoading = false;
        // drop selections of holidays that no longer exist
        final ids = list.map((h) => h['id']).toSet();
        _selectedForDelete.removeWhere((id) => !ids.contains(id));
        if (list.isEmpty) _isSelectMode = false;
      });

      debugPrint('✅ Loaded ${_holidays.length} holidays');
    } catch (e) {
      debugPrint('❌ Error loading holidays: $e');
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _isLoading = false;
        _loadError = true;
      });
      if (_holidays.isNotEmpty) {
        _showSnackBar(
          'Could not refresh holidays. Please try again.',
          Colors.red,
        );
      }
    }
  }

  // ==================== ADD HOLIDAY ====================

  Future<void> _addHoliday() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _AddEditHolidayDialog(
        salonId: widget.salonId,
        salonTimezone: _salonTimezone,
      ),
    );

    if (result != null && result['success'] == true && mounted) {
      await _loadHolidays(showLoader: false);
      if (mounted) _showSnackBar('Holiday added successfully', Colors.green);
    }
  }

  // ==================== EDIT HOLIDAY ====================

  Future<void> _editHoliday(Map<String, dynamic> holiday) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => _AddEditHolidayDialog(
        salonId: widget.salonId,
        holidayToEdit: holiday,
        salonTimezone: _salonTimezone,
      ),
    );

    if (result != null && result['success'] == true && mounted) {
      await _loadHolidays(showLoader: false);
      if (mounted) {
        _showSnackBar('Holiday updated successfully', Colors.green);
      }
    }
  }

  // ==================== DELETE SELECTED HOLIDAYS (BATCH) ====================

  Future<void> _deleteSelectedHolidays() async {
    if (_selectedForDelete.isEmpty || _isDeleting) return;

    final confirm = await showCustomAlert(
      context: context,
      title: "Delete Holidays",
      message:
          "Are you sure you want to delete ${_selectedForDelete.length} selected holiday(s)?",
      isError: true,
      showCancelButton: true,
    );

    if (confirm != true || !mounted || _isDeleting) return;
    setState(() => _isDeleting = true);

    try {
      // ✅ Batch delete — single DB call, atomic
      await supabase
          .from('salon_holidays')
          .delete()
          .eq('salon_id', widget.salonId)
          .inFilter('id', _selectedForDelete.toList());

      if (!mounted) return;
      setState(() {
        _selectedForDelete.clear();
        _isSelectMode = false;
        _isDeleting = false;
      });
      _showSnackBar('Holidays deleted successfully', Colors.green);
      await _loadHolidays(showLoader: false);
    } catch (e) {
      debugPrint('❌ Error deleting holidays: $e');
      if (!mounted) return;
      setState(() => _isDeleting = false);
      _showSnackBar('Could not delete holidays. Please try again.', Colors.red);
    }
  }

  // ==================== DELETE SINGLE HOLIDAY ====================

  Future<void> _deleteHoliday(Map<String, dynamic> holiday) async {
    if (_isDeleting) return;

    final confirm = await showCustomAlert(
      context: context,
      title: "Delete Holiday",
      message: "Are you sure you want to delete '${holiday['name']}'?",
      isError: true,
      showCancelButton: true,
    );

    if (confirm != true || !mounted || _isDeleting) return;
    setState(() => _isDeleting = true);

    try {
      await supabase
          .from('salon_holidays')
          .delete()
          .eq('id', holiday['id'])
          .eq('salon_id', widget.salonId);

      if (!mounted) return;
      setState(() {
        _selectedForDelete.remove(holiday['id']);
        _isDeleting = false;
      });
      _showSnackBar('Holiday deleted successfully', Colors.green);
      await _loadHolidays(showLoader: false);
    } catch (e) {
      debugPrint('❌ Error deleting holiday: $e');
      if (!mounted) return;
      setState(() => _isDeleting = false);
      _showSnackBar('Could not delete holiday. Please try again.', Colors.red);
    }
  }

  // ==================== SELECTION METHODS ====================

  void _toggleSelectMode() {
    setState(() {
      _isSelectMode = !_isSelectMode;
      if (!_isSelectMode) {
        _selectedForDelete.clear();
      }
    });
  }

  void _toggleSelection(int id) {
    setState(() {
      if (_selectedForDelete.contains(id)) {
        _selectedForDelete.remove(id);
      } else {
        _selectedForDelete.add(id);
      }
    });
  }

  void _selectAll() {
    setState(() {
      _selectedForDelete.clear();
      for (var holiday in _holidays) {
        _selectedForDelete.add(holiday['id'] as int);
      }
    });
  }

  void _showSnackBar(String message, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ==================== UI BUILDERS ====================

  @override
  Widget build(BuildContext context) {
    final isWeb = context.isWeb;
    final isDark = context.isDarkMode;

    if (!_isTimezoneLoaded) {
      return Scaffold(
        backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
        appBar: AppBar(
          title: Text('Holidays - ${widget.salonName}'),
          backgroundColor: AppTheme.primary,
          foregroundColor: Colors.white,
          elevation: 0,
        ),
        body: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: CircularProgressIndicator(),
              ),
              SizedBox(height: 16),
              Text('Loading...'),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF121212) : Colors.white,
      appBar: AppBar(
        title: Text(
          'Holidays - ${widget.salonName}',
          style: const TextStyle(color: Colors.white),
        ),
        backgroundColor: AppTheme.primary,
        foregroundColor: Colors.white,
        centerTitle: isWeb,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
          tooltip: 'Back',
        ),
        actions: [
          if (!_isLoading && _holidays.isNotEmpty)
            IconButton(
              icon: Icon(
                _isSelectMode ? Icons.close : Icons.edit,
                color: Colors.white,
              ),
              onPressed: _toggleSelectMode,
              tooltip: _isSelectMode ? 'Cancel' : 'Select Items',
            ),
          if (_isSelectMode)
            IconButton(
              icon: const Icon(Icons.select_all, color: Colors.white),
              onPressed: _selectAll,
              tooltip: 'Select All',
            ),
          if (_isSelectMode && _selectedForDelete.isNotEmpty)
            IconButton(
              icon: _isDeleting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Icon(Icons.delete, color: Colors.red),
              onPressed: _isDeleting ? null : _deleteSelectedHolidays,
              tooltip: 'Delete Selected',
            ),
          IconButton(
            icon: const Icon(Icons.add, color: Colors.white),
            onPressed: _addHoliday,
            tooltip: 'Add Holiday',
          ),
        ],
      ),
      body: SafeArea(
        child: _isLoading
            ? Center(child: CircularProgressIndicator(color: AppTheme.primary))
            : (_loadError && _holidays.isEmpty)
                ? _buildLoadError()
                : _holidays.isEmpty
                ? _buildEmptyState(isWeb)
                : isWeb
                    ? _buildWebLayout()
                    : _buildMobileLayout(),
      ),
    );
  }

  /// Scrollbar + ScrollView span the FULL screen width (scrollbar sits at the
  /// far-right edge, same as the employee dashboard). The 1200px max-width
  /// centering is applied INSIDE the scroll view.
  Widget _buildWebLayout() {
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
              child: _buildContent(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileLayout() {
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      child: _buildContent(),
    );
  }

  Widget _buildContent() {
    final isDark = context.isDarkMode;
    final isWeb = context.isWeb;

    final upcomingCount = _holidays
        .where((h) => !_isPastHoliday(h['holiday_date']))
        .length;
    final pastCount = _holidays
        .where((h) => _isPastHoliday(h['holiday_date']))
        .length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ✅ Salon timezone info card
        _buildTimezoneInfoCard(isDark),
        const SizedBox(height: 16),

        // Stats
        if (isWeb)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: isDark ? Border.all(color: Colors.grey[800]!) : null,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.1),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                _buildStatCard(
                  'Total Holidays',
                  _holidays.length.toString(),
                  Icons.event,
                  AppTheme.primary,
                  isDark,
                ),
                _buildStatCard(
                  'Upcoming',
                  upcomingCount.toString(),
                  Icons.upcoming,
                  Colors.green,
                  isDark,
                ),
                _buildStatCard(
                  'Past',
                  pastCount.toString(),
                  Icons.history,
                  Colors.grey,
                  isDark,
                ),
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 0),
            child: Row(
              children: [
                _buildMobileStatCard(
                  'Total',
                  _holidays.length.toString(),
                  Icons.event,
                  AppTheme.primary,
                  isDark,
                ),
                const SizedBox(width: 8),
                _buildMobileStatCard(
                  'Upcoming',
                  upcomingCount.toString(),
                  Icons.upcoming,
                  Colors.green,
                  isDark,
                ),
                const SizedBox(width: 8),
                _buildMobileStatCard(
                  'Past',
                  pastCount.toString(),
                  Icons.history,
                  Colors.grey,
                  isDark,
                ),
              ],
            ),
          ),

        const SizedBox(height: 16),

        // Holiday list
        if (isWeb) _buildWebHolidaysList() else _buildMobileHolidaysList(),
      ],
    );
  }

  // ============================================================
  // ✅ TIMEZONE INFO CARD (Salon only — holidays are DATE-only)
  // ============================================================
  Widget _buildTimezoneInfoCard(bool isDark) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.blue.withValues(alpha: 0.15)
            : Colors.blue[50],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isDark
              ? Colors.blue.withValues(alpha: 0.3)
              : Colors.blue[200]!,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.store,
            size: 18,
            color: isDark ? Colors.blue[300] : Colors.blue[700],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Business timezone: ${_getSalonTimezoneDisplay()}',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.blue[300] : Colors.blue[700],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Holidays are calendar dates — same for all timezones',
                  style: TextStyle(
                    fontSize: 10,
                    fontStyle: FontStyle.italic,
                    color: isDark ? Colors.white60 : Colors.grey[600],
                  ),
                ),
              ],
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
    bool isDark,
  ) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : color,
              ),
            ),
            Text(
              title,
              style: TextStyle(
                fontSize: 12,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileStatCard(
    String title,
    String value,
    IconData icon,
    Color color,
    bool isDark,
  ) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 18),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : color,
              ),
            ),
            Text(
              title,
              style: TextStyle(
                fontSize: 10,
                color: isDark ? Colors.white60 : Colors.grey[600],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // WEB HOLIDAYS LIST
  // ============================================================
  Widget _buildWebHolidaysList() {
    final isDark = context.isDarkMode;

    return Column(
      children: [
        // Header
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isDark
                ? AppTheme.primary.withValues(alpha: 0.15)
                : AppTheme.primary.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              if (_isSelectMode) const SizedBox(width: 50),
              Expanded(
                flex: 2,
                child: Text(
                  'Date',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  'Holiday Name',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  'Description',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
              ),
              Expanded(
                flex: 1,
                child: Text(
                  'Recurring',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
              Expanded(
                flex: 1,
                child: Text(
                  'Actions',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 8),

        // Rows
        ..._holidays.map((holiday) {
          final isSelected = _selectedForDelete.contains(holiday['id']);
          final isPast = _isPastHoliday(holiday['holiday_date']);

          return Container(
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isSelected
                  ? Colors.red.withValues(alpha: 0.05)
                  : isPast
                      ? (isDark
                          ? Colors.grey[800]
                          : Colors.grey.withValues(alpha: 0.05))
                      : (isDark ? const Color(0xFF1E1E1E) : Colors.white),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSelected
                    ? Colors.red
                    : (isDark ? Colors.grey[700]! : Colors.grey[200]!),
                width: isSelected ? 1.5 : 1,
              ),
            ),
            child: Row(
              children: [
                if (_isSelectMode)
                  SizedBox(
                    width: 50,
                    child: Checkbox(
                      value: isSelected,
                      onChanged: (_) => _toggleSelection(holiday['id']),
                      activeColor: AppTheme.primary,
                    ),
                  ),
                Expanded(
                  flex: 2,
                  child: Text(
                    _formatDateForDisplay(holiday['holiday_date']),
                    style: TextStyle(
                      color: isPast
                          ? (isDark ? Colors.white70 : Colors.grey[600])
                          : (isDark ? Colors.white : Colors.black),
                      decoration:
                          isPast ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    holiday['name'],
                    style: TextStyle(
                      fontWeight: FontWeight.w500,
                      color: isPast
                          ? (isDark ? Colors.white70 : Colors.grey[600])
                          : (isDark ? Colors.white : Colors.black),
                    ),
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Text(
                    holiday['description'] ?? '-',
                    style: TextStyle(
                      color: isPast
                          ? (isDark ? Colors.white30 : Colors.grey[500])
                          : (isDark ? Colors.white60 : Colors.grey[700]),
                      fontSize: 13,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Expanded(
                  flex: 1,
                  child: Center(
                    child: holiday['is_recurring'] == true
                        ? Icon(
                            Icons.repeat,
                            color:
                                isDark ? Colors.orange[300] : Colors.orange,
                            size: 20,
                          )
                        : Icon(
                            Icons.event,
                            color: isDark ? Colors.white30 : Colors.grey,
                            size: 20,
                          ),
                  ),
                ),
                Expanded(
                  flex: 1,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.edit,
                          color: isDark ? Colors.blue[300] : Colors.blue,
                          size: 20,
                        ),
                        onPressed: () => _editHoliday(holiday),
                        tooltip: 'Edit',
                      ),
                      IconButton(
                        icon: Icon(
                          Icons.delete,
                          color: isDark ? Colors.red[300] : Colors.red,
                          size: 20,
                        ),
                        onPressed: () => _deleteHoliday(holiday),
                        tooltip: 'Delete',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  // ============================================================
  // MOBILE HOLIDAYS LIST
  // ============================================================
  Widget _buildMobileHolidaysList() {
    final isDark = context.isDarkMode;

    return Column(
      children: _holidays.map(
        (holiday) {
          final isPast = _isPastHoliday(holiday['holiday_date']);
          final isSelected = _selectedForDelete.contains(holiday['id']);

          return Card(
            margin: const EdgeInsets.only(bottom: 12),
            color: isDark
                ? (isSelected
                    ? Colors.red.withValues(alpha: 0.15)
                    : const Color(0xFF1E1E1E))
                : (isSelected
                    ? Colors.red.withValues(alpha: 0.05)
                    : Colors.white),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: isSelected
                  ? BorderSide(color: Colors.red, width: 1.5)
                  : BorderSide.none,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  leading: CircleAvatar(
                    backgroundColor: isPast
                        ? (isDark ? Colors.grey[700] : Colors.grey[300])
                        : AppTheme.primary.withValues(alpha: 0.1),
                    child: Icon(
                      holiday['is_recurring'] == true
                          ? Icons.repeat
                          : Icons.event,
                      color: isPast
                          ? (isDark ? Colors.white30 : Colors.grey)
                          : AppTheme.primary,
                      size: 20,
                    ),
                  ),
                  title: Text(
                    holiday['name'],
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      decoration: isPast ? TextDecoration.lineThrough : null,
                      color: isPast
                          ? (isDark ? Colors.white70 : Colors.grey[600])
                          : (isDark ? Colors.white : Colors.black),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 4),
                      Text(
                        _formatDateForDisplay(holiday['holiday_date']),
                        style: TextStyle(
                          fontSize: 12,
                          color: isPast
                              ? (isDark ? Colors.white30 : Colors.grey[500])
                              : (isDark ? Colors.white60 : Colors.grey[700]),
                        ),
                      ),
                      if (holiday['description'] != null &&
                          holiday['description'].toString().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          holiday['description'],
                          style: TextStyle(
                            fontSize: 11,
                            color: isPast
                                ? (isDark
                                    ? Colors.white30
                                    : Colors.grey[500])
                                : (isDark
                                    ? Colors.white60
                                    : Colors.grey[600]),
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.edit,
                          color: isDark ? Colors.blue[300] : Colors.blue,
                          size: 20,
                        ),
                        onPressed: () => _editHoliday(holiday),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        icon: Icon(
                          Icons.delete,
                          color: isDark ? Colors.red[300] : Colors.red,
                          size: 20,
                        ),
                        onPressed: () => _deleteHoliday(holiday),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                    ],
                  ),
                ),
                if (_isSelectMode)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? Colors.grey[800] : Colors.grey[50],
                      borderRadius: const BorderRadius.only(
                        bottomLeft: Radius.circular(12),
                        bottomRight: Radius.circular(12),
                      ),
                    ),
                    child: Row(
                      children: [
                        Checkbox(
                          value: isSelected,
                          onChanged: (_) => _toggleSelection(holiday['id']),
                          activeColor: AppTheme.primary,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                        Text(
                          'Select for deletion',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark ? Colors.white60 : Colors.black87,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ).toList(),
    );
  }

  // ============================================================
  // LOAD ERROR (with retry)
  // ============================================================
  Widget _buildLoadError() {
    final isDark = context.isDarkMode;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off,
              size: 56,
              color: isDark ? Colors.white30 : Colors.grey[400],
            ),
            const SizedBox(height: 12),
            Text(
              'Could not load holidays',
              style: TextStyle(
                fontSize: 16,
                color: isDark ? Colors.white70 : Colors.grey[700],
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _loadHolidays,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // EMPTY STATE
  // ============================================================
  Widget _buildEmptyState(bool isWeb) {
    final isDark = context.isDarkMode;

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 16,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.beach_access,
                      size: isWeb ? 72 : 56,
                      color: isDark ? Colors.white30 : Colors.grey[400],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'No holidays added yet',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 16,
                        color: isDark ? Colors.white60 : Colors.grey,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Add holidays to mark days when your business is closed',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: isDark ? Colors.white70 : Colors.grey[600],
                      ),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: _addHoliday,
                      icon: const Icon(Icons.add),
                      label: const Text('Add Holiday'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ==================== ADD/EDIT HOLIDAY DIALOG ====================

class _AddEditHolidayDialog extends StatefulWidget {
  final int salonId;
  final Map<String, dynamic>? holidayToEdit;
  final String salonTimezone;

  const _AddEditHolidayDialog({
    required this.salonId,
    this.holidayToEdit,
    required this.salonTimezone,
  });

  @override
  State<_AddEditHolidayDialog> createState() => _AddEditHolidayDialogState();
}

class _AddEditHolidayDialogState extends State<_AddEditHolidayDialog> {
  // ✅ Default timezone fallback
  static const String _kDefaultSalonTimezone = 'Asia/Colombo';

  final supabase = Supabase.instance.client;

  DateTime? _selectedLocalDate;
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  bool _isRecurring = false;
  bool _isLoading = false;
  String? _errorMessage;
  bool _isEditMode = false;
  int _editId = 0;

  @override
  void initState() {
    super.initState();
    if (widget.holidayToEdit != null) {
      _isEditMode = true;
      _loadHolidayData();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  /// ✅ Parse a DATE column value — no timezone conversion
  DateTime _parseDateOnly(String dateStr) {
    try {
      final parsed = DateTime.parse(dateStr);
      return DateTime(parsed.year, parsed.month, parsed.day);
    } catch (e) {
      debugPrint('Error parsing date: $e');
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day);
    }
  }

  /// ✅ Format a DateTime as yyyy-MM-dd for storage in DATE column
  String _formatDateForStorage(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  void _loadHolidayData() {
    final holiday = widget.holidayToEdit!;
    _editId = holiday['id'] as int;

    // ✅ Simply parse — no timezone conversion for DATE column
    _selectedLocalDate = _parseDateOnly(holiday['holiday_date'] as String);

    _nameController.text = holiday['name'] ?? '';
    _descriptionController.text = holiday['description'] ?? '';
    _isRecurring = holiday['is_recurring'] ?? false;

    debugPrint(
      '📅 Loading holiday - Stored: ${holiday['holiday_date']} → '
      'Parsed: ${DateFormat('yyyy-MM-dd').format(_selectedLocalDate!)}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isWeb = context.isWeb;

    return PopScope(
      canPop: !_isLoading,
      child: Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      child: Container(
        width: isWeb ? 500 : double.infinity,
        constraints: BoxConstraints(
          maxWidth: isWeb ? 500 : MediaQuery.of(context).size.width * 0.95,
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: const BoxDecoration(
                color: AppTheme.primary,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _isEditMode ? Icons.edit : Icons.add,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _isEditMode ? 'Edit Holiday' : 'Add Holiday',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ✅ Info banner
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.blue.withValues(alpha: 0.15)
                            : Colors.blue[50],
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.info_outline,
                            size: 16,
                            color: isDark ? Colors.blue[300] : Colors.blue,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Holiday dates are calendar dates — the same for all timezones',
                              style: TextStyle(
                                fontSize: 11,
                                color: isDark
                                    ? Colors.blue[300]
                                    : Colors.blueGrey,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    if (_errorMessage != null) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.red.withValues(alpha: 0.15)
                              : Colors.red.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark
                                ? Colors.red.withValues(alpha: 0.3)
                                : Colors.red.shade200,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              color: isDark
                                  ? Colors.red[300]
                                  : Colors.red.shade700,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  color: isDark
                                      ? Colors.red[300]
                                      : Colors.red.shade700,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],

                    const Text(
                      'Holiday Name *',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _nameController,
                      style: TextStyle(
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                      decoration: InputDecoration(
                        hintText: 'e.g., New Year, Poya Day, Special Holiday',
                        hintStyle: TextStyle(
                          color: isDark ? Colors.white70 : Colors.grey[500],
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(
                            color: isDark
                                ? Colors.grey[700]!
                                : Colors.grey[300]!,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(
                            color: isDark
                                ? Colors.grey[700]!
                                : Colors.grey[300]!,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(
                            color: AppTheme.primary,
                            width: 2,
                          ),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        fillColor: isDark
                            ? const Color(0xFF2A2A2A)
                            : Colors.white,
                        filled: true,
                      ),
                    ),
                    const SizedBox(height: 16),

                    const Text(
                      'Date *',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    GestureDetector(
                      onTap: () async {
                        // ✅ Use SALON today as reference for date picker bounds
                        final tz = widget.salonTimezone.isNotEmpty
                            ? widget.salonTimezone
                            : _kDefaultSalonTimezone;

                        DateTime today;
                        try {
                          final salonNow =
                              TimezoneService.getNowInTimezone(tz);
                          today = DateTime(
                            salonNow.year,
                            salonNow.month,
                            salonNow.day,
                          );
                        } catch (e) {
                          final now = DateTime.now();
                          today = DateTime(now.year, now.month, now.day);
                        }

                        // a holiday of a past date can still be edited: the picker
                        // must start at the saved date (never before firstDate)
                        final saved = _selectedLocalDate;
                        final first = (saved != null && saved.isBefore(today))
                            ? saved
                            : today;
                        final last = today.add(const Duration(days: 365));
                        var initial = saved ?? today;
                        if (initial.isBefore(first)) initial = first;
                        if (initial.isAfter(last)) initial = last;

                        final date = await showDatePicker(
                          context: context,
                          initialDate: initial,
                          firstDate: first,
                          lastDate: last,
                        );

                        if (date != null && mounted) {
                          setState(() {
                            _selectedLocalDate = date;
                            _errorMessage = null;
                          });
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: isDark
                                ? Colors.grey[700]!
                                : Colors.grey[300]!,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          color: isDark
                              ? const Color(0xFF2A2A2A)
                              : Colors.white,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.calendar_today,
                              size: 16,
                              color:
                                  isDark ? Colors.white60 : Colors.grey[600],
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _selectedLocalDate != null
                                    ? DateFormat(
                                        'EEEE, MMM d, yyyy',
                                      ).format(_selectedLocalDate!)
                                    : 'Select date',
                                style: TextStyle(
                                  color: _selectedLocalDate != null
                                      ? (isDark ? Colors.white : Colors.black)
                                      : (isDark
                                          ? Colors.white70
                                          : Colors.grey[500]),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    const Text(
                      'Description',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _descriptionController,
                      maxLines: 3,
                      style: TextStyle(
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Optional description',
                        hintStyle: TextStyle(
                          color: isDark ? Colors.white70 : Colors.grey[500],
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(
                            color: isDark
                                ? Colors.grey[700]!
                                : Colors.grey[300]!,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(
                            color: isDark
                                ? Colors.grey[700]!
                                : Colors.grey[300]!,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(
                            color: AppTheme.primary,
                            width: 2,
                          ),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        fillColor: isDark
                            ? const Color(0xFF2A2A2A)
                            : Colors.white,
                        filled: true,
                      ),
                    ),
                    const SizedBox(height: 16),

                    Row(
                      children: [
                        Checkbox(
                          value: _isRecurring,
                          onChanged: (value) {
                            setState(() {
                              _isRecurring = value ?? false;
                            });
                          },
                          activeColor: AppTheme.primary,
                          checkColor: Colors.white,
                        ),
                        Expanded(
                          child: Text(
                            'Recurring (repeats every year)',
                            style: TextStyle(
                              color: isDark ? Colors.white : Colors.black87,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: _isLoading ? null : () => Navigator.pop(context),
                          child: Text(
                            'Cancel',
                            style: TextStyle(
                              color: isDark
                                  ? Colors.white60
                                  : Colors.grey[600],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        ElevatedButton(
                          onPressed: _isLoading ? null : _saveHoliday,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 12,
                            ),
                          ),
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(_isEditMode ? 'Update' : 'Save'),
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
    ),
    );
  }

  Future<void> _saveHoliday() async {
    if (_nameController.text.trim().isEmpty) {
      setState(() => _errorMessage = 'Please enter a holiday name');
      return;
    }

    if (_selectedLocalDate == null) {
      setState(() => _errorMessage = 'Please select a date');
      return;
    }
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // ✅ Format as DATE string (no timezone conversion)
      final dateStr = _formatDateForStorage(_selectedLocalDate!);

      debugPrint('📅 Saving holiday - Date: $dateStr');

      final holidayData = {
        'salon_id': widget.salonId,
        'holiday_date': dateStr,
        'name': _nameController.text.trim(),
        'description': _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        'is_recurring': _isRecurring,
      };

      // ✅ duplicate-date check for both add and edit (edit ignores itself)
      var dupQuery = supabase
          .from('salon_holidays')
          .select('id')
          .eq('salon_id', widget.salonId)
          .eq('holiday_date', dateStr);
      if (_isEditMode) dupQuery = dupQuery.neq('id', _editId);
      final existing = await dupQuery.limit(1);

      if (!mounted) return;
      if (existing.isNotEmpty) {
        setState(() {
          _errorMessage = 'A holiday already exists on this date';
          _isLoading = false;
        });
        return;
      }

      if (_isEditMode) {
        final updated = await supabase
            .from('salon_holidays')
            .update(holidayData)
            .eq('id', _editId)
            .eq('salon_id', widget.salonId)
            .select('id');

        if (!mounted) return;
        if (updated.isEmpty) {
          setState(() {
            _errorMessage =
                'This holiday no longer exists. Please close and refresh.';
            _isLoading = false;
          });
          return;
        }
      } else {
        holidayData['created_by'] = supabase.auth.currentUser?.id;
        await supabase.from('salon_holidays').insert(holidayData);
      }

      if (!mounted) return;
      Navigator.pop(context, {'success': true});
    } catch (e) {
      debugPrint('❌ Error saving holiday: $e');
      if (!mounted) return;
      final msg = e.toString();
      setState(() {
        _errorMessage = (msg.contains('23505') || msg.contains('duplicate'))
            ? 'A holiday already exists on this date'
            : 'Could not save the holiday. Please try again.';
        _isLoading = false;
      });
    }
  }
}