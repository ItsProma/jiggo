import 'dart:convert';

const cvProjectsPrefix = 'JIGGO_PROJECTS_V1:';

List<Map<String, String>> readCvProjects(String value) {
  if (!value.startsWith(cvProjectsPrefix)) return const [];
  try {
    final rows = (jsonDecode(value.substring(cvProjectsPrefix.length)) as List)
        .map((row) => Map<String, String>.from(row as Map))
        .toList();
    if (rows.length > 10 ||
        rows.any(
          (row) =>
              row.keys.any(
                (key) => !['name', 'description', 'link'].contains(key),
              ) ||
              row.values.any((text) => text.length > 1000),
        )) {
      return const [];
    }
    return rows;
  } catch (_) {
    return const [];
  }
}

String cvProjectsMarkdown(String value) {
  final rows = readCvProjects(value);
  String safe(String text) => text
      .replaceAllMapped(RegExp(r'([\\`*_{}\[\]<>#+!|])'), (m) => '\\${m[0]}')
      .replaceAll('\r', '');
  return rows
      .map(
        (row) => [
          if ((row['name'] ?? '').isNotEmpty) '### ${safe(row['name']!)}',
          if ((row['description'] ?? '').isNotEmpty) safe(row['description']!),
          if ((row['link'] ?? '').isNotEmpty) safe(row['link']!),
        ].where((line) => line.isNotEmpty).join('\n\n'),
      )
      .join('\n\n');
}
