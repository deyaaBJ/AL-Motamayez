import 'package:flutter/material.dart';

/// صفحة/حوار تحديث التطبيق - تصميم منظم مع أيقونة
class UpdateDialog extends StatelessWidget {
  final String currentVersion;
  final String newVersion;

  const UpdateDialog({
    super.key,
    required this.currentVersion,
    required this.newVersion,
  });

  /// دالة مساعدة لاستدعاء الحوار من أي مكان
  /// بترجع true إذا ضغط المستخدم "تحديث الآن"، false إذا "لاحقاً"
  static Future<bool?> show(
    BuildContext context, {
    required String currentVersion,
    required String newVersion,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder:
          (dialogContext) => UpdateDialog(
            currentVersion: currentVersion,
            newVersion: newVersion,
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // الأيقونة
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.primary.withOpacity(0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.system_update_alt_rounded,
                    size: 38,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 16),

                // العنوان
                const Text(
                  'تحديث جديد متوفر',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),

                // الوصف
                Text(
                  'يوجد إصدار أحدث للتطبيق، حدّث الآن للاستفادة من آخر المزايا والتحسينات.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: Colors.grey.shade600,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 18),

                // جدول النسخ
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    vertical: 10,
                    horizontal: 14,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      _VersionRow(
                        label: 'الإصدار الحالي',
                        value: currentVersion,
                      ),
                      const SizedBox(height: 6),
                      _VersionRow(
                        label: 'الإصدار الجديد',
                        value: newVersion,
                        highlight: true,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),

                // الأزرار
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () => Navigator.of(context).pop(false),
                        child: const Text('لاحقاً'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () => Navigator.of(context).pop(true),
                        child: const Text('تحديث الآن'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VersionRow extends StatelessWidget {
  final String label;
  final String value;
  final bool highlight;

  const _VersionRow({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color:
                highlight
                    ? Theme.of(context).colorScheme.primary
                    : Colors.black87,
          ),
        ),
      ],
    );
  }
}
