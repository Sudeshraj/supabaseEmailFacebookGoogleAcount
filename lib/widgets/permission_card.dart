import 'package:flutter/material.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/extensions/context_extensions.dart';

/// Compact, single-row permission banner (mobile + web friendly).
/// Layout: [icon] [title + short message] [Enable] [x]
class PermissionCard extends StatelessWidget {
  final VoidCallback onEnable;
  final VoidCallback onNotNow;
  final String title;
  final String message;
  final bool compact;
  final String? iconEmoji;
  final Color? accentColor;

  /// Shows a small spinner on the Enable button while the browser /
  /// system permission prompt is open.
  final bool isLoading;

  const PermissionCard({
    super.key,
    required this.onEnable,
    required this.onNotNow,
    required this.title,
    required this.message,
    this.compact = false,
    this.iconEmoji,
    this.accentColor,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDarkMode;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 600;
    final isNarrow = width < 360;

    final color = accentColor ?? AppTheme.primary;
    final icon = iconEmoji ?? '🔔';

    final textColor = isDark ? Colors.white : Colors.grey[900]!;
    final secondaryTextColor = isDark ? Colors.white70 : Colors.grey[600]!;
    final closeColor = isDark ? Colors.white54 : Colors.grey[500]!;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Container(
          width: double.infinity,
          margin: EdgeInsets.symmetric(
            horizontal: isWide ? 16 : 12,
            vertical: 8,
          ),
          padding: EdgeInsets.fromLTRB(
            isNarrow ? 8 : 12,
            10,
            isNarrow ? 4 : 6,
            10,
          ),
          decoration: BoxDecoration(
            color: isDark
                ? color.withValues(alpha: 0.12)
                : color.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: color.withValues(alpha: isDark ? 0.35 : 0.22),
            ),
          ),
          child: Row(
            children: [
              // Icon
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: isDark ? 0.25 : 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Center(
                  child: Text(icon, style: const TextStyle(fontSize: 18)),
                ),
              ),
              SizedBox(width: isNarrow ? 8 : 10),

              // Title + message
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: textColor,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      message,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: secondaryTextColor,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Enable button
              SizedBox(
                height: 36,
                child: ElevatedButton(
                  onPressed: isLoading ? null : onEnable,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: color,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: color.withValues(alpha: 0.6),
                    disabledForegroundColor: Colors.white,
                    elevation: 0,
                    minimumSize: const Size(64, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: isLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Enable'),
                ),
              ),

              // Close button
              Tooltip(
                message: 'Not now',
                child: InkResponse(
                  onTap: onNotNow,
                  radius: 20,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Icon(Icons.close, size: 18, color: closeColor),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}