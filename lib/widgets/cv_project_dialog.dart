import 'package:flutter/material.dart';

import '../services/app_strings.dart';

class CvProjectDialog extends StatefulWidget {
  final String language;
  final Map<String, String>? initial;
  const CvProjectDialog({super.key, required this.language, this.initial});

  @override
  State<CvProjectDialog> createState() => _CvProjectDialogState();
}

class _CvProjectDialogState extends State<CvProjectDialog> {
  final name = TextEditingController();
  final description = TextEditingController();
  final link = TextEditingController();
  final form = GlobalKey<FormState>();
  String tr(String value) =>
      AppStrings.text(value, widget.language == 'Bangla' ? 'bn' : 'en');

  @override
  void initState() {
    super.initState();
    name.text = widget.initial?['name'] ?? '';
    description.text = widget.initial?['description'] ?? '';
    link.text = widget.initial?['link'] ?? '';
  }

  @override
  void dispose() {
    name.dispose();
    description.dispose();
    link.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(tr('Project')),
    content: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            controller: name,
            maxLength: 120,
            decoration: InputDecoration(labelText: tr('Project name')),
            validator: (value) =>
                value!.trim().isEmpty ? tr('This field is required.') : null,
          ),
          TextFormField(
            controller: description,
            maxLength: 700,
            minLines: 3,
            maxLines: 5,
            decoration: InputDecoration(
              labelText: '${tr('Project description')} · ${tr('Optional')}',
            ),
          ),
          TextFormField(
            controller: link,
            maxLength: 250,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: '${tr('Project link')} · ${tr('Optional')}',
            ),
          ),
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
          Navigator.pop(context, <String, String>{
            'name': name.text.trim(),
            'description': description.text.trim(),
            'link': link.text.trim(),
          });
        },
        child: Text(tr('Save')),
      ),
    ],
  );
}
