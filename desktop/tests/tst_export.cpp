// SPDX-License-Identifier: GPL-3.0-or-later
// Export Annotations: the Markdown list and the proof PDF (each page on a wider page, its
// annotations written out in the margin).
//
// The documents are the Apple app's test documents (apple/TestData, see its README), so
// both apps export the same files and must agree: the Markdown is compared with the very
// file the Apple app's tests compare theirs with. Every run writes what it exported to
// desktop/tests/output, which git ignores, to open and compare.

#include "engine/AnnotationExport.h"
#include "engine/MuDocument.h"

#include <QDir>
#include <QFile>
#include <QImage>
#include <QTemporaryDir>
#include <QtTest>

using Kind = AnnotationExport::Kind;

class ExportTest : public QObject
{
    Q_OBJECT

private:
    static QString shared(const char *name) { return QStringLiteral(POSTILLA_SHARED_TEST_DATA "/") + QLatin1String(name); }

    static std::shared_ptr<MuDocument> open(const QString &path)
    {
        QString error;
        auto doc = MuDocument::open(path, &error);
        if (!doc)
            qWarning("%s: %s", qPrintable(path), qPrintable(error));
        return doc;
    }

    /// Writes an export to desktop/tests/output.
    static void keep(const QByteArray &data, const QString &name)
    {
        QDir().mkpath(QStringLiteral(POSTILLA_TEST_OUTPUT));
        QFile file(QStringLiteral(POSTILLA_TEST_OUTPUT "/") + name);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(data);
    }

    /// Everything on a page that's inside `rect`.
    static QString text(const MuDocument &doc, int page, QRectF rect) { return doc.textInRect(page, rect); }

private slots:
    /// The Apple app's marks, read here: each Replace paired with its caret by /IRT.
    void appleMarksReadAsEdits()
    {
        auto doc = open(shared("export-marks.pdf"));
        QVERIFY(doc);
        QList<AnnotationExport::Entry> entries;
        for (const auto &entry : AnnotationExport::entries(*doc))
            if (entry.page == 0)
                entries << entry;
        QCOMPARE(entries.size(), 5);
        const QList<Kind> kinds { Kind::Replace, Kind::Delete, Kind::Insert, Kind::Highlight, Kind::Note };
        for (int i = 0; i < 5; ++i) {
            QCOMPARE(entries[i].kind, kinds[i]);
            QCOMPARE(entries[i].number, i + 1);
        }
        QCOMPARE(entries[0].marked, QStringLiteral("teh"));
        QCOMPARE(entries[0].text, QStringLiteral("the"));
        QCOMPARE(entries[1].marked, QStringLiteral("very very"));
        QCOMPARE(entries[2].text, QStringLiteral("not"));
        QCOMPARE(entries[2].before, QStringLiteral("is"));
        QCOMPARE(entries[2].after, QStringLiteral("good"));
        QCOMPARE(entries[3].marked, QStringLiteral("Pack my box"));
        QCOMPARE(entries[3].comment, QStringLiteral("Check the quote"));
        QCOMPARE(entries[4].comment, QStringLiteral("Rewrite this paragraph\nfor clarity"));
    }

    /// The same Markdown as the Apple app writes, to the letter.
    void markdownMatchesTheAppleApp()
    {
        auto doc = open(shared("export-marks.pdf"));
        QVERIFY(doc);
        const QString markdown = AnnotationExport::markdown(*doc, QStringLiteral("Draft"));
        keep(markdown.toUtf8(), QStringLiteral("export-marks.md"));
        QFile expected(shared("export-marks.md"));
        QVERIFY(expected.open(QIODevice::ReadOnly));
        QCOMPARE(markdown, QString::fromUtf8(expected.readAll()));
    }

    void markdownEscapesFormatting()
    {
        QCOMPARE(AnnotationExport::escaped(QStringLiteral("a*b_c `d` [e]")),
                 QStringLiteral("a\\*b\\_c \\`d\\` \\[e\\]"));
    }

    /// Marks made here read as the Apple app's do.
    void desktopMarksReadAsEdits()
    {
        QTemporaryDir dir;
        const QString path = dir.filePath(QStringLiteral("text.pdf"));
        QVERIFY(QFile::copy(QStringLiteral(POSTILLA_TEST_DATA "/text.pdf"), path));
        auto doc = open(path);
        QVERIFY(doc);
        const auto quick = doc->search(0, QStringLiteral("quick"));
        QVERIFY(!quick.isEmpty());
        const int replace = doc->replaceText(0, { quick.first().rects.first() }, Qt::red);
        QVERIFY(replace > 0);
        QVERIFY(doc->setAnnotationContents(0, replace, QStringLiteral("slow")));
        const auto brown = doc->search(0, QStringLiteral("brown"));
        QVERIFY(!brown.isEmpty());
        const QRectF word = brown.first().rects.first();
        const int insert = doc->addCaret(0, MuDocument::caretRect(word.right(), word), Qt::blue);
        QVERIFY(insert > 0);
        QVERIFY(doc->setAnnotationContents(0, insert, QStringLiteral("red")));
        const int del = doc->addMarkup(0, MuDocument::AnnotationKind::StrikeOut,
                                       { doc->search(0, QStringLiteral("again and again")).first().rects.first() },
                                       Qt::red);
        QVERIFY(del > 0);

        const auto entries = AnnotationExport::entries(*doc);
        QCOMPARE(entries.size(), 3);
        QCOMPARE(entries[0].kind, Kind::Replace);
        QCOMPARE(entries[0].marked, QStringLiteral("quick"));
        QCOMPARE(entries[0].text, QStringLiteral("slow"));
        QCOMPARE(entries[1].kind, Kind::Insert);
        QCOMPARE(entries[1].text, QStringLiteral("red"));
        QCOMPARE(entries[1].before, QStringLiteral("brown"));
        QCOMPARE(entries[1].after, QStringLiteral("fox"));
        QCOMPARE(entries[2].kind, Kind::Delete);
        QCOMPARE(entries[2].marked, QStringLiteral("again and again"));
        const QString markdown = AnnotationExport::markdown(*doc, QStringLiteral("Text"));
        QVERIFY2(markdown.contains(QStringLiteral("1. **Replace** “quick” → “slow”")), qPrintable(markdown));
        QVERIFY2(markdown.contains(QStringLiteral("2. **Insert** “red” after “brown”")), qPrintable(markdown));
    }

    void drawingsWithoutANoteAreLeftOut()
    {
        QTemporaryDir dir;
        const QString path = dir.filePath(QStringLiteral("marks.pdf"));
        QVERIFY(QFile::copy(shared("export-marks.pdf"), path));
        auto doc = open(path);
        QVERIFY(doc);
        auto count = [&] {
            int n = 0;
            for (const auto &entry : AnnotationExport::entries(*doc))
                n += entry.page == 0;
            return n;
        };
        const int ink = doc->addInk(0, { { QPointF(300, 600), QPointF(350, 650) } }, Qt::black, 2);
        QVERIFY(ink > 0);
        QCOMPARE(count(), 5);
        QVERIFY(doc->setAnnotationContents(0, ink, QStringLiteral("Arrow here")));
        QCOMPARE(count(), 6);
    }

    void proofPutsEachPageBesideItsNotes()
    {
        auto doc = open(shared("export-marks.pdf"));
        QVERIFY(doc);
        QString error;
        const QByteArray data = AnnotationExport::marginPdf(*doc, &error);
        QVERIFY2(!data.isEmpty(), qPrintable(error));
        keep(data, QStringLiteral("export-marks proof.pdf"));
        auto proof = MuDocument::openData(data, &error);
        QVERIFY2(proof, qPrintable(error));
        QCOMPARE(proof->pageCount(), 2);
        const qreal margin = AnnotationExport::Layout::marginWidth(612);
        QCOMPARE(proof->pageSize(0), QSizeF(612 + margin, 792));
        // The page's own text, and the edits in the margin beside it.
        const QString page = text(*proof, 0, QRectF(0, 0, 612, 792));
        QVERIFY2(page.contains(QStringLiteral("The quick brown fox jumps over teh lazy dog")), qPrintable(page));
        QVERIFY(!page.contains(QStringLiteral("REPLACE")));
        const QString notes = text(*proof, 0, QRectF(612, 0, margin, 792));
        for (const char *word : { "REPLACE", "DELETE", "INSERT", "HIGHLIGHT", "NOTE", "Check the quote", "for clarity",
                                  "after “is”", "teh", "the" })
            QVERIFY2(notes.contains(QString::fromUtf8(word)), word);
        QVERIFY(!notes.contains(QStringLiteral("quick brown")));
        // The proof has no annotations of its own: they're drawn.
        QVERIFY(proof->annotations(0).isEmpty());
    }

    /// Printing some pages with notes in the margin: only those, as they'd be exported.
    void proofOfSomePages()
    {
        auto doc = open(shared("export-marks.pdf"));
        QVERIFY(doc);
        QString error;
        const QByteArray data = AnnotationExport::marginPdf(*doc, &error, { 1 });
        QVERIFY2(!data.isEmpty(), qPrintable(error));
        keep(data, QStringLiteral("export-marks proof, page 2.pdf"));
        auto proof = MuDocument::openData(data, &error);
        QVERIFY2(proof, qPrintable(error));
        QCOMPARE(proof->pageCount(), 1);
        const QString all = text(*proof, 0, QRectF(QPointF(), proof->pageSize(0)));
        QVERIFY2(all.contains(QStringLiteral("Page 2")), qPrintable(all));
        QVERIFY2(!all.contains(QStringLiteral("Page 1")), qPrintable(all));
    }

    void notesThatDontFitContinueOnTheNextPage()
    {
        auto doc = open(shared("export-overflow.pdf"));
        QVERIFY(doc);
        QString error;
        const QByteArray data = AnnotationExport::marginPdf(*doc, &error);
        QVERIFY2(!data.isEmpty(), qPrintable(error));
        keep(data, QStringLiteral("export-overflow proof.pdf"));
        auto proof = MuDocument::openData(data, &error);
        QVERIFY(proof);
        QVERIFY(proof->pageCount() > 1);
        const QSizeF size = proof->pageSize(0);
        const QRectF all(QPointF(), size);
        QVERIFY(text(*proof, 0, all).contains(QStringLiteral("more on the next page")));
        QVERIFY(text(*proof, 1, all).contains(QStringLiteral("Page 1: notes continued")));
        // Every note is somewhere, once.
        QString everything;
        for (int i = 0; i < proof->pageCount(); ++i)
            everything += text(*proof, i, all).simplified() + QLatin1Char(' ');
        for (int i = 1; i <= 30; ++i)
            QVERIFY2(everything.count(QStringLiteral("Note %1. ").arg(i)) == 1, qPrintable(QString::number(i)));
    }

    /// A turned page is shown turned, as on screen.
    void rotatedPagesAreDrawnAsShown()
    {
        auto doc = open(shared("export-rotated.pdf"));
        QVERIFY(doc);
        QString error;
        const QByteArray data = AnnotationExport::marginPdf(*doc, &error);
        QVERIFY2(!data.isEmpty(), qPrintable(error));
        keep(data, QStringLiteral("export-rotated proof.pdf"));
        auto proof = MuDocument::openData(data, &error);
        QVERIFY(proof);
        QCOMPARE(proof->pageCount(), 4);
        // The black square's centre on each page as shown (points from the top-left).
        const QList<QPointF> centres { { 40, 160 }, { 40, 40 }, { 260, 40 }, { 160, 260 } };
        for (int i = 0; i < 4; ++i) {
            const QSizeF shown = doc->pageSize(i);
            QCOMPARE(shown, i % 2 ? QSizeF(200, 300) : QSizeF(300, 200));
            const QImage image = proof->render(i, 1, &error);
            QVERIFY2(!image.isNull(), qPrintable(error));
            const QPointF c = centres[i];
            QVERIFY2(qGray(image.pixel(c.toPoint())) < 50, qPrintable(QString::number(i * 90)));
            const QPointF elsewhere(shown.width() - c.x(), shown.height() - c.y());
            QVERIFY2(qGray(image.pixel(elsewhere.toPoint())) > 200, qPrintable(QString::number(i * 90)));
        }
    }

    /// The README's picture: its proof, to compare with the Apple app's.
    void readmeExample()
    {
        auto doc = open(shared("readme-example.pdf"));
        QVERIFY(doc);
        const auto entries = AnnotationExport::entries(*doc);
        QCOMPARE(entries.size(), 6);
        QCOMPARE(entries[5].kind, Kind::Insert);
        QCOMPARE(entries[5].before, QStringLiteral("cannot"));
        QString error;
        const QByteArray data = AnnotationExport::marginPdf(*doc, &error);
        QVERIFY2(!data.isEmpty(), qPrintable(error));
        keep(data, QStringLiteral("readme-example proof.pdf"));
        const QString markdown = AnnotationExport::markdown(*doc, QStringLiteral("Introduction"));
        keep(markdown.toUtf8(), QStringLiteral("readme-example.md"));
        QFile expected(shared("readme-example.md"));
        QVERIFY(expected.open(QIODevice::ReadOnly));
        QCOMPARE(markdown, QString::fromUtf8(expected.readAll()));
    }
};

QTEST_GUILESS_MAIN(ExportTest)
#include "tst_export.moc"
