typedef CareJson = Map<String, dynamic>;
CareJson careMap(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<CareJson> careList(dynamic v) => v is List ? v.whereType<Map>().map(careMap).toList() : <CareJson>[];
String careText(dynamic v) => v?.toString() ?? '';
List<String> carePhotos(dynamic v) => v is List ? v.whereType<String>().where((s) => Uri.tryParse(s)?.scheme == 'https').toList() : <String>[];
String careStatus(dynamic v) {
  switch (careText(v)) {
    case 'COMPLETED': return 'Completed';
    case 'NOT_APPLICABLE': return 'Not required';
    case 'NOT_ACTIVE': return 'Not currently active';
    case 'RESCHEDULED': return 'Rescheduled';
    case 'IN_PROGRESS': case 'PARTIALLY_COMPLETED': return 'In progress';
    case 'UPCOMING': return 'Upcoming';
    case 'PENDING': case 'NOT_COMPLETED': return 'Pending';
    default: return 'Status unavailable';
  }
}
