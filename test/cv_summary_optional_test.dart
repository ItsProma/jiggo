import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jiggo/services/guided_document_model.dart';

import 'bd_cv_test.dart' show sampleCv;
import 'guided_document_screen_test.dart' show boot, enter, next, tap, Gateway;
import 'support/memory_guided_drafts.dart';

void main() {
  testWidgets('CV preview and PDF draft keep summary optional without an AI call', (
    t,
  ) async {
    final store = MemoryGuidedDrafts();
    final gateway = Gateway();
    final doc = sampleCv()..step = 2;
    await store.write('A', doc.type, jsonEncode(doc.toJson()));
    await boot(t, doc.type, store, gateway: gateway);
    expect(find.byKey(const ValueKey('guided-cvSummary')), findsNothing);
    await next(t);
    expect(find.text('Design & Preview'), findsOneWidget);
    expect(gateway.calls, 0);
    expect(
      t.widget<TextFormField>(
        find.byKey(const ValueKey('guided-cvSummary')),
      ).controller!.text,
      isEmpty,
    );
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final saved = GuidedDocument.decode(doc.type, await store.read('A', doc.type));
    expect(saved.step, 3);
    expect(saved.v('cvSummary'), isEmpty);
    expect(saved.preview, contains('Sample Applicant'));
    expect(gateway.calls, 0);
  });

  testWidgets('Manual summary survives Back and Next without calling AI', (t) async {
    final store = MemoryGuidedDrafts();
    final gateway = Gateway();
    final doc = sampleCv()..step = 3;
    doc.preview = doc.localContent;
    await store.write('A', doc.type, jsonEncode(doc.toJson()));
    await boot(t, doc.type, store, gateway: gateway);
    const summary = 'I completed HSC and use Microsoft Word.';
    await enter(t, 'cvSummary', summary);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('Skills & Extras'), findsOneWidget);
    await next(t);
    expect(
      t.widget<TextFormField>(
        find.byKey(const ValueKey('guided-cvSummary')),
      ).controller!.text,
      summary,
    );
    expect(gateway.calls, 0);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final saved = GuidedDocument.decode(doc.type, await store.read('A', doc.type));
    expect(saved.v('cvSummary'), summary);
    expect(saved.preview, contains(summary));
  });

  testWidgets('Only the summary button requests AI and limits its prompt to facts', (
    t,
  ) async {
    final store = MemoryGuidedDrafts();
    final gateway = Gateway();
    final doc = sampleCv()..step = 3;
    doc.preview = doc.localContent;
    await store.write('A', doc.type, jsonEncode(doc.toJson()));
    await boot(t, doc.type, store, gateway: gateway);
    expect(gateway.calls, 0);
    await tap(t, find.text('Generate Professional Summary'));
    expect(gateway.calls, 1);
    expect(gateway.brief, contains('Write only one concise Professional Summary'));
    expect(gateway.brief, contains('Do not invent qualifications'));
    expect(gateway.brief, contains('Sample Applicant'));
    expect(
      t.widget<TextFormField>(
        find.byKey(const ValueKey('guided-cvSummary')),
      ).controller!.text,
      contains('Supplied facts only.'),
    );
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    final saved = GuidedDocument.decode(doc.type, await store.read('A', doc.type));
    expect(saved.v('_cvSummaryOnly'), isEmpty);
    expect(saved.v('cvSummary'), contains('Supplied facts only.'));
  });
}
