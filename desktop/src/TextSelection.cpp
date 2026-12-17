// SPDX-License-Identifier: GPL-3.0-or-later
#include "TextSelection.h"

#include "PdfDocument.h"
#include "engine/MuDocument.h"

#include <QClipboard>
#include <QGuiApplication>

#include <algorithm>
#include <cmath>

namespace {

/// Whether `a` comes before `b` on the same page: by line first (points more than a few
/// points apart vertically), then left to right.
bool before(QPointF a, QPointF b)
{
    if (std::abs(a.y() - b.y()) > 4)
        return a.y() < b.y();
    return a.x() < b.x();
}

} // namespace

TextSelection::TextSelection(QObject *parent)
    : QObject(parent)
{
}

void TextSelection::setDocument(PdfDocument *document)
{
    if (document == m_document)
        return;
    if (m_document)
        disconnect(m_document, nullptr, this, nullptr);
    m_document = document;
    if (m_document)
        connect(m_document, &PdfDocument::statusChanged, this, &TextSelection::clear);
    clear();
    emit documentChanged();
}

bool TextSelection::hasSelection() const
{
    if (!m_active)
        return false;
    if (m_granularity != Characters)
        return true;
    return m_anchor.page != m_focus.page || m_anchor.from != m_focus.from;
}

bool TextSelection::hasTextAt(int page, qreal x, qreal y) const
{
    const auto engine = m_document ? m_document->engine() : nullptr;
    return engine && engine->hasTextAt(page, QPointF(x, y));
}

TextSelection::End TextSelection::makeEnd(int page, QPointF point) const
{
    if (const auto engine = m_document ? m_document->engine() : nullptr)
        point = engine->nearestTextPoint(page, point);
    End end{page, point, point};
    if (m_granularity != Characters) {
        if (const auto engine = m_document ? m_document->engine() : nullptr) {
            engine->snapSelection(page, &end.from, &end.to,
                                  m_granularity == Words ? MuDocument::Snap::Words : MuDocument::Snap::Lines);
        }
    }
    return end;
}

void TextSelection::start(int page, qreal x, qreal y, Granularity granularity)
{
    m_granularity = granularity;
    m_anchor = makeEnd(page, QPointF(x, y));
    m_focus = m_anchor;
    m_active = true;
    notify();
}

void TextSelection::extend(int page, qreal x, qreal y)
{
    if (!m_active)
        return;
    const End focus = makeEnd(page, QPointF(x, y));
    if (focus.page == m_focus.page && focus.from == m_focus.from && focus.to == m_focus.to)
        return;
    m_focus = focus;
    notify();
}

void TextSelection::selectAll()
{
    const auto engine = m_document ? m_document->engine() : nullptr;
    if (!engine || engine->pageCount() == 0)
        return;
    const int last = engine->pageCount() - 1;
    const QSizeF size = engine->pageSize(last);
    m_granularity = Characters;
    m_anchor = End{0, QPointF(0, 0), QPointF(0, 0)};
    m_focus = End{last, QPointF(size.width(), size.height()), QPointF(size.width(), size.height())};
    m_active = true;
    notify();
}

void TextSelection::clear()
{
    if (!m_active)
        return;
    m_active = false;
    notify();
}

bool TextSelection::range(int *firstPage, QPointF *start, int *lastPage, QPointF *end) const
{
    if (!hasSelection())
        return false;
    const bool forward = m_focus.page != m_anchor.page ? m_focus.page > m_anchor.page
                                                       : !before(m_focus.from, m_anchor.from);
    const End &first = forward ? m_anchor : m_focus;
    const End &last = forward ? m_focus : m_anchor;
    *firstPage = first.page;
    *start = first.from;
    *lastPage = last.page;
    *end = last.to;
    return true;
}

bool TextSelection::spanOnPage(int page, QPointF *a, QPointF *b) const
{
    int firstPage = 0, lastPage = 0;
    QPointF start, end;
    if (!range(&firstPage, &start, &lastPage, &end) || page < firstPage || page > lastPage)
        return false;

    const auto engine = m_document->engine();
    const QSizeF size = engine->pageSize(page);
    *a = page == firstPage ? start : QPointF(0, 0);
    *b = page == lastPage ? end : QPointF(size.width(), size.height());
    return true;
}

QVariantList TextSelection::rectsOnPage(int page) const
{
    const auto engine = m_document ? m_document->engine() : nullptr;
    QPointF a, b;
    if (!engine || !spanOnPage(page, &a, &b))
        return {};

    const auto cached = m_rectCache.constFind(page);
    if (cached != m_rectCache.constEnd())
        return *cached;

    QVariantList rects;
    for (const QRectF &rect : engine->selectionRects(page, a, b))
        rects.append(rect);
    m_rectCache.insert(page, rects);
    return rects;
}

QString TextSelection::text() const
{
    const auto engine = m_document ? m_document->engine() : nullptr;
    int firstPage = 0, lastPage = 0;
    QPointF start, end;
    if (!engine || !range(&firstPage, &start, &lastPage, &end))
        return {};

    QStringList pages;
    for (int page = firstPage; page <= lastPage; ++page) {
        QPointF a, b;
        if (!spanOnPage(page, &a, &b))
            continue;
        const QString text = engine->selectionText(page, a, b).trimmed();
        if (!text.isEmpty())
            pages.append(text);
    }
    return pages.join(QLatin1Char('\n'));
}

void TextSelection::copy() const
{
    const QString selected = text();
    if (!selected.isEmpty())
        QGuiApplication::clipboard()->setText(selected);
}

void TextSelection::notify()
{
    m_rectCache.clear();
    ++m_revision;
    emit changed();
}

bool TextSelection::markup(const QString &kind, const QColor &color, qreal opacity)
{
    const auto engine = m_document ? m_document->engine() : nullptr;
    int firstPage = 0, lastPage = 0;
    QPointF start, end;
    if (!engine || !range(&firstPage, &start, &lastPage, &end))
        return false;

    bool marked = false;
    const QString name = kind == QLatin1String("highlight") ? tr("Highlight")
                       : kind == QLatin1String("underline") ? tr("Underline")
                       : kind == QLatin1String("squiggly") ? tr("Squiggly") : tr("Strikethrough");
    m_document->beginChanges(name);
    for (int page = firstPage; page <= lastPage; ++page) {
        QPointF a, b;
        if (!spanOnPage(page, &a, &b))
            continue;
        const QList<QRectF> lines = PdfDocument::joinLines(*engine, page, engine->selectionRects(page, a, b));
        if (lines.isEmpty())
            continue;
        QVariantList list;
        for (const QRectF &line : lines)
            list.append(line);
        marked = m_document->addMarkup(page, kind, list, color, opacity) > 0 || marked;
    }
    m_document->endChanges();
    if (marked)
        clear();
    return marked;
}

QVariant TextSelection::replaceText(const QColor &color, qreal opacity)
{
    const auto engine = m_document ? m_document->engine() : nullptr;
    int firstPage = 0, lastPage = 0;
    QPointF start, end;
    if (!engine || !range(&firstPage, &start, &lastPage, &end))
        return {};

    // Struck out on every page; the caret goes after the last line, on the last page.
    QList<std::pair<int, QVariantList>> pages;
    for (int page = firstPage; page <= lastPage; ++page) {
        QPointF a, b;
        if (!spanOnPage(page, &a, &b))
            continue;
        QVariantList list;
        for (const QRectF &line : PdfDocument::joinLines(*engine, page, engine->selectionRects(page, a, b)))
            list.append(line);
        if (!list.isEmpty())
            pages.append({page, list});
    }
    if (pages.isEmpty())
        return {};
    m_document->beginChanges(tr("Replace Text"));
    for (qsizetype i = 0; i + 1 < pages.size(); ++i)
        m_document->addMarkup(pages[i].first, QStringLiteral("strikeout"), pages[i].second, color, opacity);
    const int page = pages.last().first;
    const int id = m_document->replaceText(page, pages.last().second, color, opacity);
    m_document->endChanges();
    if (!id)
        return {};
    clear();
    return QVariantMap{{QStringLiteral("page"), page}, {QStringLiteral("id"), id}};
}
