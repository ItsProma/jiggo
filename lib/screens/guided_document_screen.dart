import 'package:printing/printing.dart';

import '../services/docx_codec.dart';
import '../services/docx_files.dart' show DeviceDocxFiles, docxFilename;

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:image_picker/image_picker.dart';

import '../services/app_strings.dart';
import '../services/ai_eligibility_service.dart';
import '../services/ai_limit_messages.dart';
import '../services/guided_document_model.dart';
import '../services/document_details.dart';
import '../services/document_selections.dart';
import '../services/cv_education.dart';
import '../services/cv_experience.dart';
import '../services/cv_projects.dart';
import '../services/cv_photo.dart';
import '../services/bd_cv_pdf.dart';
import '../services/cv_reference_templates.dart';
import '../services/guided_document_store.dart';
import '../services/guided_document_gateway.dart';
import '../services/document_speech.dart';
import '../services/handwriting_gateway.dart';
import '../services/pdf_scan_image.dart';
import '../services/scan_image.dart';
import '../services/pdf_export_service.dart';
import '../services/pdf_file_actions.dart';
import '../services/local_file_saver.dart';
import '../services/local_file_model.dart';
import '../widgets/document_voice_dialog.dart';
import '../widgets/ai_report_button.dart';
import '../widgets/education_details_dialog.dart';
import '../widgets/cv_experience_dialog.dart';
import '../widgets/cv_project_dialog.dart';

class GuidedDocumentScreen extends StatefulWidget {
  final String documentType;
  final String? ownerId;
  final String? Function()? currentOwner;
  final GuidedDraftStore? store;
  final GuidedDocumentGateway? gateway;
  final DocumentDetailsGateway? detailsGateway;
  final LocalFileSaver? saver;
  final PdfFileActions? files;
  final DocumentSpeech? speech;
  final Future<Uint8List> Function({
    required String title,
    required String content,
    bool modern,
  })?
  pdfBuilder;
  final Future<XFile?> Function()? photoPicker;
  final Future<String> Function(Uint8List)? questionReader;
  const GuidedDocumentScreen({
    super.key,
    required this.documentType,
    this.ownerId,
    this.currentOwner,
    this.store,
    this.gateway,
    this.detailsGateway,
    this.saver,
    this.files,
    this.speech,
    this.pdfBuilder,
    this.photoPicker,
    this.questionReader,
  });
  @override
  State<GuidedDocumentScreen> createState() => _GuidedDocumentScreenState();
}

class _GuidedDocumentScreenState extends State<GuidedDocumentScreen>
    with WidgetsBindingObserver {
  late GuidedDocument _doc;
  String? _owner;
  String _uiLanguage = 'English';
  bool _loading = true,
      _busy = false,
      _loadError = false,
      _waitingForUser = false;
  String? _notice;
  String? _cvReviewText;
  int? _remaining;
  String? _detailsInput;
  Map<String, dynamic>? _detailsResponse;
  bool get _quick =>
      _doc.type != 'Invoice' && _doc.step == 0 && _doc.v('_entry') != 'form';
  var _form = GlobalKey<FormState>();
  final _scroll = ScrollController();
  void _top() {
    final stage = _doc.step;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients && _doc.step == stage) {
          _scroll.jumpTo(0);
        }
      });
    });
  }

  final _fields = <String, TextEditingController>{};
  final _education = <TextEditingController>[],
      _experience = <TextEditingController>[];
  final _items = <Map<String, TextEditingController>>[];
  final _preview = TextEditingController();
  Timer? _debounce;
  Future<void> _saveWork = Future.value();
  String? _lastSnapshot;
  Uint8List? _pdf;
  GuidedDraftStore get _store => widget.store ?? guidedDrafts;
  String? _uid() => widget.currentOwner != null
      ? widget.currentOwner!()
      : widget.ownerId ?? FirebaseAuth.instance.currentUser?.uid;
  bool get _active => mounted && _owner != null && _uid() == _owner;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _doc = GuidedDocument(widget.documentType);
    _owner = widget.ownerId ?? _uid();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _uiLanguage = Localizations.localeOf(context).languageCode == 'bn'
            ? 'Bangla'
            : 'English';
        _load();
      }
    });
  }

  void _disposeInputs() {
    for (final c in [
      ..._fields.values,
      ..._education,
      ..._experience,
      ..._items.expand((m) => m.values),
    ]) {
      c.dispose();
    }
    _fields.clear();
    _education.clear();
    _experience.clear();
    _items.clear();
  }

  void _fillInputs() {
    for (final e in _doc.values.entries) {
      _fields[e.key] = TextEditingController(text: e.value);
    }
    _education.addAll(
      _doc.education.map((s) => TextEditingController(text: s)),
    );
    _experience.addAll(
      _doc.experience.map((s) => TextEditingController(text: s)),
    );
    _items.addAll(
      _doc.items.map(
        (m) => m.map((k, v) => MapEntry(k, TextEditingController(text: v))),
      ),
    );
    _preview.text = _doc.preview;
  }

  Future<void> _load() async {
    if (!mounted || !_active) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = true;
          _notice = 'Please sign in to use saved drafts.';
        });
      }
      return;
    }
    setState(() {
      _loading = true;
      _loadError = false;
      _notice = null;
    });
    try {
      final raw = await _store
          .read(_owner!, widget.documentType)
          .timeout(const Duration(seconds: 5));
      if (!mounted || !_active) return;
      _doc = GuidedDocument.decode(widget.documentType, raw);
      if (raw == null) {
        _doc.language = _uiLanguage;
        if (_doc.type == 'Leave Application' && widget.ownerId == null) {
          final name = FirebaseAuth.instance.currentUser?.displayName?.trim();
          if (name != null && name.isNotEmpty && name.length <= 120) {
            _doc.values['name'] = name;
          }
        }
      }
      prepareDocumentSelections(_doc, fresh: raw == null);
      if (_doc.type == 'CV / Resume' && _doc.v('_bdLayout') != 'yes') {
        if (raw == null) _doc.design = 'Modern Sidebar';
        _doc.values['_bdLayout'] = 'yes';
      }
      if (_doc.values['_entry'] == null &&
          _doc.fields.any((f) => _doc.v(f.id).isNotEmpty)) {
        _doc.values['_entry'] = 'form';
      }
      _fillInputs();
      _lastSnapshot = jsonEncode(_doc.toJson());
    } catch (_) {
      if (_active) {
        setState(() {
          _loadError = true;
          _notice =
              'Saved draft could not be loaded. Retry or start a new draft.';
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _fresh() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(c.tr('Replace the saved draft?')),
        content: Text(
          c.tr(
            'This starts a new form on this device. Downloaded and Library files are kept.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(c.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(c.tr('Start new')),
          ),
        ],
      ),
    );
    if (yes != true || !_active) return;
    final old = [
      ..._fields.values,
      ..._education,
      ..._experience,
      ..._items.expand((m) => m.values),
    ];
    _fields.clear();
    _education.clear();
    _experience.clear();
    _items.clear();
    final catalogue = {
      for (final key in ['_customers', '_products'])
        if (_doc.values.containsKey(key)) key: _doc.values[key]!,
    };
    _keepDraft = true;
    _returnToReviewFrom = null;
    _doc = GuidedDocument(widget.documentType)..language = _uiLanguage;
    prepareDocumentSelections(_doc, fresh: true);
    if (_doc.type == 'CV / Resume') {
      _doc.design = 'Modern Sidebar';
      _doc.values['_bdLayout'] = 'yes';
    }
    _doc.values.addAll(catalogue);
    _form = GlobalKey<FormState>();
    _remaining = null;
    _detailsInput = null;
    _detailsResponse = null;
    _pdf = null;
    _preview.clear();
    _notice = null;
    _fillInputs();
    setState(() => _loadError = false);
    _top();
    _persist();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in old) {
        c.dispose();
      }
    });
  }

  TextEditingController _c(String id) => _fields.putIfAbsent(
    id,
    () => TextEditingController(text: id == 'title' ? _doc.title : _doc.v(id)),
  );
  void _changed() {
    _doc.preview = '';
    _preview.clear();
    _pdf = null;
    _doc.aiGenerated = false;
    _cvReviewText = null;
    if (_doc.type == 'CV / Resume' && _doc.v('_cvSummaryGenerated') == 'yes') {
      _doc.values.remove('cvSummary');
      _doc.values.remove('_cvSummaryGenerated');
      _fields['cvSummary']?.clear();
    }
    _schedule();
    setState(() => _notice = null);
  }

  void _set(String id, String value) {
    if (id == 'cvSummary' && _doc.type == 'CV / Resume' && _doc.step == 3) {
      _updateCvSummary(value);
      return;
    }
    _doc.values[id] = value;
    if (_doc.type == 'Leave Application' &&
        (id == 'start' || id == 'end') &&
        _doc.v('start') != _doc.v('end')) {
      _doc.values.remove('_halfDay');
    }
    if (id == 'mode') {
      _doc.values['noExperience'] = value == 'Experienced' ? 'no' : 'yes';
    }
    if (id == 'title' || id == '_input' || id == 'signature') {
      _pdf = null;
      _schedule();
      setState(() {});
    } else {
      _changed();
    }
  }

  void _schedule() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _persist);
  }

  void _persist() {
    if (!mounted || !_active || _loadError || _loading || !_keepDraft) {
      return;
    }
    _doc.preview = _preview.text;
    final raw = jsonEncode(_doc.toJson());
    if (raw == _lastSnapshot) return;
    _lastSnapshot = raw;
    final owner = _owner!;
    _saveWork = _saveWork
        .then((_) => _store.write(owner, widget.documentType, raw))
        .catchError((Object _) {
          _lastSnapshot = null;
          if (_active) {
            setState(
              () => _notice = 'Your form could not be saved on this device. Download your document before leaving.',
            );
          }
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _debounce?.cancel();
      _persist();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _persist();
    _disposeInputs();
    _preview.dispose();
    _scroll.dispose();
    super.dispose();
  }

  int? _returnToReviewFrom;
  bool _keepDraft = true;
  bool get _isWritingDocument =>
      _doc.type != 'Invoice' && _doc.type != 'CV / Resume';
  bool get _isWordDocument =>
      ['Formal Letter', 'Assignment'].contains(_doc.type);

  void _editReviewStep(int step) {
    setState(() {
      _returnToReviewFrom = step;
      _doc.step = step;
      _form = GlobalKey<FormState>();
      _notice = null;
    });
    _top();
  }

  Future<void> _next() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_busy) return;
    final error =
        selectionValidation(_doc, step: _doc.step) ??
        _doc.validation(onlyStep: _doc.step);
    if (_form.currentState?.validate() == false || error != null) {
      setState(() => _notice = error ?? 'Complete the required fields.');
      _top();
      return;
    }
    if (_doc.step < 2) {
      final returnToReview = _returnToReviewFrom != null;
      _returnToReviewFrom = null;
      setState(() {
        _doc.step = returnToReview ? 2 : _doc.step + 1;
        _form = GlobalKey<FormState>();
        _notice = null;
        if (_doc.type == 'Assignment' &&
            _doc.step == 2 &&
            _doc.v('outline').isEmpty) {
          final outline = _doc.label(
            'Introduction\nMain discussion\nExamples\nConclusion\nVerified sources (if available)',
            'ভূমিকা\nমূল আলোচনা\nউদাহরণ\nউপসংহার\nযাচাই করা সূত্র (থাকলে)',
          );
          _doc.values['outline'] = outline;
          _c('outline').text = outline;
        }
      });
      _top();
      _persist();
      return;
    }
    if (selectionValidation(_doc) != null || _doc.validation() != null) {
      setState(() => _notice = selectionValidation(_doc) ?? _doc.validation());
      return;
    }
    if (_doc.preview.isNotEmpty && _doc.type != 'CV / Resume') {
      setState(() => _doc.step = 3);
      _top();
      return;
    }
    if (_doc.type == 'CV / Resume') {
      _preview.text = _doc.preview.isNotEmpty
          ? _doc.preview
          : _doc.localContent;
      setState(() => _doc.step = 3);
      _top();
      _persist();
      return;
    }
    if (_doc.type == 'Invoice') {
      _preview.text = _doc.localContent;
      setState(() => _doc.step = 3);
      _top();
      _persist();
      return;
    }
    await _generate();
  }

  Future<void> _generate() async {
    if (_busy || !_active) return;
    if (_doc.instructions.length > 8000) {
      setState(() => _notice = 'Shorten your details to fit the AI limit.');
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (widget.gateway == null &&
          !await AiEligibilityService.ensure(context)) {
        return;
      }
      if (!mounted || !_active) return;
      final data =
          await (widget.gateway ?? FirebaseGuidedDocumentGateway(_owner!))
              .generate(_doc);
      if (!mounted || !_active) return;
      final text = data['document'];
      if (text is! String || text.trim().isEmpty || text.length > 20000) {
        throw const FormatException('document-result');
      }
      _preview.text = text;
      _pdf = null;
      _doc.aiGenerated = true;
      setState(() {
        _doc.step = 3;
        _remaining = (data['remainingToday'] as num?)?.toInt();
      });
      _top();
    } on FirebaseFunctionsException catch (e) {
      if (_active) {
        setState(
          () => _notice =
              aiSafetyMessage(e.details) ??
              (e.code == 'resource-exhausted'
                  ? aiLimitMessage(e.details)
                  : e.code == 'invalid-argument'
                  ? 'The document service needs updating or some details are too long. Your form is kept.'
                  : 'Unable to create the draft. Check your connection and try again.'),
        );
      }
    } catch (_) {
      if (_active) {
        setState(
          () => _notice = 'Unable to create the draft. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  void _updateCvSummary(String value, {bool generated = false}) {
    final original = _doc.localContent;
    _doc.values['cvSummary'] = value;
    if (generated) {
      _doc.values['_cvSummaryGenerated'] = 'yes';
    } else {
      _doc.values.remove('_cvSummaryGenerated');
    }
    final updated = _doc.localContent;
    if (_preview.text == original || _preview.text.isEmpty) {
      _preview.text = updated;
    } else if (original != updated) {
      final heading = _doc.label('Professional Summary', 'পেশাগত পরিচিতি');
      final section = RegExp(
        '^## ${RegExp.escape(heading)}'
        r'[ \t]*\n[\s\S]*?(?=^## |(?![\s\S]))',
        multiLine: true,
      );
      final replacement = section.stringMatch(updated)?.trim();
      final current = _preview.text;
      final match = section.firstMatch(current);
      if (match != null) {
        _preview.text = current
            .replaceRange(
              match.start,
              match.end,
              replacement == null ? '' : '$replacement\n\n',
            )
            .trimRight();
      } else if (replacement != null) {
        final firstSection = RegExp(
          r'^## ',
          multiLine: true,
        ).firstMatch(current);
        final offset = firstSection?.start ?? current.length;
        _preview.text = current
            .replaceRange(offset, offset, '\n\n$replacement\n\n')
            .trimRight();
      }
    }
    _doc.preview = _preview.text;
    _cvReviewText = null;
    _pdf = null;
    _schedule();
    setState(() {});
  }

  Future<void> _generateCvSummary() async {
    if (_busy || !_active || _doc.type != 'CV / Resume') return;
    final hasProjects = _doc.v('projects').startsWith(cvProjectsPrefix)
        ? readCvProjects(_doc.v('projects')).isNotEmpty
        : _doc.v('projects').isNotEmpty;
    final hasCareerFacts =
        _doc.education.any((s) => s.trim().isNotEmpty) ||
        (_doc.v('noExperience') != 'yes' &&
            _doc.experience.any((s) => s.trim().isNotEmpty)) ||
        _doc.v('skills').isNotEmpty ||
        hasProjects ||
        _doc.v('role').isNotEmpty ||
        _doc.v('cvCertificates').isNotEmpty ||
        _doc.v('cvTraining').isNotEmpty ||
        _doc.v('cvVolunteer').isNotEmpty;
    if (!hasCareerFacts && _doc.v('cvSummary').isEmpty) {
      setState(
        () => _notice = 'Add education, skills, projects or experience to create a summary.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
      _cvReviewText = null;
    });
    _doc.values['_cvSummaryOnly'] = 'yes';
    try {
      if (widget.gateway == null &&
          !await AiEligibilityService.ensure(context)) {
        return;
      }
      if (!mounted || !_active) return;
      final data =
          await (widget.gateway ?? FirebaseGuidedDocumentGateway(_owner!))
              .generate(_doc);
      if (!mounted || !_active) return;
      final text = data['document'];
      if (text is! String || text.trim().isEmpty || text.length > 1500) {
        throw const FormatException('cv-summary');
      }
      final summary = text
          .trim()
          .replaceFirst(
            RegExp(r'^#{1,3}\s*Professional Summary\s*', caseSensitive: false),
            '',
          )
          .trim();
      if (summary.isEmpty || summary.length > 700) {
        throw const FormatException('cv-summary');
      }
      _updateCvSummary(summary, generated: true);
      _fields['cvSummary']?.text = summary;
      _doc.aiGenerated = true;
      setState(() {
        _remaining = (data['remainingToday'] as num?)?.toInt();
      });
    } on FirebaseFunctionsException catch (e) {
      if (_active) {
        setState(
          () => _notice =
              aiSafetyMessage(e.details) ??
              (e.code == 'resource-exhausted'
                  ? aiLimitMessage(e.details)
                  : 'AI summary could not be created. You can write it yourself or try again.'),
        );
      }
    } catch (_) {
      if (_active) {
        setState(
          () => _notice = 'AI summary could not be created. You can write it yourself or try again.',
        );
      }
    } finally {
      _doc.values.remove('_cvSummaryOnly');
      if (mounted) {
        _persist();
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reviewCv() async {
    if (_busy || !_active || _doc.type != 'CV / Resume') return;
    if (_preview.text.trim().isEmpty) {
      setState(
        () => _notice = 'Preview your CV before asking AI to review it.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    _doc.values['_cvReviewOnly'] = 'yes';
    try {
      if (widget.gateway == null &&
          !await AiEligibilityService.ensure(context)) {
        return;
      }
      if (!mounted || !_active) return;
      final data =
          await (widget.gateway ?? FirebaseGuidedDocumentGateway(_owner!))
              .generate(_doc);
      if (!mounted || !_active) return;
      final text = data['document'];
      if (text is! String || text.trim().isEmpty || text.length > 5000) {
        throw const FormatException('cv-review');
      }
      setState(() {
        _cvReviewText = text.trim();
        _remaining = (data['remainingToday'] as num?)?.toInt();
      });
    } on FirebaseFunctionsException catch (e) {
      if (_active) {
        setState(
          () => _notice =
              aiSafetyMessage(e.details) ??
              (e.code == 'resource-exhausted'
                  ? aiLimitMessage(e.details)
                  : 'AI review could not be created. Try again later.'),
        );
      }
    } catch (_) {
      if (_active) {
        setState(
          () => _notice = 'AI review could not be created. Try again later.',
        );
      }
    } finally {
      _doc.values.remove('_cvReviewOnly');
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _voice(
    String id,
    int max, {
    TextEditingController? target,
    ValueChanged<String>? onAccepted,
  }) async {
    if (_busy || !_active) return;
    final c = target ?? _c(id);
    final space = max - c.text.length - (c.text.isEmpty ? 0 : 1);
    if (space < 1) return;
    setState(() => _busy = true);
    try {
      setState(() => _waitingForUser = true);
      final text = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => DocumentVoiceDialog(
          speech: widget.speech ?? DeviceDocumentSpeech.instance,
          initialLanguage: Localizations.localeOf(context).languageCode == 'bn'
              ? 'bn'
              : 'en',
          maxCharacters: space,
        ),
      );
      if (!mounted || !_active || text == null || text.trim().isEmpty) return;
      final combined = [
        c.text,
        text.trim(),
      ].where((s) => s.isNotEmpty).join('\n');
      if (combined.length > max) return;
      c.text = combined;
      if (onAccepted != null) {
        onAccepted(combined);
      } else {
        _set(id, combined);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  Future<void> _date(String id) async {
    if (_busy) return;
    DateTime initial = DateTime.now();
    try {
      initial = id == 'cvDob'
          ? (DateTime.tryParse(_c(id).text) ?? DateTime.now())
          : parseDocumentDate(_c(id).text);
    } catch (_) {}
    var first = DateTime(id == 'cvDob' ? 1900 : 2000);
    final last = id == 'cvDob' ? DateTime.now() : DateTime(2100, 12, 31);
    if (id == 'due' && _doc.v('date').isNotEmpty) {
      try {
        final issue = parseDocumentDate(_doc.v('date'));
        if (!issue.isBefore(first) && !issue.isAfter(last)) first = issue;
      } on FormatException {
        // The invoice date is validated separately.
      }
    }
    if (initial.isBefore(first)) initial = first;
    if (DateUtils.dateOnly(initial).isAfter(DateUtils.dateOnly(last))) {
      initial = last;
    }
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (d == null || !_active) return;
    final value =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    _c(id).text = value;
    _set(id, value);
  }

  Future<void> _useCv() async {
    if (_busy || !_active) return;
    setState(() => _busy = true);
    try {
      final raw = await _store.read(_owner!, 'CV / Resume');
      if (!mounted || !_active) return;
      if (raw == null) {
        setState(
          () => _notice = 'Create and save CV details on this device first.',
        );
        return;
      }
      final cv = GuidedDocument.decode('CV / Resume', raw);
      setState(() => _waitingForUser = true);
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text(c.tr('Use these CV details?')),
          content: Text(
            [
              cv.v('name'),
              cv.v('email'),
              cv.v('phone'),
              ...cv.education.map(cvEducationSummary),
              cv.v('skills'),
              ...cv.experience,
            ].where((s) => s.isNotEmpty).join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(c.tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(c.tr('Use details')),
            ),
          ],
        ),
      );
      if (!mounted || !_active || yes != true) return;
      for (final entry in {
        'name': cv.v('name'),
        'email': cv.v('email'),
        'phone': cv.v('phone'),
        'qualification': cv.education.map(cvEducationSummary).join('\n'),
        'jobSkills': cv.v('skills'),
        'jobSummary': cv.v('cvSummary'),
        'experience': cv.v('noExperience') == 'yes'
            ? ''
            : cv.experience.map(cvExperienceSummary).join('\n'),
      }.entries) {
        final limit = _doc.fields.where((f) => f.id == entry.key).first.max;
        if (entry.value.length > limit) continue;
        _c(entry.key).text = entry.value;
        _doc.values[entry.key] = entry.value;
        _doc.values.remove('_pick_${entry.key}');
        _doc.values.remove('_other_${entry.key}');
        _fields['_custom_${entry.key}']?.text = entry.value;
      }
      _doc.values['_entry'] = 'form';
      _changed();
    } catch (_) {
      if (_active) {
        setState(
          () => _notice = 'Saved CV details could not be loaded. You can type them instead.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  Future<void> _photo() async {
    if (_busy || !_active) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final photo =
          await (widget.photoPicker?.call() ??
              ImagePicker().pickImage(
                source: ImageSource.gallery,
                maxWidth: 2000,
                maxHeight: 2000,
                requestFullMetadata: false,
              ));
      if (photo == null || !_active) return;
      if (await photo.length() > 15 * 1024 * 1024) {
        throw const FormatException('photo');
      }
      if (!mounted || !_active) return;
      if (widget.questionReader == null &&
          !await AiEligibilityService.ensure(context)) {
        return;
      }
      if (!mounted || !_active) return;
      final prepared = await PdfScanImages().prepare(
        await photo.readAsBytes(),
        id: 0,
        name: photo.name,
      );
      final bytes = await ScanImage.prepare(prepared.preview);
      if (!mounted || !_active) return;
      final text = widget.questionReader != null
          ? await widget.questionReader!(bytes)
          : (await FirebaseHandwritingGateway(expectedUid: _owner)
                .recognize(bytes, 'auto'))['text'];
      if (!mounted || !_active) return;
      if (text is! String || text.trim().isEmpty) {
        throw const FormatException('photo-text');
      }
      // Review before replacing an existing typed question; no silent truncation.
      setState(() => _waitingForUser = true);
      final reviewed = await showDialog<String>(
        context: context,
        builder: (_) => _QuestionReview(text: text),
      );
      if (!mounted || !_active || reviewed == null) return;
      _c('question').text = reviewed;
      _doc.values['question'] = reviewed;
      _changed();
    } catch (_) {
      if (_active) {
        setState(
          () => _notice = 'Could not read this question photo. Type or paste the question instead.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  Future<void> _deliver(String action) async {
    if (_busy || !_active || _preview.text.trim().isEmpty) return;
    if (_preview.text.length > 20000) {
      setState(() => _notice = 'Use 20000 characters or fewer.');
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final LocalFileSaver? saver = action == 'library'
          ? (widget.saver ?? AccountLocalFileSaver.capture())
          : null;
      _persist();
      await _saveWork;
      if (!mounted || !_active) return;
      final bytes = _pdf ??=
          await (widget.pdfBuilder == null &&
                  _doc.type == 'CV / Resume' &&
                  referenceCvDesigns.contains(_doc.design)
              ? CvReferencePdf.build(
                  content: _preview.text,
                  design: _doc.design,
                  color: _doc.v('_cvColor').isEmpty
                      ? 'Teal'
                      : _doc.v('_cvColor'),
                  photo: _doc.cvPhoto.isEmpty
                      ? null
                      : base64Decode(_doc.cvPhoto),
                )
              : (widget.pdfBuilder == null &&
                        _doc.type == 'CV / Resume' &&
                        _doc.design == 'BD Traditional'
                    ? BdCvPdf.build(
                        title: _doc.title,
                        content: _preview.text,
                        photo: _doc.cvPhoto.isEmpty
                            ? null
                            : base64Decode(_doc.cvPhoto),
                      )
                    : widget.pdfBuilder != null
                    ? widget.pdfBuilder!(
                        title: _doc.title,
                        content: _documentOutput,
                        modern:
                            _doc.type == 'CV / Resume' &&
                            _doc.design == 'Modern',
                      )
                    : PdfExportService.buildDocument(
                        title: _doc.title,
                        logo: _documentLogo,
                        content: _documentOutput,
                        modern:
                            _doc.type == 'CV / Resume' &&
                            _doc.design == 'Modern',
                        cvMinimal:
                            _doc.type == 'CV / Resume' &&
                            _doc.design == 'Minimal',
                        cvAts:
                            _doc.type == 'CV / Resume' &&
                            _doc.design == 'ATS Friendly',
                        fontFamily:
                            _doc.v('_cvFont') == 'Serif' &&
                                _doc.design != 'ATS Friendly'
                            ? 'serif'
                            : 'JiggoSans',
                      )));
      if (!mounted || !_active) return;
      final name = localFileName(_doc.title, LocalFileKind.pdf);
      final result = action == 'library'
          ? await saveLocalCopy(
              saver!,
              name,
              LocalFileKind.pdf,
              bytes,
              'Document Maker',
            )
          : action == 'share'
          ? await (widget.files ?? DevicePdfFileActions()).share(bytes, name)
          : await (widget.files ?? DevicePdfFileActions()).save(bytes, name);
      if (!mounted || !_active) return;
      setState(
        () => _notice = switch (result) {
          PdfDelivery.saved =>
            action == 'library'
                ? 'Saved to Library on this device.'
                : 'PDF copy saved.',
          PdfDelivery.downloadRequested =>
            'PDF download requested. Check Downloads before leaving.',
          PdfDelivery.shareOpened =>
            'PDF share sheet opened. Finish sharing before leaving.',
          PdfDelivery.cancelled => 'Cancelled. Your draft is kept.',
        },
      );
    } catch (e) {
      if (_active) {
        setState(
          () => _notice = action == 'library' ? localSaveFailure(e) : 'Unable to export PDF. Your draft is kept. Try shorter paragraphs.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  Widget _field(GuidedField field, {bool showLabel = true}) {
    final date = ['start', 'end', 'date', 'due', 'cvDob'].contains(field.id);
    final label = field.required
        ? '${context.tr(field.label)} *'
        : _doc.type == 'CV / Resume' && ['city', 'country'].contains(field.id)
        ? context.tr(field.label)
        : '${context.tr(field.label)} · ${context.tr('Optional')}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showLabel) ...[
            Text(label, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 6),
          ],
          Semantics(
            label: context.tr(field.label),
            child: TextFormField(
              key: ValueKey('guided-${field.id}'),
              controller: _c(field.id),
              enabled: !_busy,
              readOnly: date,
              onTap: date ? () => _date(field.id) : null,
              minLines: field.multiline ? 3 : 1,
              maxLines: field.multiline ? 5 : 1,
              maxLength: field.max,
              keyboardType: switch (field.id) {
                'email' => TextInputType.emailAddress,
                'phone' => TextInputType.phone,
                'linkedin' || 'portfolio' => TextInputType.url,
                _ =>
                  field.multiline
                      ? TextInputType.multiline
                      : TextInputType.text,
              },
              decoration: InputDecoration(
                hintText: context.tr(field.hint),
                hintMaxLines: field.multiline ? 3 : 1,
                counterText: field.multiline && !date ? null : '',
                errorMaxLines: 3,
                prefixIcon: _doc.type == 'CV / Resume'
                    ? switch (field.id) {
                        'name' => const Icon(Icons.person_outline),
                        'email' => const Icon(Icons.mail_outline),
                        'phone' => const Icon(Icons.phone_outlined),
                        'linkedin' || 'portfolio' => const Icon(Icons.link),
                        _ => null,
                      }
                    : null,
                border: const OutlineInputBorder(),
                suffixIcon: field.id == 'due' && _doc.v('due').isNotEmpty
                    ? IconButton(
                        tooltip: context.tr('Clear due date'),
                        onPressed: _busy
                            ? null
                            : () {
                                _c('due').clear();
                                _set('due', '');
                              },
                        icon: const Icon(Icons.clear),
                      )
                    : date
                    ? const Icon(Icons.calendar_month)
                    : IconButton(
                        tooltip: context.tr('Say your details'),
                        onPressed: _busy
                            ? null
                            : () => _voice(field.id, field.max),
                        icon: const Icon(Icons.mic_none),
                      ),
              ),
              onChanged: (v) => _set(field.id, v),
              validator: (value) {
                final text = (value ?? '').trim();
                if (field.required && text.isEmpty) {
                  return context.tr('This field is required.');
                }
                if (text.length > field.max) {
                  return context.tr('Shorten this field.');
                }
                if (field.id == 'due' &&
                    text.isNotEmpty &&
                    _doc.v('date').isNotEmpty) {
                  try {
                    if (parseDocumentDate(text)
                        .isBefore(parseDocumentDate(_doc.v('date')))) {
                      return context.tr(
                        'The due date must be on or after the invoice date.',
                      );
                    }
                  } on FormatException {
                    return context.tr('Choose a valid date.');
                  }
                }
                return null;
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _repeat(bool education) {
    final inputs = education ? _education : _experience,
        data = education ? _doc.education : _doc.experience;
    final label = education ? 'Education' : 'Experience';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(context.tr(label), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        for (var i = 0; i < inputs.length; i++)
          if ((education && readCvEducation(data[i]) != null) ||
              (!education && readCvExperience(data[i]) != null))
            Card(
              child: ListTile(
                title: Text(
                  education
                      ? cvEducationSummary(data[i])
                      : cvExperienceSummary(data[i]),
                ),
                subtitle: Text(
                  context.tr(
                    education
                        ? 'Tap to edit education details'
                        : 'Tap to edit experience details',
                  ),
                ),
                onTap: _busy
                    ? null
                    : () => education ? _editEducation(i) : _editExperience(i),
                trailing: IconButton(
                  tooltip: context.tr('Remove'),
                  onPressed: _busy
                      ? null
                      : () {
                          final old = inputs.removeAt(i);
                          data.removeAt(i);
                          _changed();
                          WidgetsBinding.instance.addPostFrameCallback(
                            (_) => old.dispose(),
                          );
                        },
                  icon: const Icon(Icons.close),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextFormField(
                key: ValueKey(inputs[i]),
                controller: inputs[i],
                enabled: !_busy,
                maxLength: 500,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: '${context.tr(label)} ${i + 1}',
                  hintText: context.tr(
                    education
                        ? 'Qualification, institution and year'
                        : 'Job title, company, dates and what you did',
                  ),
                  border: const OutlineInputBorder(),
                  prefixIcon: IconButton(
                    tooltip: context.tr('Say your details'),
                    icon: const Icon(Icons.mic_none),
                    onPressed: _busy
                        ? null
                        : () => _voice(
                            '',
                            500,
                            target: inputs[i],
                            onAccepted: (value) {
                              data[i] = value;
                              _changed();
                            },
                          ),
                  ),
                  suffixIcon: IconButton(
                    tooltip: context.tr('Remove'),
                    onPressed: _busy
                        ? null
                        : () {
                            final old = inputs.removeAt(i);
                            data.removeAt(i);
                            _changed();
                            WidgetsBinding.instance.addPostFrameCallback(
                              (_) => old.dispose(),
                            );
                          },
                    icon: const Icon(Icons.close),
                  ),
                ),
                onChanged: (v) {
                  data[i] = v;
                  _changed();
                },
                onTapOutside: (_) =>
                    FocusManager.instance.primaryFocus?.unfocus(),
              ),
            ),
        if (inputs.length < 8)
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () {
                    if (education) {
                      _addEducation();
                    } else {
                      _addExperience();
                    }
                  },
            icon: const Icon(Icons.add),
            label: Text(
              context.tr(education ? 'Add education' : 'Add experience'),
            ),
          ),
      ],
    );
  }

  Widget _invoiceItems() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        context.tr('Items and prices'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      for (var i = 0; i < _items.length; i++)
        Card(
          key: ObjectKey(_items[i]),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(child: Text('${context.tr('Item')} ${i + 1}')),
                    if (_items.length > 1)
                      IconButton(
                        tooltip: context.tr('Remove'),
                        onPressed: _busy
                            ? null
                            : () {
                                final old = _items.removeAt(i);
                                _doc.items.removeAt(i);
                                _changed();
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  for (final c in old.values) {
                                    c.dispose();
                                  }
                                });
                              },
                        icon: const Icon(Icons.delete_outline),
                      ),
                  ],
                ),
                if (savedInvoiceProducts(_doc)
                    .any((m) => m['currency'] == _doc.v('currency')))
                  TextButton.icon(
                    onPressed: _busy ? null : () => _chooseProduct(i),
                    icon: const Icon(Icons.inventory_2_outlined),
                    label: Text(context.tr('Choose saved item')),
                  ),
                for (final key in ['name', 'quantity', 'rate'])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      key: ValueKey(_items[i][key]),
                      controller: _items[i][key],
                      enabled: !_busy,
                      maxLength: key == 'name' ? 120 : 12,
                      keyboardType: key == 'name'
                          ? TextInputType.text
                          : const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                      decoration: InputDecoration(
                        labelText: context.tr(switch (key) {
                          'name' => 'Product or service',
                          'quantity' => 'Quantity',
                          _ => 'Unit price',
                        }),
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (v) {
                        _doc.items[i][key] = v;
                        _changed();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      if (_items.length < 20)
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () {
                  final item = {'name': '', 'quantity': '1', 'rate': ''};
                  _doc.items.add(item);
                  _items.add(
                    item.map(
                      (k, v) => MapEntry(k, TextEditingController(text: v)),
                    ),
                  );
                  _changed();
                },
          icon: const Icon(Icons.add),
          label: Text(context.tr('Add another item')),
        ),
      _totals(),
    ],
  );
  Widget _totals() {
    try {
      final t = _doc.invoice,
          currency = _doc.v('currency').isEmpty ? 'BDT' : _doc.v('currency');
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final row in [
              ('Subtotal', t.subtotal),
              ('Discount', t.discount),
              ('Tax', t.tax),
              ('Total', t.total),
            ])
              Text(
                '${context.tr(row.$1)}: $currency ${money(row.$2)}',
                style: TextStyle(
                  fontWeight: row.$1 == 'Total' ? FontWeight.bold : null,
                ),
              ),
          ],
        ),
      );
    } catch (_) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(context.tr('Enter valid items to see the total.')),
      );
    }
  }

  Widget _selectField(GuidedField field) {
    final matches = documentSelections(_doc).where((s) => s.id == field.id);
    if (matches.isNotEmpty) {
      return _selectionControl(matches.first, field: field);
    }
    if (_doc.type == 'Invoice' && field.id == 'buyer') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (savedInvoiceCustomers(_doc).isNotEmpty)
            OutlinedButton.icon(
              onPressed: _busy ? null : _chooseCustomer,
              icon: const Icon(Icons.person_search_outlined),
              label: Text(context.tr('Choose saved customer')),
            ),
          _field(field),
        ],
      );
    }
    if (_doc.type == 'CV / Resume' &&
        [
          'email',
          'phone',
          'city',
          'country',
          'linkedin',
          'portfolio',
        ].contains(field.id)) {
      return _field(field);
    }
    if ([
      'hiringManager',
      'jobSummary',
      'jobSubject',
      'jobInstitution',
      'jobWork',
      'jobSkills',
      'leaveSubject',
      'leaveExtra',
      'due',
      'paymentInstructions',
      'position',
      'contact',
      'organizationAddress',
    ].contains(field.id)) {
      return _field(field);
    }
    if (!field.required) {
      return ExpansionTile(
        key: ValueKey('optional-${field.id}'),
        initiallyExpanded: _doc.v(field.id).isNotEmpty,
        title: Text('${context.tr(field.label)} · ${context.tr('Optional')}'),
        childrenPadding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        children: [_field(field, showLabel: false)],
      );
    }
    return _field(field);
  }

  bool _moreCvSkills = false;

  Widget _selectionControl(DocumentSelection spec, {GuidedField? field}) {
    final chosen = selectedOptions(_doc, spec);
    final custom = _fields.putIfAbsent(
      '_custom_${spec.id}',
      () => TextEditingController(text: otherSelectionText(_doc, spec)),
    );
    void update(List<String> options, String other) {
      applyDocumentSelection(_doc, spec, options, other);
      if (spec.id == 'mode') {
        final experienced = options.contains('Experienced');
        final noExperience = documentSelections(_doc)
            .firstWhere((s) => s.id == 'noExperience');
        applyDocumentSelection(_doc, noExperience, [
          experienced ? 'no' : 'yes',
        ], '');
      }
      if (spec.id == 'context') {
        final recipient = documentSelections(_doc)
            .firstWhere((s) => s.id == 'recipient');
        final pick = _doc.v('_pick_recipient');
        if (pick.isNotEmpty &&
            !selectedOptions(_doc, recipient).contains('Other') &&
            !recipient.options.contains(_doc.v('recipient')) &&
            !recipient.options.any(
              (p) =>
                  AppStrings.text(p, _doc.bn ? 'bn' : 'en') ==
                  _doc.v('recipient'),
            )) {
          _doc.values['recipient'] = '';
          _doc.values.remove('_pick_recipient');
          _doc.values.remove('_other_recipient');
        }
      }
      _changed();
    }

    final skillPicker = spec.id == 'skills';
    final suggestions = skillPicker
        ? spec.options.take(_moreCvSkills ? spec.options.length : 6)
        : spec.options;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${context.tr(spec.label)}${spec.required ? ' *' : ''}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final option in suggestions)
                FilterChip(
                  key: ValueKey('select-${spec.id}-$option'),
                  label: Text(
                    context.tr(
                      spec.id == 'noExperience'
                          ? (option == 'yes'
                                ? 'No work experience'
                                : 'Have work experience')
                          : option,
                    ),
                  ),
                  showCheckmark: spec.id == 'mode' ? false : null,
                  selected: chosen.contains(option),
                  onSelected: _busy
                      ? null
                      : (selected) {
                          final next = spec.multiple
                              ? List<String>.of(chosen)
                              : <String>[];
                          if (selected) {
                            next.add(option);
                          } else {
                            next.remove(option);
                          }
                          update(next, custom.text);
                        },
                ),
            ],
          ),
          if (skillPicker) ...[
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => setState(() => _moreCvSkills = !_moreCvSkills),
              icon: Icon(_moreCvSkills ? Icons.expand_less : Icons.expand_more),
              label: Text(
                context.tr(_moreCvSkills ? 'View less' : 'View more'),
              ),
            ),
            if (chosen.isNotEmpty) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(child: Text(context.tr('Selected skills'))),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            custom.clear();
                            update([], '');
                          },
                    child: Text(context.tr('Clear all')),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final option in chosen)
                    InputChip(
                      label: Text(
                        option == 'Other' && custom.text.trim().isNotEmpty
                            ? custom.text.trim()
                            : context.tr(option),
                      ),
                      onDeleted: _busy
                          ? null
                          : () {
                              if (option == 'Other') custom.clear();
                              update(
                                chosen.where((item) => item != option).toList(),
                                custom.text,
                              );
                            },
                    ),
                ],
              ),
              for (final option in chosen)
                if (option != 'Other' || custom.text.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('skill-level-$option'),
                      initialValue:
                          [
                            'Basic',
                            'Intermediate',
                            'Advanced',
                          ].contains(_doc.v('_skillLevel_$option'))
                          ? _doc.v('_skillLevel_$option')
                          : '',
                      decoration: InputDecoration(
                        labelText:
                            '${context.tr(option)} · ${context.tr('Proficiency')}',
                      ),
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(context.tr('Optional')),
                        ),
                        for (final level in [
                          'Basic',
                          'Intermediate',
                          'Advanced',
                        ])
                          DropdownMenuItem(
                            value: level,
                            child: Text(context.tr(level)),
                          ),
                      ],
                      onChanged: _busy
                          ? null
                          : (level) {
                              _doc.values['_skillLevel_$option'] = level ?? '';
                              _changed();
                            },
                    ),
                  ),
            ],
          ],
          if (spec.id == 'languages')
            for (final option in chosen)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DropdownButtonFormField<String>(
                  key: ValueKey('language-level-$option'),
                  initialValue:
                      [
                        'Basic',
                        'Intermediate',
                        'Fluent',
                      ].contains(_doc.v('_languageLevel_$option'))
                      ? _doc.v('_languageLevel_$option')
                      : 'Intermediate',
                  decoration: InputDecoration(
                    labelText:
                        '${context.tr(option)} · ${context.tr('Proficiency')}',
                    border: const OutlineInputBorder(),
                  ),
                  items: ['Basic', 'Intermediate', 'Fluent']
                      .map(
                        (level) => DropdownMenuItem(
                          value: level,
                          child: Text(context.tr(level)),
                        ),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (level) {
                          if (level == null) return;
                          _doc.values['_languageLevel_$option'] = level;
                          _changed();
                        },
                ),
              ),
          if (chosen.contains('Other'))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TextFormField(
                key: ValueKey('guided-${spec.id}'),
                controller: custom,
                enabled: !_busy,
                minLines: field?.multiline == true ? 2 : 1,
                maxLines: field?.multiline == true ? 4 : 1,
                maxLength: field?.max ?? 120,
                decoration: InputDecoration(
                  labelText: context.tr('Write your own detail'),
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: context.tr('Say your details'),
                    onPressed: _busy
                        ? null
                        : () => _voice(
                            '',
                            field?.max ?? 120,
                            target: custom,
                            onAccepted: (value) => update(chosen, value),
                          ),
                    icon: const Icon(Icons.mic_none),
                  ),
                ),
                validator: (v) => (v ?? '').trim().isEmpty
                    ? context.tr('This field is required.')
                    : null,
                onChanged: (value) => update(chosen, value),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _editEducation(int index) async {
    final row = _education[index];
    final text = await showDialog<String>(
      context: context,
      builder: (_) => EducationDetailsDialog(
        language: _doc.language,
        initial: readCvEducation(_doc.education[index]),
      ),
    );
    if (!_active || text == null || !_education.contains(row)) return;
    final current = _education.indexOf(row);
    row.text = text;
    _doc.education[current] = text;
    _changed();
  }

  Future<void> _editExperience(int index) async {
    final row = _experience[index];
    final text = await showDialog<String>(
      context: context,
      builder: (_) => CvExperienceDialog(
        language: _doc.language,
        initial: readCvExperience(_doc.experience[index]),
      ),
    );
    if (!_active || text == null || !_experience.contains(row)) return;
    final current = _experience.indexOf(row);
    row.text = text;
    _doc.experience[current] = text;
    _changed();
  }

  Future<void> _addExperience() async {
    if (_busy || !_active || _experience.length >= 8) return;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => CvExperienceDialog(language: _doc.language),
    );
    if (!_active || text == null) return;
    _experience.add(TextEditingController(text: text));
    _doc.experience.add(text);
    _changed();
  }

  Future<void> _editProject(int index) async {
    final rows = readCvProjects(_doc.v('projects'));
    if (index < 0 || index >= rows.length) return;
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) =>
          CvProjectDialog(language: _doc.language, initial: rows[index]),
    );
    if (!_active || result == null) return;
    rows[index] = result;
    _doc.values['projects'] = cvProjectsPrefix + jsonEncode(rows);
    _changed();
  }

  Future<void> _addProject() async {
    if (_busy || !_active) return;
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => CvProjectDialog(language: _doc.language),
    );
    if (!_active || result == null) return;
    final rows = readCvProjects(_doc.v('projects'));
    final legacy = _doc.v('projects');
    if (rows.isEmpty &&
        legacy.isNotEmpty &&
        !legacy.startsWith(cvProjectsPrefix)) {
      rows.add({'name': '', 'description': legacy, 'link': ''});
    }
    if (rows.length >= 10) return;
    rows.add(result);
    _doc.values['projects'] = cvProjectsPrefix + jsonEncode(rows);
    _changed();
  }

  Widget _cvProjects() {
    final rows = readCvProjects(_doc.v('projects'));
    final legacy =
        _doc.v('projects').isNotEmpty &&
        !_doc.v('projects').startsWith(cvProjectsPrefix);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr(
            _doc.v('mode') == 'Student' ? 'Projects & Internships' : 'Projects',
          ),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (legacy)
          _field(
            const GuidedField(
              'projects',
              'Projects or training',
              'Optional: include only your real work or training',
              max: 500,
              multiline: true,
            ),
          ),
        for (var i = 0; i < rows.length; i++)
          Card(
            child: ListTile(
              title: Text(
                rows[i]['name']!.isEmpty
                    ? context.tr('Project details')
                    : rows[i]['name']!,
              ),
              subtitle: Text(rows[i]['description'] ?? ''),
              onTap: _busy ? null : () => _editProject(i),
              trailing: IconButton(
                tooltip: context.tr('Remove'),
                onPressed: _busy
                    ? null
                    : () {
                        rows.removeAt(i);
                        _doc.values['projects'] =
                            cvProjectsPrefix + jsonEncode(rows);
                        _changed();
                      },
                icon: const Icon(Icons.close),
              ),
            ),
          ),
        if (rows.length < 10)
          OutlinedButton.icon(
            onPressed: _busy ? null : _addProject,
            icon: const Icon(Icons.add),
            label: Text(context.tr('Add project')),
          ),
      ],
    );
  }

  Future<void> _addCvPhoto() async {
    if (_busy || !_active) return;
    setState(() => _busy = true);
    try {
      final file =
          await (widget.photoPicker?.call() ??
              ImagePicker().pickImage(source: ImageSource.gallery));
      if (file == null || !_active) return;
      if (await file.length() > PdfScanImages.maxInputBytes) {
        throw const FormatException('cv-photo-size');
      }
      final bytes = await prepareCvPhoto(await file.readAsBytes());
      if (!_active) return;
      _doc.cvPhoto = base64Encode(bytes);
      _pdf = null;
      _schedule();
      setState(() {});
    } catch (_) {
      if (_active) {
        setState(
          () => _notice =
              'Could not open this photo. Try a JPG or PNG under 15 MB.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addEducation() async {
    if (_busy || !_active || _education.length >= 8) return;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => EducationDetailsDialog(language: _doc.language),
    );
    if (!_active || text == null) return;
    _education.add(TextEditingController(text: text));
    _doc.education.add(text);
    _changed();
  }

  void _rememberInvoice() {
    try {
      if (_doc.validation() != null || selectionValidation(_doc) != null) {
        throw const FormatException();
      }
      rememberInvoiceChoices(_doc);
      _schedule();
      setState(() => _notice = 'Customer and items remembered on this device.');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr('Customer and items remembered on this device.'),
          ),
        ),
      );
    } catch (_) {
      setState(
        () => _notice = 'Complete the invoice details before remembering them.',
      );
    }
  }

  Future<void> _chooseCustomer() async {
    final customer = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(c.tr('Choose saved customer')),
        children: [
          for (final name in savedInvoiceCustomers(_doc))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, name),
              child: Text(name),
            ),
        ],
      ),
    );
    if (!_active || customer == null) return;
    _c('buyer').text = customer;
    _set('buyer', customer);
  }

  Future<void> _chooseProduct(int i) async {
    final row = _items[i];
    final currency = _doc.v('currency');
    final product = await showDialog<Map<String, String>>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(c.tr('Choose saved item')),
        children: [
          for (final item in savedInvoiceProducts(
            _doc,
          ).where((m) => m['currency'] == currency))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, item),
              child: Text('${item['name']} · $currency ${item['rate']}'),
            ),
        ],
      ),
    );
    if (!_active ||
        product == null ||
        !_items.contains(row) ||
        _doc.v('currency') != currency) {
      return;
    }
    final index = _items.indexOf(row);
    for (final key in ['name', 'rate']) {
      row[key]!.text = product[key]!;
      _doc.items[index][key] = product[key]!;
    }
    _changed();
  }

  Widget _cvReviewSection(IconData icon, Widget child) => Card(
    margin: const EdgeInsets.only(bottom: 16),
    elevation: 0,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );

  List<Widget> _cvReview() => [
    if (_doc.v('mode') == 'Student') ...[
      _cvReviewSection(
        Icons.school_outlined,
        _field(_doc.fields.firstWhere((f) => f.id == 'cvTraining')),
      ),
    ],
    _cvReviewSection(
      Icons.auto_awesome_outlined,
      _selectField(_doc.fields.firstWhere((f) => f.id == 'skills')),
    ),
    _cvReviewSection(
      Icons.translate,
      _selectField(_doc.fields.firstWhere((f) => f.id == 'languages')),
    ),
    _cvReviewSection(
      Icons.emoji_events_outlined,
      _field(_doc.fields.firstWhere((f) => f.id == 'cvCertificates')),
    ),
    if (_doc.v('mode') != 'Student')
      _cvReviewSection(Icons.work_outline, _cvProjects()),
    if (_doc.v('mode') == 'First job')
      _cvReviewSection(
        Icons.school_outlined,
        _field(_doc.fields.firstWhere((f) => f.id == 'cvTraining')),
      ),
    Card(
      margin: const EdgeInsets.only(bottom: 16),
      elevation: 0,
      child: ExpansionTile(
        key: const ValueKey('cv-extra-details'),
        leading: const Icon(Icons.add_circle_outline),
        title: Text(context.tr('Add more to your CV')),
        subtitle: Text(context.tr('Optional — you can skip this')),
        childrenPadding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final id in [
            'cvObjective',
            if (_doc.v('mode') == 'Experienced') 'cvTraining',
            'cvVolunteer',
          ]) ...[_field(_doc.fields.firstWhere((f) => f.id == id))],
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value:
                _doc.v('_cvIncludeHobbies') == 'yes' ||
                (_doc.v('_cvIncludeHobbies').isEmpty &&
                    _doc.v('cvHobbies').isNotEmpty),
            title: Text('${context.tr('Include')} ${context.tr('Hobbies')}'),
            onChanged: _busy
                ? null
                : (value) =>
                      _set('_cvIncludeHobbies', value == true ? 'yes' : 'no'),
          ),
          if (_doc.v('_cvIncludeHobbies') == 'yes' ||
              (_doc.v('_cvIncludeHobbies').isEmpty &&
                  _doc.v('cvHobbies').isNotEmpty))
            _field(_doc.fields.firstWhere((f) => f.id == 'cvHobbies')),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value:
                _doc.v('_cvIncludeReferences') == 'yes' ||
                (_doc.v('_cvIncludeReferences').isEmpty &&
                    _doc.v('cvReferences').isNotEmpty),
            title: Text('${context.tr('Include')} ${context.tr('References')}'),
            onChanged: _busy
                ? null
                : (value) => _set(
                    '_cvIncludeReferences',
                    value == true ? 'yes' : 'no',
                  ),
          ),
          if (_doc.v('_cvIncludeReferences') == 'yes' ||
              (_doc.v('_cvIncludeReferences').isEmpty &&
                  _doc.v('cvReferences').isNotEmpty))
            _field(_doc.fields.firstWhere((f) => f.id == 'cvReferences')),
          const Divider(),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _doc.v('_cvDeclaration') == 'yes',
            title: Text(context.tr('Include a declaration and signature line')),
            onChanged: _busy
                ? null
                : (value) =>
                      _set('_cvDeclaration', value == true ? 'yes' : 'no'),
          ),
        ],
      ),
    ),
    _cvReviewSection(Icons.description_outlined, _language()),
  ];

  List<Widget> _stepContent() {
    final type = _doc.type, step = _doc.step;
    if (type == 'CV / Resume' && step == 2) return _cvReview();
    return [
      if (type == 'CV / Resume' && step == 0)
        _cvReviewSection(
          Icons.auto_awesome,
          Text(
            context.tr('Use the contact details you want employers to see.'),
          ),
        ),
      for (final spec in documentSelections(_doc).where(
        (spec) => spec.step == step && !_doc.fields.any((f) => f.id == spec.id),
      ))
        _selectionControl(spec),
      if (step == 0 && type == 'Job Application')
        OutlinedButton.icon(
          onPressed: _busy ? null : _useCv,
          icon: const Icon(Icons.badge_outlined),
          label: Text(context.tr('Use saved CV details')),
        ),
      if (_doc.v('_assisted') != 'yes')
        for (final f in _doc.fields.where(
          (f) =>
              f.step == step &&
              !(type == 'Job Application' &&
                  ((f.id == 'experience' &&
                          _doc.v('jobExperienceMode') == 'No experience') ||
                      (f.id == 'jobWork' &&
                          _doc.v('jobExperienceMode') != 'No experience'))) &&
              !(_doc.type == 'CV / Resume' &&
                  step == 0 &&
                  [
                    'country',
                    'cvAddress',
                    'cvDob',
                    'cvNationality',
                    'cvPersonal',
                    'cvTravel',
                  ].contains(f.id)),
        ))
          if (type == 'CV / Resume' && f.id == 'city')
            LayoutBuilder(
              builder: (context, constraints) {
                final city = _field(f);
                final country = _field(
                  _doc.fields.firstWhere((field) => field.id == 'country'),
                );
                if (constraints.maxWidth < 320 ||
                    MediaQuery.textScalerOf(context).scale(14) > 17) {
                  return Column(children: [city, country]);
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: city),
                    const SizedBox(width: 12),
                    Expanded(child: country),
                  ],
                );
              },
            )
          else
            _selectField(f)
      else ...[
        for (final f in _doc.fields.where(
          (f) =>
              f.step == step &&
              _needsAnswer(f) &&
              !(_doc.type == 'CV / Resume' &&
                  step == 0 &&
                  [
                    'cvAddress',
                    'cvDob',
                    'cvNationality',
                    'cvPersonal',
                    'cvTravel',
                  ].contains(f.id)),
        ))
          _selectField(f),
        if (_doc.fields.any(
          (f) =>
              f.step == step &&
              !_needsAnswer(f) &&
              !(_doc.type == 'CV / Resume' &&
                  step == 0 &&
                  [
                    'cvAddress',
                    'cvDob',
                    'cvNationality',
                    'cvPersonal',
                    'cvTravel',
                  ].contains(f.id)),
        ))
          ExpansionTile(
            title: Text(context.tr('View or change other details')),
            children: [
              for (final f in _doc.fields.where(
                (f) =>
                    f.step == step &&
                    !_needsAnswer(f) &&
                    !(_doc.type == 'CV / Resume' &&
                        step == 0 &&
                        [
                          'cvAddress',
                          'cvDob',
                          'cvNationality',
                          'cvPersonal',
                          'cvTravel',
                        ].contains(f.id)),
              ))
                _selectField(f),
            ],
          ),
      ],
      if (step == 0 && type == 'CV / Resume')
        ExpansionTile(
          title: Text(context.tr('Optional personal details')),
          children: [
            for (final id in [
              'cvAddress',
              'cvDob',
              'cvNationality',
              'cvPersonal',
              'cvTravel',
            ])
              _field(_doc.fields.firstWhere((f) => f.id == id)),
          ],
        ),
      if (step == 0 && type != 'Invoice')
        TextButton.icon(
          onPressed: _busy
              ? null
              : () {
                  _doc.values['_entry'] = 'quick';
                  setState(() {});
                  _top();
                  _persist();
                },
          icon: const Icon(Icons.mic_none),
          label: Text(context.tr('Write or say it instead')),
        ),
      if (step == 0 && type == 'Assignment') ...[
        OutlinedButton.icon(
          onPressed: _busy ? null : _photo,
          icon: const Icon(Icons.photo_camera_outlined),
          label: Text(context.tr('Read question from a photo')),
        ),
        Text(
          context.tr(
            'Photo reading uses the scan allowance and may save a transcription in your cloud Library. Review the text before using it.',
          ),
        ),
      ],
      if (step == 0 && type == 'CV / Resume') ...[
        if (_doc.cvPhoto.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Image.memory(
              base64Decode(_doc.cvPhoto),
              width: 85,
              height: 110,
              fit: BoxFit.contain,
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _addCvPhoto,
              icon: const Icon(Icons.portrait_outlined),
              label: Text(context.tr('Add or change CV photo (optional)')),
            ),
            if (_doc.cvPhoto.isNotEmpty)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        _doc.cvPhoto = '';
                        _pdf = null;
                        setState(() {});
                        _schedule();
                      },
                child: Text(context.tr('Remove photo')),
              ),
          ],
        ),
        Text(
          context.tr(
            'Your CV photo stays in this device draft and PDF. It is not sent to the writing AI.',
          ),
        ),
      ],
      if (step == 2 && type == 'CV / Resume') ...[
        TextButton(
          onPressed: _busy
              ? null
              : () {
                  final text = _doc.label(
                    'I am seeking an opportunity to contribute my skills, learn through practical work and support the goals of the organisation.',
                    'নিজের দক্ষতা কাজে লাগিয়ে বাস্তব অভিজ্ঞতা অর্জন এবং প্রতিষ্ঠানের লক্ষ্য পূরণে অবদান রাখার সুযোগ চাই।',
                  );
                  _c('cvObjective').text = text;
                  _set('cvObjective', text);
                },
          child: Text(context.tr('Use a simple career objective')),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _doc.v('_cvDeclaration') == 'yes',
          title: Text(context.tr('Include a declaration and signature line')),
          onChanged: _busy
              ? null
              : (value) => _set('_cvDeclaration', value == true ? 'yes' : 'no'),
        ),
      ],
      if (step == 1 && type == 'CV / Resume') ...[
        if (_doc.v('mode') == 'Experienced' && _doc.v('noExperience') == 'no')
          _repeat(false),
        _repeat(true),
        const SizedBox(height: 20),
        if (_doc.v('mode') != 'Experienced' && _doc.v('noExperience') == 'no')
          _repeat(false),
        if (_doc.v('mode') == 'Student') _cvProjects(),
      ],
      if (step == 1 && type == 'Invoice') ...[
        _invoiceItems(),
        _invoicePricing(),
      ],
      ..._documentExtras(type, step),
      if (step == 2) ...[
        if (type == 'Invoice') ...[
          _totals(),
          OutlinedButton.icon(
            onPressed: _busy ? null : _rememberInvoice,
            icon: const Icon(Icons.bookmark_add_outlined),
            label: Text(context.tr('Remember customer and items')),
          ),
        ],
        if (type == 'CV / Resume')
          Text(
            context.tr(
              'Only information you provide will appear. No experience or qualifications will be invented.',
            ),
          ),
        if (type == 'Assignment')
          Text(
            context.tr(
              'This is a suggested outline you can change. Review facts and verify sources before submitting your work.',
            ),
          ),
        _language(),
        ..._reviewCards(),
      ],
    ];
  }

  Widget _invoicePricing() => Column(
    children: [
      ExpansionTile(
        title: Text(context.tr('Discount and tax (optional)')),
        children: [
          _field(
            const GuidedField(
              'discount',
              'Discount amount',
              'Optional: 0',
              max: 12,
            ),
          ),
          _field(
            const GuidedField(
              'tax',
              'Tax rate (%)',
              'Optional: 0 to 100',
              max: 6,
            ),
          ),
        ],
      ),
      _totals(),
    ],
  );

  List<Widget> _reviewCards() => [
    for (final step in [0, 1])
      Card(
        child: ListTile(
          leading: Icon(step == 0 ? Icons.badge_outlined : Icons.list_alt),
          title: Text(context.tr(step == 0 ? 'Basic details' : 'More details')),
          subtitle: Text(
            [
              for (final field in _doc.fields.where(
                (f) => f.step == step && _doc.v(f.id).isNotEmpty,
              ))
                '${context.tr(field.label)}: ${_doc.v(field.id)}',
              for (final spec in documentSelections(_doc).where(
                (spec) =>
                    spec.step == step &&
                    _doc.v(spec.id).isNotEmpty &&
                    !_doc.fields.any((field) => field.id == spec.id),
              ))
                '${context.tr(spec.label)}: ${context.tr(_doc.v(spec.id))}',
              if (_doc.type == 'Leave Application' &&
                  step == 1 &&
                  _leaveDuration != null)
                '${context.tr('Duration')}: $_leaveDuration',
              if (_doc.type == 'Invoice' && step == 1)
                for (final item in _doc.items)
                  '${item['name']} · ${item['quantity']} × ${_doc.v('currency')} ${item['rate']}',
            ].join('\n'),
          ),
          trailing: TextButton(
            onPressed: _busy ? null : () => _editReviewStep(step),
            child: Text(context.tr('Edit')),
          ),
        ),
      ),
    if (_doc.type == 'Job Application')
      SwitchListTile(
        title: Text(context.tr('Save as Draft')),
        value: _keepDraft,
        onChanged: _busy
            ? null
            : (value) {
                setState(() => _keepDraft = value);
                if (value) _schedule();
              },
      ),
  ];

  String? get _leaveDuration {
    try {
      final days = leaveDays(_doc.v('start'), _doc.v('end'));
      return '${days == 1 && _doc.v('_halfDay') == 'yes' ? '0.5' : '$days'} ${context.tr('days')}';
    } catch (_) {
      return null;
    }
  }

  List<Widget> _documentExtras(String type, int step) => [
    if (type == 'Invoice' && step == 0) _logoActions(),
    if (type == 'Formal Letter' && step == 0)
      SwitchListTile(
        title: Text(context.tr('Save this information')),
        value: _keepDraft,
        onChanged: _busy
            ? null
            : (value) {
                setState(() => _keepDraft = value);
                if (value) _schedule();
              },
      ),
    if (type == 'Leave Application' &&
        step == 0 &&
        _doc.v('leaveType').isNotEmpty)
      TextButton.icon(
        icon: const Icon(Icons.lightbulb_outline),
        label: Text(context.tr('Use suggested subject')),
        onPressed: _busy
            ? null
            : () {
                final type = _doc.v('leaveType');
                final value = '$type ${context.tr('application')}';
                _c('leaveSubject').text = value;
                _set('leaveSubject', value);
              },
      ),
    if (type == 'Leave Application' && step == 1) ...[
      SwitchListTile(
        title: Text(context.tr('Half-day leave')),
        value: _doc.v('_halfDay') == 'yes',
        onChanged:
            _busy || _doc.v('start').isEmpty || _doc.v('start') != _doc.v('end')
            ? null
            : (value) => _set('_halfDay', value ? 'yes' : 'no'),
      ),
      if (_leaveDuration != null)
        Text('${context.tr('Duration')}: $_leaveDuration'),
    ],
    if (type == 'Job Application' && step == 0)
      _aiAction(
        'AI Professional Summary Suggestion',
        'Write one short professional summary for the job application from the applicant facts.',
        field: 'jobSummary',
      ),
    if (type == 'Job Application' && step == 1) ...[
      Wrap(
        spacing: 8,
        children: [
          for (final skill in [
            'Communication',
            'Creativity',
            'Problem solving',
            'Teamwork',
          ])
            FilterChip(
              label: Text(context.tr(skill)),
              selected: _jobSkills.contains(skill),
              onSelected: _busy
                  ? null
                  : (selected) {
                      final values = _jobSkills;
                      if (selected) {
                        values.add(skill);
                      } else {
                        values.remove(skill);
                      }
                      final updated = values.join(', ');
                      if (updated.length >
                          _doc.fields
                              .firstWhere((f) => f.id == 'jobSkills')
                              .max) {
                        return;
                      }
                      _c('jobSkills').text = updated;
                      _set('jobSkills', updated);
                    },
            ),
        ],
      ),
      if (_doc.v('jobAd').isNotEmpty)
        _aiAction(
          'Analyze with AI',
          'Summarize the job advertisement requirements. Separate applicant matches that are supported by supplied facts from missing evidence.',
        ),
    ],
    if (type == 'Formal Letter' && step == 1)
      _aiAction(
        'AI Smart Question',
        'Ask one short question that will clarify the purpose or details of this letter.',
      ),
    if (type == 'Assignment' && step == 2)
      _aiAction(
        'AI Outline Preview',
        'Suggest a short assignment outline with headings only. Flag insufficient source information and do not invent sources.',
        field: 'outline',
      ),
  ];

  List<String> get _jobSkills => _doc
      .v('jobSkills')
      .split(',')
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toList();

  Widget _aiAction(
    String label,
    String task, {
    String? field,
    bool replaceDraft = false,
  }) => OutlinedButton.icon(
    onPressed: _busy
        ? null
        : () => _documentAi(
            label,
            task,
            field: field,
            replaceDraft: replaceDraft,
          ),
    icon: const Icon(Icons.auto_awesome),
    label: Text(context.tr(label)),
  );

  Future<void> _documentAi(
    String label,
    String task, {
    String? field,
    bool replaceDraft = false,
  }) async {
    if (_busy || !_active) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (widget.gateway == null &&
          !await AiEligibilityService.ensure(context)) {
        return;
      }
      if (!mounted || !_active) return;
      final request = GuidedDocument.decode(
        _doc.type,
        jsonEncode(_doc.toJson()),
      );
      request.values['_documentTask'] = task;
      request.preview = replaceDraft ? _preview.text : '';
      final result =
          await (widget.gateway ?? FirebaseGuidedDocumentGateway(_owner!))
              .generate(request);
      if (!mounted || !_active) return;
      final output = result['document'];
      if (output is! String || output.trim().isEmpty || output.length > 20000) {
        throw const FormatException('ai-result');
      }
      final limit = field == null
          ? 20000
          : _doc.fields.firstWhere((f) => f.id == field).max;
      final canApply =
          (field != null || replaceDraft) && output.trim().length <= limit;
      setState(() => _waitingForUser = true);
      final applied = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text(c.tr(label)),
          content: SelectableText(output.trim()),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(c.tr('Close')),
            ),
            if (canApply)
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(c.tr('Apply')),
              ),
          ],
        ),
      );
      if (!_active || applied != true) return;
      if (field != null) {
        _c(field).text = output.trim();
        _set(field, output.trim());
      } else {
        _preview.text = output.trim();
        _pdf = null;
        _doc.aiGenerated = true;
        _schedule();
      }
    } on FirebaseFunctionsException catch (error) {
      if (_active) {
        setState(
          () => _notice =
              aiSafetyMessage(error.details) ??
              (error.code == 'resource-exhausted'
                  ? aiLimitMessage(error.details)
                  : 'Could not complete the AI request.'),
        );
      }
    } catch (_) {
      if (_active) {
        setState(() => _notice = 'Could not complete the AI request.');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  Future<void> _downloadWord() async {
    if (_busy || !_active || _preview.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final bytes = DocxCodec().encode([
        for (final line in _documentOutput.split('\n'))
          {'insert': '${line.replaceFirst(RegExp(r'^#{1,6} +'), '')}\n'},
      ]);
      final result = await DeviceDocxFiles().save(
        bytes,
        docxFilename(_doc.title),
      );
      if (mounted && _active) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tr(
                result == PdfDelivery.cancelled
                    ? 'Cancelled. Your draft is kept.'
                    : 'Word export requested.',
              ),
            ),
          ),
        );
      }
    } catch (_) {
      if (_active) setState(() => _notice = 'Unable to export Word.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _canUseLogo => ['Invoice', 'Formal Letter'].contains(_doc.type);

  Uint8List? get _documentLogo => _canUseLogo && _doc.cvPhoto.isNotEmpty
      ? base64Decode(_doc.cvPhoto)
      : null;

  Widget _logoActions() => Wrap(
    spacing: 8,
    children: [
      OutlinedButton.icon(
        onPressed: _busy ? null : _addCvPhoto,
        icon: const Icon(Icons.image_outlined),
        label: Text(context.tr('Add logo')),
      ),
      if (_doc.cvPhoto.isNotEmpty)
        TextButton(
          onPressed: _busy
              ? null
              : () {
                  setState(() {
                    _doc.cvPhoto = '';
                    _pdf = null;
                  });
                  _schedule();
                },
          child: Text(context.tr('Remove logo')),
        ),
    ],
  );

  String get _documentOutput => !_isWordDocument || _doc.v('signature').isEmpty
      ? _preview.text
      : '${_preview.text}\n\n${safe(_doc.v('signature'))}';

  Widget _language() => DropdownButtonFormField<String>(
    key: const ValueKey('guided-language'),
    initialValue: _doc.language,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: context.tr('Document Language'),
      border: const OutlineInputBorder(),
    ),
    items: ['Bangla', 'English']
        .map((s) => DropdownMenuItem(value: s, child: Text(context.tr(s))))
        .toList(),
    onChanged: _busy
        ? null
        : (v) {
            if (v != null) {
              _doc.language = v;
              syncSelectionLanguage(_doc);
              if (_doc.v('title').isEmpty) _fields['title']?.text = _doc.title;
              _changed();
            }
          },
  );
  bool _needsAnswer(GuidedField field) =>
      _doc.v('_missing').split(',').contains(field.id);

  Widget _quickEntry() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        context.tr('Write or say your details'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 8),
      Text(
        context.tr(
          'Tell Jiggo what you need in your own words. You will check the details before they enter your form.',
        ),
      ),
      const SizedBox(height: 16),
      TextFormField(
        key: const ValueKey('guided-quick-input'),
        controller: _c('_input'),
        enabled: !_busy,
        minLines: 5,
        maxLines: 8,
        maxLength: 2000,
        decoration: InputDecoration(
          border: const OutlineInputBorder(),
          labelText: context.tr('Your details'),
          hintText: context.tr(_quickExample),
        ),
        onChanged: (value) {
          _doc.values['_input'] = value;
          _schedule();
        },
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _busy ? null : () => _voice('_input', 2000),
          icon: const Icon(Icons.mic_none),
          label: Text(context.tr('Say your details')),
        ),
      ),
      FilledButton.icon(
        key: const ValueKey('guided-arrange'),
        onPressed: _busy ? null : _arrange,
        icon: const Icon(Icons.auto_awesome_outlined),
        label: Text(context.tr('Arrange my details')),
      ),
      const SizedBox(height: 8),
      Text(
        context.tr(
          'Arranging details uses one AI request. Creating an AI draft uses another. Both count towards your daily document limit.',
        ),
      ),
      if (_doc.type == 'Job Application')
        OutlinedButton.icon(
          onPressed: _busy ? null : _useCv,
          icon: const Icon(Icons.badge_outlined),
          label: Text(context.tr('Use saved CV details')),
        ),
      TextButton(
        key: const ValueKey('guided-manual'),
        onPressed: _busy
            ? null
            : () {
                _doc.values['_entry'] = 'form';
                setState(() {});
                _top();
                _persist();
              },
        child: Text(context.tr('Fill in the form myself')),
      ),
    ],
  );
  String get _quickExample => switch (_doc.type) {
    'CV / Resume' => 'For example: My name is Rina. I finished HSC in 2022. I can use Photoshop. This is my first job. My email is rina@example.com.',
    'Job Application' => 'For example: I am applying for a sales assistant job at Sample Shop. I finished HSC and have one year of shop experience. My name is Rina.',
    'Leave Application' => 'For example: I am Rina, a student at Sample College. I need leave from 20 to 22 November 2026 because I am ill. Write to the principal.',
    'Formal Letter' => 'For example: My name is Rina. Write to my landlord to request a repair to the kitchen tap.',
    _ => 'For example: I need a college Biology assignment explaining photosynthesis, about 500 words. My teacher asked for an introduction and examples.',
  };
  Future<void> _arrange() async {
    if (_busy || !_active) return;
    final input = _c('_input').text.trim();
    if (input.length < 10 || input.length > 2000) {
      setState(
        () => _notice = 'Write a few details first (10 to 2000 characters).',
      );
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (widget.detailsGateway == null &&
          !await AiEligibilityService.ensure(context)) {
        return;
      }
      if (!_active) return;
      final response = input == _detailsInput && _detailsResponse != null
          ? _detailsResponse!
          : await (widget.detailsGateway ??
                    FirebaseDocumentDetailsGateway(_owner!))
                .extract(_doc, input);
      if (!mounted || !_active) return;
      final proposal = DocumentDetails.parse(_doc, response['details']);
      _detailsInput = input;
      _detailsResponse = response;
      final candidate = proposal.proposed(_doc);
      _remaining = (response['remainingToday'] as num?)?.toInt();
      final fieldLabels = {
        for (final f in _doc.fields) f.id: f.label,
        'mode': 'Which describes you?',
        'noExperience': 'I have no work experience',
        'context': 'Where do you need leave?',
        'purpose': 'Letter type',
        'length': 'Approximate word count',
      };
      setState(() => _waitingForUser = true);
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text(c.tr('Check the suggested details')),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                c.tr(
                  'AI can misunderstand. Accept only if these details are yours. Existing matching fields will be replaced.',
                ),
              ),
              const SizedBox(height: 12),
              for (final e in proposal.values.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SelectableText(
                    '${c.tr(fieldLabels[e.key] ?? e.key)}: ${['mode', 'context', 'purpose', 'length', 'noExperience'].contains(e.key) ? c.tr(e.key == 'noExperience' ? (e.value == 'yes' ? 'Yes' : 'No') : e.value) : e.value}',
                  ),
                ),
              if (proposal.education.isNotEmpty)
                SelectableText(
                  '${c.tr('Education')}: ${proposal.education.join('\n')}',
                ),
              if (proposal.experience.isNotEmpty)
                SelectableText(
                  '${c.tr('Experience')}: ${proposal.experience.join('\n')}',
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(c.tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(c.tr('Use these details')),
            ),
          ],
        ),
      );
      if (!_active || accepted != true) return;
      final old = [
        ..._fields.values,
        ..._education,
        ..._experience,
        ..._items.expand((m) => m.values),
      ];
      _fields.clear();
      _education.clear();
      _experience.clear();
      _items.clear();
      _doc = candidate;
      _doc.values['_assisted'] = 'yes';
      _doc.step = 2;
      for (var i = 0; i < 3; i++) {
        if (selectionValidation(_doc, step: i) != null ||
            _doc.validation(onlyStep: i) != null) {
          _doc.step = i;
          break;
        }
      }
      if (_doc.type == 'Assignment' && _doc.v('outline').isEmpty) {
        _doc.values['outline'] = _doc.label(
          'Introduction\nMain discussion\nExamples\nConclusion\nVerified sources (if available)',
          'ভূমিকা\nমূল আলোচনা\nউদাহরণ\nউপসংহার\nযাচাই করা সূত্র (থাকলে)',
        );
      }
      final missing = _doc.fields
          .where((f) => f.required && _doc.v(f.id).isEmpty)
          .map((f) => f.id)
          .toSet();
      if (_doc.type == 'CV / Resume' &&
          _doc.v('email').isEmpty &&
          _doc.v('phone').isEmpty) {
        missing.addAll(['email', 'phone']);
      }
      if (_doc.type == 'Leave Application' &&
          _doc.validation(onlyStep: 1) != null) {
        missing.addAll(['start', 'end']);
      }
      _doc.values['_missing'] = missing.join(',');
      _form = GlobalKey<FormState>();
      _fillInputs();
      _pdf = null;
      setState(
        () => _notice = _doc.validation() != null
            ? 'Fill in the missing details below.'
            : 'Details added. Review them before creating your document.',
      );
      _top();
      _persist();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final controller in old) {
          controller.dispose();
        }
      });
    } on FirebaseFunctionsException catch (e) {
      if (_active) {
        setState(
          () => _notice =
              aiSafetyMessage(e.details) ??
              (e.code == 'resource-exhausted'
                  ? aiLimitMessage(e.details)
                  : 'Could not arrange your details. Your text and form are kept. Try again or fill in the form yourself.'),
        );
      }
    } catch (_) {
      if (_active) {
        setState(
          () => _notice = 'Could not arrange your details. Your text and form are kept. Try again or fill in the form yourself.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _waitingForUser = false;
        });
      }
    }
  }

  List<String> _cvAvailableSections() => [
    if (_doc.v('cvSummary').isNotEmpty) 'summary',
    if (_doc.v('cvObjective').isNotEmpty) 'objective',
    if (_doc.education.any((value) => value.trim().isNotEmpty)) 'education',
    if (_doc.v('noExperience') != 'yes' &&
        _doc.experience.any((value) => value.trim().isNotEmpty))
      'experience',
    if (_doc.v('skills').isNotEmpty) 'skills',
    if (_doc.v('languages').isNotEmpty) 'languages',
    if (_doc.v('projects').startsWith(cvProjectsPrefix)
        ? readCvProjects(_doc.v('projects')).isNotEmpty
        : _doc.v('projects').isNotEmpty)
      'projects',
    if (_doc.v('cvDob').isNotEmpty ||
        _doc.v('cvNationality').isNotEmpty ||
        _doc.v('cvPersonal').isNotEmpty)
      'personal',
    if (_doc.v('cvTravel').isNotEmpty) 'travel',
    if (_doc.v('cvHobbies').isNotEmpty &&
        (_doc.v('_cvIncludeHobbies') == 'yes' ||
            _doc.v('_cvIncludeHobbies').isEmpty))
      'hobbies',
    if (_doc.v('cvCertificates').isNotEmpty) 'certificates',
    if (_doc.v('cvTraining').isNotEmpty) 'training',
    if (_doc.v('cvVolunteer').isNotEmpty) 'volunteer',
    if (_doc.v('cvReferences').isNotEmpty &&
        (_doc.v('_cvIncludeReferences') == 'yes' ||
            _doc.v('_cvIncludeReferences').isEmpty))
      'references',
    if (_doc.v('_cvDeclaration') == 'yes') 'declaration',
  ];

  List<String> _cvOrder() {
    try {
      final stored = List<String>.from(
        jsonDecode(_doc.v('_cvSectionOrder')) as List,
      );
      return [
        ...stored.where(cvSectionIds.contains),
        ...cvSectionIds.where((id) => !stored.contains(id)),
      ];
    } catch (_) {
      return List<String>.of(cvSectionIds);
    }
  }

  Set<String> _cvHidden() {
    try {
      return Set<String>.from(jsonDecode(_doc.v('_cvHiddenSections')) as List)
          .where(cvSectionIds.contains)
          .toSet();
    } catch (_) {
      return {};
    }
  }

  void _refreshCvSections() {
    _preview.text = _doc.localContent;
    _doc.preview = _preview.text;
    _pdf = null;
    _schedule();
    setState(() {});
  }

  Widget _cvSectionControls() {
    final available = _cvAvailableSections();
    final hidden = _cvHidden();
    final order = _cvOrder().where(available.contains).toList();
    return ExpansionTile(
      title: Text(context.tr('Show, hide or reorder sections')),
      children: [
        for (var i = 0; i < order.length; i++)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr(cvSectionLabels[order[i]]!)),
            leading: Switch(
              value: !hidden.contains(order[i]),
              onChanged: (show) {
                if (show) {
                  hidden.remove(order[i]);
                } else {
                  hidden.add(order[i]);
                }
                _doc.values['_cvHiddenSections'] = jsonEncode(hidden.toList());
                _refreshCvSections();
              },
            ),
            trailing: Wrap(
              spacing: 0,
              children: [
                IconButton(
                  tooltip: context.tr('Move up'),
                  onPressed: i == 0
                      ? null
                      : () {
                          final all = _cvOrder();
                          final a = all.indexOf(order[i]);
                          final b = all.indexOf(order[i - 1]);
                          if (a >= 0 && b >= 0) {
                            final item = all.removeAt(a);
                            all.insert(b, item);
                            _doc.values['_cvSectionOrder'] = jsonEncode(all);
                            _refreshCvSections();
                          }
                        },
                  icon: const Icon(Icons.keyboard_arrow_up),
                ),
                IconButton(
                  tooltip: context.tr('Move down'),
                  onPressed: i == order.length - 1
                      ? null
                      : () {
                          final all = _cvOrder();
                          final a = all.indexOf(order[i]);
                          final b = all.indexOf(order[i + 1]);
                          if (a >= 0 && b >= 0) {
                            final item = all.removeAt(a);
                            all.insert(b, item);
                            _doc.values['_cvSectionOrder'] = jsonEncode(all);
                            _refreshCvSections();
                          }
                        },
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _wizardProgress() => Builder(
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      final step = _doc.step;
      final title = (_doc.type == 'CV / Resume'
          ? [
              'Personal information',
              'Education & Experience',
              'Skills & Extras',
              'Design & Preview',
            ]
          : [
              'Basic details',
              'More details',
              'Review details',
              'Preview',
            ])[step];
      return Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          children: [
            Semantics(
              label: context.tr('Step {number} of 4', {'number': step + 1}),
              child: ExcludeSemantics(
                child: Row(
                  children: [
                    for (var i = 0; i < 4; i++) ...[
                      if (i > 0)
                        Expanded(
                          child: Divider(
                            color: i <= step
                                ? colors.primary
                                : colors.primaryContainer,
                            thickness: 2,
                          ),
                        ),
                      CircleAvatar(
                        radius: 15,
                        backgroundColor: i <= step
                            ? colors.primary
                            : colors.primaryContainer,
                        foregroundColor: i <= step
                            ? colors.onPrimary
                            : colors.onPrimaryContainer,
                        child: Text('${i + 1}'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              context.tr(title),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
        ),
      );
    },
  );

  Widget _wizardNavigation() {
    final finalStep = _doc.step == 3;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: Row(
          children: [
            if (_doc.step > 0) ...[
              OutlinedButton(
                onPressed: _busy ? null : _back,
                child: Text(context.tr('Back')),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: FilledButton.icon(
                key: ValueKey(finalStep ? 'cv-download' : 'guided-next'),
                onPressed: _busy
                    ? null
                    : (finalStep ? () => _deliver('download') : _next),
                icon: Icon(finalStep ? Icons.download : Icons.arrow_forward),
                label: Text(
                  context.tr(
                    finalStep
                        ? 'Download PDF'
                        : _returnToReviewFrom != null
                        ? 'Return to review'
                        : _doc.step == 2 && _isWritingDocument
                        ? 'Create draft'
                        : _doc.step == 2 && _doc.type == 'Invoice'
                        ? 'Preview invoice'
                        : 'Next',
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cvTemplatePicker() => Builder(
    builder: (context) {
      const featured = ['Minimal', 'Modern Sidebar', 'ATS Friendly'];
      final colors = Theme.of(context).colorScheme;
      void select(String value) {
        if (value == _doc.design) return;
        setState(() => _doc.design = value);
        _pdf = null;
        _schedule();
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.tr('Choose template'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final design in featured)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Semantics(
                      selected: _doc.design == design,
                      button: true,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: _busy ? null : () => select(design),
                        child: Column(
                          children: [
                            Container(
                              height: 88,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: _doc.design == design
                                      ? colors.primary
                                      : colors.outlineVariant,
                                  width: _doc.design == design ? 2 : 1,
                                ),
                              ),
                              padding: const EdgeInsets.all(8),
                              child: ExcludeSemantics(
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (design == 'Modern Sidebar') ...[
                                      Container(
                                        width: 16,
                                        color: Color(
                                          cvPalette[_doc.v('_cvColor')] ??
                                              cvPalette['Teal']!,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                    ],
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          FractionallySizedBox(
                                            widthFactor: design == 'Minimal'
                                                ? .85
                                                : .65,
                                            child: Container(
                                              height: 5,
                                              color: const Color(0xff292342),
                                            ),
                                          ),
                                          for (var i = 0; i < 3; i++) ...[
                                            const SizedBox(height: 5),
                                            Container(
                                              width: 14,
                                              height: 3,
                                              color: const Color(0xff685b84),
                                            ),
                                            const SizedBox(height: 3),
                                            const Divider(
                                              height: 2,
                                              color: Color(0xffcbc5d3),
                                            ),
                                            const Divider(
                                              height: 3,
                                              endIndent: 5,
                                              color: Color(0xffcbc5d3),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              context.tr(design),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          KeyedSubtree(
            key: const ValueKey('cv-design'),
            child: DropdownButtonFormField<String>(
              key: ValueKey(_doc.design),
              initialValue: _doc.design,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: context.tr('All templates'),
              ),
              items:
                  [
                        ...featured,
                        'BD Classic',
                        'BD Traditional',
                        'Simple',
                        'Modern',
                      ]
                      .map(
                        (design) => DropdownMenuItem(
                          value: design,
                          child: Text(context.tr(design)),
                        ),
                      )
                      .toList(),
              onChanged: _busy
                  ? null
                  : (value) {
                      if (value != null) select(value);
                    },
            ),
          ),
        ],
      );
    },
  );

  Widget _cvColorPicker() => Builder(
    builder: (context) {
      final selected = _doc.v('_cvColor').isEmpty ? 'Teal' : _doc.v('_cvColor');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('Pick a color'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Wrap(
            children: [
              for (final entry in cvPalette.entries)
                IconButton(
                  key: ValueKey('cv-color-${entry.key}'),
                  tooltip: context.tr(entry.key),
                  isSelected: selected == entry.key,
                  icon: Icon(Icons.circle, color: Color(entry.value)),
                  selectedIcon: Icon(
                    Icons.radio_button_checked,
                    color: Color(entry.value),
                  ),
                  onPressed: _busy
                      ? null
                      : () {
                          _doc.values['_cvColor'] = entry.key;
                          _pdf = null;
                          setState(() {});
                          _schedule();
                        },
                ),
            ],
          ),
        ],
      );
    },
  );

  Widget _previewContent() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _field(
        const GuidedField(
          'title',
          'Document Title',
          'You can change the automatic title',
          max: 150,
        ),
      ),
      if (_doc.type == 'Formal Letter') _logoActions(),
      if (_documentLogo case final logo?)
        Align(
          alignment: Alignment.centerLeft,
          child: Image.memory(logo, width: 96, height: 54, fit: BoxFit.contain),
        ),
      if (_isWritingDocument) ...[
        Wrap(
          spacing: 8,
          children: [
            _aiAction(
              'AI Improve',
              'Improve the supplied draft for clarity.',
              replaceDraft: true,
            ),
            _aiAction(
              'Grammar Fix',
              'Correct grammar, spelling and punctuation in the supplied draft. Keep the original tone.',
              replaceDraft: true,
            ),
            if (_doc.type == 'Job Application')
              _aiAction(
                'Regenerate Draft',
                'Write a fresh job application using the supplied applicant facts.',
                replaceDraft: true,
              ),
            PopupMenuButton<String>(
              enabled: !_busy,
              tooltip: context.tr('Change tone'),
              onSelected: (tone) => _documentAi(
                'Change tone',
                'Rewrite the supplied draft in a $tone tone.',
                replaceDraft: true,
              ),
              itemBuilder: (_) => [
                for (final tone in ['Formal', 'Professional', 'Simple'])
                  PopupMenuItem(value: tone, child: Text(context.tr(tone))),
              ],
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(context.tr('Change tone')),
              ),
            ),
          ],
        ),
        if (_isWordDocument) ...[
          DropdownButtonFormField<String>(
            initialValue: _doc.v('_cvFont') == 'Serif' ? 'Serif' : 'Sans Serif',
            decoration: InputDecoration(labelText: context.tr('Font')),
            items: [
              for (final font in ['Sans Serif', 'Serif'])
                DropdownMenuItem(value: font, child: Text(context.tr(font))),
            ],
            onChanged: _busy
                ? null
                : (font) {
                    if (font == null) return;
                    setState(() {
                      _doc.values['_cvFont'] = font;
                      _pdf = null;
                    });
                    _schedule();
                  },
          ),
          _field(_doc.fields.firstWhere((field) => field.id == 'signature')),
        ],
      ],
      if (_doc.type == 'CV / Resume') ...[
        _cvReviewSection(
          Icons.auto_awesome,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _field(_doc.fields.firstWhere((f) => f.id == 'cvSummary')),
              OutlinedButton.icon(
                onPressed: _busy ? null : _generateCvSummary,
                icon: const Icon(Icons.auto_awesome),
                label: Text(
                  context.tr(
                    _doc.v('cvSummary').isEmpty
                        ? 'Generate Professional Summary'
                        : 'Improve with AI',
                  ),
                ),
              ),
            ],
          ),
        ),
        _cvTemplatePicker(),
      ],
      if (_doc.type == 'CV / Resume' &&
          !referenceCvDesigns.contains(_doc.design) &&
          !['BD Traditional', 'ATS Friendly'].contains(_doc.design))
        DropdownButtonFormField<String>(
          key: const ValueKey('cv-font'),
          initialValue: _doc.v('_cvFont') == 'Serif' ? 'Serif' : 'Sans Serif',
          decoration: InputDecoration(
            labelText: context.tr('Font'),
            border: const OutlineInputBorder(),
          ),
          items: ['Sans Serif', 'Serif']
              .map(
                (font) => DropdownMenuItem(
                  value: font,
                  child: Text(context.tr(font)),
                ),
              )
              .toList(),
          onChanged: _busy
              ? null
              : (font) {
                  if (font == null) return;
                  _doc.values['_cvFont'] = font;
                  _pdf = null;
                  setState(() {});
                  _schedule();
                },
        ),
      if (_doc.type == 'CV / Resume' &&
          _doc.cvPhoto.isNotEmpty &&
          !['BD Traditional', ...referenceCvDesigns].contains(_doc.design))
        Text(
          context.tr(
            'Photos are included in Modern Sidebar, BD Classic and BD Traditional.',
          ),
        ),
      const SizedBox(height: 16),
      if (_doc.type != 'Invoice')
        ExpansionTile(
          title: Text(context.tr('Edit draft text')),
          children: [
            TextField(
              key: const ValueKey('guided-preview-text'),
              controller: _preview,
              enabled: !_busy,
              minLines: 8,
              maxLines: 18,
              maxLength: 20000,
              onChanged: (value) {
                _doc.preview = value;
                _cvReviewText = null;
                _pdf = null;
                _schedule();
                setState(() {});
              },
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                helperText: context.tr(
                  'Changes here are included in your PDF.',
                ),
              ),
            ),
          ],
        ),
      if (_doc.type == 'CV / Resume' && _doc.design == 'Modern Sidebar')
        _cvColorPicker(),
      if (_doc.type == 'CV / Resume') _cvSectionControls(),
      if (_doc.type == 'CV / Resume' &&
          referenceCvDesigns.contains(_doc.design))
        CvReferencePaper(
          content: _preview.text,
          design: _doc.design,
          color: _doc.v('_cvColor').isEmpty ? 'Teal' : _doc.v('_cvColor'),
          photo: _doc.cvPhoto.isEmpty ? null : base64Decode(_doc.cvPhoto),
        )
      else if (_doc.type == 'CV / Resume' && _doc.design == 'BD Traditional')
        BdCvPaper(
          title: _doc.title,
          content: _preview.text,
          photo: _doc.cvPhoto.isEmpty ? null : base64Decode(_doc.cvPhoto),
        )
      else
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(
              color: _doc.design == 'Modern' && _doc.type == 'CV / Resume'
                  ? const Color(0xff4355c8)
                  : Colors.grey.shade300,
              width: _doc.design == 'Modern' ? 2 : 1,
            ),
            borderRadius: BorderRadius.circular(8),
          ),
          child: MarkdownBody(
            data: _documentOutput,
            imageBuilder: (uri, title, alt) => Text(alt ?? ''),
            selectable: true,
            styleSheet:
                MarkdownStyleSheet.fromTheme(
                  ThemeData(
                    textTheme: Typography.material2021().englishLike.merge(
                      Typography.material2021().black,
                    ),
                  ),
                ).copyWith(
                  p: TextStyle(
                    color: Colors.black,
                    fontFamily: _doc.v('_cvFont') == 'Serif'
                        ? 'serif'
                        : 'JiggoSans',
                    fontFamilyFallback: ['JiggoBengali'],
                    fontSize: 14,
                  ),
                  h1: TextStyle(
                    fontFamily: _doc.v('_cvFont') == 'Serif'
                        ? 'serif'
                        : 'JiggoSans',
                    fontFamilyFallback: const ['JiggoBengali'],
                    color: _doc.design == 'Modern'
                        ? const Color(0xff4355c8)
                        : Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: _doc.design == 'Minimal' ? 26 : 24,
                  ),
                  h2: TextStyle(
                    fontFamily: _doc.v('_cvFont') == 'Serif'
                        ? 'serif'
                        : 'JiggoSans',
                    fontFamilyFallback: const ['JiggoBengali'],
                    color: _doc.design == 'Modern'
                        ? const Color(0xff4355c8)
                        : Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: _doc.design == 'Minimal' ? 15 : 18,
                  ),
                  listBullet: const TextStyle(color: Colors.black),
                ),
          ),
        ),
      if (_remaining != null)
        Text(
          context.tr('AI requests remaining today: {count}', {
            'count': _remaining,
          }),
        ),
      if (_doc.type == 'CV / Resume')
        Card(
          child: ExpansionTile(
            title: Text(context.tr('AI CV Review')),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _reviewCv,
                  icon: const Icon(Icons.rate_review_outlined),
                  label: Text(context.tr('Review my CV')),
                ),
              ),
              if (_cvReviewText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: MarkdownBody(data: _cvReviewText!, selectable: true),
                ),
            ],
          ),
        ),
      if (_doc.aiGenerated)
        AiReportButton(source: 'document', content: _preview.text),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            key: const ValueKey('guided-save-library'),
            onPressed: _busy ? null : () => _deliver('library'),
            icon: const Icon(Icons.library_add_outlined),
            label: Text(context.tr('Save to Library')),
          ),

          if (_isWordDocument)
            OutlinedButton.icon(
              onPressed: _busy ? null : _downloadWord,
              icon: const Icon(Icons.description_outlined),
              label: Text(context.tr('Download Word')),
            ),
          if (_doc.type == 'Job Application')
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      try {
                        final bytes = await PdfExportService.buildDocument(
                          title: _doc.title,
                          content: _documentOutput,
                        );
                        if (!mounted || !_active) return;
                        await showDialog<void>(
                          context: context,
                          builder: (_) => Dialog(
                            child: SizedBox(
                              width: 720,
                              height: 680,
                              child: PdfPreview(
                                build: (_) => bytes,
                                allowPrinting: false,
                                allowSharing: false,
                                canChangeOrientation: false,
                                canChangePageFormat: false,
                              ),
                            ),
                          ),
                        );
                      } catch (_) {
                        if (_active) {
                          setState(
                            () => _notice = 'Unable to open PDF preview.',
                          );
                        }
                      } finally {
                        if (mounted) setState(() => _busy = false);
                      }
                    },
              icon: const Icon(Icons.preview_outlined),
              label: Text(context.tr('Final PDF Preview')),
            ),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _deliver('share'),
            icon: const Icon(Icons.share),
            label: Text(context.tr('Share PDF')),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        context.tr(
          'Forms and new Library PDFs stay on this device. Download a backup to use them elsewhere.',
        ),
      ),
    ],
  );
  bool _leavingForm = false, _backPending = false;
  Future<void> _back() async {
    if (_busy || _backPending) return;
    _backPending = true;
    try {
      FocusManager.instance.primaryFocus?.unfocus();
      if (_returnToReviewFrom != null) {
        setState(() {
          _returnToReviewFrom = null;
          _doc.step = 2;
          _form = GlobalKey<FormState>();
        });
        _top();
        _persist();
        return;
      }
      if (!_loading && !_loadError && _doc.step > 0) {
        setState(() {
          _doc.step--;
          _form = GlobalKey<FormState>();
        });
        _top();
        _persist();
        return;
      }
      _debounce?.cancel();
      _persist();
      await _saveWork;
      if (!mounted) return;
      if (!_loadError && !_loading && _lastSnapshot == null) {
        final leave = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(c.tr('Leave without saving?')),
            content: Text(
              c.tr('Your latest changes could not be saved on this device.'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(c.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(c.tr('Leave')),
              ),
            ],
          ),
        );
        if (!mounted || leave != true) return;
      }
      setState(() => _leavingForm = true);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) Navigator.pop(context);
    } finally {
      _backPending = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final step = _doc.step;
    final isCv = _doc.type == 'CV / Resume';
    final documentWizard = !_loading && !_loadError && !_quick && _active;
    if (!_loading && !_loadError && !_active) {
      return Scaffold(
        appBar: AppBar(title: Text(context.tr(widget.documentType))),
        body: Center(
          child: Text(
            context.tr('Account changed. Reopen this form to continue.'),
          ),
        ),
      );
    }
    final scaffold = PopScope(
      canPop: _leavingForm,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _busy ? null : _back),
          title: Text(
            context.tr(isCv ? 'Create your CV' : widget.documentType),
          ),
          centerTitle: isCv,
          actions: [
            if (!_loading && !_loadError)
              PopupMenuButton<String>(
                tooltip: context.tr('Document options'),
                enabled: !_busy,
                onSelected: (_) => _fresh(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'new',
                    child: Text(context.tr('Start new')),
                  ),
                ],
              ),
          ],
        ),
        bottomNavigationBar: documentWizard ? _wizardNavigation() : null,
        body: SafeArea(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadError
              ? ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(context.tr(_notice ?? 'Unable to load draft.')),
                    TextButton(
                      onPressed: _load,
                      child: Text(context.tr('Retry')),
                    ),
                    if (_owner != null)
                      TextButton(
                        onPressed: _fresh,
                        child: Text(context.tr('Start new')),
                      ),
                  ],
                )
              : Form(
                  key: _form,
                  child: ListView(
                    controller: _scroll,
                    padding: const EdgeInsets.all(20),
                    children: [
                      if (documentWizard)
                        _wizardProgress()
                      else if (!_quick) ...[
                        Text(
                          context.tr('Step {number} of 4', {
                            'number': step + 1,
                          }),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        LinearProgressIndicator(value: (step + 1) / 4),
                        const SizedBox(height: 12),
                        Text(
                          context.tr(
                            [
                              'Basic details',
                              'More details',
                              'Review details',
                              'Preview',
                            ][step],
                          ),
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.tr(
                            'Your form is kept on this device for this account. You can return later.',
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                      if (_busy && !_waitingForUser)
                        const LinearProgressIndicator(),
                      if (_notice != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(context.tr(_notice!)),
                        ),
                      if (_quick)
                        _quickEntry()
                      else if (step == 3)
                        _previewContent()
                      else
                        ..._stepContent(),
                      const SizedBox(height: 20),
                      if (!documentWizard)
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (step > 0)
                              OutlinedButton(
                                onPressed: _busy ? null : _back,
                                child: Text(context.tr('Back')),
                              ),
                            if (step < 3 && !_quick)
                              FilledButton(
                                key: const ValueKey('guided-next'),
                                onPressed: _busy ? null : _next,
                                child: Text(
                                  context.tr(
                                    step < 2
                                        ? 'Next'
                                        : [
                                            'CV / Resume',
                                            'Invoice',
                                          ].contains(_doc.type)
                                        ? 'Preview document'
                                        : 'Create draft',
                                  ),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );

    final theme = Theme.of(context);
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xff5134cc),
      brightness: theme.brightness,
    );
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    return Theme(
      data: theme.copyWith(
        colorScheme: colors,
        scaffoldBackgroundColor: colors.surface,
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: colors.surface,
          foregroundColor: colors.onSurface,
        ),
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          filled: true,
          fillColor: colors.surface,
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
            borderSide: BorderSide(color: colors.primary),
          ),
        ),
        cardTheme: theme.cardTheme.copyWith(color: colors.surfaceContainerLow),
      ),
      child: scaffold,
    );
  }
}

class _QuestionReview extends StatefulWidget {
  final String text;
  const _QuestionReview({required this.text});
  @override
  State<_QuestionReview> createState() => _QuestionReviewState();
}

class _QuestionReviewState extends State<_QuestionReview> {
  late final _text = TextEditingController(text: widget.text);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => AlertDialog(
    scrollable: true,
    title: Text(c.tr('Review the question text')),
    content: TextField(
      controller: _text,
      maxLength: 2000,
      maxLines: 8,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        helperText: c.tr('Correct any reading mistakes before using it.'),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(c),
        child: Text(c.tr('Cancel')),
      ),
      FilledButton(
        onPressed: _text.text.trim().isEmpty || _text.text.length > 2000
            ? null
            : () => Navigator.pop(c, _text.text.trim()),
        child: Text(c.tr('Use this text')),
      ),
    ],
  );
}
