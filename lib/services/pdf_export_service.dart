import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'bangla_pdf_paginator.dart';

class PdfExportService {
  static bool _containsBangla(String text) {
    return RegExp(r'[\u0980-\u09FF]').hasMatch(text);
  }

  static List<pw.TextSpan> _buildInlineSpans(List<md.Node>? nodes) {
    final spans = <pw.TextSpan>[];

    for (final node in nodes ?? <md.Node>[]) {
      if (node is md.Text) {
        spans.add(pw.TextSpan(text: node.text));
      } else if (node is md.Element) {
        final isBold = node.tag == 'strong' || node.tag == 'b';
        final isItalic = node.tag == 'em' || node.tag == 'i';

        spans.add(
          pw.TextSpan(
            style: pw.TextStyle(
              fontWeight: isBold ? pw.FontWeight.bold : null,
              fontStyle: isItalic ? pw.FontStyle.italic : null,
            ),
            children: _buildInlineSpans(node.children),
          ),
        );
      }
    }

    return spans;
  }

  static Future<void> exportDocument({
    required String title,
    required String content,
  }) async {
    await Printing.sharePdf(
      bytes: await buildDocument(title: title, content: content),
      filename: 'jiggo_document.pdf',
    );
  }

  static Future<Uint8List> buildDocument({
    required String title,
    required String content,
    bool modern = false,
    bool cvMinimal = false,
    bool cvAts = false,
    Uint8List? logo,
    String fontFamily = 'JiggoSans',
  }) async {
    final isBanglaDocument = _containsBangla('$title\n$content');

    if (isBanglaDocument) {
      final pages = await BanglaPdfPaginator.renderPages(
        content: cvMinimal || cvAts ? content : '# $title\n\n$content',
        modern: modern,
        fontFamily: fontFamily,
      );

      final banglaPdf = pw.Document();

      for (var index = 0; index < pages.length; index++) {
        final pageImage = pw.MemoryImage(pages[index]);
        final pageLogo = index == 0 && logo != null
            ? pw.MemoryImage(logo)
            : null;

        banglaPdf.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: pw.EdgeInsets.zero,
            build: (context) => pw.FullPage(
              ignoreMargins: true,
              child: pageLogo == null
                  ? pw.Image(pageImage, fit: pw.BoxFit.fill)
                  : pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(left: 36, top: 16),
                          child: pw.Image(pageLogo, width: 96, height: 42),
                        ),
                        pw.Expanded(
                          child: pw.Image(pageImage, fit: pw.BoxFit.contain),
                        ),
                      ],
                    ),
            ),
          ),
        );
      }

      return banglaPdf.save();
    }

    final englishFontData = await rootBundle.load(
      'assets/fonts/NotoSans-Regular.ttf',
    );
    final banglaFontData = await rootBundle.load(
      'assets/fonts/NotoSansBengali-Regular.ttf',
    );

    final englishFont = fontFamily == 'serif'
        ? pw.Font.times()
        : pw.Font.ttf(englishFontData);
    final banglaFont = pw.Font.ttf(banglaFontData);

    final theme = pw.ThemeData.withFont(
      base: englishFont,
      bold: englishFont,
      fontFallback: [banglaFont],
    );

    final markdownNodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ).parseLines(content.split('\n'));

    final widgets = <pw.Widget>[];

    for (final node in markdownNodes) {
      if (node is! md.Element) continue;

      final tag = node.tag;
      final text = node.textContent.trim();

      if (text.isEmpty) continue;

      if (!cvMinimal &&
          !cvAts &&
          RegExp(r'^h[1-6]$').hasMatch(tag) &&
          text.toLowerCase() == title.trim().toLowerCase()) {
        continue;
      }

      if (RegExp(r'^h[1-6]$').hasMatch(tag)) {
        final level = int.parse(tag.substring(1));

        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 12, bottom: 8),
            child: pw.Text(
              text,
              style: pw.TextStyle(
                fontSize: cvMinimal
                    ? (level == 1 ? 23 : 13)
                    : cvAts
                    ? (level == 1 ? 19 : 14)
                    : (level <= 2 ? 17 : 14),
                color: modern ? PdfColor.fromHex('#4355C8') : PdfColors.black,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
        );
      } else if (tag == 'table') {
        final rows = <List<String>>[];
        void visit(md.Node n) {
          if (n is md.Element) {
            if (n.tag == 'tr') {
              rows.add([
                for (final c in n.children ?? <md.Node>[])
                  if (c is md.Element && (c.tag == 'th' || c.tag == 'td'))
                    c.textContent,
              ]);
            } else {
              for (final c in n.children ?? <md.Node>[]) {
                visit(c);
              }
            }
          }
        }

        visit(node);
        if (rows.isNotEmpty) {
          widgets.add(
            pw.TableHelper.fromTextArray(
              headers: rows.first,
              data: rows.skip(1).toList(),
              headerStyle: pw.TextStyle(
                fontSize: 9,
                fontWeight: pw.FontWeight.bold,
              ),
              cellStyle: const pw.TextStyle(fontSize: 9),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey200,
              ),
              border: pw.TableBorder.all(width: .5),
              cellPadding: const pw.EdgeInsets.all(5),
            ),
          );
        }
      } else if (tag == 'p') {
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 10),
            child: pw.RichText(
              text: pw.TextSpan(
                style: const pw.TextStyle(fontSize: 11, lineSpacing: 4),
                children: _buildInlineSpans(node.children),
              ),
            ),
          ),
        );
      } else if (tag == 'ul' || tag == 'ol') {
        var number = 1;

        for (final child in node.children ?? <md.Node>[]) {
          if (child is! md.Element || child.tag != 'li') {
            continue;
          }

          final prefix = tag == 'ol' ? '${number++}.' : '-';

          widgets.add(
            pw.Padding(
              padding: const pw.EdgeInsets.only(left: 12, bottom: 6),
              child: pw.Text(
                '$prefix ${child.textContent.trim()}',
                style: const pw.TextStyle(fontSize: 11, lineSpacing: 3),
              ),
            ),
          );
        }
      } else {
        widgets.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 8),
            child: pw.Text(text, style: const pw.TextStyle(fontSize: 11)),
          ),
        );
      }
    }

    final pdf = pw.Document();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: pw.EdgeInsets.all(cvMinimal ? 48 : 36),
        theme: theme,
        build: (context) => [
          if (logo != null)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 12),
              child: pw.Image(pw.MemoryImage(logo), width: 96, height: 42),
            ),
          if (!cvMinimal && !cvAts)
            pw.Text(
              title,
              style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold),
            ),
          if (modern)
            pw.Container(
              height: 3,
              color: PdfColor.fromHex('#4355C8'),
              margin: const pw.EdgeInsets.only(top: 10),
            ),
          if (!cvMinimal && !cvAts) pw.SizedBox(height: 20),
          ...widgets,
        ],
      ),
    );

    return pdf.save();
  }
}
