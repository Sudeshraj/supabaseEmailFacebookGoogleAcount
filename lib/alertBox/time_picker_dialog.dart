import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';
import 'package:flutter_application_1/theme/app_theme.dart';

// ==================== ENHANCED TIME PICKER ====================
class EnhancedTimePicker extends StatefulWidget {
  final TimeOfDay? initialTime;
  final ValueChanged<TimeOfDay> onTimeSelected;

  const EnhancedTimePicker({
    super.key,
    required this.initialTime,
    required this.onTimeSelected,
  });

  @override
  State<EnhancedTimePicker> createState() => _EnhancedTimePickerState();
}

class _EnhancedTimePickerState extends State<EnhancedTimePicker> {
  static const List<int> hours12 = [12, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
  static final List<int> minutes = List.generate(60, (i) => i);
  static const List<String> periods = ['AM', 'PM'];

  late int _hour; // 1 - 12
  late int _minute; // 0 - 59
  late String _period;

  late final FixedExtentScrollController _hourWheel;
  late final FixedExtentScrollController _minuteWheel;
  late final FixedExtentScrollController _periodWheel;

  final _hourText = TextEditingController();
  final _minuteText = TextEditingController();
  final _hourFocus = FocusNode();
  final _minuteFocus = FocusNode();
  final _periodFocus = FocusNode();

  // true while the code itself moves a wheel
  bool _syncing = false;
  double _scrollSum = 0;

  @override
  void initState() {
    super.initState();
    final time = widget.initialTime ?? TimeOfDay.now();
    _hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
    _minute = time.minute;
    _period = time.hour >= 12 ? 'PM' : 'AM';

    // the wheels start at the selected value
    _hourWheel = FixedExtentScrollController(
      initialItem: hours12.indexOf(_hour),
    );
    _minuteWheel = FixedExtentScrollController(initialItem: _minute);
    _periodWheel = FixedExtentScrollController(
      initialItem: periods.indexOf(_period),
    );

    _hourText.text = _pad(_hour);
    _minuteText.text = _pad(_minute);

    _hourFocus.addListener(() => _onFocus(_hourFocus, _hourText, () => _hour));
    _minuteFocus.addListener(
      () => _onFocus(_minuteFocus, _minuteText, () => _minute),
    );
    _periodFocus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _hourWheel.dispose();
    _minuteWheel.dispose();
    _periodWheel.dispose();
    _hourText.dispose();
    _minuteText.dispose();
    _hourFocus.dispose();
    _minuteFocus.dispose();
    _periodFocus.dispose();
    super.dispose();
  }

  String _pad(int v) => v.toString().padLeft(2, '0');

  void _selectAll(TextEditingController c) {
    c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
  }

  void _onFocus(
    FocusNode node,
    TextEditingController c,
    int Function() value,
  ) {
    if (node.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && node.hasFocus) _selectAll(c);
      });
    } else {
      c.text = _pad(value());
    }
  }

  // shortest move to the wanted item
  void _moveWheel(FixedExtentScrollController wheel, int index, int length) {
    if (!wheel.hasClients) return;
    final current = wheel.selectedItem;
    var diff = (index - current) % length;
    if (diff > length / 2) diff -= length;
    _syncing = true;
    wheel.jumpToItem(current + diff);
    _syncing = false;
  }

  void _setHour(int v, {bool typed = false}) {
    setState(() => _hour = v);
    if (!typed) {
      _hourText.text = _pad(v);
      if (_hourFocus.hasFocus) _selectAll(_hourText);
    }
    _moveWheel(_hourWheel, hours12.indexOf(v), 12);
  }

  void _setMinute(int v, {bool typed = false}) {
    setState(() => _minute = v);
    if (!typed) {
      _minuteText.text = _pad(v);
      if (_minuteFocus.hasFocus) _selectAll(_minuteText);
    }
    _moveWheel(_minuteWheel, v, 60);
  }

  void _setPeriod(String v) {
    setState(() => _period = v);
    if (!_periodWheel.hasClients) return;
    _syncing = true;
    _periodWheel.jumpToItem(periods.indexOf(v));
    _syncing = false;
  }

  void _togglePeriod() => _setPeriod(_period == 'AM' ? 'PM' : 'AM');

  // ---------- Keyboard ----------
  KeyEventResult _onKey(
    KeyEvent event, {
    required VoidCallback up,
    required VoidCallback down,
    FocusNode? left,
    FocusNode? right,
  }) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowUp) {
      up();
    } else if (key == LogicalKeyboardKey.arrowDown) {
      down();
    } else if (key == LogicalKeyboardKey.arrowLeft && left != null) {
      left.requestFocus();
    } else if (key == LogicalKeyboardKey.arrowRight && right != null) {
      right.requestFocus();
    } else if (key == LogicalKeyboardKey.keyA) {
      _setPeriod('AM');
    } else if (key == LogicalKeyboardKey.keyP) {
      _setPeriod('PM');
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _confirmTime() {
    final hour24 = (_hour % 12) + (_period == 'PM' ? 12 : 0);
    final selectedTime = TimeOfDay(hour: hour24, minute: _minute);
    widget.onTimeSelected(selectedTime);
    Navigator.of(context).pop(selectedTime);
  }

  void _cancelTime() => Navigator.of(context).pop();

  // ---------- Typeable number box ----------
  Widget _numberBox({
    required TextEditingController controller,
    required FocusNode focusNode,
    required int max,
    required ValueChanged<String> onChanged,
    required KeyEventResult Function(KeyEvent) onKey,
    bool autofocus = false,
  }) {
    return SizedBox(
      width: 76,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => onKey(event),
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          autofocus: autofocus,
          textAlign: TextAlign.center,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(2),
            TextInputFormatter.withFunction((oldValue, newValue) {
              final n = int.tryParse(newValue.text);
              return n != null && n > max ? oldValue : newValue;
            }),
          ],
          onTap: () => _selectAll(controller),
          onChanged: onChanged,
          onSubmitted: (_) => _confirmTime(),
          style: const TextStyle(
            fontSize: 44,
            fontWeight: FontWeight.bold,
            color: AppTheme.primary,
          ),
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 4),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: Colors.transparent),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(color: AppTheme.primary, width: 2),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final isMobile = context.isMobile;
    final screenHeight = MediaQuery.of(context).size.height;
    // auto focus only on computers (no keyboard popup on phones)
    final isComputer =
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux;

    return Dialog(
      backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: isMobile ? double.infinity : 320,
          maxHeight: screenHeight * 0.85,
        ),
        // the whole body scrolls, so it never overflows on small screens
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Select Time',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _numberBox(
                        controller: _hourText,
                        focusNode: _hourFocus,
                        max: 12,
                        autofocus: isComputer,
                        onChanged: (text) {
                          final n = int.tryParse(text);
                          if (n == null || n == 0) return;
                          _setHour(n, typed: true);
                          // no second digit possible: go to minutes
                          if (text.length == 2 || n > 1) {
                            _minuteFocus.requestFocus();
                          }
                        },
                        onKey: (e) => _onKey(
                          e,
                          up: () => _setHour(_hour % 12 + 1),
                          down: () => _setHour((_hour + 10) % 12 + 1),
                          right: _minuteFocus,
                        ),
                      ),
                      const Text(
                        ':',
                        style: TextStyle(
                          fontSize: 44,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.primary,
                        ),
                      ),
                      _numberBox(
                        controller: _minuteText,
                        focusNode: _minuteFocus,
                        max: 59,
                        onChanged: (text) {
                          final n = int.tryParse(text);
                          if (n != null) _setMinute(n, typed: true);
                        },
                        onKey: (e) => _onKey(
                          e,
                          up: () => _setMinute((_minute + 1) % 60),
                          down: () => _setMinute((_minute + 59) % 60),
                          left: _hourFocus,
                          right: _periodFocus,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Focus(
                        focusNode: _periodFocus,
                        onKeyEvent: (_, e) => _onKey(
                          e,
                          up: _togglePeriod,
                          down: _togglePeriod,
                          left: _minuteFocus,
                        ),
                        child: GestureDetector(
                          onTap: () {
                            _periodFocus.requestFocus();
                            _togglePeriod();
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.grey[800]
                                  : Colors.grey[200],
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                width: 2,
                                color: _periodFocus.hasFocus
                                    ? AppTheme.primary
                                    : Colors.transparent,
                              ),
                            ),
                            child: Text(
                              _period,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Colors.white : Colors.black87,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  _buildScrollPicker<int>(
                    title: 'HOUR',
                    items: hours12,
                    selectedValue: _hour,
                    wheel: _hourWheel,
                    loop: true,
                    onChanged: _setHour,
                  ),
                  const SizedBox(width: 12),
                  _buildScrollPicker<int>(
                    title: 'MINUTE',
                    items: minutes,
                    selectedValue: _minute,
                    wheel: _minuteWheel,
                    loop: true,
                    onChanged: _setMinute,
                  ),
                  const SizedBox(width: 12),
                  _buildScrollPicker<String>(
                    title: 'PERIOD',
                    items: periods,
                    selectedValue: _period,
                    wheel: _periodWheel,
                    loop: false,
                    onChanged: _setPeriod,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: _cancelTime,
                      style: TextButton.styleFrom(
                        foregroundColor: isDark ? Colors.white60 : Colors.grey,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        'Cancel',
                        style: TextStyle(fontSize: 16),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _confirmTime,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text(
                        'OK',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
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

  Widget _buildScrollPicker<T>({
    required String title,
    required List<T> items,
    required T selectedValue,
    required FixedExtentScrollController wheel,
    required bool loop,
    required ValueChanged<T> onChanged,
  }) {
    final isDark = context.isDarkMode;

    // one mouse wheel notch = exactly one number
    void onPointerSignal(PointerSignalEvent event) {
      if (event is! PointerScrollEvent) return;
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        _scrollSum += event.scrollDelta.dy;
        if (_scrollSum.abs() < 40) return; // small touchpad movements
        final step = _scrollSum > 0 ? 1 : -1;
        _scrollSum = 0;
        var target = wheel.selectedItem + step;
        if (!loop) target = target.clamp(0, items.length - 1);
        wheel.jumpToItem(target);
      });
    }

    final children = [
      for (final item in items)
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: onPointerSignal,
          child: Center(
            child: Text(
              item.toString(),
              style: TextStyle(
                fontSize: 20,
                fontWeight: item == selectedValue
                    ? FontWeight.bold
                    : FontWeight.normal,
                color: item == selectedValue
                    ? AppTheme.primary
                    : (isDark ? Colors.white70 : Colors.grey[800]),
              ),
            ),
          ),
        ),
    ];

    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12,
              color: isDark ? Colors.white60 : Colors.grey,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            height: 150,
            decoration: BoxDecoration(
              border: Border.all(
                color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            // also allow dragging with a mouse (web / desktop)
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: PointerDeviceKind.values.toSet(),
                scrollbars: false,
              ),
              child: ListWheelScrollView.useDelegate(
                controller: wheel,
                itemExtent: 40,
                // always stops exactly on a number
                physics: const FixedExtentScrollPhysics(),
                onSelectedItemChanged: (index) {
                  if (!_syncing) onChanged(items[index % items.length]);
                },
                childDelegate: loop
                    ? ListWheelChildLoopingListDelegate(children: children)
                    : ListWheelChildListDelegate(children: children),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ==================== TIME PICKER FIELD ====================
class TimePickerField extends StatefulWidget {
  final String label;
  final TimeOfDay? initialTime;
  final ValueChanged<TimeOfDay> onTimeSelected;
  final bool isRequired;

  const TimePickerField({
    super.key,
    required this.label,
    this.initialTime,
    required this.onTimeSelected,
    this.isRequired = true,
  });

  @override
  State<TimePickerField> createState() => _TimePickerFieldState();
}

class _TimePickerFieldState extends State<TimePickerField> {
  TimeOfDay? _selectedTime;

  @override
  void initState() {
    super.initState();
    _selectedTime = widget.initialTime;
  }

  String _formatTimeForDisplay(TimeOfDay time) {
    final hour = time.hour == 0
        ? 12
        : (time.hour > 12 ? time.hour - 12 : time.hour);
    final minute = time.minute.toString().padLeft(2, '0');
    final period = time.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  Future<void> _showTimePicker() async {
    final result = await showDialog<TimeOfDay>(
      context: context,
      builder: (context) => EnhancedTimePicker(
        initialTime: _selectedTime,
        onTimeSelected: (time) {},
      ),
    );

    if (result != null && mounted) {
      setState(() => _selectedTime = result);
      widget.onTimeSelected(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final accentColor = AppTheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            text: widget.label,
            children: [
              if (widget.isRequired)
                const TextSpan(
                  text: ' *',
                  style: TextStyle(color: Colors.red),
                ),
            ],
          ),
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white70 : Colors.grey[700],
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onTap: _showTimePicker,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              border: Border.all(
                color: isDark ? Colors.grey[700]! : Colors.grey[300]!,
                width: 1,
              ),
              borderRadius: BorderRadius.circular(12),
              color: isDark ? const Color(0xFF2A2A2A) : Colors.white,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.access_time,
                  size: 20,
                  color: _selectedTime != null ? accentColor : Colors.grey[400],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _selectedTime != null
                        ? _formatTimeForDisplay(_selectedTime!)
                        : 'Select time',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: _selectedTime != null
                          ? (isDark ? Colors.white : Colors.black)
                          : (isDark ? Colors.white70 : Colors.grey[500]),
                    ),
                  ),
                ),
                Icon(
                  Icons.arrow_drop_down,
                  color: isDark ? Colors.white70 : Colors.grey,
                  size: 24,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}