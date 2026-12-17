// SPDX-License-Identifier: GPL-3.0-or-later
#include "AnnotationExport.h"

extern "C" {
#include <mupdf/fitz.h>
}

#include <QHash>
#include <QScopeGuard>

#include <algorithm>
#include <cmath>
#include <vector>

// MuPDF reports errors with longjmp, which skips C++ destructors. So every MuPDF call
// here goes through mu(), whose fz_try holds C calls only and turns an error into a C++
// exception (MuError); what MuPDF made is dropped by scope guards.

namespace AnnotationExport {

using Kind = AnnotationExport::Kind;
using AKind = MuDocument::AnnotationKind;

QString title(Kind kind)
{
    switch (kind) {
    case Kind::Replace: return QStringLiteral("Replace");
    case Kind::Delete: return QStringLiteral("Delete");
    case Kind::Insert: return QStringLiteral("Insert");
    case Kind::Highlight: return QStringLiteral("Highlight");
    case Kind::Underline: return QStringLiteral("Underline");
    case Kind::Squiggly: return QStringLiteral("Squiggly");
    case Kind::Note: return QStringLiteral("Note");
    case Kind::TextBox: return QStringLiteral("Text box");
    case Kind::Drawing: return QStringLiteral("Drawing");
    case Kind::Line: return QStringLiteral("Line");
    case Kind::Area: return QStringLiteral("Area");
    case Kind::Oval: return QStringLiteral("Oval");
    }
    return {};
}

// ---- Entries ------------------------------------------------------------------

namespace {

/// A note's text, trimmed, with its line breaks as "\n".
QString clean(QString text)
{
    text.replace(QLatin1String("\r\n"), QLatin1String("\n"));
    text.replace(QLatin1Char('\r'), QLatin1Char('\n'));
    return text.trimmed();
}

/// The text marked by `lines`, each line read across its middle (its box may reach into
/// the next line) and a point in from its ends (where the next character may start), as
/// PDFKit reads it in the Apple app.
QString markedText(const MuDocument &document, int page, const QList<QRectF> &lines)
{
    QStringList parts;
    for (const QRectF &r : lines) {
        const qreal inset = std::min<qreal>(1, std::max(r.width(), r.height()) / 4);
        const QString part = document.textInRect(page, document.lineCore(page, r, inset)).simplified();
        if (!part.isEmpty())
            parts << part;
    }
    return parts.join(QLatin1Char(' '));
}

/// The word just before an Insert caret and the one just after it, on its line.
void wordsAround(const MuDocument &document, int page, const QRectF &caret, QString *before, QString *after)
{
    qreal x = 0;
    QRectF character;
    // The caret's point is at its top, at about the baseline.
    for (const qreal dy : { -1.0, 2.0, -3.0 }) {
        if (!document.insertionPoint(page, QPointF(caret.center().x(), caret.top() + dy), &x, &character))
            continue;
        const QRectF band(character.left(), character.top() + character.height() * 0.3, 0, character.height() * 0.4);
        const QString left = document.textInRect(page, QRectF(x - 120, band.top(), 119.5, band.height()))
                                 .simplified();
        const QString right = document.textInRect(page, QRectF(x + 0.5, band.top(), 120, band.height()))
                                  .simplified();
        const QStringList leftWords = left.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        const QStringList rightWords = right.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        if (!leftWords.isEmpty())
            *before = leftWords.last();
        if (!rightWords.isEmpty())
            *after = rightWords.first();
        return;
    }
}

}

QList<Entry> entries(const MuDocument &document)
{
    QList<Entry> result;
    for (int page = 0; page < document.pageCount(); ++page) {
        const QList<MuDocument::Annotation> all = document.annotations(page);
        auto byId = [&all](int id) -> const MuDocument::Annotation * {
            for (const auto &a : all)
                if (a.id == id)
                    return &a;
            return nullptr;
        };
        QList<Entry> onPage;
        for (const MuDocument::Annotation &a : all) {
            Entry entry;
            entry.page = page;
            entry.color = a.color;
            entry.comment = clean(a.contents);
            entry.anchor = a.rect.topRight();
            entry.place = a.rect.topLeft();
            switch (a.kind) {
            case AKind::Caret: {
                // The caret's point is the middle of its top; the number goes by its foot.
                entry.anchor = a.rect.bottomRight();
                // Its point, raised to the middle of the line it points into (a caret is
                // half as tall as its line, its point a little above the line's foot).
                entry.place = QPointF(a.rect.center().x(), a.rect.top() - a.rect.height() * 0.56);
                entry.text = entry.comment;
                entry.comment.clear();
                const MuDocument::Annotation *strike = a.partner ? byId(a.partner) : nullptr;
                if (strike && a.replaces) {
                    entry.kind = Kind::Replace;
                    entry.marked = markedText(document, page, strike->lines);
                    entry.color = strike->color;
                    const QString strikeNote = clean(strike->contents);
                    if (strikeNote != entry.text)
                        entry.comment = strikeNote;
                } else {
                    entry.kind = Kind::Insert;
                    wordsAround(document, page, a.rect, &entry.before, &entry.after);
                }
                break;
            }
            case AKind::StrikeOut:
                // A Replace mark is written out once, as its caret.
                if (a.partner)
                    continue;
                entry.kind = Kind::Delete;
                break;
            case AKind::Highlight: entry.kind = Kind::Highlight; break;
            case AKind::Underline: entry.kind = Kind::Underline; break;
            case AKind::Squiggly: entry.kind = Kind::Squiggly; break;
            case AKind::Note: entry.kind = Kind::Note; break;
            case AKind::TextBox:
                entry.kind = Kind::TextBox;
                entry.text = entry.comment;
                entry.comment.clear();
                break;
            case AKind::Ink: entry.kind = a.linePoints.isEmpty() ? Kind::Drawing : Kind::Line; break;
            case AKind::Area: entry.kind = Kind::Area; break;
            case AKind::Other:
                if (a.subtype != QLatin1String("Circle"))
                    continue;
                entry.kind = Kind::Oval;
                break;
            }
            if (!a.lines.isEmpty() && (a.kind == AKind::Highlight || a.kind == AKind::Underline
                                       || a.kind == AKind::Squiggly || a.kind == AKind::StrikeOut)) {
                entry.marked = markedText(document, page, a.lines);
                entry.anchor = a.lines.first().topRight();
                entry.place = QPointF(a.lines.first().left(), a.lines.first().center().y());
            }
            switch (entry.kind) {
            case Kind::Note:
                if (entry.comment.isEmpty())
                    continue;
                break;
            case Kind::TextBox:
                if (entry.text.isEmpty())
                    continue;
                break;
            case Kind::Drawing:
            case Kind::Line:
            case Kind::Area:
            case Kind::Oval:
                if (entry.comment.isEmpty())
                    continue;
                break;
            default:
                break;
            }
            onPage << entry;
        }
        // Top to bottom, then left to right along a line.
        std::stable_sort(onPage.begin(), onPage.end(), [](const Entry &a, const Entry &b) {
            if (std::abs(a.place.y() - b.place.y()) > 3)
                return a.place.y() < b.place.y();
            return a.place.x() < b.place.x();
        });
        for (Entry &entry : onPage) {
            entry.number = int(result.size()) + 1;
            result << entry;
        }
    }
    return result;
}

// ---- Markdown -----------------------------------------------------------------

QString escaped(const QString &text)
{
    QString result;
    result.reserve(text.size());
    for (const QChar c : text) {
        if (QStringLiteral("\\`*_<[]").contains(c))
            result += QLatin1Char('\\');
        result += c;
    }
    return result;
}

namespace {

QString pageHeading(const MuDocument &document, int page)
{
    Q_UNUSED(document)
    return QStringLiteral("Page %1").arg(page + 1);
}

/// Where an insertion goes, in words: after the word before it, else before the one after.
bool placement(const Entry &entry, QString *where, QString *word)
{
    if (!entry.before.isEmpty()) {
        *where = QStringLiteral("after");
        *word = entry.before;
        return true;
    }
    if (!entry.after.isEmpty()) {
        *where = QStringLiteral("before");
        *word = entry.after;
        return true;
    }
    return false;
}

QString quote(QString text)
{
    text.replace(QLatin1Char('\n'), QLatin1Char(' '));
    return QStringLiteral("“%1”").arg(escaped(text));
}

QString summary(const Entry &entry)
{
    switch (entry.kind) {
    case Kind::Replace:
        return QStringLiteral(" %1 → %2").arg(quote(entry.marked), quote(entry.text));
    case Kind::Delete:
        return QLatin1Char(' ') + quote(entry.marked);
    case Kind::Insert: {
        QString where, word;
        QString result = QLatin1Char(' ') + quote(entry.text);
        if (placement(entry, &where, &word))
            result += QStringLiteral(" %1 %2").arg(where, quote(word));
        return result;
    }
    case Kind::Highlight:
    case Kind::Underline:
    case Kind::Squiggly:
        return entry.marked.isEmpty() ? QString() : QLatin1Char(' ') + quote(entry.marked);
    case Kind::TextBox:
        return QLatin1Char(' ') + quote(entry.text);
    default:
        return {};
    }
}

}

QString markdown(const MuDocument &document, const QString &title)
{
    return markdown(entries(document), document, title);
}

QString markdown(const QList<Entry> &entries, const MuDocument &document, const QString &title)
{
    QStringList lines { QStringLiteral("# %1: annotations").arg(title), QString() };
    if (entries.isEmpty())
        lines << QStringLiteral("No annotations.");
    int page = -1;
    for (qsizetype i = 0; i < entries.size(); ++i) {
        const Entry &entry = entries[i];
        if (entry.page != page) {
            page = entry.page;
            lines << QStringLiteral("## ") + pageHeading(document, page) << QString();
        }
        const QString indent(QStringLiteral("%1. ").arg(entry.number).size(), QLatin1Char(' '));
        QStringList body { QStringLiteral("%1. **%2**").arg(entry.number).arg(AnnotationExport::title(entry.kind))
                           + summary(entry) };
        if (!entry.comment.isEmpty()) {
            for (const QString &line : entry.comment.split(QLatin1Char('\n')))
                body << indent + escaped(line);
        }
        // A hard line break (CommonMark's backslash) between the lines of one item.
        lines << body.join(QStringLiteral("\\\n"));
        // A blank line closes the page's list.
        if (i + 1 == entries.size() || entries[i + 1].page != page)
            lines << QString();
    }
    return lines.join(QLatin1Char('\n'));
}

// ---- The proof ----------------------------------------------------------------

namespace Layout {
qreal marginWidth(qreal pageWidth) { return std::max<qreal>(216, std::round(pageWidth * 0.6)); }
constexpr float padding = 14;
constexpr float header = 26;
constexpr float gap = 6;
constexpr float badge = 11;
constexpr float pageBadge = 9;
constexpr float titleSize = 7.5f;
constexpr float bodySize = 9.5f;
}

namespace {

struct MuError
{
    QString message;
};

/// Runs `calls` (MuPDF calls only) and throws MuError if MuPDF reports an error.
template<typename Calls>
void mu(fz_context *ctx, Calls &&calls)
{
    fz_try(ctx)
        calls();
    fz_catch(ctx)
        throw MuError { QString::fromUtf8(fz_caught_message(ctx)) };
}

struct Rgb
{
    float c[3] = { 0, 0, 0 };
};

Rgb rgb(const QColor &color)
{
    const QColor c = color.toRgb();
    return { { float(c.redF()), float(c.greenF()), float(c.blueF()) } };
}

Rgb gray(float level) { return { { level, level, level } }; }

float luminance(const Rgb &c) { return 0.2126f * c.c[0] + 0.7152f * c.c[1] + 0.0722f * c.c[2]; }

/// A mark's colour made dark enough for lines and text on white.
Rgb ink(const QColor &color)
{
    Rgb c = rgb(color);
    const float l = luminance(c);
    if (l > 0.55f)
        for (float &v : c.c)
            v *= 0.55f / l;
    return c;
}

enum Face { Regular, Bold, Italic, FaceCount };

/// A stretch of text in one style.
struct Span
{
    QString text;
    Face face = Regular;
    float size = Layout::bodySize;
    Rgb color;
    bool strike = false;
    Rgb strikeColor;
    float tracking = 0;
};

struct Glyph
{
    fz_font *font = nullptr; ///< not kept: the Fonts' own or MuPDF's fallback fonts
    int gid = 0;
    int unicode = 0;
    float x = 0;
    float advance = 0;
    int span = 0;
};

struct TextLine
{
    std::vector<Glyph> glyphs;
    float ascent = 0;
    float height = 0;
    float top = 0;          ///< from the top of the text
};

/// The text faces, and glyph measurements, kept for one export.
struct Fonts
{
    fz_font *faces[FaceCount] = {};
    QHash<quint64, std::pair<fz_font *, int>> glyphs;
    QHash<quint64, float> advances;

    void load(fz_context *ctx)
    {
        mu(ctx, [&] {
            faces[Regular] = fz_new_base14_font(ctx, "Helvetica");
            faces[Bold] = fz_new_base14_font(ctx, "Helvetica-Bold");
            faces[Italic] = fz_new_base14_font(ctx, "Helvetica-Oblique");
        });
    }
    void drop(fz_context *ctx)
    {
        for (fz_font *&font : faces) {
            fz_drop_font(ctx, font);
            font = nullptr;
        }
    }
    /// The glyph for `unicode` in `face` or a fallback font, and its advance at size 1.
    /// Throws MuError.
    std::pair<fz_font *, int> glyph(fz_context *ctx, Face face, int unicode, float *advance)
    {
        const quint64 key = (quint64(face) << 32) | quint32(unicode);
        auto found = glyphs.find(key);
        if (found == glyphs.end()) {
            fz_font *font = nullptr;
            int gid = 0;
            float width = 0.5f;
            fz_font *base = faces[face];
            mu(ctx, [&] {
                gid = fz_encode_character_with_fallback(ctx, base, unicode, 0, 0, &font);
                if (font)
                    width = fz_advance_glyph(ctx, font, gid, 0);
            });
            found = glyphs.insert(key, { font, gid });
            advances.insert(key, width);
        }
        *advance = advances.value(key);
        return *found;
    }
};

/// Lays out `spans` in `width` points: wrapped between words, a "\n" starting a new
/// paragraph. Throws MuError.
std::vector<TextLine> lay(fz_context *ctx, Fonts &fonts, const std::vector<Span> &spans, float width, float *height)
{
    struct Piece
    {
        std::vector<Glyph> glyphs;
        float width = 0;
        bool space = false;
        bool newline = false;
        float size = 0;
    };
    // Words, spaces and line breaks.
    std::vector<Piece> pieces;
    for (int s = 0; s < int(spans.size()); ++s) {
        const Span &span = spans[std::size_t(s)];
        const QList<uint> codes = span.text.toUcs4();
        for (const uint code : codes) {
            if (code == '\n') {
                pieces.push_back({ {}, 0, false, true, span.size });
                continue;
            }
            const bool space = code == ' ';
            if (pieces.empty() || pieces.back().space != space || pieces.back().newline || space)
                pieces.push_back({ {}, 0, space, false, span.size });
            float advance = 0;
            const auto [font, gid] = fonts.glyph(ctx, span.face, int(code), &advance);
            Glyph glyph { font, gid, int(code), 0, advance * span.size + span.tracking, s };
            Piece &piece = pieces.back();
            piece.glyphs.push_back(glyph);
            piece.width += glyph.advance;
            piece.size = std::max(piece.size, span.size);
        }
    }

    std::vector<TextLine> lines(1);
    float x = 0;
    float lineSize = 0;
    float top = 0;
    auto finish = [&](float extra) {
        TextLine &line = lines.back();
        const float size = lineSize > 0 ? lineSize : Layout::bodySize;
        line.ascent = size * 0.95f;
        line.height = size * 1.22f;
        line.top = top;
        top += line.height + extra;
        lines.emplace_back();
        x = 0;
        lineSize = 0;
    };
    auto place = [&](const Glyph &g, float size) {
        Glyph placed = g;
        placed.x = x;
        x += g.advance;
        lines.back().glyphs.push_back(placed);
        lineSize = std::max(lineSize, size);
    };
    for (const Piece &piece : pieces) {
        if (piece.newline) {
            lineSize = std::max(lineSize, piece.size);
            finish(1.5f);
            continue;
        }
        if (piece.space) {
            if (x > 0)
                for (const Glyph &g : piece.glyphs)
                    place(g, piece.size);
            continue;
        }
        if (x > 0 && x + piece.width > width) {
            // Spaces at the end of the line don't count.
            while (!lines.back().glyphs.empty() && lines.back().glyphs.back().unicode == ' ')
                lines.back().glyphs.pop_back();
            finish(0);
        }
        for (const Glyph &g : piece.glyphs) {
            // A word wider than the line breaks where it must.
            if (x > 0 && x + g.advance > width)
                finish(0);
            place(g, piece.size);
        }
    }
    if (!lines.back().glyphs.empty() || lines.size() == 1)
        finish(0);
    lines.pop_back();
    *height = lines.empty() ? 0 : lines.back().top + lines.back().height;
    return lines;
}

/// Draws laid-out lines with the top of the text at `origin`. Throws MuError.
void drawLines(fz_context *ctx, fz_device *dev, const std::vector<TextLine> &lines, const std::vector<Span> &spans,
               fz_point origin, float maxHeight = 1e9f)
{
    fz_colorspace *rgbSpace = fz_device_rgb(ctx);
    for (const TextLine &line : lines) {
        if (line.top + line.height > maxHeight + 0.5f)
            break;
        const float baseline = origin.y + line.top + line.ascent;
        // One text object per span on the line (each has its colour).
        for (int s = 0; s < int(spans.size()); ++s) {
            const Span &span = spans[std::size_t(s)];
            fz_text *text = nullptr;
            fz_path *strike = nullptr;
            fz_stroke_state *stroke = nullptr;
            const auto drop = qScopeGuard([&] {
                fz_drop_text(ctx, text);
                fz_drop_path(ctx, strike);
                fz_drop_stroke_state(ctx, stroke);
            });
            float first = -1, last = 0;
            for (const Glyph &g : line.glyphs) {
                if (g.span != s)
                    continue;
                if (first < 0)
                    first = g.x;
                last = g.x + g.advance;
                if (!g.font || g.unicode == ' ')
                    continue;
                const fz_matrix trm = fz_make_matrix(span.size, 0, 0, -span.size, origin.x + g.x, baseline);
                mu(ctx, [&] {
                    if (!text)
                        text = fz_new_text(ctx);
                    fz_show_glyph(ctx, text, g.font, trm, g.gid, g.unicode, 0, 0, FZ_BIDI_LTR, FZ_LANG_UNSET);
                });
            }
            if (text)
                mu(ctx, [&] { fz_fill_text(ctx, dev, text, fz_identity, rgbSpace, span.color.c, 1, fz_default_color_params); });
            if (span.strike && first >= 0) {
                // Through the middle of the lower-case letters.
                const float y = baseline - span.size * 0.28f;
                const float width = std::max(0.6f, span.size * 0.08f);
                mu(ctx, [&] {
                    strike = fz_new_path(ctx);
                    fz_moveto(ctx, strike, origin.x + first, y);
                    fz_lineto(ctx, strike, origin.x + last, y);
                    stroke = fz_new_stroke_state(ctx);
                    stroke->linewidth = width;
                    fz_stroke_path(ctx, dev, strike, stroke, fz_identity, rgbSpace, span.strikeColor.c, 1,
                                   fz_default_color_params);
                });
            }
        }
    }
}

float textWidth(fz_context *ctx, Fonts &fonts, const QString &text, Face face, float size)
{
    float width = 0;
    for (const uint code : text.toUcs4()) {
        float advance = 0;
        fonts.glyph(ctx, face, int(code), &advance);
        width += advance * size;
    }
    return width;
}

void fillRect(fz_context *ctx, fz_device *dev, fz_rect r, const Rgb &color)
{
    fz_path *path = nullptr;
    const auto drop = qScopeGuard([&] { fz_drop_path(ctx, path); });
    mu(ctx, [&] {
        path = fz_new_path(ctx);
        fz_rectto(ctx, path, r.x0, r.y0, r.x1, r.y1);
        fz_fill_path(ctx, dev, path, 0, fz_identity, fz_device_rgb(ctx), color.c, 1, fz_default_color_params);
    });
}

/// A polyline in `color`, `width` wide. Throws MuError.
void strokeLine(fz_context *ctx, fz_device *dev, const std::vector<fz_point> &points, float width, const Rgb &color,
                float alpha)
{
    fz_path *path = nullptr;
    fz_stroke_state *stroke = nullptr;
    const auto drop = qScopeGuard([&] {
        fz_drop_path(ctx, path);
        fz_drop_stroke_state(ctx, stroke);
    });
    mu(ctx, [&] {
        path = fz_new_path(ctx);
        fz_moveto(ctx, path, points[0].x, points[0].y);
        for (std::size_t i = 1; i < points.size(); ++i)
            fz_lineto(ctx, path, points[i].x, points[i].y);
        stroke = fz_new_stroke_state(ctx);
        stroke->linewidth = width;
        stroke->linejoin = FZ_LINEJOIN_ROUND;
        fz_stroke_path(ctx, dev, path, stroke, fz_identity, fz_device_rgb(ctx), color.c, alpha, fz_default_color_params);
    });
}

/// A rounded rectangle (a pill, or a disc when square) as a path.
void addRoundRect(fz_context *ctx, fz_path *path, fz_rect r, float radius)
{
    const float k = 0.5523f * radius;
    fz_moveto(ctx, path, r.x0 + radius, r.y0);
    fz_lineto(ctx, path, r.x1 - radius, r.y0);
    fz_curveto(ctx, path, r.x1 - radius + k, r.y0, r.x1, r.y0 + radius - k, r.x1, r.y0 + radius);
    fz_lineto(ctx, path, r.x1, r.y1 - radius);
    fz_curveto(ctx, path, r.x1, r.y1 - radius + k, r.x1 - radius + k, r.y1, r.x1 - radius, r.y1);
    fz_lineto(ctx, path, r.x0 + radius, r.y1);
    fz_curveto(ctx, path, r.x0 + radius - k, r.y1, r.x0, r.y1 - radius + k, r.x0, r.y1 - radius);
    fz_lineto(ctx, path, r.x0, r.y0 + radius);
    fz_curveto(ctx, path, r.x0, r.y0 + radius - k, r.x0 + radius - k, r.y0, r.x0 + radius, r.y0);
    fz_closepath(ctx, path);
}

/// A numbered disc in the mark's colour. Throws MuError.
void drawBadge(fz_context *ctx, fz_device *dev, Fonts &fonts, const Entry &entry, fz_point centre, float diameter)
{
    const Rgb fill = rgb(entry.color);
    const QString label = QString::number(entry.number);
    const float width = std::max(diameter, diameter * 0.55f * float(label.size()) + 2);
    const fz_rect shape = fz_make_rect(centre.x - width / 2, centre.y - diameter / 2, centre.x + width / 2,
                                       centre.y + diameter / 2);
    const Rgb outline = ink(entry.color);
    fz_path *path = nullptr;
    fz_stroke_state *stroke = nullptr;
    const auto drop = qScopeGuard([&] {
        fz_drop_path(ctx, path);
        fz_drop_stroke_state(ctx, stroke);
    });
    mu(ctx, [&] {
        path = fz_new_path(ctx);
        addRoundRect(ctx, path, shape, diameter / 2);
        fz_fill_path(ctx, dev, path, 0, fz_identity, fz_device_rgb(ctx), fill.c, 1, fz_default_color_params);
        stroke = fz_new_stroke_state(ctx);
        stroke->linewidth = 0.4f;
        fz_stroke_path(ctx, dev, path, stroke, fz_identity, fz_device_rgb(ctx), outline.c, 1, fz_default_color_params);
    });

    const float size = diameter * 0.62f;
    Span span { label, Bold, size, luminance(fill) > 0.55f ? gray(0) : gray(1) };
    const float labelWidth = textWidth(ctx, fonts, label, Bold, size);
    TextLine line;
    float x = 0;
    for (const uint code : label.toUcs4()) {
        float advance = 0;
        const auto [font, gid] = fonts.glyph(ctx, Bold, int(code), &advance);
        line.glyphs.push_back({ font, gid, int(code), x, advance * size, 0 });
        x += advance * size;
    }
    // Digits are about 0.72 of the size tall: centred on that.
    line.ascent = size * 0.36f;
    drawLines(ctx, dev, { line }, { span }, fz_make_point(centre.x - labelWidth / 2, centre.y));
}

/// What a margin note says: its kind, then the edit or the note.
std::vector<Span> noteSpans(const Entry &entry)
{
    const Rgb dark = gray(0.1f), grey = gray(0.42f);
    std::vector<Span> spans;
    auto add = [&spans](const QString &text, Face face, float size, Rgb color, bool strike = false,
                        Rgb strikeColor = {}, float tracking = 0) {
        spans.push_back({ text, face, size, color, strike, strikeColor, tracking });
    };
    auto shortened = [](QString text, int length) {
        text.replace(QLatin1Char('\n'), QLatin1Char(' '));
        return text.size() <= length ? text : text.left(length - 1).trimmed() + QStringLiteral("…");
    };
    add(title(entry.kind).toUpper() + QLatin1Char('\n'), Bold, Layout::titleSize, ink(entry.color), false, {}, 0.6f);
    switch (entry.kind) {
    case Kind::Replace:
        add(entry.marked, Regular, Layout::bodySize, grey, true, ink(entry.color));
        add(QStringLiteral("  →  "), Regular, Layout::bodySize, dark);
        add(entry.text.isEmpty() ? QStringLiteral("(nothing)") : entry.text, Bold, Layout::bodySize, dark);
        break;
    case Kind::Delete:
        add(entry.marked.isEmpty() ? QStringLiteral("(marked text)") : entry.marked, Regular, Layout::bodySize, grey,
            true, ink(entry.color));
        break;
    case Kind::Insert: {
        add(entry.text.isEmpty() ? QStringLiteral("(nothing yet)") : entry.text, Bold, Layout::bodySize, dark);
        QString where, word;
        if (placement(entry, &where, &word))
            add(QStringLiteral("  %1 “%2”").arg(where, word), Regular, Layout::bodySize - 1, grey);
        break;
    }
    case Kind::Highlight:
    case Kind::Underline:
    case Kind::Squiggly:
        if (entry.comment.isEmpty() || entry.marked.size() <= 60)
            add(QStringLiteral("“%1”").arg(shortened(entry.marked, entry.comment.isEmpty() ? 160 : 60)), Italic,
                Layout::bodySize, grey);
        break;
    case Kind::TextBox:
        add(entry.text, Regular, Layout::bodySize, dark);
        break;
    default:
        break;
    }
    if (!entry.comment.isEmpty()) {
        if (!spans.back().text.endsWith(QLatin1Char('\n')))
            add(QStringLiteral("\n"), Regular, Layout::bodySize, dark);
        add(entry.comment, Regular, Layout::bodySize, dark);
    }
    // No trailing break.
    while (!spans.empty() && spans.back().text.endsWith(QLatin1Char('\n'))) {
        spans.back().text.chop(1);
        if (spans.back().text.isEmpty())
            spans.pop_back();
    }
    return spans;
}

/// A note laid out for the margin.
struct Note
{
    Entry entry;
    std::vector<Span> spans;
    std::vector<TextLine> lines;
    float height = 0;
};

/// A note's box: a stripe in its mark's colour, its number, and its text, its top-left
/// corner at `topLeft`. Throws MuError.
void drawNote(fz_context *ctx, fz_device *dev, Fonts &fonts, const Note &note, fz_point topLeft, float width,
              float maxHeight = 1e9f)
{
    const float height = std::min(note.height, maxHeight);
    const fz_rect box = fz_make_rect(topLeft.x, topLeft.y, topLeft.x + width, topLeft.y + height);
    fillRect(ctx, dev, fz_make_rect(box.x0 - 3, box.y0 - 2, box.x1 + 3, box.y1 + 2), gray(1));
    fillRect(ctx, dev, fz_make_rect(box.x1 + 1, box.y0 - 2, box.x1 + 3, box.y1 + 2), rgb(note.entry.color));
    drawBadge(ctx, dev, fonts, note.entry, fz_make_point(box.x0 + Layout::badge / 2, box.y0 + Layout::badge / 2),
              Layout::badge);
    drawLines(ctx, dev, note.lines, note.spans, fz_make_point(box.x0 + Layout::badge + 5, box.y0), maxHeight);
}

void drawLabel(fz_context *ctx, fz_device *dev, Fonts &fonts, const QString &text, Face face, float size,
               const Rgb &color, fz_point topLeft, float width)
{
    const std::vector<Span> spans { { text, face, size, color } };
    float height = 0;
    const std::vector<TextLine> lines = lay(ctx, fonts, spans, width, &height);
    drawLines(ctx, dev, lines, spans, topLeft);
}

}

QByteArray marginPdf(const MuDocument &document, QString *error, const QList<int> &pages)
{
    const QList<Entry> all = entries(document);
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx) {
        *error = QStringLiteral("Could not start the PDF engine.");
        return {};
    }

    Fonts fonts;
    fz_buffer *buffer = nullptr;
    fz_document_writer *writer = nullptr;
    const auto drop = qScopeGuard([&] {
        fz_drop_document_writer(ctx, writer);
        fz_drop_buffer(ctx, buffer);
        fonts.drop(ctx);
    });
    try {
        fonts.load(ctx);
        mu(ctx, [&] {
            buffer = fz_new_buffer(ctx, 1 << 16);
            writer = fz_new_document_writer_with_buffer(ctx, buffer, "pdf", "compress");
        });
        for (int index = 0; index < document.pageCount(); ++index) {
            if (!pages.isEmpty() && !pages.contains(index))
                continue;
            const QSizeF pageSize = document.pageSize(index);
            const float w = float(pageSize.width()), h = float(pageSize.height());
            const float margin = float(Layout::marginWidth(pageSize.width()));
            const fz_rect mediabox = fz_make_rect(0, 0, w + margin, h);
            const float noteX = w + Layout::padding;
            const float noteWidth = margin - 2 * Layout::padding;
            const float textWidth = noteWidth - Layout::badge - 5;
            const float top = Layout::header, bottom = h - Layout::padding;

            std::vector<Note> notes;
            for (const Entry &entry : all) {
                if (entry.page != index)
                    continue;
                Note note { entry, noteSpans(entry), {}, 0 };
                note.lines = lay(ctx, fonts, note.spans, textWidth, &note.height);
                note.height = std::max(note.height + 1, Layout::badge);
                notes.push_back(std::move(note));
            }

            // The notes that fit beside the page, in order, and where each goes (its top).
            struct Placed
            {
                std::size_t note;
                float top;
                fz_point anchor;
            };
            std::vector<Placed> fitted;
            float used = 0;
            for (std::size_t i = 0; i < notes.size(); ++i) {
                const float needed = used + (fitted.empty() ? 0 : Layout::gap) + notes[i].height;
                if (needed > bottom - top)
                    break;
                used = needed;
                const fz_point anchor = fz_make_point(float(notes[i].entry.anchor.x()), float(notes[i].entry.anchor.y()));
                fitted.push_back({ i, std::max(top, anchor.y - Layout::badge / 2 - 1), anchor });
            }
            // Each below the one before it, then pushed up from the bottom if they run over.
            for (std::size_t i = 1; i < fitted.size(); ++i)
                fitted[i].top = std::max(fitted[i].top, fitted[i - 1].top + notes[fitted[i - 1].note].height + Layout::gap);
            float ceiling = bottom;
            for (std::size_t i = fitted.size(); i-- > 0;) {
                fitted[i].top = std::min(fitted[i].top, ceiling - notes[fitted[i].note].height);
                ceiling = fitted[i].top - Layout::gap;
            }
            const std::size_t overflowFrom = fitted.size();

            auto pageBadgeCentre = [&](fz_point anchor) {
                const float r = Layout::pageBadge / 2;
                return fz_make_point(std::clamp(anchor.x + r + 0.5f, r + 1, w - r - 1),
                                     std::clamp(anchor.y - r * 0.6f, r + 1, h - r - 1));
            };

            fz_device *dev = nullptr;
            mu(ctx, [&] { dev = fz_begin_page(ctx, writer, mediabox); });
            // The page as it is, annotations drawn as on screen.
            QString pageError;
            if (!document.drawPage(index, dev, &pageError))
                throw MuError { pageError };
            // The margin.
            fillRect(ctx, dev, fz_make_rect(w, 0, w + margin, h), gray(0.965f));
            fillRect(ctx, dev, fz_make_rect(w, 0, w + 0.5f, h), gray(0.78f));
            drawLabel(ctx, dev, fonts, QStringLiteral("Page %1").arg(index + 1), Bold, 8, gray(0.45f),
                      fz_make_point(noteX, 8), noteWidth);

            // Leader lines, then the numbers over them.
            for (const Placed &placed : fitted) {
                const fz_point badge = pageBadgeCentre(placed.anchor);
                const float targetY = placed.top + Layout::badge / 2;
                strokeLine(ctx, dev,
                           { badge, fz_make_point(w + 2, badge.y), fz_make_point(noteX - 5, targetY),
                             fz_make_point(noteX, targetY) },
                           0.6f, ink(notes[placed.note].entry.color), 0.85f);
            }
            for (const Placed &placed : fitted) {
                const Note &note = notes[placed.note];
                drawBadge(ctx, dev, fonts, note.entry, pageBadgeCentre(placed.anchor), Layout::pageBadge);
                drawNote(ctx, dev, fonts, note, fz_make_point(noteX, placed.top), noteWidth);
            }
            if (overflowFrom < notes.size())
                drawLabel(ctx, dev, fonts, QStringLiteral("%1 more on the next page").arg(notes.size() - overflowFrom),
                          Regular, Layout::titleSize, gray(0.4f), fz_make_point(noteX, bottom + 3), noteWidth);
            mu(ctx, [&] { fz_end_page(ctx, writer); });

            // What didn't fit: in columns on pages of the same size.
            std::size_t next = overflowFrom;
            while (next < notes.size()) {
                mu(ctx, [&] { dev = fz_begin_page(ctx, writer, mediabox); });
                drawLabel(ctx, dev, fonts, QStringLiteral("Page %1: notes continued").arg(index + 1), Bold, 10,
                          gray(0.45f), fz_make_point(Layout::padding, 8), mediabox.x1 - 2 * Layout::padding);
                float x = Layout::padding, y = top;
                std::size_t placed = 0;
                for (std::size_t i = next; i < notes.size(); ++i) {
                    const float height = std::min(notes[i].height, bottom - top);
                    if (y + height > bottom && y > top) {
                        x += noteWidth + 2 * Layout::padding;
                        y = top;
                    }
                    if (x + noteWidth > mediabox.x1 - Layout::padding + 0.5f && placed > 0)
                        break;
                    drawNote(ctx, dev, fonts, notes[i], fz_make_point(x, y), noteWidth, bottom - top);
                    y += height + Layout::gap;
                    ++placed;
                }
                next += std::max<std::size_t>(1, placed);
                mu(ctx, [&] { fz_end_page(ctx, writer); });
            }
        }
        QByteArray result;
        mu(ctx, [&] { fz_close_document_writer(ctx, writer); });
        unsigned char *data = nullptr;
        const size_t length = fz_buffer_storage(ctx, buffer, &data);
        result = QByteArray(reinterpret_cast<const char *>(data), qsizetype(length));
        return result;
    } catch (const MuError &e) {
        *error = e.message.isEmpty() ? QStringLiteral("The proof couldn't be made.") : e.message;
        return {};
    }
}

}
