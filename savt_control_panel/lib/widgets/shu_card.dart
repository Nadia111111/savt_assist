import 'package:flutter/material.dart';
import '../theme/app_spacing.dart';
import 'atoms/app_card.dart';

class ShuCard extends StatelessWidget {
  final String type;
  final String objectNumber;
  final int unreadMessages;
  final VoidCallback onTap;

  const ShuCard({
    super.key,
    required this.type,
    required this.objectNumber,
    required this.unreadMessages,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      onTap: onTap,
      padding: const EdgeInsets.all(20),
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  type,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1F2937),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  objectNumber,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ],
            ),
          ),
          Row(
            children: [
              if (unreadMessages > 0)
                Stack(
                  children: [
                    const Icon(
                      Icons.chat_bubble_outline,
                      color: Color(0xFF054582),
                      size: 20,
                    ),
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          color: Color(0xFF991B1B),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                ),
              const SizedBox(width: 8),
              Icon(
                Icons.more_vert,
                color: Colors.grey.shade400,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
