// lib/models/project.dart
class Project {
  final int projectId;
  final String name;
  final int cabinetCount;
  final bool isPinned;
  final bool isPrimary;
  final String warrantyStatus;

  String get displayName => name;

  Project({
    required this.projectId,
    required this.name,
    required this.cabinetCount,
    this.isPinned = false,
    this.isPrimary = false,
    this.warrantyStatus = 'none',
  });

  Project copyWith({
    bool? isPinned,
    bool? isPrimary,
    String? warrantyStatus,
  }) {
    return Project(
      projectId: projectId,
      name: name,
      cabinetCount: cabinetCount,
      isPinned: isPinned ?? this.isPinned,
      isPrimary: isPrimary ?? this.isPrimary,
      warrantyStatus: warrantyStatus ?? this.warrantyStatus,
    );
  }

  factory Project.fromJson(Map<String, dynamic> json) {
    final id = json['project_id'] ?? json['id'];
    final rawCount = json['cabinet_count'] ?? json['cabinetCount'];
    final parsedCount = rawCount is int
        ? rawCount
        : int.tryParse(rawCount?.toString() ?? '') ?? 0;
    return Project(
      projectId: id is int ? id : int.tryParse(id.toString()) ?? 0,
      name: json['name']?.toString() ?? 'Без названия',
      cabinetCount: parsedCount,
      isPinned: json['is_pinned'] == true,
      isPrimary: json['is_primary'] == true,
      warrantyStatus:
          (json['warranty_status'] ?? json['warrantyStatus'] ?? 'none')
              .toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'project_id': projectId,
      'name': name,
      'cabinet_count': cabinetCount,
      'is_pinned': isPinned,
      'is_primary': isPrimary,
      'warranty_status': warrantyStatus,
    };
  }
}

class ProjectDetails {
  final int projectId;
  final String name;
  final List<ProjectCabinetInfo> cabinets;
  final String warrantyStatus;
  final String? warrantyStartsAt;
  final String? warrantyEndsAt;

  ProjectDetails({
    required this.projectId,
    required this.name,
    required this.cabinets,
    this.warrantyStatus = 'none',
    this.warrantyStartsAt,
    this.warrantyEndsAt,
  });

  ProjectDetails copyWith({
    int? projectId,
    String? name,
    List<ProjectCabinetInfo>? cabinets,
    String? warrantyStatus,
    String? warrantyStartsAt,
    String? warrantyEndsAt,
  }) {
    return ProjectDetails(
      projectId: projectId ?? this.projectId,
      name: name ?? this.name,
      cabinets: cabinets ?? this.cabinets,
      warrantyStatus: warrantyStatus ?? this.warrantyStatus,
      warrantyStartsAt: warrantyStartsAt ?? this.warrantyStartsAt,
      warrantyEndsAt: warrantyEndsAt ?? this.warrantyEndsAt,
    );
  }

  factory ProjectDetails.fromJson(Map<String, dynamic> json) {
    final id = json['project_id'] ?? json['id'];
    final cabsList = json['cabinets'] as List<dynamic>? ?? [];
    return ProjectDetails(
      projectId: id is int ? id : int.tryParse(id.toString()) ?? 0,
      name: json['name']?.toString() ?? '',
      cabinets: cabsList.map((c) => ProjectCabinetInfo.fromJson(c)).toList(),
      warrantyStatus:
          (json['warranty_status'] ?? json['warrantyStatus'] ?? 'none')
              .toString(),
      warrantyStartsAt:
          (json['warranty_starts_at'] ?? json['warrantyStartsAt'])?.toString(),
      warrantyEndsAt:
          (json['warranty_ends_at'] ?? json['warrantyEndsAt'])?.toString(),
    );
  }
}

class ProjectCabinetInfo {
  final int id;
  final String type;
  final String objectNumber;
  final String? adminInternalName;
  final bool isPinned;

  ProjectCabinetInfo({
    required this.id,
    required this.type,
    required this.objectNumber,
    this.adminInternalName,
    this.isPinned = false,
  });

  ProjectCabinetInfo copyWith({
    int? id,
    String? type,
    String? objectNumber,
    String? adminInternalName,
    bool? isPinned,
  }) {
    return ProjectCabinetInfo(
      id: id ?? this.id,
      type: type ?? this.type,
      objectNumber: objectNumber ?? this.objectNumber,
      adminInternalName: adminInternalName ?? this.adminInternalName,
      isPinned: isPinned ?? this.isPinned,
    );
  }

  factory ProjectCabinetInfo.fromJson(Map<String, dynamic> json) {
    final cabId = json['id'] ?? json['cabinet_id'];
    return ProjectCabinetInfo(
      id: cabId is int ? cabId : int.tryParse(cabId.toString()) ?? 0,
      type: json['type'] ?? json['cabinet_type'] ?? 'Неизвестно',
      objectNumber: json['object_number'] ?? json['objectNumber'] ?? '',
      adminInternalName: json['admin_internal_name'] ?? json['adminInternalName'],
      isPinned: json['is_pinned'] == true || json['isPinned'] == true,
    );
  }
}
