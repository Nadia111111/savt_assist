// lib/models/shu_model.dart
class ShuModel {
  final String id;
  final String type;
  final String objectNumber;
  String customName;
  String comment;
  final String? stationType;
  final String? purpose;
  final String moderationStatus;
  int unreadMessages;
  final DateTime addedDate;

  ShuModel({
    required this.id,
    required this.type,
    required this.objectNumber,
    this.customName = '',
    this.comment = '',
    this.stationType,
    this.purpose,
    required this.moderationStatus,
    this.unreadMessages = 0,
    required this.addedDate,
  });
}
