import 'package:flutter/material.dart' hide DateUtils;
import 'package:motamayez/utils/date_utils.dart';

class MainScreenHeader extends StatelessWidget {
  final String userName;
  final String? activationLabel;
  final Color indicatorColor;

  const MainScreenHeader({
    super.key,
    required this.userName,
    required this.activationLabel,
    this.indicatorColor = const Color(0xFF7C3AED),
  });

  @override
  Widget build(BuildContext context) {
    final hasLabel = activationLabel?.trim().isNotEmpty == true;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            // ignore: deprecated_member_use
            color: const Color(0xFF7C3AED).withOpacity(0.15),
            width: 1,
          ),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'مرحبًا، $userName',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1E1B4B),
                    ),
                  ),
                  Text(
                    DateUtils.getCurrentDate(),
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade600,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ],
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(30),
              boxShadow: [
                BoxShadow(
                  // ignore: deprecated_member_use
                  color: Colors.black.withOpacity(0.03),
                  blurRadius: 15,
                  offset: const Offset(0, 3),
                ),
              ],
              border: Border.all(
                // ignore: deprecated_member_use
                color: const Color(0xFF7C3AED).withOpacity(0.2),
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: indicatorColor,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                if (hasLabel) ...[
                  const SizedBox(width: 8),
                  Text(
                    activationLabel!.trim(),
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF4C1D95),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
