import 'dart:convert';

const cvExperiencePrefix = 'JIGGO_EXP_V1:';

String _safe(String value) => value
    .replaceAllMapped(
      RegExp(r'([\\`*_{}\[\]<>#+!|])'),
      (match) => '\\${match[0]}',
    )
    .replaceAll('\r', '');

Map<String, String>? readCvExperience(String entry) {
  if (!entry.startsWith(cvExperiencePrefix)) return null;
  try {
    final row = Map<String, String>.from(
      jsonDecode(entry.substring(cvExperiencePrefix.length)) as Map,
    );
    if (row.keys.any(
          (key) => ![
            'title',
            'company',
            'duration',
            'description',
            'location',
            'start',
            'end',
          ].contains(key),
        ) ||
        row.values.any((value) => value.length > 500)) {
      return null;
    }
    return row;
  } catch (_) {
    return null;
  }
}

String cvExperienceSummary(String entry) {
  final row = readCvExperience(entry);
  if (row == null) return entry;
  return [
    row['title'] ?? '',
    row['company'] ?? '',
    row['location'] ?? '',
    _experiencePeriod(row),
  ].where((value) => value.isNotEmpty).join(' · ');
}

String _experiencePeriod(Map<String, String> row) {
  final dates = [
    row['start'],
    row['end'],
  ].whereType<String>().where((value) => value.isNotEmpty).join(' – ');
  return dates.isEmpty ? row['duration'] ?? '' : dates;
}

String cvExperienceMarkdown(List<String> entries) => entries
    .map((entry) {
      final row = readCvExperience(entry);
      if (row == null) return '- ${_safe(entry)}';
      return [
        '### ${_safe(row['title'] ?? '')}',
        [
          row['company'] ?? '',
          row['location'] ?? '',
          _experiencePeriod(row),
        ].where((value) => value.isNotEmpty).map(_safe).join(' · '),
        if ((row['description'] ?? '').isNotEmpty) _safe(row['description']!),
      ].where((value) => value.isNotEmpty).join('\n\n');
    })
    .join('\n\n');
