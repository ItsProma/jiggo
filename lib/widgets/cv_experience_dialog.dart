import 'dart:convert';

import 'package:flutter/material.dart';

import '../services/app_strings.dart';
import '../services/cv_experience.dart';

class CvExperienceDialog extends StatefulWidget {
  final String language;
  final Map<String, String>? initial;
  const CvExperienceDialog({super.key, required this.language, this.initial});

  @override
  State<CvExperienceDialog> createState() => _CvExperienceDialogState();
}

class _CvExperienceDialogState extends State<CvExperienceDialog> {
  final title = TextEditingController();
  final company = TextEditingController();
  final location = TextEditingController();
  final start = TextEditingController();
  final end = TextEditingController();
  final duration = TextEditingController();
  final description = TextEditingController();
  final form = GlobalKey<FormState>();
  bool tooLong = false;

  String tr(String value) =>
      AppStrings.text(value, widget.language == 'Bangla' ? 'bn' : 'en');

  @override
  void initState() {
    super.initState();
    final row = widget.initial;
    if (row == null) return;
    title.text = row['title'] ?? '';
    company.text = row['company'] ?? '';
    duration.text = row['duration'] ?? '';
    location.text = row['location'] ?? '';
    start.text = row['start'] ?? '';
    end.text = row['end'] ?? '';
    description.text = row['description'] ?? '';
  }

  @override
  void dispose() {
    title.dispose();
    company.dispose();
    duration.dispose();
    description.dispose();
    location.dispose();
    start.dispose();
    end.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(tr('Add experience')),
    content: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final field in [
            (title, 'Job title', 120, true),
            (company, 'Company name', 120, true),
            (location, 'Location', 100, false),
            (start, 'Start date', 32, false),
            (end, 'End date or Present', 32, false),
            if (widget.initial?['duration']?.isNotEmpty == true)
              (duration, 'Employment duration', 120, false),
          ])
            TextFormField(
              controller: field.$1,
              maxLength: field.$3,
              decoration: InputDecoration(
                labelText: field.$4
                    ? '${tr(field.$2)} *'
                    : '${tr(field.$2)} · ${tr('Optional')}',
              ),
              validator: field.$4
                  ? (value) => value!.trim().isEmpty
                        ? tr('This field is required.')
                        : null
                  : null,
            ),
          TextFormField(
            controller: description,
            maxLength: 500,
            minLines: 3,
            maxLines: 5,
            decoration: InputDecoration(
              labelText:
                  '${tr('Responsibilities / Achievements')} · ${tr('Optional')}',
            ),
          ),
          if (tooLong) Text(tr('Shorten this entry.')),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (!form.currentState!.validate()) return;
          final entry =
              cvExperiencePrefix +
              jsonEncode({
                'title': title.text.trim(),
                'company': company.text.trim(),
                if (location.text.trim().isNotEmpty)
                  'location': location.text.trim(),
                if (start.text.trim().isNotEmpty) 'start': start.text.trim(),
                if (end.text.trim().isNotEmpty) 'end': end.text.trim(),
                if (start.text.trim().isEmpty && end.text.trim().isEmpty)
                  'duration': duration.text.trim(),
                'description': description.text.trim(),
              });
          if (entry.length > 1200) {
            setState(() => tooLong = true);
            return;
          }
          Navigator.pop(context, entry);
        },
        child: Text(tr('Save')),
      ),
    ],
  );
}
