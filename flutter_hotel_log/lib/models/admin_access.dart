class AdminUserAccount {
  final int id;
  final String username;
  final String displayName;
  final String role;
  final String createdAt;
  final bool isActive;

  const AdminUserAccount({
    required this.id,
    required this.username,
    required this.displayName,
    required this.role,
    required this.createdAt,
    required this.isActive,
  });

  factory AdminUserAccount.fromJson(Map<String, dynamic> json) =>
      AdminUserAccount(
        id: json['id'] as int,
        username: json['username'] as String,
        displayName: json['display_name'] as String,
        role: json['role'] as String,
        createdAt: json['created_at'] as String,
        isActive: json['is_active'] as bool,
      );
}

class AdminShiftAssignment {
  final int userId;
  final String username;
  final String displayName;
  final String shiftDate;
  final String? shiftPeriod;
  final String? updatedAt;

  const AdminShiftAssignment({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.shiftDate,
    required this.shiftPeriod,
    required this.updatedAt,
  });

  factory AdminShiftAssignment.fromJson(Map<String, dynamic> json) =>
      AdminShiftAssignment(
        userId: json['user_id'] as int,
        username: json['username'] as String,
        displayName: json['display_name'] as String,
        shiftDate: json['shift_date'] as String,
        shiftPeriod: json['shift_period'] as String?,
        updatedAt: json['updated_at'] as String?,
      );
}

class LogAuditEntry {
  final int id;
  final int logId;
  final String actorUsername;
  final String actorRole;
  final String action;
  final String beforeJson;
  final String? afterJson;
  final String createdAt;

  const LogAuditEntry({
    required this.id,
    required this.logId,
    required this.actorUsername,
    required this.actorRole,
    required this.action,
    required this.beforeJson,
    required this.afterJson,
    required this.createdAt,
  });

  factory LogAuditEntry.fromJson(Map<String, dynamic> json) => LogAuditEntry(
        id: json['id'] as int,
        logId: json['log_id'] as int,
        actorUsername: json['actor_username'] as String,
        actorRole: json['actor_role'] as String,
        action: json['action'] as String,
        beforeJson: json['before_json'] as String,
        afterJson: json['after_json'] as String?,
        createdAt: json['created_at'] as String,
      );
}
