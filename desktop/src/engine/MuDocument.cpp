// SPDX-License-Identifier: GPL-3.0-or-later
#include "MuDocument.h"
#include "Spline.h"
#include "TextLayout.h"

extern "C" {
#include <mupdf/fitz.h>
#include <mupdf/pdf.h>
}

#include <QBuffer>
#include <QFile>
#include <QFileInfo>
#include <QMutexLocker>
#include <QSaveFile>
#include <QUuid>

#include <cmath>
#include <cstring>

#include <algorithm>
#include <vector>
#include <mutex>

// Rules for the fz_try blocks below: only C calls inside fz_try/fz_always (a MuPDF error
// longjmps out of them, skipping C++ destructors), never `return` from fz_try or fz_always,
// and mark variables assigned inside fz_try with fz_var.

namespace {

// Never destroyed, like the root context: worker threads (thread pools, the image
// loader) may still finish a render, or drop their context, while the program exits,
// after static objects are gone.
std::mutex *const g_locks = new std::mutex[FZ_LOCK_MAX];

void lockFn(void *, int lock) { g_locks[lock].lock(); }
void unlockFn(void *, int lock) { g_locks[lock].unlock(); }

fz_context *rootContext()
{
    // Created once and kept for the life of the process: the per-thread clones depend on it.
    static fz_context *root = [] {
        static fz_locks_context locks{nullptr, lockFn, unlockFn};
        fz_context *ctx = fz_new_context(nullptr, &locks, FZ_STORE_DEFAULT);
        if (ctx)
            fz_register_document_handlers(ctx);
        return ctx;
    }();
    return root;
}

struct ThreadContext
{
    fz_context *ctx = nullptr;
    ~ThreadContext()
    {
        if (ctx)
            fz_drop_context(ctx);
    }
};

QString caught(fz_context *ctx)
{
    return QString::fromUtf8(fz_caught_message(ctx));
}

/// The PDF behind `doc`, or nullptr for other formats.
pdf_document *pdfDocument(fz_context *ctx, fz_document *doc)
{
    pdf_document *pdf = nullptr;
    fz_try(ctx)
        pdf = pdf_specifics(ctx, doc);
    fz_catch(ctx)
        pdf = nullptr;
    return pdf;
}

/// Drops the document's page numbering (/PageLabels), part of a change to its pages:
/// the numbering is a table by place (from place 3 on, count 1, 2, 3...), so pages moved,
/// added or taken out would be numbered wrongly. Without it, they are numbered by place,
/// here and in other readers. In the same undo step, so undoing brings it back.
void dropPageLabels(fz_context *ctx, pdf_document *pdf)
{
    pdf_obj *root = pdf_dict_get(ctx, pdf_trailer(ctx, pdf), PDF_NAME(Root));
    if (pdf_dict_get(ctx, root, PDF_NAME(PageLabels)))
        pdf_dict_del(ctx, root, PDF_NAME(PageLabels));
}

/// Copies the annotations of `from` (a page of the graft map's source) to `to`, its copy:
/// pdf_graft_mapped_page leaves them out. Each is copied key by key, leaving out what
/// points elsewhere in the source (its page, popup, the annotation it replies to), which
/// grafting would otherwise copy whole. Form fields (they belong to the source's form),
/// popups (readers make their own) and links to the source's own pages (which aren't all
/// coming along) stay behind. The source is only read.
void graftAnnotations(fz_context *ctx, pdf_graft_map *map, pdf_document *dst, pdf_obj *from, pdf_obj *to)
{
    pdf_obj *annots = pdf_dict_get(ctx, from, PDF_NAME(Annots));
    const int count = pdf_array_len(ctx, annots);
    if (count == 0)
        return;
    pdf_obj *copies = pdf_dict_put_array(ctx, to, PDF_NAME(Annots), count);
    for (int i = 0; i < count; ++i) {
        pdf_obj *annot = pdf_array_get(ctx, annots, i);
        pdf_obj *subtype = pdf_dict_get(ctx, annot, PDF_NAME(Subtype));
        if (pdf_name_eq(ctx, subtype, PDF_NAME(Widget)) || pdf_name_eq(ctx, subtype, PDF_NAME(Popup)))
            continue;
        if (pdf_name_eq(ctx, subtype, PDF_NAME(Link))) {
            pdf_obj *action = pdf_dict_get(ctx, annot, PDF_NAME(A));
            if (pdf_dict_get(ctx, annot, PDF_NAME(Dest))
                || pdf_name_eq(ctx, pdf_dict_get(ctx, action, PDF_NAME(S)), PDF_NAME(GoTo)))
                continue;
        }
        pdf_obj *dict = pdf_new_dict(ctx, dst, pdf_dict_len(ctx, annot));
        pdf_obj *copy = nullptr;
        fz_try(ctx)
        {
            for (int k = 0; k < pdf_dict_len(ctx, annot); ++k) {
                pdf_obj *key = pdf_dict_get_key(ctx, annot, k);
                if (pdf_name_eq(ctx, key, PDF_NAME(P)) || pdf_name_eq(ctx, key, PDF_NAME(Popup))
                    || pdf_name_eq(ctx, key, PDF_NAME(IRT)) || pdf_name_eq(ctx, key, PDF_NAME(Parent)))
                    continue;
                pdf_obj *value = pdf_graft_mapped_object(ctx, map, pdf_dict_get_val(ctx, annot, k));
                pdf_dict_put_drop(ctx, dict, key, value);
            }
            pdf_dict_put(ctx, dict, PDF_NAME(P), to);
            copy = pdf_add_object(ctx, dst, dict);
            pdf_array_push(ctx, copies, copy);
        }
        fz_always(ctx)
        {
            pdf_drop_obj(ctx, copy);
            pdf_drop_obj(ctx, dict);
        }
        fz_catch(ctx)
            fz_rethrow(ctx);
    }
}

/// Opens a PDF to take pages from: from a file or from memory. Throws on failure.
pdf_document *openSource(fz_context *ctx, const MuDocument::PageSource &source)
{
    if (!source.path.isEmpty())
        return pdf_open_document(ctx, source.path.toUtf8().constData());
    fz_buffer *buffer = fz_new_buffer_from_copied_data(ctx, reinterpret_cast<const unsigned char *>(source.data.constData()),
                                                       size_t(source.data.size()));
    fz_stream *stream = nullptr;
    pdf_document *pdf = nullptr;
    fz_var(stream);
    fz_try(ctx)
    {
        stream = fz_open_buffer(ctx, buffer);
        pdf = pdf_open_document_with_stream(ctx, stream);
    }
    fz_always(ctx)
    {
        fz_drop_stream(ctx, stream);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
    return pdf;
}

} // namespace

fz_context *MuContext::forThisThread()
{
    thread_local ThreadContext holder;
    if (!holder.ctx) {
        fz_context *root = rootContext();
        holder.ctx = root ? fz_clone_context(root) : nullptr;
    }
    return holder.ctx;
}

std::shared_ptr<MuDocument> MuDocument::open(const QString &path, QString *error)
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx) {
        *error = QStringLiteral("Could not start the PDF engine.");
        return {};
    }

    const QByteArray utf8Path = path.toUtf8();
    fz_document *doc = nullptr;
    fz_buffer *buffer = nullptr;
    fz_stream *stream = nullptr;
    int needsPassword = 0;
    fz_var(doc);
    fz_var(buffer);
    fz_var(stream);
    fz_try(ctx)
    {
        // Read from memory, so the file isn't held open: saving replaces it, which
        // Windows refuses for an open file.
        buffer = fz_read_file(ctx, utf8Path.constData());
        stream = fz_open_buffer(ctx, buffer);
        doc = fz_open_document_with_stream(ctx, utf8Path.constData(), stream);
        needsPassword = fz_needs_password(ctx, doc);
        // Edits are recorded for undo; any PDF can be annotated.
        if (pdf_document *pdf = pdf_specifics(ctx, doc))
            pdf_enable_journal(ctx, pdf);
    }
    fz_always(ctx)
    {
        fz_drop_stream(ctx, stream);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
    {
        fz_drop_document(ctx, doc);
        *error = caught(ctx);
        return {};
    }

    std::shared_ptr<MuDocument> result(new MuDocument);
    result->m_doc = doc;
    result->m_locked = needsPassword != 0;
    if (!result->m_locked && !result->loadLayout(error))
        return {};
    return result;
}

std::shared_ptr<MuDocument> MuDocument::openData(const QByteArray &data, QString *error)
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx) {
        *error = QStringLiteral("Could not start the PDF engine.");
        return {};
    }
    fz_document *doc = nullptr;
    fz_buffer *buffer = nullptr;
    fz_stream *stream = nullptr;
    fz_var(doc);
    fz_var(buffer);
    fz_var(stream);
    fz_try(ctx)
    {
        buffer = fz_new_buffer_from_copied_data(ctx, reinterpret_cast<const unsigned char *>(data.constData()),
                                                size_t(data.size()));
        stream = fz_open_buffer(ctx, buffer);
        doc = fz_open_document_with_stream(ctx, "application/pdf", stream);
        if (pdf_document *pdf = pdf_specifics(ctx, doc))
            pdf_enable_journal(ctx, pdf);
    }
    fz_always(ctx)
    {
        fz_drop_stream(ctx, stream);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
    {
        fz_drop_document(ctx, doc);
        *error = caught(ctx);
        return {};
    }

    std::shared_ptr<MuDocument> result(new MuDocument);
    result->m_doc = doc;
    if (!result->loadLayout(error))
        return {};
    return result;
}

MuDocument::~MuDocument()
{
    fz_context *ctx = MuContext::forThisThread();
    for (auto &entry : m_texts)
        fz_drop_stext_page(ctx, static_cast<fz_stext_page *>(entry.second));
    for (auto &entry : m_lists)
        fz_drop_display_list(ctx, entry.second);
    fz_drop_document(ctx, m_doc);
}

bool MuDocument::needsPassword() const
{
    QMutexLocker lock(&m_mutex);
    return m_locked;
}

bool MuDocument::authenticate(const QString &password)
{
    QMutexLocker lock(&m_mutex);
    if (!m_locked)
        return true;

    fz_context *ctx = MuContext::forThisThread();
    const QByteArray utf8 = password.toUtf8();
    int ok = 0;
    fz_try(ctx)
        ok = fz_authenticate_password(ctx, m_doc, utf8.constData());
    fz_catch(ctx)
        ok = 0;
    if (!ok)
        return false;

    m_locked = false;
    QString ignored;
    lock.unlock();
    return loadLayout(&ignored);
}

bool MuDocument::loadLayout(QString *error)
{
    QMutexLocker lock(&m_mutex);
    return readLayout(MuContext::forThisThread(), error);
}

bool MuDocument::readLayout(fz_context *ctx, QString *error)
{
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    int count = 0;
    fz_try(ctx)
        count = fz_count_pages(ctx, m_doc);
    fz_catch(ctx)
    {
        *error = caught(ctx);
        return false;
    }

    std::vector<QSizeF> sizes(std::size_t(std::max(count, 0)));
    std::vector<QPointF> origins(sizes.size());
    std::vector<int> rotations(sizes.size());
    std::vector<int> objects(sizes.size());
    for (int i = 0; i < count; ++i) {
        fz_page *page = nullptr;
        fz_rect bounds = fz_empty_rect;
        int rotation = 0;
        int object = 0;
        fz_var(page);
        fz_try(ctx)
        {
            if (pdf) {
                object = pdf_to_num(ctx, pdf_lookup_page_obj(ctx, pdf, i));
                rotation = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, pdf_lookup_page_obj(ctx, pdf, i), PDF_NAME(Rotate)));
                // What fz_bound_page gives, without loading the page (its annotations
                // and links): quick enough to do again after every undo.
                fz_rect box;
                fz_matrix ctm;
                pdf_page_obj_transform(ctx, pdf_lookup_page_obj(ctx, pdf, i), &box, &ctm);
                bounds = fz_transform_rect(box, ctm);
            } else {
                page = fz_load_page(ctx, m_doc, i);
                bounds = fz_bound_page(ctx, page);
            }
        }
        fz_always(ctx)
            fz_drop_page(ctx, page);
        fz_catch(ctx)
        {
            // A broken page still gets a slot, at Letter size, so the rest stay reachable.
            bounds = fz_make_rect(0, 0, 612, 792);
        }
        sizes[std::size_t(i)] = QSizeF(bounds.x1 - bounds.x0, bounds.y1 - bounds.y0);
        origins[std::size_t(i)] = QPointF(bounds.x0, bounds.y0);
        rotations[std::size_t(i)] = rotation;
        objects[std::size_t(i)] = object;
    }

    // A square page turned keeps its size, but not where its text is; pages of one size
    // rearranged keep every size.
    if (sizes != m_sizes || origins != m_origins || rotations != m_rotations || objects != m_pageObjects) {
        ++m_layoutRevision;
        // Links are kept by page number, which may now be another page.
        m_links.clear();
        m_rules.clear();
    }
    m_sizes = std::move(sizes);
    m_origins = std::move(origins);
    m_rotations = std::move(rotations);
    m_pageObjects = std::move(objects);
    m_maxPageWidth = 0;
    for (const QSizeF &size : m_sizes)
        m_maxPageWidth = std::max(m_maxPageWidth, size.width());
    return true;
}

quint64 MuDocument::layoutRevision() const
{
    QMutexLocker lock(&m_mutex);
    return m_layoutRevision;
}

int MuDocument::pageCount() const
{
    QMutexLocker lock(&m_mutex);
    return int(m_sizes.size());
}

QSizeF MuDocument::pageSize(int index) const
{
    QMutexLocker lock(&m_mutex);
    if (index < 0 || std::size_t(index) >= m_sizes.size())
        return {};
    return m_sizes[std::size_t(index)];
}

QStringList MuDocument::pageLabels() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    QStringList labels;
    labels.reserve(int(m_sizes.size()));
    for (int page = 0; page < int(m_sizes.size()); ++page) {
        char buffer[128] = {};
        if (pdf) {
            fz_try(ctx)
                pdf_page_label(ctx, pdf, page, buffer, sizeof buffer);
            fz_catch(ctx)
                buffer[0] = 0;
        }
        const QString label = QString::fromUtf8(buffer);
        labels.append(label.isEmpty() ? QString::number(page + 1) : label);
    }
    return labels;
}

QString MuDocument::title() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    char buffer[512] = {};
    int length = -1;
    fz_try(ctx)
        length = fz_lookup_metadata(ctx, m_doc, FZ_META_INFO_TITLE, buffer, int(sizeof buffer));
    fz_catch(ctx)
        length = -1;
    return length > 0 ? QString::fromUtf8(buffer).trimmed() : QString();
}

namespace {

// ---- Carets as drawn ----------------------------------------------------------------
//
// Other apps' carets come in all sizes and shapes. Every caret is drawn as Postilla's: the
// size of the line of text it points into, its point where the caret's own is (the middle
// of its top), as the Apple app does (AnnotationFactory.displayBounds). A caret already
// that size (Postilla's) keeps its own rect; so does one with no text near it. Only the
// drawing changes: the file keeps the caret until it, or its page, is edited.

/// The text of a page's own contents (not its annotations), or nullptr. The caller drops it.
fz_stext_page *contentText(fz_context *ctx, fz_page *page)
{
    fz_stext_page *text = nullptr;
    fz_device *device = nullptr;
    fz_var(text);
    fz_var(device);
    fz_try(ctx)
    {
        text = fz_new_stext_page(ctx, fz_bound_page(ctx, page));
        fz_stext_options options;
        fz_init_stext_options(ctx, &options);
        device = fz_new_stext_device(ctx, text, &options);
        fz_run_page_contents(ctx, page, device, fz_identity, nullptr);
        fz_close_device(ctx, device);
    }
    fz_always(ctx)
        fz_drop_device(ctx, device);
    fz_catch(ctx)
    {
        fz_drop_stext_page(ctx, text);
        return nullptr;
    }
    return text;
}

/// Where caret `rect` is drawn (both in page space, y down).
fz_rect caretDisplayRect(fz_context *, fz_stext_page *text, fz_rect rect)
{
    if (!text)
        return rect;
    const float x = (rect.x0 + rect.x1) / 2;
    // The point sits at about the baseline: just below it is still the line.
    for (const float dy : {1.f, -2.f, 3.f}) {
        const float y = rect.y0 + dy;
        const fz_rect *found = nullptr;
        float best = 0;
        for (fz_stext_block *block = text->first_block; block; block = block->next) {
            if (block->type != FZ_STEXT_BLOCK_TEXT)
                continue;
            for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
                const fz_rect &r = line->bbox;
                if (y < r.y0 || y > r.y1)
                    continue;
                // Beside the text counts too, within 40 points, as for a click.
                const float distance = x < r.x0 ? r.x0 - x : x > r.x1 ? x - r.x1 : 0;
                if (distance <= 40 && (!found || distance < best)) {
                    found = &r;
                    best = distance;
                }
            }
        }
        if (!found)
            continue;
        const float lineHeight = found->y1 - found->y0;
        const float h = std::max(4.f, lineHeight * 0.5f), w = h * 1.1f;
        const float top = found->y1 - lineHeight * 0.22f;
        const fz_rect ideal = fz_make_rect(x - w / 2, top, x + w / 2, top + h);
        const float rh = rect.y1 - rect.y0, rw = rect.x1 - rect.x0;
        const bool fits = rh > 0 && std::abs(rw / rh - 1.1f) < 0.05f && std::abs(rh - h) <= h * 0.25f
            && std::abs(rect.y0 - ideal.y0) <= h * 0.5f;
        return fits ? rect : ideal;
    }
    return rect;
}

/// Draws caret `annot` as Postilla's, in `rect` (page space): a filled ^ with a notch below
/// its point, 1.1 times as wide as tall, at the top of `rect`.
void drawCaret(fz_context *ctx, fz_device *device, pdf_annot *annot, fz_rect rect)
{
    int n = 0;
    float c[4] = {1, 0, 0, 0};
    pdf_annot_color(ctx, annot, &n, c);
    fz_colorspace *space = n == 1 ? fz_device_gray(ctx) : n == 4 ? fz_device_cmyk(ctx) : fz_device_rgb(ctx);
    if (n != 1 && n != 3 && n != 4) {
        c[0] = 1, c[1] = 0, c[2] = 0;
    }
    const float w = rect.x1 - rect.x0, h = rect.y1 - rect.y0;
    const float ch = std::min(h, w / 1.1f), cw = ch * 1.1f;
    const float mid = (rect.x0 + rect.x1) / 2, top = rect.y0;
    fz_path *path = fz_new_path(ctx);
    fz_try(ctx)
    {
        fz_moveto(ctx, path, mid - cw / 2, top + ch);
        fz_lineto(ctx, path, mid, top);
        fz_lineto(ctx, path, mid + cw / 2, top + ch);
        fz_lineto(ctx, path, mid, top + ch * 0.55f);
        fz_closepath(ctx, path);
        fz_fill_path(ctx, device, path, 0, fz_identity, space, c, pdf_annot_opacity(ctx, annot),
                     fz_default_color_params);
    }
    fz_always(ctx)
        fz_drop_path(ctx, path);
    fz_catch(ctx)
        fz_rethrow(ctx);
}

/// Whether a reader shows `annot` on screen (its /F flags).
bool isShown(fz_context *ctx, pdf_annot *annot)
{
    return !(pdf_annot_flags(ctx, annot) & (PDF_ANNOT_IS_HIDDEN | PDF_ANNOT_IS_INVISIBLE | PDF_ANNOT_IS_NO_VIEW));
}

void fixListAppearance(fz_context *ctx, pdf_document *pdf, pdf_annot *widget, bool shown);

// A page's form fields, as the file has them. MuPDF gives an empty signature field an
// orange "SIGN" arrow of its own (kept in memory, never saved): left out, as the app
// shows its own "Sign here", and nothing that isn't in the file is printed or exported.
// (MuPDF puts that arrow in place of any the file gives an unsigned field, so those
// aren't shown either.)

void runWidgets(fz_context *ctx, pdf_page *page, fz_device *device)
{
    // Appearances as MuPDF draws them, then list boxes' chosen rows on them.
    pdf_update_page(ctx, page);
    for (pdf_annot *widget = pdf_first_widget(ctx, page); widget; widget = pdf_next_widget(ctx, widget))
        fixListAppearance(ctx, page->doc, widget, true);
    for (pdf_annot *widget = pdf_first_widget(ctx, page); widget; widget = pdf_next_widget(ctx, widget)) {
        if (pdf_widget_type(ctx, widget) == PDF_WIDGET_TYPE_SIGNATURE) {
            pdf_obj *appearance = pdf_annot_ap(ctx, widget);
            if (!appearance || pdf_is_local_object(ctx, page->doc, appearance))
                continue;
        }
        pdf_run_annot(ctx, widget, device, fz_identity, nullptr);
    }
}

} // namespace

fz_display_list *MuDocument::keepDisplayList(fz_context *ctx, int index, QString *error) const
{
    QMutexLocker lock(&m_mutex);
    if (m_locked || index < 0 || std::size_t(index) >= m_sizes.size()) {
        *error = QStringLiteral("No such page.");
        return nullptr;
    }

    for (auto it = m_lists.begin(); it != m_lists.end(); ++it) {
        if (it->first == index) {
            m_lists.splice(m_lists.begin(), m_lists, it);
            return fz_keep_display_list(ctx, it->second);
        }
    }

    fz_page *page = nullptr;
    fz_display_list *list = nullptr;
    fz_device *device = nullptr;
    // The text box being typed in is left out: the editor shows its text.
    const int hidden = m_hiddenFromDrawing.first == index ? m_hiddenFromDrawing.second : 0;
    fz_var(page);
    fz_var(list);
    fz_var(device);
    fz_stext_page *text = nullptr;
    fz_var(text);
    fz_try(ctx)
    {
        page = fz_load_page(ctx, m_doc, index);
        pdf_page *pdfPage = pdf_page_from_fz_page(ctx, page);
        if (!pdfPage) {
            list = fz_new_display_list_from_page(ctx, page);
        } else {
            // Carets are drawn here (see "Carets as drawn"), from the text they sit on.
            for (pdf_annot *a = pdf_first_annot(ctx, pdfPage); a && !text; a = pdf_next_annot(ctx, a)) {
                if (pdf_annot_type(ctx, a) == PDF_ANNOT_CARET)
                    text = contentText(ctx, page);
            }
            list = fz_new_display_list(ctx, fz_bound_page(ctx, page));
            device = fz_new_list_device(ctx, list);
            fz_run_page_contents(ctx, page, device, fz_identity, nullptr);
            for (pdf_annot *a = pdf_first_annot(ctx, pdfPage); a; a = pdf_next_annot(ctx, a)) {
                if (pdf_to_num(ctx, pdf_annot_obj(ctx, a)) == hidden)
                    continue;
                if (pdf_annot_type(ctx, a) != PDF_ANNOT_CARET)
                    pdf_run_annot(ctx, a, device, fz_identity, nullptr);
                else if (isShown(ctx, a))
                    drawCaret(ctx, device, a, caretDisplayRect(ctx, text, pdf_bound_annot(ctx, a)));
            }
            runWidgets(ctx, pdfPage, device);
            fz_close_device(ctx, device);
        }
    }
    fz_always(ctx)
    {
        fz_drop_stext_page(ctx, text);
        fz_drop_device(ctx, device);
        fz_drop_page(ctx, page);
    }
    fz_catch(ctx)
    {
        fz_drop_display_list(ctx, list);
        *error = caught(ctx);
        return nullptr;
    }

    m_lists.emplace_front(index, list);
    while (m_lists.size() > kMaxCachedLists) {
        fz_drop_display_list(ctx, m_lists.back().second);
        m_lists.pop_back();
    }
    return fz_keep_display_list(ctx, list);
}

fz_display_list *MuDocument::bareDisplayList(fz_context *ctx, int index, QString *error) const
{
    QMutexLocker lock(&m_mutex);
    if (m_locked || index < 0 || std::size_t(index) >= m_sizes.size()) {
        *error = QStringLiteral("No such page.");
        return nullptr;
    }
    fz_page *page = nullptr;
    fz_display_list *list = nullptr;
    fz_device *device = nullptr;
    fz_var(page);
    fz_var(list);
    fz_var(device);
    fz_try(ctx)
    {
        page = fz_load_page(ctx, m_doc, index);
        list = fz_new_display_list(ctx, fz_bound_page(ctx, page));
        device = fz_new_list_device(ctx, list);
        fz_run_page_contents(ctx, page, device, fz_identity, nullptr);
        if (pdf_page *pdfPage = pdf_page_from_fz_page(ctx, page))
            runWidgets(ctx, pdfPage, device);
        else
            fz_run_page_widgets(ctx, page, device, fz_identity, nullptr);
        fz_close_device(ctx, device);
    }
    fz_always(ctx)
    {
        fz_drop_device(ctx, device);
        fz_drop_page(ctx, page);
    }
    fz_catch(ctx)
    {
        fz_drop_display_list(ctx, list);
        *error = caught(ctx);
        return nullptr;
    }
    return list;
}

QImage MuDocument::render(int index, double scale, QString *error, bool annotations) const
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx) {
        *error = QStringLiteral("Could not start the PDF engine.");
        return {};
    }

    fz_display_list *list = annotations ? keepDisplayList(ctx, index, error)
                                        : bareDisplayList(ctx, index, error);
    if (!list)
        return {};

    fz_pixmap *pixmap = nullptr;
    fz_var(pixmap);
    fz_try(ctx)
    {
        // No alpha: MuPDF clears the pixmap to white, the colour of paper.
        pixmap = fz_new_pixmap_from_display_list(ctx, list, fz_scale(float(scale), float(scale)),
                                                 fz_device_rgb(ctx), 0);
    }
    fz_always(ctx)
        fz_drop_display_list(ctx, list);
    fz_catch(ctx)
    {
        *error = caught(ctx);
        return {};
    }

    const QImage view(fz_pixmap_samples(ctx, pixmap), fz_pixmap_width(ctx, pixmap),
                      fz_pixmap_height(ctx, pixmap), int(fz_pixmap_stride(ctx, pixmap)),
                      QImage::Format_RGB888);
    QImage image = view.copy();
    fz_drop_pixmap(ctx, pixmap);
    return image;
}

bool MuDocument::drawPage(int index, fz_device *device, QString *error) const
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx) {
        *error = QStringLiteral("Could not start the PDF engine.");
        return false;
    }
    fz_display_list *list = keepDisplayList(ctx, index, error);
    if (!list)
        return false;
    const QPointF o = origin(index);
    const fz_matrix ctm = fz_translate(float(-o.x()), float(-o.y()));
    bool ok = true;
    fz_try(ctx)
        fz_run_display_list(ctx, list, device, ctm, fz_infinite_rect, nullptr);
    fz_always(ctx)
        fz_drop_display_list(ctx, list);
    fz_catch(ctx)
    {
        *error = caught(ctx);
        ok = false;
    }
    return ok;
}

// ---- Text --------------------------------------------------------------------

namespace {

fz_point toFz(QPointF point, QPointF origin)
{
    return fz_make_point(float(point.x() + origin.x()), float(point.y() + origin.y()));
}

QPointF fromFz(fz_point point, QPointF origin)
{
    return QPointF(point.x - origin.x(), point.y - origin.y());
}

} // namespace

QPointF MuDocument::origin(int index) const
{
    QMutexLocker lock(&m_mutex);
    return index >= 0 && std::size_t(index) < m_origins.size() ? m_origins[std::size_t(index)] : QPointF();
}

void *MuDocument::textPage(fz_context *ctx, int index) const
{
    for (auto it = m_texts.begin(); it != m_texts.end(); ++it) {
        if (it->first == index) {
            m_texts.splice(m_texts.begin(), m_texts, it);
            return it->second;
        }
    }

    QString error;
    fz_display_list *list = keepDisplayList(ctx, index, &error);
    if (!list)
        return nullptr;

    fz_stext_page *text = nullptr;
    fz_var(text);
    fz_try(ctx)
    {
        fz_stext_options options;
        fz_init_stext_options(ctx, &options);
        text = fz_new_stext_page_from_display_list(ctx, list, &options);
    }
    fz_always(ctx)
    {
        fz_drop_display_list(ctx, list);
    }
    fz_catch(ctx)
    {
        return nullptr;
    }

    m_texts.emplace_front(index, text);
    while (m_texts.size() > kMaxCachedTexts) {
        fz_drop_stext_page(ctx, static_cast<fz_stext_page *>(m_texts.back().second));
        m_texts.pop_back();
    }
    return text;
}

bool MuDocument::hasTextAt(int index, QPointF point, qreal tolerance) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return false;

    const fz_point p = toFz(point, origin(index));
    const float t = float(tolerance);
    for (fz_stext_block *block = text->first_block; block; block = block->next) {
        if (block->type != FZ_STEXT_BLOCK_TEXT)
            continue;
        for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
            const fz_rect r = line->bbox;
            if (p.x >= r.x0 - t && p.x <= r.x1 + t && p.y >= r.y0 - t && p.y <= r.y1 + t)
                return true;
        }
    }
    return false;
}

bool MuDocument::insertionPoint(int index, QPointF point, qreal *x, QRectF *character, qreal tolerance) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return false;

    const QPointF o = origin(index);
    const fz_point p = toFz(point, o);
    const float t = float(tolerance);
    // The clicked glyph's own box (spaces too) gives the edge; its line's box the height,
    // so a caret is the same size wherever it goes on a line.
    fz_rect best = fz_empty_rect;
    fz_rect bestLine = fz_empty_rect;
    float bestDistance = 0;
    for (fz_stext_block *block = text->first_block; block; block = block->next) {
        if (block->type != FZ_STEXT_BLOCK_TEXT)
            continue;
        for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
            const fz_rect r = line->bbox;
            if (p.x < r.x0 - t || p.x > r.x1 + t || p.y < r.y0 - t || p.y > r.y1 + t)
                continue;
            for (fz_stext_char *ch = line->first_char; ch; ch = ch->next) {
                const fz_rect box = fz_rect_from_quad(ch->quad);
                if (box.x1 <= box.x0)
                    continue;
                // Inside the glyph: distance 0; beside it, how far from its nearer edge.
                const float distance = p.x < box.x0 ? box.x0 - p.x : p.x > box.x1 ? p.x - box.x1 : 0;
                if (fz_is_empty_rect(best) || distance < bestDistance) {
                    best = box;
                    bestLine = r;
                    bestDistance = distance;
                }
            }
        }
    }
    if (fz_is_empty_rect(best))
        return false;
    *x = (p.x < (best.x0 + best.x1) / 2 ? best.x0 : best.x1) - o.x();
    *character = QRectF(best.x0 - o.x(), bestLine.y0 - o.y(), best.x1 - best.x0, bestLine.y1 - bestLine.y0);
    return true;
}

QPointF MuDocument::nearestTextPoint(int index, QPointF point) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return point;

    const QPointF o = origin(index);
    const fz_point p = toFz(point, o);
    const fz_rect *nearest = nullptr;
    float best = 0;
    for (fz_stext_block *block = text->first_block; block; block = block->next) {
        if (block->type != FZ_STEXT_BLOCK_TEXT)
            continue;
        for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
            const fz_rect &r = line->bbox;
            if (fz_is_empty_rect(r))
                continue;
            const float dx = p.x < r.x0 ? r.x0 - p.x : p.x > r.x1 ? p.x - r.x1 : 0;
            const float dy = p.y < r.y0 ? r.y0 - p.y : p.y > r.y1 ? p.y - r.y1 : 0;
            // Across counts more than along: the line beside the pointer, not one further
            // down that happens to reach under it.
            const float distance = dx * dx + 9 * dy * dy;
            if (!nearest || distance < best) {
                nearest = &r;
                best = distance;
            }
        }
    }
    if (!nearest)
        return point;
    // Halfway up the line: even inside a line's box, MuPDF can pick a character far
    // away for a point near its bottom or top.
    const fz_point inside = fz_make_point(std::clamp(p.x, nearest->x0, nearest->x1),
                                          (nearest->y0 + nearest->y1) / 2);
    return fromFz(inside, o);
}

QList<QRectF> MuDocument::selectionRects(int index, QPointF a, QPointF b) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return {};

    const QPointF o = origin(index);
    std::vector<fz_quad> quads(512);
    int count = 0;
    for (;;) {
        fz_try(ctx)
        {
            count = fz_highlight_selection(ctx, text, toFz(a, o), toFz(b, o), quads.data(), int(quads.size()));
        }
        fz_catch(ctx)
        {
            count = 0;
        }
        if (count < int(quads.size()) || quads.size() >= 65536)
            break;
        quads.resize(quads.size() * 4);
    }

    QList<QRectF> rects;
    rects.reserve(count);
    for (int i = 0; i < count; ++i) {
        const fz_rect r = fz_rect_from_quad(quads[std::size_t(i)]);
        rects.append(QRectF(fromFz(fz_make_point(r.x0, r.y0), o), fromFz(fz_make_point(r.x1, r.y1), o)));
    }
    return rects;
}

QString MuDocument::selectionText(int index, QPointF a, QPointF b) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return {};

    const QPointF o = origin(index);
    char *copied = nullptr;
    fz_var(copied);
    fz_try(ctx)
    {
        copied = fz_copy_selection(ctx, text, toFz(a, o), toFz(b, o), 0);
    }
    fz_catch(ctx)
    {
        copied = nullptr;
    }
    const QString result = copied ? QString::fromUtf8(copied) : QString();
    fz_free(ctx, copied);
    return result;
}

void MuDocument::snapSelection(int index, QPointF *a, QPointF *b, Snap snap) const
{
    if (snap == Snap::Characters)
        return;

    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return;

    const QPointF o = origin(index);
    fz_point pa = toFz(*a, o);
    fz_point pb = toFz(*b, o);
    const int mode = snap == Snap::Words ? FZ_SELECT_WORDS : FZ_SELECT_LINES;
    bool ok = true;
    fz_try(ctx)
    {
        fz_snap_selection(ctx, text, &pa, &pb, mode);
    }
    fz_catch(ctx)
    {
        ok = false;
    }
    if (ok) {
        *a = fromFz(pa, o);
        *b = fromFz(pb, o);
    }
}

// ---- Outline and search ---------------------------------------------------------

namespace {

void walkOutline(fz_context *ctx, fz_document *doc, fz_outline *node, int depth,
                 const std::vector<QPointF> &origins, std::vector<MuDocument::OutlineItem> &out)
{
    for (; node; node = node->next) {
        int page = -1;
        fz_try(ctx)
        {
            page = node->page.page >= 0 ? fz_page_number_from_location(ctx, doc, node->page) : -1;
        }
        fz_catch(ctx)
        {
            page = -1;
        }
        MuDocument::OutlineItem item;
        item.title = QString::fromUtf8(node->title ? node->title : "").simplified();
        item.page = page;
        if (page >= 0 && std::size_t(page) < origins.size() && node->y > 0)
            item.y = node->y - origins[std::size_t(page)].y();
        item.depth = depth;
        item.hasChildren = node->down != nullptr;
        out.push_back(item);
        walkOutline(ctx, doc, node->down, depth + 1, origins, out);
    }
}

QString lineText(fz_stext_line *line)
{
    QString text;
    for (fz_stext_char *ch = line->first_char; ch; ch = ch->next)
        text.append(QString::fromUcs4(reinterpret_cast<const char32_t *>(&ch->c), 1));
    return text;
}

} // namespace

std::vector<MuDocument::OutlineItem> MuDocument::outline() const
{
    QMutexLocker lock(&m_mutex);
    std::vector<OutlineItem> items;
    if (m_locked)
        return items;

    fz_context *ctx = MuContext::forThisThread();
    fz_outline *root = nullptr;
    fz_var(root);
    fz_try(ctx)
    {
        root = fz_load_outline(ctx, m_doc);
    }
    fz_catch(ctx)
    {
        return items;
    }
    walkOutline(ctx, m_doc, root, 0, m_origins, items);
    fz_drop_outline(ctx, root);
    return items;
}

QList<MuDocument::SearchHit> MuDocument::search(int index, const QString &needle) const
{
    QMutexLocker lock(&m_mutex);
    QList<SearchHit> hits;
    if (m_locked || needle.isEmpty() || index < 0 || std::size_t(index) >= m_sizes.size())
        return hits;

    fz_context *ctx = MuContext::forThisThread();
    const QByteArray utf8 = needle.toUtf8();
    const QPointF o = m_origins[std::size_t(index)];
    constexpr int kMaxQuads = 1024;
    std::vector<fz_quad> quads(kMaxQuads);
    std::vector<int> marks(kMaxQuads);

    // Not cached: searching walks every page once, which would only churn the cache.
    fz_page *page = nullptr;
    fz_stext_page *text = nullptr;
    int count = 0;
    fz_var(page);
    fz_var(text);
    fz_try(ctx)
    {
        page = fz_load_page(ctx, m_doc, index);
        fz_stext_options options;
        fz_init_stext_options(ctx, &options);
        text = fz_new_stext_page_from_page(ctx, page, &options);
        count = fz_search_stext_page(ctx, text, utf8.constData(), marks.data(), quads.data(), kMaxQuads);
    }
    fz_always(ctx)
    {
        fz_drop_page(ctx, page);
    }
    fz_catch(ctx)
    {
        fz_drop_stext_page(ctx, text);
        return hits;
    }

    for (int i = 0; i < count; ++i) {
        const fz_rect r = fz_rect_from_quad(quads[std::size_t(i)]);
        const QRectF rect(r.x0 - o.x(), r.y0 - o.y(), r.x1 - r.x0, r.y1 - r.y0);
        if (marks[std::size_t(i)] || hits.isEmpty())
            hits.append(SearchHit{});
        hits.last().rects.append(rect);
    }

    // Context: the text of the line each match starts on.
    for (SearchHit &hit : hits) {
        const QPointF centre = hit.rects.first().center() + o;
        for (fz_stext_block *block = text->first_block; block && hit.context.isEmpty(); block = block->next) {
            if (block->type != FZ_STEXT_BLOCK_TEXT)
                continue;
            for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
                const fz_rect b = line->bbox;
                if (centre.x() >= b.x0 && centre.x() <= b.x1 && centre.y() >= b.y0 && centre.y() <= b.y1) {
                    hit.context = lineText(line).simplified();
                    break;
                }
            }
        }
        hit.matchStart = hit.context.indexOf(needle.simplified(), 0, Qt::CaseInsensitive);
        hit.matchLength = hit.matchStart >= 0 ? int(needle.simplified().size()) : 0;
    }

    fz_drop_stext_page(ctx, text);
    return hits;
}

// ---- Links and text lines -----------------------------------------------------

QList<MuDocument::Link> MuDocument::links(int index) const
{
    QMutexLocker lock(&m_mutex);
    if (m_locked || index < 0 || std::size_t(index) >= m_sizes.size())
        return {};
    if (auto found = m_links.find(index); found != m_links.end())
        return found->second;

    fz_context *ctx = MuContext::forThisThread();
    fz_page *page = nullptr;
    fz_link *first = nullptr;
    fz_var(page);
    fz_var(first);
    fz_try(ctx)
    {
        page = fz_load_page(ctx, m_doc, index);
        first = fz_load_links(ctx, page);
    }
    fz_catch(ctx)
    {
        fz_drop_link(ctx, first);
        fz_drop_page(ctx, page);
        return {};
    }

    const QPointF o = m_origins[std::size_t(index)];
    QList<Link> result;
    for (fz_link *link = first; link; link = link->next) {
        if (!link->uri)
            continue;
        Link item;
        item.rect = QRectF(link->rect.x0 - o.x(), link->rect.y0 - o.y(),
                           link->rect.x1 - link->rect.x0, link->rect.y1 - link->rect.y0);
        if (fz_is_external_link(ctx, link->uri)) {
            item.uri = QString::fromUtf8(link->uri);
            result.append(item);
            continue;
        }
        fz_link_dest dest = fz_make_link_dest_none();
        int target = -1;
        fz_try(ctx)
        {
            dest = fz_resolve_link_dest(ctx, m_doc, link->uri);
            target = dest.loc.page >= 0 ? fz_page_number_from_location(ctx, m_doc, dest.loc) : -1;
        }
        fz_catch(ctx)
        {
            target = -1;
        }
        if (target < 0 || std::size_t(target) >= m_sizes.size())
            continue;
        item.page = target;
        const QPointF to = m_origins[std::size_t(target)];
        const bool hasX = dest.type == FZ_LINK_DEST_XYZ || dest.type == FZ_LINK_DEST_FIT_R
                          || dest.type == FZ_LINK_DEST_FIT_V || dest.type == FZ_LINK_DEST_FIT_BV;
        const bool hasY = dest.type == FZ_LINK_DEST_XYZ || dest.type == FZ_LINK_DEST_FIT_R
                          || dest.type == FZ_LINK_DEST_FIT_H || dest.type == FZ_LINK_DEST_FIT_BH;
        if (hasX && std::isfinite(dest.x))
            item.x = dest.x - to.x();
        if (hasY && std::isfinite(dest.y))
            item.y = dest.y - to.y();
        result.append(item);
    }
    fz_drop_link(ctx, first);
    fz_drop_page(ctx, page);
    m_links[index] = result;
    return result;
}

QList<MuDocument::TextLine> MuDocument::textLines(int index) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return {};
    const QPointF o = origin(index);
    QList<TextLine> lines;
    for (fz_stext_block *block = text->first_block; block; block = block->next) {
        if (block->type != FZ_STEXT_BLOCK_TEXT)
            continue;
        for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
            const fz_rect r = line->bbox;
            if (r.x1 - r.x0 <= 0.5f || r.y1 - r.y0 <= 0.5f)
                continue;
            lines.append({lineText(line), QRectF(r.x0 - o.x(), r.y0 - o.y(), r.x1 - r.x0, r.y1 - r.y0)});
        }
    }
    return lines;
}

MuDocument::TextDirection MuDocument::textDirection(int index, QRectF line) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return TextDirection::Right;
    // As the line of text that covers most of the box runs.
    const QPointF o = origin(index);
    const QRectF box = line.translated(o);
    qreal most = 0;
    fz_point dir = fz_make_point(1, 0);
    for (fz_stext_block *block = text->first_block; block; block = block->next) {
        if (block->type != FZ_STEXT_BLOCK_TEXT)
            continue;
        for (fz_stext_line *l = block->u.t.first_line; l; l = l->next) {
            const QRectF both = box & QRectF(QPointF(l->bbox.x0, l->bbox.y0), QPointF(l->bbox.x1, l->bbox.y1));
            if (both.width() * both.height() > most) {
                most = both.width() * both.height();
                dir = l->dir;
            }
        }
    }
    if (std::abs(dir.y) <= std::abs(dir.x))
        return TextDirection::Right;
    return dir.y < 0 ? TextDirection::Up : TextDirection::Down;
}

QRectF MuDocument::lineCore(int index, QRectF r, qreal inset) const
{
    if (textDirection(index, r) == TextDirection::Right)
        return QRectF(r.x() + inset, r.y() + r.height() * 0.3, r.width() - 2 * inset, r.height() * 0.4);
    return QRectF(r.x() + r.width() * 0.3, r.y() + inset, r.width() * 0.4, r.height() - 2 * inset);
}

namespace {

/// Collects the level lines a page draws (stroked level segments, and filled shapes no
/// thicker than a heavy rule) and the boxes it outlines (see MuDocument::rules).
struct RuleDevice
{
    fz_device super;
    QList<MuDocument::Rule> *rules;
};

constexpr qreal kRuleMinLength = 30;
constexpr qreal kRuleMaxThickness = 2.5;

struct RuleWalk
{
    fz_matrix ctm;
    qreal halfWidth = 0;   ///< for strokes: half the line's width on the page
    bool stroke = false;
    QList<MuDocument::Rule> *rules = nullptr;
    fz_point start{0, 0}, current{0, 0};
    // The subpath so far, on the page: its box, its level segments, and whether every
    // segment is level or upright (a rectangle) and it is closed.
    QRectF shape;
    bool hasShape = false;
    QList<QRectF> level;
    bool square = true, closed = false, curved = false;

    void segment(fz_point to)
    {
        const fz_point a = fz_transform_point(current, ctm), b = fz_transform_point(to, ctm);
        const bool flat = std::abs(a.y - b.y) < 0.5, upright = std::abs(a.x - b.x) < 0.5;
        if (!flat && !upright)
            square = false;
        if (flat && std::abs(a.x - b.x) >= kRuleMinLength) {
            const qreal y = (a.y + b.y) / 2;
            level.append(QRectF(QPointF(std::min(a.x, b.x), y - halfWidth), QPointF(std::max(a.x, b.x), y + halfWidth)));
        }
        add(b);
        current = to;
    }
    void add(fz_point p)
    {
        // Not QRectF::united, which leaves out an empty rectangle such as a point.
        if (!hasShape)
            shape = QRectF(p.x, p.y, 0, 0);
        else
            shape = QRectF(QPointF(std::min<qreal>(shape.left(), p.x), std::min<qreal>(shape.top(), p.y)),
                           QPointF(std::max<qreal>(shape.right(), p.x), std::max<qreal>(shape.bottom(), p.y)));
        hasShape = true;
    }
    void begin(fz_point p)
    {
        end();
        start = current = p;
        add(fz_transform_point(p, ctm));
    }
    void end()
    {
        if (hasShape && !curved) {
            if (!stroke) {
                if (shape.width() >= kRuleMinLength && shape.height() <= kRuleMaxThickness)
                    rules->append({shape, false});
            } else if (closed && square && shape.height() > kRuleMaxThickness) {
                // An outlined box: its edges are no lines to write on.
                if (shape.width() >= kRuleMinLength)
                    rules->append({shape, true});
            } else {
                for (const QRectF &r : level)
                    rules->append({r, false});
            }
        }
        shape = QRectF();
        hasShape = false;
        level.clear();
        square = true;
        closed = curved = false;
    }
};

void ruleMoveTo(fz_context *, void *arg, float x, float y) { static_cast<RuleWalk *>(arg)->begin(fz_make_point(x, y)); }

void ruleLineTo(fz_context *, void *arg, float x, float y) { static_cast<RuleWalk *>(arg)->segment(fz_make_point(x, y)); }

void ruleCurveTo(fz_context *, void *arg, float, float, float, float, float x3, float y3)
{
    // A curved shape is no rule or box.
    auto *w = static_cast<RuleWalk *>(arg);
    w->current = fz_make_point(x3, y3);
    w->curved = true;
}

void ruleClosePath(fz_context *, void *arg)
{
    auto *w = static_cast<RuleWalk *>(arg);
    w->segment(w->start);
    w->closed = true;
}

void ruleRectTo(fz_context *, void *arg, float x0, float y0, float x1, float y1)
{
    auto *w = static_cast<RuleWalk *>(arg);
    w->begin(fz_make_point(x0, y0));
    w->segment(fz_make_point(x1, y0));
    w->segment(fz_make_point(x1, y1));
    w->segment(fz_make_point(x0, y1));
    w->segment(w->start);
    w->closed = true;
    w->end();
}

const fz_path_walker kRuleWalker = {ruleMoveTo, ruleLineTo, ruleCurveTo, ruleClosePath, nullptr, nullptr, nullptr, ruleRectTo};

void walkRules(fz_context *ctx, fz_device *dev, const fz_path *path, fz_matrix ctm, bool stroke, qreal lineWidth,
               float alpha)
{
    if (alpha < 0.1f)
        return;
    RuleWalk walk;
    walk.ctm = ctm;
    walk.stroke = stroke;
    walk.halfWidth = std::max<qreal>(0.25, lineWidth * fz_matrix_expansion(ctm) / 2);
    walk.rules = reinterpret_cast<RuleDevice *>(dev)->rules;
    fz_walk_path(ctx, path, &kRuleWalker, &walk);
    walk.end();
}

void ruleFillPath(fz_context *ctx, fz_device *dev, const fz_path *path, int, fz_matrix ctm, fz_colorspace *,
                  const float *, float alpha, fz_color_params)
{
    walkRules(ctx, dev, path, ctm, false, 0, alpha);
}

void ruleStrokePath(fz_context *ctx, fz_device *dev, const fz_path *path, const fz_stroke_state *stroke, fz_matrix ctm,
                    fz_colorspace *, const float *, float alpha, fz_color_params)
{
    if (stroke->linewidth * fz_matrix_expansion(ctm) <= kRuleMaxThickness)
        walkRules(ctx, dev, path, ctm, true, stroke->linewidth, alpha);
}

/// Whether a character is a dot of a dotted blank, and how many dots it counts as.
int dots(int c) { return c == '.' ? 1 : c == 0x2026 ? 3 : 0; }
bool isUnderscore(int c) { return c == '_' || c == 0xFF3F; }

} // namespace

QList<MuDocument::Rule> MuDocument::rules(int index) const
{
    QMutexLocker lock(&m_mutex);
    if (m_locked || index < 0 || std::size_t(index) >= m_sizes.size())
        return {};
    if (auto found = m_rules.find(index); found != m_rules.end())
        return found->second;
    fz_context *ctx = MuContext::forThisThread();
    QList<Rule> rules;
    fz_page *page = nullptr;
    fz_device *device = nullptr;
    fz_var(page);
    fz_var(device);
    fz_try(ctx)
    {
        page = fz_load_page(ctx, m_doc, index);
        auto *rd = fz_new_derived_device(ctx, RuleDevice);
        rd->rules = &rules;
        rd->super.fill_path = ruleFillPath;
        rd->super.stroke_path = ruleStrokePath;
        device = &rd->super;
        // The page's own drawing: not its annotations or form fields.
        fz_run_page_contents(ctx, page, device, fz_identity, nullptr);
        fz_close_device(ctx, device);
    }
    fz_always(ctx)
    {
        fz_drop_device(ctx, device);
        fz_drop_page(ctx, page);
    }
    fz_catch(ctx)
        rules.clear();
    const QPointF o = m_origins[std::size_t(index)];
    for (Rule &r : rules)
        r.rect.translate(-o);
    m_rules[index] = rules;
    return rules;
}

QList<MuDocument::Blank> MuDocument::blanks(int index) const
{
    // Shorter runs are more often punctuation than a place to write.
    constexpr int kMinUnderscores = 3;
    constexpr int kMinDots = 5;
    constexpr qreal kMinWidth = 18;
    // Before the text lock (lock order: m_textMutex before m_mutex, and rules takes m_mutex).
    const QList<Rule> lines = rules(index);
    const qreal pageWidth = pageSize(index).width();
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return {};
    const QPointF o = origin(index);
    QList<Blank> blanks;
    // The page's other characters, to tell a line under text (an underline) from a blank.
    struct Glyph { QRectF box; qreal baseline; qreal size; };
    QList<Glyph> glyphs;
    for (fz_stext_block *block = text->first_block; block; block = block->next) {
        if (block->type != FZ_STEXT_BLOCK_TEXT)
            continue;
        for (fz_stext_line *line = block->u.t.first_line; line; line = line->next) {
            const bool level = line->dir.x >= 0.99f;
            Blank run;
            int kind = 0;  // 1: underscores, 2: dots
            int count = 0;
            const auto flush = [&] {
                const int least = kind == 1 ? kMinUnderscores : kMinDots;
                if (kind && count >= least && run.rect.width() >= kMinWidth)
                    blanks.append(run);
                run = Blank();
                kind = 0;
                count = 0;
            };
            for (fz_stext_char *ch = line->first_char; ch; ch = ch->next) {
                const fz_rect r = fz_rect_from_quad(ch->quad);
                const int chKind = isUnderscore(ch->c) ? 1 : dots(ch->c) ? 2 : 0;
                if (!chKind && ch->c != ' ' && ch->c != 0xA0)
                    glyphs.append({QRectF(r.x0 - o.x(), r.y0 - o.y(), r.x1 - r.x0, r.y1 - r.y0),
                                   ch->origin.y - o.y(), ch->size});
                if (!level)
                    continue;
                // A space may be inside a blank (". . . . ."); anything else ends it.
                if (ch->c == ' ' || ch->c == 0xA0)
                    continue;
                if (chKind != kind)
                    flush();
                if (!chKind)
                    continue;
                // The blank is the line it is on, a font size tall, to be clicked: an
                // underscore's or a dot's glyph is only a sliver of it.
                const qreal top = ch->origin.y - 0.85 * ch->size;
                const qreal bottom = std::max<qreal>(r.y1, ch->origin.y) + 0.15 * ch->size;
                const QRectF box(r.x0 - o.x(), top - o.y(), r.x1 - r.x0, bottom - top);
                // Characters apart (spaced out by the layout) are separate blanks.
                if (count > 0 && box.left() - run.rect.right() > std::max<qreal>(box.width(), 0.4 * ch->size))
                    flush();
                kind = chKind;
                run.rect = count > 0 ? run.rect.united(box) : box;
                run.baseline = ch->origin.y - o.y();
                run.fontSize = ch->size;
                count += chKind == 1 ? 1 : dots(ch->c);
            }
            flush();
        }
    }

    // Lines drawn under empty space, as long as a word or two and not across the page; and
    // empty boxes a line or two of text tall.
    const auto labelSize = [&](const QRectF &r, qreal baseline) {
        // The size of the text beside it (its label), if any.
        qreal size = 0;
        qreal nearest = 200;
        for (const Glyph &g : glyphs) {
            if (std::abs(g.baseline - baseline) > 0.6 * g.size + 2)
                continue;
            const qreal apart = g.box.right() <= r.left() + 1 ? r.left() - g.box.right()
                              : g.box.left() >= r.right() - 1 ? g.box.left() - r.right() : -1;
            if (apart >= 0 && apart < nearest) {
                nearest = apart;
                size = g.size;
            }
        }
        return size;
    };
    const auto writtenIn = [&](const QRectF &area) {
        return std::any_of(glyphs.begin(), glyphs.end(), [&](const Glyph &g) {
            const QRectF both = g.box & area;
            return both.width() > 0.5 && both.height() > 0.3 * g.size;
        });
    };
    for (const Rule &rule : lines) {
        const QRectF &line = rule.rect;
        if (line.width() > 0.8 * pageWidth)
            continue;
        if (rule.box) {
            if (line.height() < 10 || line.height() > 40)
                continue;
            const QRectF inside = line.adjusted(1.5, 1.5, -1.5, -1.5);
            if (writtenIn(inside))
                continue;
            const qreal size = labelSize(line, line.bottom() - 0.3 * line.height());
            const qreal tall = size > 0 ? std::min(size, 0.75 * line.height()) : std::min<qreal>(12, 0.7 * line.height());
            // A line of text in the middle of the box.
            const qreal baseline = line.center().y() + 0.35 * tall;
            blanks.append({inside, baseline, size > 0 ? tall : 0});
            continue;
        }
        const qreal size = labelSize(line, line.top() - 2);
        const qreal tall = size > 0 ? size : 12;
        const qreal baseline = line.top() - std::max<qreal>(1.5, 0.2 * tall);
        const QRectF box(QPointF(line.left(), baseline - 0.85 * tall), QPointF(line.right(), line.bottom() + 1));
        // Written on already (an underline, or a filled-in form), or inside a box (its
        // edge): not a blank.
        if (writtenIn(box.adjusted(1, 0, -1, -(line.height() + 1.5))))
            continue;
        const bool edge = std::any_of(lines.begin(), lines.end(), [&](const Rule &r) {
            return r.box && r.rect.adjusted(-1, -1, 1, 1).contains(line);
        });
        if (!edge)
            blanks.append({box, baseline, size});
    }

    // A run MuPDF split into lines (or that was written in pieces) is one blank; so is a
    // line drawn twice, or as a thin box.
    std::sort(blanks.begin(), blanks.end(), [](const Blank &a, const Blank &b) {
        return std::make_pair(qRound(a.baseline), a.rect.left()) < std::make_pair(qRound(b.baseline), b.rect.left());
    });
    QList<Blank> merged;
    for (const Blank &b : blanks) {
        bool joined = false;
        for (Blank &m : merged) {
            if (std::abs(m.baseline - b.baseline) < 2.5 && b.rect.left() - m.rect.right() < 1
                && m.rect.left() - b.rect.right() < 1) {
                m.rect = m.rect.united(b.rect);
                m.fontSize = std::max(m.fontSize, b.fontSize);
                joined = true;
                break;
            }
        }
        if (!joined)
            merged.append(b);
    }
    return merged;
}

QString MuDocument::textInRect(int index, QRectF rect) const
{
    QMutexLocker lock(&m_textMutex);
    fz_context *ctx = MuContext::forThisThread();
    auto *text = static_cast<fz_stext_page *>(textPage(ctx, index));
    if (!text)
        return {};
    const QPointF o = origin(index);
    const fz_rect area = fz_make_rect(float(rect.left() + o.x()), float(rect.top() + o.y()),
                                      float(rect.right() + o.x()), float(rect.bottom() + o.y()));
    char *copied = nullptr;
    fz_var(copied);
    fz_try(ctx)
    {
        copied = fz_copy_rectangle(ctx, text, area, 0);
    }
    fz_catch(ctx)
    {
        return {};
    }
    const QString result = QString::fromUtf8(copied);
    fz_free(ctx, copied);
    return result;
}

QString MuDocument::metadata(const char *key) const
{
    QMutexLocker lock(&m_mutex);
    if (!m_doc)
        return {};
    fz_context *ctx = MuContext::forThisThread();
    char buffer[1024];
    int length = -1;
    fz_try(ctx)
    {
        length = fz_lookup_metadata(ctx, m_doc, key, buffer, int(sizeof buffer));
    }
    fz_catch(ctx)
    {
        length = -1;
    }
    if (length <= 0)
        return {};
    return QString::fromUtf8(buffer).trimmed();
}

// ---- Annotations ----------------------------------------------------------------
//
// Annotations are created and edited as the Apple app does (AnnotationFactory.swift), so
// files move between the two: Highlight/Underline/StrikeOut with one quad per line, Text
// notes with the "Note" icon, Ink, and Square for areas (filled or not). MuPDF writes
// their appearance streams, except for notes and filled areas (see below). No author (/T) is set: it would put the user's name in the file.
//
// Coordinates: page coordinates as elsewhere here (points from the page's top-left);
// MuPDF's annotation calls take its page space, which is ours plus the page's origin.

namespace {


MuDocument::AnnotationKind kindOf(enum pdf_annot_type type)
{
    switch (type) {
    case PDF_ANNOT_HIGHLIGHT: return MuDocument::AnnotationKind::Highlight;
    case PDF_ANNOT_UNDERLINE: return MuDocument::AnnotationKind::Underline;
    case PDF_ANNOT_SQUIGGLY: return MuDocument::AnnotationKind::Squiggly;
    case PDF_ANNOT_STRIKE_OUT: return MuDocument::AnnotationKind::StrikeOut;
    case PDF_ANNOT_CARET: return MuDocument::AnnotationKind::Caret;
    case PDF_ANNOT_TEXT: return MuDocument::AnnotationKind::Note;
    case PDF_ANNOT_INK:
    case PDF_ANNOT_LINE: // a straight Line: drawn and edited like the Pen's curves
        return MuDocument::AnnotationKind::Ink;
    case PDF_ANNOT_SQUARE: return MuDocument::AnnotationKind::Area;
    case PDF_ANNOT_FREE_TEXT: return MuDocument::AnnotationKind::TextBox;
    case PDF_ANNOT_STAMP: return MuDocument::AnnotationKind::Stamp;
    default: return MuDocument::AnnotationKind::Other;
    }
}

bool listed(enum pdf_annot_type type)
{
    // Links are read with links(); form fields and popups belong to other things.
    return type != PDF_ANNOT_LINK && type != PDF_ANNOT_WIDGET && type != PDF_ANNOT_POPUP;
}

QColor colorFrom(int n, const float c[4])
{
    switch (n) {
    case 1: return QColor::fromRgbF(c[0], c[0], c[0]);
    case 3: return QColor::fromRgbF(c[0], c[1], c[2]);
    case 4: return QColor::fromCmykF(c[0], c[1], c[2], c[3]).toRgb();
    default: return {};
    }
}

struct Rgb
{
    float c[3];
};

Rgb rgbOf(const QColor &color)
{
    const QColor rgb = color.toRgb();
    return {{float(rgb.redF()), float(rgb.greenF()), float(rgb.blueF())}};
}

fz_rect fzRect(QRectF r, QPointF o)
{
    return fz_make_rect(float(r.left() + o.x()), float(r.top() + o.y()),
                        float(r.right() + o.x()), float(r.bottom() + o.y()));
}

/// A marked line's corners as its text reads: upper left is where the line starts, at the
/// top of its letters. A highlight's drawing rounds the ends of the line and an underline
/// goes along the lower edge, so corners in page order made a bow tie of a highlight on
/// text running up the page.
fz_quad lineQuad(const MuDocument &document, int index, const QRectF &line, QPointF o)
{
    const fz_rect r = fzRect(line, o);
    const fz_point topLeft = fz_make_point(r.x0, r.y0), topRight = fz_make_point(r.x1, r.y0);
    const fz_point bottomLeft = fz_make_point(r.x0, r.y1), bottomRight = fz_make_point(r.x1, r.y1);
    // ul, ur, ll, lr
    switch (document.textDirection(index, line)) {
    case MuDocument::TextDirection::Up: return {bottomLeft, topLeft, bottomRight, topRight};
    case MuDocument::TextDirection::Down: return {topRight, bottomRight, topLeft, bottomLeft};
    case MuDocument::TextDirection::Right: break;
    }
    return {topLeft, topRight, bottomLeft, bottomRight};
}

/// The annotation with PDF object number `id` on `page`, or nullptr (borrowed).
pdf_annot *findAnnot(fz_context *ctx, pdf_page *page, int id)
{
    for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
        if (pdf_to_num(ctx, pdf_annot_obj(ctx, a)) == id)
            return a;
    }
    return nullptr;
}

// ---- Proofreading -------------------------------------------------------------------
//
// Proofreading marks, as Acrobat makes them. Insert Text is a Caret whose /Contents is
// the text to insert. Replace Text is a StrikeOut over the old text (/IT
// /StrikeOutTextEdit) grouped with a Caret at its end (/IT /Replace) holding the new
// text: the strikeout's /IRT is the caret and its /RT /Group (ISO 32000-1, 12.5.6.2 and
// 12.5.6.10). The pair is listed, deleted and recoloured as one.

/// Whether `strike` is the strikeout of the Replace mark whose caret is `caret`.
bool replaces(fz_context *ctx, pdf_annot *strike, pdf_annot *caret)
{
    if (pdf_annot_type(ctx, strike) != PDF_ANNOT_STRIKE_OUT || pdf_annot_type(ctx, caret) != PDF_ANNOT_CARET)
        return false;
    pdf_obj *s = pdf_annot_obj(ctx, strike);
    pdf_obj *c = pdf_annot_obj(ctx, caret);
    pdf_obj *irt = pdf_dict_get(ctx, s, PDF_NAME(IRT));
    return irt && pdf_to_num(ctx, irt) == pdf_to_num(ctx, c)
        && pdf_name_eq(ctx, pdf_dict_get(ctx, s, PDF_NAME(RT)), PDF_NAME(Group));
}

/// The strikeout grouped with `caret` on `page`: the first one whose /IRT is it, should
/// several be (a caret pairs with one strikeout, as in the Apple app), or nullptr.
pdf_annot *strikeOf(fz_context *ctx, pdf_page *page, pdf_annot *caret)
{
    for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
        if (a != caret && replaces(ctx, a, caret))
            return a;
    }
    return nullptr;
}

/// The other half of `annot`'s Replace mark on `page`, or nullptr (borrowed).
pdf_annot *partnerOf(fz_context *ctx, pdf_page *page, pdf_annot *annot)
{
    const enum pdf_annot_type type = pdf_annot_type(ctx, annot);
    if (type == PDF_ANNOT_CARET)
        return strikeOf(ctx, page, annot);
    if (type != PDF_ANNOT_STRIKE_OUT)
        return nullptr;
    // Its caret, unless an earlier strikeout is grouped with that caret already.
    for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
        if (a != annot && replaces(ctx, annot, a))
            return strikeOf(ctx, page, a) == annot ? a : nullptr;
    }
    return nullptr;
}

/// A Replace caret: /IT /Replace, or a strikeout grouped with it.
bool isReplaceCaret(fz_context *ctx, pdf_page *page, pdf_annot *annot)
{
    if (pdf_annot_type(ctx, annot) != PDF_ANNOT_CARET)
        return false;
    const char *intent = pdf_to_name(ctx, pdf_dict_get(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(IT)));
    return std::strcmp(intent, "Replace") == 0 || partnerOf(ctx, page, annot) != nullptr;
}

void putOpacity(fz_context *ctx, pdf_annot *annot, float opacity);

/// A new caret in `rect` (MuPDF's page space) named `name` (its /NM), drawn by MuPDF.
pdf_annot *createCaret(fz_context *ctx, pdf_page *page, fz_rect rect, const char *name, const float rgb[3],
                       float opacity, bool replace)
{
    pdf_annot *annot = pdf_create_annot(ctx, page, PDF_ANNOT_CARET);
    pdf_set_annot_rect(ctx, annot, rect);
    pdf_set_annot_color(ctx, annot, 3, rgb);
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    pdf_dict_put_text_string(ctx, obj, PDF_NAME(NM), name);
    if (replace)
        pdf_dict_put_drop(ctx, obj, PDF_NAME(IT), pdf_new_name(ctx, "Replace"));
    putOpacity(ctx, annot, opacity);
    pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
    return annot;
}

// The app was called NoteIt, and files saved before the rename have its keys
// (/NoteItOpacity and so on) and marks (%NoteIt caret). The app's keys are read under
// either name and written under the new one, which takes the old one's place; its marks
// are known by either. Only for the first releases after the rename: then these go, and
// the keys are read and written directly.

/// `key` (one of the app's, "Postilla…") as NoteIt wrote it.
QByteArray noteItName(const char *key)
{
    return QByteArray(key).replace("Postilla", "NoteIt");
}

pdf_obj *storedGets(fz_context *ctx, pdf_obj *obj, const char *key)
{
    pdf_obj *value = pdf_dict_gets(ctx, obj, key);
    return value ? value : pdf_dict_gets(ctx, obj, noteItName(key).constData());
}

void storedDels(fz_context *ctx, pdf_obj *obj, const char *key)
{
    pdf_dict_dels(ctx, obj, key);
    pdf_dict_dels(ctx, obj, noteItName(key).constData());
}

void storedPuts(fz_context *ctx, pdf_obj *obj, const char *key, pdf_obj *value)
{
    pdf_dict_dels(ctx, obj, noteItName(key).constData());
    pdf_dict_puts(ctx, obj, key, value);
}

void storedPutsDrop(fz_context *ctx, pdf_obj *obj, const char *key, pdf_obj *value)
{
    pdf_dict_dels(ctx, obj, noteItName(key).constData());
    pdf_dict_puts_drop(ctx, obj, key, value);
}

// ---- Opacity and fills ------------------------------------------------------------
//
// An annotation's opacity is the standard /CA. The Apple app (PDFKit) can't keep /CA, so
// both apps also write it as /PostillaOpacity, and read that when /CA is missing. An area's
// fill is /IC, in the area's colour; PDF has no key for how see-through a fill is, so
// that goes in /PostillaFillOpacity (the fill's own; the opacity is the outline's). Readers draw both from the
// appearance stream, which carries the two alphas.

constexpr char kOpacity[] = "PostillaOpacity";
constexpr char kFillOpacity[] = "PostillaFillOpacity";
// An area drawn without an outline (filled only) has a line width of 0. PDFKit can't
// write that, so both apps also mark it with /PostillaNoOutline.
constexpr char kNoOutline[] = "PostillaNoOutline";
// What a stamp is: "Signature", "Text", "Image" or a standard stamp's name (see Stamps).
constexpr char kStamp[] = "PostillaStamp";

float clampUnit(float value)
{
    return std::clamp(value, 0.f, 1.f);
}

float opacityOf(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    pdf_obj *value = pdf_dict_get(ctx, obj, PDF_NAME(CA));
    if (!pdf_is_number(ctx, value))
        value = storedGets(ctx, obj, kOpacity);
    return pdf_is_number(ctx, value) ? clampUnit(pdf_to_real(ctx, value)) : 1.f;
}

void putOpacity(fz_context *ctx, pdf_annot *annot, float opacity)
{
    opacity = clampUnit(opacity);
    pdf_set_annot_opacity(ctx, annot, opacity);
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (opacity < 1)
        storedPutsDrop(ctx, obj, kOpacity, pdf_new_real(ctx, opacity));
    else
        storedDels(ctx, obj, kOpacity);
}

bool marksNoOutline(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *value = storedGets(ctx, pdf_annot_obj(ctx, annot), kNoOutline);
    return pdf_to_bool(ctx, value) || pdf_to_int(ctx, value) != 0;
}

/// The line width, 0 for an area marked as having no outline.
float lineWidthOf(fz_context *ctx, pdf_annot *annot)
{
    if (pdf_annot_type(ctx, annot) == PDF_ANNOT_SQUARE && marksNoOutline(ctx, annot))
        return 0;
    return pdf_annot_border_width(ctx, annot);
}

using LineDash = MuDocument::LineDash;

/// Solid unless dashed (/BS /S /D): short dashes are dots. No line is solid.
LineDash dashOf(fz_context *ctx, pdf_annot *annot)
{
    const float width = lineWidthOf(ctx, annot);
    if (width <= 0 || pdf_annot_border_style(ctx, annot) != PDF_BORDER_STYLE_DASHED)
        return LineDash::Solid;
    const float first = pdf_annot_border_dash_count(ctx, annot) > 0 ? pdf_annot_border_dash_item(ctx, annot, 0) : 3;
    return first <= 1.5f * std::max(width, 1.f) ? LineDash::Dotted : LineDash::Dashed;
}

/// The dash pattern for `dash` at `width`, as the Apple app's LineDash; empty when solid.
std::vector<float> dashPattern(LineDash dash, float width)
{
    const float unit = std::max(width, 1.f);
    switch (dash) {
    case LineDash::Dashed: return {3 * unit, 3 * unit};
    case LineDash::Dotted: return {unit, 2 * unit};
    default: return {};
    }
}

/// Dashes (or not) in proportion to the current line width.
void putDash(fz_context *ctx, pdf_annot *annot, LineDash dash)
{
    if (!pdf_annot_has_border(ctx, annot))
        return;
    const std::vector<float> pattern = dashPattern(dash, pdf_annot_border_width(ctx, annot));
    if (pattern.empty() && pdf_annot_border_style(ctx, annot) != PDF_BORDER_STYLE_DASHED)
        return; // solid already
    pdf_clear_annot_border_dash(ctx, annot);
    pdf_set_annot_border_style(ctx, annot, pattern.empty() ? PDF_BORDER_STYLE_SOLID : PDF_BORDER_STYLE_DASHED);
    for (float length : pattern)
        pdf_add_annot_border_dash_item(ctx, annot, length);
}

/// Sets the line width (keeping its dashes in proportion), and on an area, the mark that
/// it has no outline.
void putLineWidth(fz_context *ctx, pdf_annot *annot, float width)
{
    const LineDash dash = dashOf(ctx, annot);
    pdf_set_annot_border_width(ctx, annot, width);
    if (width > 0 && dash != LineDash::Solid)
        putDash(ctx, annot, dash);
    if (pdf_annot_type(ctx, annot) == PDF_ANNOT_SQUARE && width <= 0)
        storedPuts(ctx, pdf_annot_obj(ctx, annot), kNoOutline, PDF_TRUE);
    else
        storedDels(ctx, pdf_annot_obj(ctx, annot), kNoOutline);
}

/// An annotation saved by the Apple app keeps its opacity only as /PostillaOpacity, and an
/// area without an outline only as /PostillaNoOutline: give it /CA and a line width of 0
/// too before MuPDF redraws it, or it would come out opaque, or outlined.
void adoptStoredStyle(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (!pdf_dict_get(ctx, obj, PDF_NAME(CA)) && pdf_is_number(ctx, storedGets(ctx, obj, kOpacity)))
        pdf_set_annot_opacity(ctx, annot, opacityOf(ctx, annot));
    if (pdf_annot_type(ctx, annot) == PDF_ANNOT_SQUARE && marksNoOutline(ctx, annot)
        && pdf_annot_border_width(ctx, annot) > 0)
        pdf_set_annot_border_width(ctx, annot, 0);
}

bool isFilled(fz_context *ctx, pdf_annot *annot)
{
    return pdf_array_len(ctx, pdf_dict_get(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(IC))) > 0;
}

/// A fill from another app, with no /PostillaFillOpacity, is opaque.
float fillOpacityOf(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *value = storedGets(ctx, pdf_annot_obj(ctx, annot), kFillOpacity);
    return pdf_is_number(ctx, value) ? clampUnit(pdf_to_real(ctx, value)) : 1.f;
}

/// Fills an area in `rgb` (or, when null, the fill it has, or its colour), or takes the
/// fill away.
void putFill(fz_context *ctx, pdf_annot *annot, bool filled, float fillOpacity, const float *rgb = nullptr)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (filled) {
        if (rgb) {
            pdf_set_annot_interior_color(ctx, annot, 3, rgb);
        } else if (!isFilled(ctx, annot)) {
            int n = 0;
            float c[4] = {};
            pdf_annot_color(ctx, annot, &n, c);
            pdf_set_annot_interior_color(ctx, annot, n, c);
        }
        storedPutsDrop(ctx, obj, kFillOpacity, pdf_new_real(ctx, clampUnit(fillOpacity)));
    } else {
        pdf_dict_del(ctx, obj, PDF_NAME(IC));
        storedDels(ctx, obj, kFillOpacity);
    }
    pdf_dirty_annot(ctx, annot);
}

/// Adds to the resources `res` a graphics state `name` with these stroke and fill alphas.
void putAlpha(fz_context *ctx, pdf_obj *res, const char *name, float stroke, float fill)
{
    pdf_obj *states = pdf_dict_get(ctx, res, PDF_NAME(ExtGState));
    if (!states)
        states = pdf_dict_put_dict(ctx, res, PDF_NAME(ExtGState), 2);
    pdf_obj *state = pdf_dict_puts_dict(ctx, states, name, 3);
    pdf_dict_put(ctx, state, PDF_NAME(Type), PDF_NAME(ExtGState));
    pdf_dict_put_real(ctx, state, PDF_NAME(CA), stroke);
    pdf_dict_put_real(ctx, state, PDF_NAME(ca), fill);
}

/// Whether the annotation's appearance is one drawn here, starting with `mark`.
bool appearanceStartsWith(fz_context *ctx, pdf_obj *obj, const char *mark)
{
    pdf_obj *current = pdf_dict_getp(ctx, obj, "AP/N");
    if (!pdf_is_stream(ctx, current))
        return false;
    fz_buffer *existing = pdf_load_stream(ctx, current);
    unsigned char *data = nullptr;
    const size_t length = fz_buffer_storage(ctx, existing, &data);
    const size_t size = strlen(mark);
    const QByteArray old = noteItName(mark);
    const bool ours = (length >= size && memcmp(data, mark, size) == 0)
        || (length >= size_t(old.size()) && memcmp(data, old.constData(), old.size()) == 0);
    fz_drop_buffer(ctx, existing);
    return ours;
}

/// The annotation's colour as RGB (black if it has none).
void toRgb(int n, const float c[4], float rgb[3], const float fallback[3])
{
    if (n == 1)
        rgb[0] = rgb[1] = rgb[2] = c[0];
    else if (n == 3)
        rgb[0] = c[0], rgb[1] = c[1], rgb[2] = c[2];
    else if (n == 4)
        for (int i = 0; i < 3; ++i)
            rgb[i] = (1 - c[i]) * (1 - c[3]);
    else
        rgb[0] = fallback[0], rgb[1] = fallback[1], rgb[2] = fallback[2];
}

void annotRgb(fz_context *ctx, pdf_annot *annot, float rgb[3], const float fallback[3])
{
    int n = 0;
    float c[4] = {};
    pdf_annot_color(ctx, annot, &n, c);
    toRgb(n, c, rgb, fallback);
}

/// An area's fill colour (/IC), or `fallback`.
void interiorRgb(fz_context *ctx, pdf_annot *annot, float rgb[3], const float fallback[3])
{
    int n = 0;
    float c[4] = {};
    pdf_annot_interior_color(ctx, annot, &n, c);
    toRgb(n, c, rgb, fallback);
}

/// Whether a filled area's fill has its outline's colour, and so changes with it (as it
/// does when there is no outline to see).
bool fillFollowsOutline(fz_context *ctx, pdf_annot *annot)
{
    if (!isFilled(ctx, annot) || pdf_annot_border_width(ctx, annot) <= 0)
        return true;
    const float black[3] = {0, 0, 0};
    float line[3], fill[3];
    annotRgb(ctx, annot, line, black);
    interiorRgb(ctx, annot, fill, line);
    for (int i = 0; i < 3; ++i)
        if (std::abs(line[i] - fill[i]) > 0.004f)
            return false;
    return true;
}

// ---- Areas: the same geometry as the Apple app --------------------------------------
//
// An area's line is centred on the box the user dragged. The Apple app (PDFKit) stores
// /Rect as that box grown by half the line width and draws the line just inside it;
// MuPDF centres the line on /Rect less /RD and pads /Rect further. So areas carry /RD of
// half the line width, and after MuPDF draws one its /Rect is brought back to the box
// grown by half the width: both apps then draw the line in the same place (otherwise
// each draws its own line, a point apart). All in PDF space, as the dictionaries are.

/// An area's box (where its line is centred): /Rect less /RD, or less half the line
/// width when there's no /RD (as the Apple app writes it).
fz_rect areaBox(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    const fz_rect r = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
    const float half = lineWidthOf(ctx, annot) / 2;
    pdf_obj *rd = pdf_dict_get(ctx, obj, PDF_NAME(RD));
    // /RD is [left top right bottom]; in PDF space the top is y1.
    float d[4] = {half, half, half, half};
    if (pdf_array_len(ctx, rd) == 4) {
        for (int i = 0; i < 4; ++i)
            d[i] = pdf_array_get_real(ctx, rd, i);
    }
    return fz_make_rect(r.x0 + d[0], r.y0 + d[3], r.x1 - d[2], r.y1 - d[1]);
}

/// Sets an area's /Rect to `box` grown by half of `width`, and /RD to match.
void setAreaGeometry(fz_context *ctx, pdf_annot *annot, fz_rect box, float width)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    const float half = width / 2;
    pdf_dict_put_rect(ctx, obj, PDF_NAME(Rect), fz_make_rect(box.x0 - half, box.y0 - half, box.x1 + half, box.y1 + half));
    pdf_obj *rd = pdf_dict_put_array(ctx, obj, PDF_NAME(RD), 4);
    for (int i = 0; i < 4; ++i)
        pdf_array_push_real(ctx, rd, half);
}

bool isArea(fz_context *ctx, pdf_annot *annot)
{
    return pdf_annot_type(ctx, annot) == PDF_ANNOT_SQUARE;
}

/// From PDF space to MuPDF's page space (ours plus the page origin).
fz_matrix pageTransform(fz_context *ctx, pdf_annot *annot)
{
    fz_matrix ctm;
    pdf_page_transform(ctx, pdf_annot_page(ctx, annot), nullptr, &ctm);
    return ctm;
}

/// An area's /Rect in page space. pdf_annot_rect() and pdf_set_annot_rect() aren't used
/// for areas: they adjust the rectangle for /RD and the border on the way.
fz_rect areaRect(fz_context *ctx, pdf_annot *annot)
{
    return fz_transform_rect(pdf_dict_get_rect(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(Rect)),
                             pageTransform(ctx, annot));
}

/// Places an area's line on `box`, in page space.
void setAreaBox(fz_context *ctx, pdf_annot *annot, fz_rect box)
{
    setAreaGeometry(ctx, annot, fz_transform_rect(box, fz_invert_matrix(pageTransform(ctx, annot))),
                    pdf_annot_border_width(ctx, annot));
    pdf_dirty_annot(ctx, annot);
}

/// After MuPDF drew an area: its /Rect back to the box grown by half the line width.
void fixAreaAppearance(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    const float half = pdf_annot_border_width(ctx, annot) / 2;
    pdf_obj *rd = pdf_dict_get(ctx, obj, PDF_NAME(RD));
    bool matches = pdf_array_len(ctx, rd) == 4;
    for (int i = 0; matches && i < 4; ++i)
        matches = std::abs(pdf_array_get_real(ctx, rd, i) - half) < 0.01f;
    if (matches || !rd)
        return; // not redrawn by MuPDF
    setAreaGeometry(ctx, annot, areaBox(ctx, annot), 2 * half);
    // MuPDF's drawing is in page space, framed by its /BBox: frame it by the new /Rect.
    pdf_obj *form = pdf_dict_getp(ctx, obj, "AP/N");
    if (pdf_is_stream(ctx, form))
        pdf_dict_put_rect(ctx, form, PDF_NAME(BBox), pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect)));
}

/// A filled area: MuPDF draws the fill with the outline's opacity, so it's drawn here,
/// the fill at its own opacity. Only areas filled here or in the Apple app (with
/// /PostillaFillOpacity): other apps' filled squares keep their own drawing.
constexpr char kFilledAreaMark[] = "%Postilla filled area\n";

void fixAreaFill(fz_context *ctx, pdf_document *pdf, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (!isFilled(ctx, annot) || !storedGets(ctx, obj, kFillOpacity)
        || appearanceStartsWith(ctx, obj, kFilledAreaMark))
        return;
    const float opacity = opacityOf(ctx, annot);
    const float fill = fillOpacityOf(ctx, annot);
    const float black[3] = {0, 0, 0};
    float c[3], f[3];
    annotRgb(ctx, annot, c, black);
    interiorRgb(ctx, annot, f, c);
    const float width = pdf_annot_border_width(ctx, annot);
    const fz_rect rect = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
    const fz_rect box = areaBox(ctx, annot);

    fz_buffer *buffer = fz_new_buffer(ctx, 256);
    pdf_obj *res = nullptr;
    pdf_obj *form = nullptr;
    fz_var(res);
    fz_var(form);
    fz_try(ctx)
    {
        fz_append_string(ctx, buffer, kFilledAreaMark);
        fz_append_printf(ctx, buffer, "/Fill gs %g %g %g rg %g %g %g %g re f\n",
                         f[0], f[1], f[2], box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0);
        if (width > 0) {
            const std::vector<float> pattern = dashPattern(dashOf(ctx, annot), width);
            if (!pattern.empty())
                fz_append_printf(ctx, buffer, "[%g %g] 0 d\n", pattern[0], pattern[1]);
            fz_append_printf(ctx, buffer, "/Line gs %g %g %g RG %g w %g %g %g %g re S\n",
                             c[0], c[1], c[2], width, box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0);
        }
        res = pdf_new_dict(ctx, pdf, 1);
        putAlpha(ctx, res, "Fill", fill, fill);
        putAlpha(ctx, res, "Line", opacity, opacity);
        form = pdf_new_xobject(ctx, pdf, rect, fz_identity, res, buffer);
        pdf_obj *ap = pdf_dict_put_dict(ctx, obj, PDF_NAME(AP), 1);
        pdf_dict_put(ctx, ap, PDF_NAME(N), form);
    }
    fz_always(ctx)
    {
        pdf_drop_obj(ctx, form);
        pdf_drop_obj(ctx, res);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
}

// ---- Notes: the Apple app's icon ---------------------------------------------------
//
// A post-it in the note's colour with a folded corner and two lines of writing, like
// PostItIcon in the Apple app (MuPDF's own "Note" icon is a dark box of lines). Drawn in
// a 20-point square that readers fit to the note's /Rect.

constexpr char kNoteIconMark[] = "%Postilla note icon\n";

constexpr const char *kListSelectionMark = "% Postilla: chosen rows\n";

/// Puts `bands` (fills of the chosen rows) in a list box's appearance `stream`, after its
/// clip to inside the border and before its text, unless they're there. Whether it did.
bool addListBands(fz_context *ctx, pdf_document *pdf, pdf_obj *stream, const char *bands, size_t used)
{
    fz_buffer *old = pdf_load_stream(ctx, stream);
    fz_buffer *changed = nullptr;
    bool added = false;
    fz_var(changed);
    fz_var(added);
    fz_try(ctx)
    {
        unsigned char *data = nullptr;
        const size_t length = fz_buffer_storage(ctx, old, &data);
        const char *text = reinterpret_cast<const char *>(data);
        bool marked = false;
        for (const QByteArray &mark : {QByteArray(kListSelectionMark), noteItName(kListSelectionMark)}) {
            for (size_t i = 0; i + mark.size() <= length && !marked; ++i)
                marked = memcmp(text + i, mark.constData(), mark.size()) == 0;
        }
        size_t at = 0;
        for (size_t i = 0; i + 4 <= length && at == 0; ++i) {
            if (memcmp(text + i, "W\nn\n", 4) == 0)
                at = i + 4;
        }
        if (!marked && at > 0) {
            changed = fz_new_buffer(ctx, length + used + 64);
            fz_append_data(ctx, changed, data, at);
            fz_append_string(ctx, changed, kListSelectionMark);
            fz_append_string(ctx, changed, "q 0.6 0.757 0.855 rg\n");
            fz_append_data(ctx, changed, bands, used);
            fz_append_string(ctx, changed, "Q\n");
            fz_append_data(ctx, changed, data + at, length - at);
            pdf_update_stream(ctx, pdf, stream, changed, 0);
            added = true;
        }
    }
    fz_always(ctx)
    {
        fz_drop_buffer(ctx, changed);
        fz_drop_buffer(ctx, old);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
    return added;
}

/// A list box's appearance with its chosen options marked, as other readers draw them
/// (MuPDF lists the options only): a band behind each, under its text. The rows are
/// MuPDF's: 1.116 times the font size tall, from the top inside the border (twice its
/// width in), from option /TI (ISO 32000 12.7.4.4).
///
/// `shown`: the appearance MuPDF draws, if it's its own copy for display, as it makes for
/// every field of a form that asks readers to (/NeedAppearances) and for an empty
/// signature field; else the document's, once per appearance MuPDF writes (from editPage).
void fixListAppearance(fz_context *ctx, pdf_document *pdf, pdf_annot *widget, bool shown)
{
    if (pdf_widget_type(ctx, widget) != PDF_WIDGET_TYPE_LISTBOX)
        return;
    pdf_obj *obj = pdf_annot_obj(ctx, widget);
    if (pdf_dict_get_int(ctx, pdf_dict_get(ctx, obj, PDF_NAME(MK)), PDF_NAME(R)) % 360 != 0)
        return;

    const int count = pdf_choice_widget_options(ctx, widget, 1, nullptr);
    const int chosenCount = pdf_choice_widget_value(ctx, widget, nullptr);
    if (count <= 0 || chosenCount <= 0 || count > 256 || chosenCount > 256)
        return;
    const char *options[256];
    const char *chosen[256];
    pdf_choice_widget_options(ctx, widget, 1, options);
    pdf_choice_widget_value(ctx, widget, chosen);

    const char *font = nullptr;
    float size = 0, color[4] = {};
    int n = 0;
    pdf_annot_default_appearance(ctx, widget, &font, &size, &n, color);
    if (size <= 0)
        size = 12;
    const float border = pdf_annot_border_width(ctx, widget);
    const fz_rect rect = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
    const float width = rect.x1 - rect.x0, height = rect.y1 - rect.y0;
    const float top = height - border * 2, line = size * 1.116f;
    const int first = std::max(0, pdf_dict_get_int(ctx, obj, PDF_NAME(TI)));

    // MuPDF calls only from here (no C++ objects a MuPDF error would skip).
    char bands[4096] = "";
    size_t used = 0;
    for (int i = first; i < count; ++i) {
        bool isChosen = false;
        for (int c = 0; c < chosenCount && !isChosen; ++c)
            isChosen = options[i] && chosen[c] && strcmp(options[i], chosen[c]) == 0;
        if (!isChosen || used + 96 > sizeof bands)
            continue;
        const float y = top - (i - first + 1) * line - size * 0.25f;
        used += fz_snprintf(bands + used, sizeof bands - used, "%g %g %g %g re f\n",
                            border, y, width - border * 2, line);
    }
    if (used == 0)
        return;

    if (!shown) {
        pdf_obj *stream = pdf_dict_getp(ctx, obj, "AP/N");
        if (pdf_is_stream(ctx, stream) && !pdf_is_local_object(ctx, pdf, stream)
            && addListBands(ctx, pdf, stream, bands, used)) {
            // Up to date: MuPDF isn't to draw it again over this.
            pdf_clean_obj(ctx, obj);
            pdf_set_annot_resynthesised(ctx, widget);
        }
        return;
    }
    // Its copy for display is found with its local objects in view, and changed as MuPDF
    // changes it (an implicit operation: no undo step, never saved).
    pdf_annot_push_local_xref(ctx, widget);
    bool began = false;
    fz_var(began);
    fz_try(ctx)
    {
        pdf_obj *stream = pdf_dict_getp(ctx, obj, "AP/N");
        if (pdf_is_stream(ctx, stream) && pdf_is_local_object(ctx, pdf, stream)) {
            pdf_begin_implicit_operation(ctx, pdf);
            began = true;
            addListBands(ctx, pdf, stream, bands, used);
            pdf_end_operation(ctx, pdf);
            began = false;
        }
    }
    fz_always(ctx)
    {
        if (began)
            pdf_abandon_operation(ctx, pdf);
        pdf_annot_pop_local_xref(ctx, widget);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
}

void fixNoteAppearance(fz_context *ctx, pdf_document *pdf, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (appearanceStartsWith(ctx, obj, kNoteIconMark))
        return;

    const float yellow[3] = {1, 0.82f, 0.1f};
    float c[3];
    annotRgb(ctx, annot, c, yellow);
    const float opacity = opacityOf(ctx, annot);
    // The Apple icon's black overlays at 25%, 18% and 35%, mixed into the colour.
    auto shade = [&](float keep, int i) { return c[i] * keep; };

    fz_buffer *buffer = fz_new_buffer(ctx, 512);
    pdf_obj *res = nullptr;
    pdf_obj *form = nullptr;
    fz_var(res);
    fz_var(form);
    fz_try(ctx)
    {
        fz_append_string(ctx, buffer, kNoteIconMark);
        if (opacity < 1)
            fz_append_string(ctx, buffer, "/Alpha gs\n");
        // The note, its bottom-right corner cut off for the fold.
        fz_append_printf(ctx, buffer, "%g %g %g rg %g %g %g RG 0.5 w 1 j\n",
                         c[0], c[1], c[2], shade(0.75f, 0), shade(0.75f, 1), shade(0.75f, 2));
        fz_append_string(ctx, buffer, "1 19 m 19 19 l 19 6.4 l 13.6 1 l 1 1 l h B\n");
        // The fold.
        fz_append_printf(ctx, buffer, "%g %g %g rg\n", shade(0.82f, 0), shade(0.82f, 1), shade(0.82f, 2));
        fz_append_string(ctx, buffer, "13.6 1 m 13.6 6.4 l 19 6.4 l h B\n");
        // Two lines of writing.
        fz_append_printf(ctx, buffer, "%g %g %g RG 1.2 w 1 J\n", shade(0.65f, 0), shade(0.65f, 1), shade(0.65f, 2));
        fz_append_string(ctx, buffer, "4.6 14 m 14.5 14 l S 4.6 10.3 m 11.8 10.3 l S\n");

        res = pdf_new_dict(ctx, pdf, 1);
        if (opacity < 1)
            putAlpha(ctx, res, "Alpha", opacity, opacity);
        form = pdf_new_xobject(ctx, pdf, fz_make_rect(0, 0, 20, 20), fz_identity, res, buffer);
        pdf_obj *ap = pdf_dict_put_dict(ctx, obj, PDF_NAME(AP), 1);
        pdf_dict_put(ctx, ap, PDF_NAME(N), form);
    }
    fz_always(ctx)
    {
        pdf_drop_obj(ctx, form);
        pdf_drop_obj(ctx, res);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
}

// ---- Carets -------------------------------------------------------------------------
//
// MuPDF draws a caret at a fixed 20 × 14 points and resizes its /Rect to that, which
// would be far bigger than the text it sits on and than the Apple app's carets (sized to
// the line). The rect it had is put back and the caret drawn in it: a filled ^ with a
// notch below its point, as the Apple app draws it (MarkupDrawing).

constexpr char kCaretMark[] = "%Postilla caret\n";

/// Draws caret `annot` in `rect` (PDF space, its /Rect before MuPDF redrew it).
void fixCaretAppearance(fz_context *ctx, pdf_document *pdf, pdf_annot *annot, fz_rect rect)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    pdf_dict_put_rect(ctx, obj, PDF_NAME(Rect), rect);
    pdf_dict_del(ctx, obj, PDF_NAME(RD));

    const float red[3] = {1, 0, 0};
    float c[3];
    annotRgb(ctx, annot, c, red);
    const float opacity = opacityOf(ctx, annot);
    const float w = rect.x1 - rect.x0, h = rect.y1 - rect.y0;
    // Always 1.1 times as wide as it is tall, at the top of its bounds, whatever their shape.
    const float ch = std::min(h, w / 1.1f), cw = ch * 1.1f;
    const float left = (w - cw) / 2, base = h - ch;

    fz_buffer *buffer = fz_new_buffer(ctx, 256);
    pdf_obj *res = nullptr;
    pdf_obj *form = nullptr;
    fz_var(res);
    fz_var(form);
    fz_try(ctx)
    {
        fz_append_string(ctx, buffer, kCaretMark);
        if (opacity < 1)
            fz_append_string(ctx, buffer, "/Alpha gs\n");
        fz_append_printf(ctx, buffer, "%g %g %g rg\n", c[0], c[1], c[2]);
        fz_append_printf(ctx, buffer, "%g %g m %g %g l %g %g l %g %g l h f\n", left, base, w / 2, h,
                         left + cw, base, w / 2, base + ch * 0.45f);
        res = pdf_new_dict(ctx, pdf, 1);
        if (opacity < 1)
            putAlpha(ctx, res, "Alpha", opacity, opacity);
        form = pdf_new_xobject(ctx, pdf, fz_make_rect(0, 0, w, h), fz_identity, res, buffer);
        pdf_obj *ap = pdf_dict_put_dict(ctx, obj, PDF_NAME(AP), 1);
        pdf_dict_put(ctx, ap, PDF_NAME(N), form);
    }
    fz_always(ctx)
    {
        pdf_drop_obj(ctx, form);
        pdf_drop_obj(ctx, res);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
}

/// Gives every appearance on `page` a /Resources entry. MuPDF leaves it out when a
/// drawing needs none, which the PDF format allows, but PDFKit (Preview, Safari, the
/// Apple app) then draws the annotation in black or white.
void addMissingResources(fz_context *ctx, pdf_page *page)
{
    for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
        pdf_obj *ap = pdf_dict_get(ctx, pdf_annot_obj(ctx, a), PDF_NAME(AP));
        pdf_obj *kinds[] = {PDF_NAME(N), PDF_NAME(R), PDF_NAME(D)};
        for (pdf_obj *kind : kinds) {
            pdf_obj *entry = pdf_dict_get(ctx, ap, kind);
            // An appearance, or a dictionary of them by state.
            const int states = pdf_is_stream(ctx, entry) ? 1 : pdf_dict_len(ctx, entry);
            for (int i = 0; i < states; ++i) {
                pdf_obj *form = pdf_is_stream(ctx, entry) ? entry : pdf_dict_get_val(ctx, entry, i);
                if (pdf_is_stream(ctx, form) && !pdf_dict_get(ctx, form, PDF_NAME(Resources)))
                    pdf_dict_put_dict(ctx, form, PDF_NAME(Resources), 0);
            }
        }
    }
}

// ---- Lines: the Apple app's smooth curves ------------------------------------------
//
// A straight Line (two points) is a standard PDF Line annotation: its ends in /L, its
// arrows in /LE, so other apps treat it as the line it is. A Line from another app is one
// too. A curved Line is an Ink annotation whose stroke is its curve, finely sampled (see
// Spline.h), so any reader draws it; its arrowheads are more strokes, drawn in, and which
// ends have them is kept in /PostillaLineEndings, as /LE ([/OpenArrow /None] and so on). The
// same annotation turns from one into the other as points are added or taken away, so its
// object number (its id) stays the same.
// The points it passes through are kept as the Apple app keeps
// them: /PostillaSpline [x y x y …] in PDF space relative to the corner of /Rect, and
// /PostillaSplineClosed true on a closed Line. MuPDF fits /Rect to the drawing when it
// draws it, so the points are written in PDF space with /PostillaSplineAbsolute and made
// relative to the final /Rect afterwards (fixLinePoints), in the same undo step.

constexpr char kLinePoints[] = "PostillaSpline";
constexpr char kLineClosed[] = "PostillaSplineClosed";
constexpr char kLinePointsAbsolute[] = "PostillaSplineAbsolute";
constexpr char kLineEndings[] = "PostillaLineEndings";

/// Whether an entry of /PostillaLineEndings asks for an arrowhead: any line ending but None.
/// The Apple app writes them as strings, this app as names.
bool isArrowEnding(fz_context *ctx, pdf_obj *ending)
{
    const char *text = pdf_is_name(ctx, ending) ? pdf_to_name(ctx, ending) : pdf_to_text_string(ctx, ending);
    return text && *text && strcmp(text, "None") != 0;
}

/// A straight Line's open arrows. MuPDF draws them three times the size PDFKit does (and
/// the arrowheads drawn into a curve), so they're redrawn here at that size: MuPDF's
/// drawing up to its first path (opacity, dashes, width, colour), then the line, then the
/// heads. Only Lines whose ends are open arrows or none; other line endings keep MuPDF's.
constexpr char kLineArrowsMark[] = "%Postilla line arrows\n";

void fixLineAppearance(fz_context *ctx, pdf_document *pdf, pdf_annot *annot)
{
    enum pdf_line_ending start = PDF_ANNOT_LE_NONE;
    enum pdf_line_ending end = PDF_ANNOT_LE_NONE;
    pdf_annot_line_ending_styles(ctx, annot, &start, &end);
    auto ours = [](enum pdf_line_ending e) { return e == PDF_ANNOT_LE_NONE || e == PDF_ANNOT_LE_OPEN_ARROW; };
    if (!ours(start) || !ours(end) || (start == PDF_ANNOT_LE_NONE && end == PDF_ANNOT_LE_NONE))
        return;
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    pdf_obj *form = pdf_dict_getp(ctx, obj, "AP/N");
    pdf_obj *ends = pdf_dict_get(ctx, obj, PDF_NAME(L));
    if (!pdf_is_stream(ctx, form) || pdf_array_len(ctx, ends) != 4 || appearanceStartsWith(ctx, obj, kLineArrowsMark))
        return;
    // In the appearance's space, as MuPDF draws it: /L as stored.
    const fz_point a = fz_make_point(pdf_array_get_real(ctx, ends, 0), pdf_array_get_real(ctx, ends, 1));
    const fz_point b = fz_make_point(pdf_array_get_real(ctx, ends, 2), pdf_array_get_real(ctx, ends, 3));
    const float length = std::hypot(b.x - a.x, b.y - a.y);
    if (length < 0.001f)
        return;
    const float ux = (b.x - a.x) / length;
    const float uy = (b.y - a.y) / length;
    const float back = float(Spline::arrowLength(pdf_annot_border_width(ctx, annot)));
    const float side = back * float(Spline::kArrowSpread);

    fz_buffer *existing = pdf_load_stream(ctx, form);
    fz_buffer *buffer = nullptr;
    fz_var(buffer);
    fz_try(ctx)
    {
        buffer = fz_new_buffer(ctx, 256);
        fz_append_string(ctx, buffer, kLineArrowsMark);
        unsigned char *data = nullptr;
        const size_t size = fz_buffer_storage(ctx, existing, &data);
        size_t lineStart = 0;
        bool foundPath = false;
        for (size_t i = 0; i < size && !foundPath; ++i) {
            if (data[i] != '\n')
                continue;
            foundPath = i >= lineStart + 2 && data[i - 1] == 'm' && data[i - 2] == ' ';
            if (!foundPath)
                fz_append_data(ctx, buffer, data + lineStart, i + 1 - lineStart);
            lineStart = i + 1;
        }
        if (foundPath) {
            fz_append_printf(ctx, buffer, "%g %g m %g %g l S\n[] 0 d 1 J 1 j\n", a.x, a.y, b.x, b.y);
            // A wing, the tip, the other wing, as Spline::arrowhead draws a curve's.
            auto head = [&](fz_point tip, float dx, float dy) {
                fz_append_printf(ctx, buffer, "%g %g m %g %g l %g %g l S\n",
                                 tip.x - back * dx - side * dy, tip.y - back * dy + side * dx, tip.x, tip.y,
                                 tip.x - back * dx + side * dy, tip.y - back * dy - side * dx);
            };
            if (start == PDF_ANNOT_LE_OPEN_ARROW)
                head(a, -ux, -uy);
            if (end == PDF_ANNOT_LE_OPEN_ARROW)
                head(b, ux, uy);
            pdf_update_stream(ctx, pdf, form, buffer, 0);
        }
    }
    fz_always(ctx)
    {
        fz_drop_buffer(ctx, buffer);
        fz_drop_buffer(ctx, existing);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
}

/// A Line's shape as it's to be written: worked out before the edit (with Qt), so the edit
/// itself makes MuPDF calls only. Points in MuPDF's page space.
struct LineShape
{
    std::vector<int> counts;      ///< a curve: the number of points in each stroke
    std::vector<fz_point> ink;    ///< a curve: its strokes, the curve then its arrowheads
    std::vector<fz_point> points; ///< the points it passes through
    bool closed = false;
    bool startArrow = false;
    bool endArrow = false;
};

LineShape lineShape(const QList<QPointF> &points, bool closed, bool startArrow, bool endArrow, qreal width,
                    QPointF o)
{
    LineShape shape;
    shape.closed = closed && points.size() > 2;
    shape.startArrow = startArrow && !shape.closed;
    shape.endArrow = endArrow && !shape.closed;
    for (const QPointF &p : points)
        shape.points.push_back(fz_make_point(float(p.x() + o.x()), float(p.y() + o.y())));
    if (points.size() > 2) {
        for (const QList<QPointF> &stroke : Spline::strokes(points, shape.closed, shape.startArrow, shape.endArrow, width)) {
            shape.counts.push_back(int(stroke.size()));
            for (const QPointF &p : stroke)
                shape.ink.push_back(fz_make_point(float(p.x() + o.x()), float(p.y() + o.y())));
        }
    }
    return shape;
}

bool hasLinePoints(fz_context *ctx, pdf_annot *annot)
{
    return pdf_annot_type(ctx, annot) == PDF_ANNOT_INK
        && pdf_array_len(ctx, storedGets(ctx, pdf_annot_obj(ctx, annot), kLinePoints)) >= 4;
}

/// Writes a Line's points (`count` of them, in PDF space) and whether it's closed.
void putLinePoints(fz_context *ctx, pdf_annot *annot, const fz_point *points, int count, bool closed)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    pdf_obj *array = pdf_new_array(ctx, pdf_get_bound_document(ctx, obj), 2 * count);
    fz_try(ctx)
    {
        for (int i = 0; i < count; ++i) {
            pdf_array_push_real(ctx, array, points[i].x);
            pdf_array_push_real(ctx, array, points[i].y);
        }
        storedPuts(ctx, obj, kLinePoints, array);
    }
    fz_always(ctx)
        pdf_drop_obj(ctx, array);
    fz_catch(ctx)
        fz_rethrow(ctx);
    if (closed && count > 2)
        storedPuts(ctx, obj, kLineClosed, PDF_TRUE);
    else
        storedDels(ctx, obj, kLineClosed);
    storedPuts(ctx, obj, kLinePointsAbsolute, PDF_TRUE);
}

/// Before a change that refits /Rect (a new line width): the points to PDF space, to be
/// made relative to the new /Rect afterwards.
void unfixLinePoints(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (!hasLinePoints(ctx, annot) || storedGets(ctx, obj, kLinePointsAbsolute))
        return;
    const fz_rect r = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
    pdf_obj *array = storedGets(ctx, obj, kLinePoints);
    const int n = pdf_array_len(ctx, array);
    for (int i = 0; i + 1 < n; i += 2) {
        pdf_array_put_real(ctx, array, i, pdf_array_get_real(ctx, array, i) + r.x0);
        pdf_array_put_real(ctx, array, i + 1, pdf_array_get_real(ctx, array, i + 1) + r.y0);
    }
    storedPuts(ctx, obj, kLinePointsAbsolute, PDF_TRUE);
}

/// After MuPDF drew a Line: its points relative to /Rect, as the Apple app keeps them.
void fixLinePoints(fz_context *ctx, pdf_annot *annot)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (!storedGets(ctx, obj, kLinePointsAbsolute))
        return;
    const fz_rect r = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
    pdf_obj *array = storedGets(ctx, obj, kLinePoints);
    const int n = pdf_array_len(ctx, array);
    for (int i = 0; i + 1 < n; i += 2) {
        pdf_array_put_real(ctx, array, i, pdf_array_get_real(ctx, array, i) - r.x0);
        pdf_array_put_real(ctx, array, i + 1, pdf_array_get_real(ctx, array, i + 1) - r.y0);
    }
    storedDels(ctx, obj, kLinePointsAbsolute);
}

/// Writes a Line's shape, making it a PDF Line annotation if it's straight and an Ink
/// annotation if it's a curve. A straight Line keeps a line ending another app gave it (a
/// circle, say) where it's to have an arrow. A curve's points are turned to PDF space in
/// `shape` (no C++ objects made here, which a MuPDF error would skip).
void writeLine(fz_context *ctx, pdf_annot *annot, LineShape &shape)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    const enum pdf_annot_type type = pdf_annot_type(ctx, annot);
    if (shape.points.size() == 2) {
        enum pdf_line_ending keptStart = PDF_ANNOT_LE_NONE, keptEnd = PDF_ANNOT_LE_NONE;
        if (type == PDF_ANNOT_LINE) {
            pdf_annot_line_ending_styles(ctx, annot, &keptStart, &keptEnd);
        } else {
            pdf_dict_del(ctx, obj, PDF_NAME(InkList));
            storedDels(ctx, obj, kLinePoints);
            storedDels(ctx, obj, kLineClosed);
            storedDels(ctx, obj, kLinePointsAbsolute);
            storedDels(ctx, obj, kLineEndings);
            pdf_dict_put(ctx, obj, PDF_NAME(Subtype), PDF_NAME(Line));
        }
        pdf_set_annot_line(ctx, annot, shape.points[0], shape.points[1]);
        pdf_set_annot_line_ending_styles(
            ctx, annot,
            !shape.startArrow ? PDF_ANNOT_LE_NONE : keptStart != PDF_ANNOT_LE_NONE ? keptStart : PDF_ANNOT_LE_OPEN_ARROW,
            !shape.endArrow ? PDF_ANNOT_LE_NONE : keptEnd != PDF_ANNOT_LE_NONE ? keptEnd : PDF_ANNOT_LE_OPEN_ARROW);
        return;
    }
    if (type != PDF_ANNOT_INK) {
        pdf_dict_del(ctx, obj, PDF_NAME(L));
        pdf_dict_del(ctx, obj, PDF_NAME(LE));
        pdf_dict_put(ctx, obj, PDF_NAME(Subtype), PDF_NAME(Ink));
    }
    pdf_set_annot_ink_list(ctx, annot, int(shape.counts.size()), shape.counts.data(), shape.ink.data());
    // The points in PDF space (made relative to /Rect once it's drawn).
    const fz_matrix toPdf = fz_invert_matrix(pageTransform(ctx, annot));
    for (fz_point &p : shape.points)
        p = fz_transform_point(p, toPdf);
    putLinePoints(ctx, annot, shape.points.data(), int(shape.points.size()), shape.closed);
    if (shape.startArrow || shape.endArrow) {
        storedPutsDrop(ctx, obj, kLineEndings, pdf_new_array(ctx, pdf_get_bound_document(ctx, obj), 2));
        pdf_obj *array = storedGets(ctx, obj, kLineEndings);
        pdf_array_push(ctx, array, shape.startArrow ? PDF_NAME(OpenArrow) : PDF_NAME(None));
        pdf_array_push(ctx, array, shape.endArrow ? PDF_NAME(OpenArrow) : PDF_NAME(None));
    } else {
        storedDels(ctx, obj, kLineEndings);
    }
}

// ---- Text boxes: typewriter text, as the Apple app writes it ----------------------
//
// A FreeText annotation (TextBox.swift in the Apple app): its font, size and colour in
// /DA ("/Helvetica-Bold 14 Tf 0 g"), its alignment in /Q, its background in /C (none:
// no background), no border, its text in /Contents, and /PostillaGrowsWithText true when
// it grows with its text rather than wrapping to its width. Its size always fits its
// text, laid out as PDFKit lays it out (see TextLayout.h).
//
// MuPDF's own drawing of FreeText has no bold or italic and lays out text its own way,
// so a text box that changes is drawn here (TextLayout::content) instead; one that
// doesn't, such as one from the Apple app, keeps the drawing it came with.

constexpr char kGrowsWithText[] = "PostillaGrowsWithText";

/// What a text box's dictionary says, read with C calls only (see readTextBox()).
struct TextBoxFields
{
    char font[128] = {};
    float size = 0;
    int colorCount = 0;
    float color[4] = {};
    int quadding = 0;
    int backgroundCount = 0;
    float background[4] = {};
    bool grows = false;
};

/// Reads a text box's fields. MuPDF errors propagate (call inside fz_try).
void readTextBoxFields(fz_context *ctx, pdf_annot *annot, TextBoxFields *fields)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (pdf_annot_has_default_appearance(ctx, annot) && pdf_dict_get(ctx, obj, PDF_NAME(DA)))
        pdf_annot_default_appearance_unmapped(ctx, annot, fields->font, int(sizeof fields->font), &fields->size,
                                              &fields->colorCount, fields->color);
    fields->quadding = pdf_annot_quadding(ctx, annot);
    pdf_annot_color(ctx, annot, &fields->backgroundCount, fields->background);
    pdf_obj *grows = storedGets(ctx, obj, kGrowsWithText);
    fields->grows = pdf_to_bool(ctx, grows) || pdf_to_int(ctx, grows) != 0;
}

MuDocument::TextStyle textStyleFrom(const TextBoxFields &fields)
{
    MuDocument::TextStyle style;
    TextLayout::readFontName(fields.font, &style);
    style.size = fields.size > 0 ? fields.size : 12;
    style.color = fields.colorCount > 0 ? colorFrom(fields.colorCount, fields.color) : QColor(Qt::black);
    style.align = fields.quadding == 1 ? MuDocument::TextAlign::Center
                : fields.quadding == 2 ? MuDocument::TextAlign::Right : MuDocument::TextAlign::Left;
    if (fields.backgroundCount > 0)
        style.background = colorFrom(fields.backgroundCount, fields.background);
    return style;
}

/// Writes a text box's style into its dictionary: font, size and colour (/DA), alignment
/// and background. `font` is the name for /DA (TextLayout::fileFontName).
void putTextStyle(fz_context *ctx, pdf_annot *annot, const char *font, float size, const float color[3],
                  int quadding, const float *background)
{
    pdf_set_annot_default_appearance(ctx, annot, font, size, 3, color);
    pdf_set_annot_quadding(ctx, annot, quadding);
    if (background)
        pdf_set_annot_color(ctx, annot, 3, background);
    else
        pdf_dict_del(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(C));
    // No border (the Apple app's text boxes have none).
    pdf_set_annot_border_width(ctx, annot, 0);
    pdf_annot_request_resynthesis(ctx, annot);
}

void putGrowsWithText(fz_context *ctx, pdf_annot *annot, bool grows)
{
    pdf_obj *obj = pdf_annot_obj(ctx, annot);
    if (grows)
        storedPutsDrop(ctx, obj, kGrowsWithText, PDF_TRUE);
    else
        storedDels(ctx, obj, kGrowsWithText);
}

int quaddingOf(MuDocument::TextAlign align)
{
    return align == MuDocument::TextAlign::Center ? 1 : align == MuDocument::TextAlign::Right ? 2 : 0;
}

/// Draws a text box (see above). MuPDF errors propagate, once the C++ objects here are gone.
void drawTextBox(fz_context *ctx, pdf_document *pdf, pdf_annot *annot)
{
    bool failed = false;
    {
        TextBoxFields fields;
        const char *contents = nullptr;
        fz_rect rect = fz_empty_rect;
        fz_var(contents);
        fz_try(ctx)
        {
            readTextBoxFields(ctx, annot, &fields);
            contents = pdf_annot_contents(ctx, annot);
            rect = pdf_dict_get_rect(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(Rect));
        }
        fz_catch(ctx)
            failed = true;
        const MuDocument::TextStyle style = textStyleFrom(fields);
        const float width = rect.x1 - rect.x0, height = rect.y1 - rect.y0;
        TextLayout::Drawing drawing;
        if (!failed)
            TextLayout::lay(ctx, QString::fromUtf8(contents ? contents : ""), style, fields.grows ? 0 : width, &drawing);
        // Drawn in the box as it is.
        drawing.width = width;
        drawing.height = height;
        const std::string stream = TextLayout::content(drawing, style);
        const char *standard = TextLayout::fontName(style);
        const int cjk = drawing.cjk;
        const bool serif = style.family == MuDocument::TextFamily::Serif;
        const int embeddedCount = int(drawing.fonts.size());
        fz_font **embedded = drawing.fonts.data();
        // Each embedded font's glyphs (with glyph 0, which a font must keep), to embed only
        // those; and the cut-down fonts, made below.
        std::vector<std::vector<int>> used(static_cast<std::size_t>(embeddedCount));
        std::vector<int *> usedGlyphs;
        std::vector<int> usedCounts;
        std::vector<std::string> toUnicodeStore;
        for (std::size_t i = 0; i < used.size(); ++i) {
            std::vector<int> &glyphs = used[i];
            glyphs.push_back(0);
            if (i < drawing.glyphs.size())
                for (const auto &[glyph, c] : drawing.glyphs[i])
                    if (glyph != 0)
                        glyphs.push_back(glyph);
            toUnicodeStore.push_back(TextLayout::toUnicode(drawing, i));
            usedGlyphs.push_back(glyphs.data());
            usedCounts.push_back(int(glyphs.size()));
        }
        std::vector<fz_font *> subsetStore(std::size_t(embeddedCount), nullptr);
        fz_font **subsets = subsetStore.data();
        int **glyphLists = usedGlyphs.data();
        const std::string *toUnicodes = toUnicodeStore.data();
        const int *glyphCounts = usedCounts.data();

        fz_buffer *buffer = nullptr;
        pdf_obj *res = nullptr, *form = nullptr;
        fz_font *cjkFont = nullptr;
        fz_var(buffer);
        fz_var(res);
        fz_var(form);
        fz_var(cjkFont);
        if (!failed) {
            fz_try(ctx)
            {
                buffer = fz_new_buffer_from_copied_data(ctx, reinterpret_cast<const unsigned char *>(stream.data()),
                                                        stream.size());
                res = pdf_new_dict(ctx, pdf, 1);
                pdf_obj *fonts = pdf_dict_put_dict(ctx, res, PDF_NAME(Font), 4);
                // The standard font, by name: every reader has it.
                pdf_obj *font = pdf_dict_put_dict(ctx, fonts, PDF_NAME(F), 4);
                pdf_dict_put(ctx, font, PDF_NAME(Type), PDF_NAME(Font));
                pdf_dict_put(ctx, font, PDF_NAME(Subtype), PDF_NAME(Type1));
                pdf_dict_put_name(ctx, font, PDF_NAME(BaseFont), standard);
                pdf_dict_put(ctx, font, PDF_NAME(Encoding), PDF_NAME(WinAnsiEncoding));
                if (cjk >= 0) {
                    cjkFont = fz_new_cjk_font(ctx, cjk);
                    pdf_dict_puts_drop(ctx, fonts, "CJK", pdf_add_cjk_font(ctx, pdf, cjkFont, cjk, 0, serif));
                }
                for (int i = 0; i < embeddedCount; ++i) {
                    char name[16];
                    fz_snprintf(name, sizeof name, "E%d", i);
                    // A TrueType font cut down to the glyphs drawn (same glyph numbers): an
                    // installed font can be large. Others whole.
                    fz_font *font = embedded[i];
                    fz_buffer *data = font->buffer;
                    unsigned char *bytes = nullptr;
                    const size_t length = data ? fz_buffer_storage(ctx, data, &bytes) : 0;
                    const bool trueType = length > 4
                        && ((bytes[0] == 0 && bytes[1] == 1 && bytes[2] == 0 && bytes[3] == 0)
                            || memcmp(bytes, "true", 4) == 0);
                    if (trueType) {
                        fz_buffer *cut = nullptr;
                        fz_var(cut);
                        fz_try(ctx)
                        {
                            cut = fz_subset_ttf_for_gids(ctx, data, glyphLists[i], glyphCounts[i], 0, 1);
                            subsets[i] = fz_new_font_from_buffer(ctx, font->name, cut, 0, 0);
                        }
                        fz_always(ctx)
                            fz_drop_buffer(ctx, cut);
                        fz_catch(ctx)
                            subsets[i] = nullptr;
                        if (subsets[i])
                            font = subsets[i];
                    }
                    pdf_obj *added = pdf_add_cid_font(ctx, pdf, font);
                    pdf_dict_puts_drop(ctx, fonts, name, added);
                    // What text the glyphs are (for copying it), where MuPDF couldn't say:
                    // a cut-down font has no character map of its own.
                    if (!pdf_dict_get(ctx, added, PDF_NAME(ToUnicode))) {
                        fz_buffer *cmap = fz_new_buffer_from_copied_data(
                            ctx, reinterpret_cast<const unsigned char *>(toUnicodes[i].data()), toUnicodes[i].size());
                        fz_try(ctx)
                            pdf_dict_put_drop(ctx, added, PDF_NAME(ToUnicode), pdf_add_stream(ctx, pdf, cmap, nullptr, 0));
                        fz_always(ctx)
                            fz_drop_buffer(ctx, cmap);
                        fz_catch(ctx)
                            fz_rethrow(ctx);
                    }
                }
                form = pdf_new_xobject(ctx, pdf, fz_make_rect(0, 0, width, height), fz_identity, res, buffer);
                pdf_obj *ap = pdf_dict_put_dict(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(AP), 1);
                pdf_dict_put(ctx, ap, PDF_NAME(N), form);
                pdf_set_annot_resynthesised(ctx, annot);
            }
            fz_always(ctx)
            {
                pdf_drop_obj(ctx, form);
                pdf_drop_obj(ctx, res);
                fz_drop_buffer(ctx, buffer);
                fz_drop_font(ctx, cjkFont);
                for (int i = 0; i < embeddedCount; ++i)
                    fz_drop_font(ctx, subsets[i]);
            }
            fz_catch(ctx)
                failed = true;
        }
        TextLayout::release(ctx, &drawing);
    }
    if (failed)
        fz_throw(ctx, FZ_ERROR_GENERIC, "could not draw a text box");
}

} // namespace

std::optional<MuDocument::Annotation> MuDocument::annotation(int index, int id) const
{
    for (const Annotation &a : annotations(index)) {
        if (a.id == id)
            return a;
    }
    return std::nullopt;
}

bool MuDocument::canAnnotate() const
{
    QMutexLocker lock(&m_mutex);
    return !m_locked && pdfDocument(MuContext::forThisThread(), m_doc) != nullptr;
}

QList<MuDocument::Annotation> MuDocument::annotations(int index) const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf || m_locked || index < 0 || std::size_t(index) >= m_sizes.size())
        return {};
    const QPointF o = m_origins[std::size_t(index)];

    pdf_page *page = nullptr;
    pdf_annot *first = nullptr;
    fz_var(page);
    fz_try(ctx)
    {
        page = pdf_load_page(ctx, pdf, index);
        first = pdf_first_annot(ctx, page);
    }
    fz_catch(ctx)
    {
        fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
        return {};
    }

    QList<Annotation> result;
    for (pdf_annot *annot = first; annot; ) {
        // Scalars first; C++ objects are only built outside fz_try.
        enum pdf_annot_type type = PDF_ANNOT_UNKNOWN;
        fz_rect rect = fz_empty_rect;
        float color[4] = {};
        int colorCount = 0;
        float fillColor[4] = {};
        int fillCount = 0;
        float width = 0;
        float opacity = 1, fillOpacity = 1;
        bool filled = false;
        LineDash dash = LineDash::Solid;
        int64_t modified = 0;
        const char *contents = nullptr;
        int quadCount = 0, strokeCount = 0;
        int lineValues = 0;
        bool lineClosed = false;
        bool straight = false;
        fz_point lineStart = {}, lineEnd = {};
        bool startArrow = false, endArrow = false;
        TextBoxFields textFields;
        fz_rect pdfRect = fz_empty_rect;
        fz_matrix ctm = fz_identity;
        int id = 0;
        int flags = 0;
        const char *stampKind = nullptr;
        int partner = 0;
        bool replaceCaret = false;
        bool ok = true;
        fz_try(ctx)
        {
            type = pdf_annot_type(ctx, annot);
            flags = pdf_annot_flags(ctx, annot);
            id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
            if (listed(type)) {
                if (pdf_annot *other = partnerOf(ctx, page, annot))
                    partner = pdf_to_num(ctx, pdf_annot_obj(ctx, other));
                replaceCaret = isReplaceCaret(ctx, page, annot);
                rect = isArea(ctx, annot) ? areaRect(ctx, annot)
                     : pdf_annot_has_rect(ctx, annot) ? pdf_annot_rect(ctx, annot) : pdf_bound_annot(ctx, annot);
                pdf_annot_color(ctx, annot, &colorCount, color);
                if (pdf_annot_has_border(ctx, annot)) {
                    width = lineWidthOf(ctx, annot);
                    dash = dashOf(ctx, annot);
                }
                opacity = opacityOf(ctx, annot);
                filled = isArea(ctx, annot) && isFilled(ctx, annot);
                if (filled)
                    pdf_annot_interior_color(ctx, annot, &fillCount, fillColor);
                fillOpacity = fillOpacityOf(ctx, annot);
                modified = pdf_annot_modification_date(ctx, annot);
                contents = pdf_annot_contents(ctx, annot);
                if (pdf_annot_has_quad_points(ctx, annot))
                    quadCount = pdf_annot_quad_point_count(ctx, annot);
                if (pdf_annot_has_ink_list(ctx, annot))
                    strokeCount = pdf_annot_ink_list_count(ctx, annot);
                if (hasLinePoints(ctx, annot)) {
                    pdf_obj *obj = pdf_annot_obj(ctx, annot);
                    lineValues = pdf_array_len(ctx, storedGets(ctx, obj, kLinePoints));
                    pdf_obj *closed = storedGets(ctx, obj, kLineClosed);
                    lineClosed = pdf_to_bool(ctx, closed) || pdf_to_int(ctx, closed) != 0;
                    pdfRect = pdf_dict_get_rect(ctx, obj, PDF_NAME(Rect));
                    ctm = pageTransform(ctx, annot);
                    pdf_obj *endings = storedGets(ctx, obj, kLineEndings);
                    if (!lineClosed && pdf_array_len(ctx, endings) == 2) {
                        startArrow = isArrowEnding(ctx, pdf_array_get(ctx, endings, 0));
                        endArrow = isArrowEnding(ctx, pdf_array_get(ctx, endings, 1));
                    }
                } else if (type == PDF_ANNOT_LINE) {
                    straight = true;
                    pdf_annot_line(ctx, annot, &lineStart, &lineEnd);
                    enum pdf_line_ending start = PDF_ANNOT_LE_NONE, end = PDF_ANNOT_LE_NONE;
                    pdf_annot_line_ending_styles(ctx, annot, &start, &end);
                    startArrow = start != PDF_ANNOT_LE_NONE;
                    endArrow = end != PDF_ANNOT_LE_NONE;
                }
                if (type == PDF_ANNOT_FREE_TEXT)
                    readTextBoxFields(ctx, annot, &textFields);
                if (type == PDF_ANNOT_STAMP)
                    stampKind = pdf_to_name(ctx, storedGets(ctx, pdf_annot_obj(ctx, annot), kStamp));
            }
        }
        fz_catch(ctx)
            ok = false;

        if (ok && listed(type)) {
            Annotation item;
            item.id = id;
            item.kind = kindOf(type);
            item.subtype = QString::fromUtf8(pdf_string_from_annot_type(ctx, type));
            item.rect = QRectF(rect.x0 - o.x(), rect.y0 - o.y(), rect.x1 - rect.x0, rect.y1 - rect.y0);
            item.color = colorFrom(colorCount, color);
            item.width = width;
            item.dash = dash;
            item.opacity = opacity;
            item.filled = filled;
            item.fillOpacity = fillOpacity;
            if (filled)
                item.fillColor = colorFrom(fillCount, fillColor);
            item.contents = QString::fromUtf8(contents);
            item.hidden = flags & (PDF_ANNOT_IS_HIDDEN | PDF_ANNOT_IS_INVISIBLE);
            if (stampKind)
                item.stampKind = QString::fromUtf8(stampKind);
            item.partner = partner;
            item.replaces = replaceCaret;
            if (modified > 0)
                item.modified = QDateTime::fromSecsSinceEpoch(modified);

            std::vector<fz_quad> quads(std::size_t(std::max(quadCount, 0)));
            fz_try(ctx)
            {
                for (int i = 0; i < quadCount; ++i)
                    quads[std::size_t(i)] = pdf_annot_quad_point(ctx, annot, i);
            }
            fz_catch(ctx)
                quads.clear();
            for (const fz_quad &q : quads) {
                const fz_rect r = fz_rect_from_quad(q);
                item.lines.append(QRectF(r.x0 - o.x(), r.y0 - o.y(), r.x1 - r.x0, r.y1 - r.y0));
                // Along the top of the letters, from the start of the line to its end.
                const float dx = q.ur.x - q.ul.x, dy = q.ur.y - q.ul.y;
                item.directions.append(std::abs(dy) <= std::abs(dx) ? TextDirection::Right
                                       : dy < 0 ? TextDirection::Up : TextDirection::Down);
            }

            for (int s = 0; s < strokeCount; ++s) {
                int count = 0;
                fz_try(ctx)
                    count = pdf_annot_ink_list_stroke_count(ctx, annot, s);
                fz_catch(ctx)
                    count = 0;
                std::vector<fz_point> points(std::size_t(std::max(count, 0)));
                fz_try(ctx)
                {
                    for (int k = 0; k < count; ++k)
                        points[std::size_t(k)] = pdf_annot_ink_list_stroke_vertex(ctx, annot, s, k);
                }
                fz_catch(ctx)
                    points.clear();
                QList<QPointF> stroke;
                for (const fz_point &p : points)
                    stroke.append(QPointF(p.x - o.x(), p.y - o.y()));
                item.strokes.append(stroke);
            }

            // A Line's points: relative to /Rect in PDF space, as the Apple app keeps them.
            std::vector<float> values(std::size_t(lineValues - lineValues % 2));
            fz_try(ctx)
            {
                pdf_obj *array = storedGets(ctx, pdf_annot_obj(ctx, annot), kLinePoints);
                for (std::size_t i = 0; i < values.size(); ++i)
                    values[i] = pdf_array_get_real(ctx, array, int(i));
            }
            fz_catch(ctx)
                values.clear();
            for (std::size_t i = 0; i + 1 < values.size(); i += 2) {
                const fz_point p = fz_transform_point(
                    fz_make_point(pdfRect.x0 + values[i], pdfRect.y0 + values[i + 1]), ctm);
                item.linePoints.append(QPointF(p.x - o.x(), p.y - o.y()));
            }
            if (item.linePoints.size() >= 2) {
                item.lineClosed = lineClosed && item.linePoints.size() > 2;
                // If another app has changed the drawing since, the points follow it, so
                // editing here carries on from the shape in the file.
                if (!item.strokes.isEmpty()) {
                    const QList<QPointF> moved = Spline::following(item.linePoints, item.lineClosed, item.strokes.first());
                    if (!moved.isEmpty())
                        item.linePoints = moved;
                }
            } else {
                item.linePoints.clear();
            }
            if (straight) {
                // Its two ends, which are also what it draws.
                item.linePoints = {QPointF(lineStart.x - o.x(), lineStart.y - o.y()),
                                   QPointF(lineEnd.x - o.x(), lineEnd.y - o.y())};
                item.strokes = {item.linePoints};
            }
            if (item.linePoints.size() >= 2 && !item.lineClosed) {
                item.startArrow = startArrow;
                item.endArrow = endArrow;
            }
            if (item.kind == AnnotationKind::TextBox) {
                // Its colour is its text's; /C is its background.
                item.text = textStyleFrom(textFields);
                item.color = item.text.color;
                item.width = 0;
                item.growsWithText = textFields.grows;
            }
            result.append(item);
        }

        fz_try(ctx)
            annot = pdf_next_annot(ctx, annot);
        fz_catch(ctx)
            annot = nullptr;
    }
    fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
    return result;
}

int MuDocument::undoPosition() const
{
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    int steps = 0, position = 0;
    if (!pdf)
        return 0;
    fz_try(ctx)
        position = pdf_undoredo_state(ctx, pdf, &steps);
    fz_catch(ctx)
        position = 0;
    return position;
}

void MuDocument::pageChanged(int index)
{
    fz_context *ctx = MuContext::forThisThread();
    for (auto it = m_lists.begin(); it != m_lists.end();) {
        if (index < 0 || it->first == index) {
            fz_drop_display_list(ctx, it->second);
            it = m_lists.erase(it);
        } else {
            ++it;
        }
    }
    for (auto it = m_texts.begin(); it != m_texts.end();) {
        if (index < 0 || it->first == index) {
            fz_drop_stext_page(ctx, static_cast<fz_stext_page *>(it->second));
            it = m_texts.erase(it);
        } else {
            ++it;
        }
    }
    if (index < 0)
        m_rules.clear();
    else
        m_rules.erase(index);
    if (index < 0)
        ++m_allPagesRevision;
    else
        ++m_pageRevisions[index];
}

template<typename Edit>
bool MuDocument::editPage(int index, const char *name, Edit &&edit)
{
    QMutexLocker textLock(&m_textMutex);
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf || m_locked || index < 0 || std::size_t(index) >= m_sizes.size())
        return false;
    // An edit after undoing past the saved state drops that state from the history.
    // Within beginChanges(), MuPDF reports position 0: beginChanges() checked instead.
    if (m_openChanges == 0 && undoPosition() < m_savedPosition)
        m_savedPosition = -1;

    pdf_page *page = nullptr;
    bool began = false;
    bool ok = false;
    fz_var(page);
    fz_var(began);
    fz_var(ok);
    fz_try(ctx)
    {
        page = pdf_load_page(ctx, pdf, index);
        pdf_begin_operation(ctx, pdf, name);
        began = true;
        // `edit` makes MuPDF calls only: no C++ objects that a MuPDF error would skip.
        ok = edit(ctx, page);
        if (ok) {
            // Text boxes that changed are drawn here, not by MuPDF. A stamp with a picture
            // keeps it when moved or resized: readers scale it to its rectangle (MuPDF would
            // draw its own in place of a signature or image).
            // Carets MuPDF is about to redraw: their rects, to put back (see "Carets").
            constexpr int kMaxCarets = 64;
            fz_rect caretRects[kMaxCarets];
            int caretIds[kMaxCarets];
            int carets = 0;
            for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
                if (pdf_annot_type(ctx, a) == PDF_ANNOT_FREE_TEXT && pdf_annot_needs_resynthesis(ctx, a))
                    drawTextBox(ctx, pdf, a);
                else if (pdf_annot_type(ctx, a) == PDF_ANNOT_STAMP && pdf_annot_needs_resynthesis(ctx, a)
                         && pdf_dict_get(ctx, pdf_dict_get(ctx, pdf_annot_obj(ctx, a), PDF_NAME(AP)), PDF_NAME(N)))
                    pdf_set_annot_resynthesised(ctx, a);
                if (pdf_annot_type(ctx, a) == PDF_ANNOT_CARET && carets < kMaxCarets
                    && (pdf_annot_needs_resynthesis(ctx, a) || !appearanceStartsWith(ctx, pdf_annot_obj(ctx, a), kCaretMark))) {
                    caretRects[carets] = pdf_dict_get_rect(ctx, pdf_annot_obj(ctx, a), PDF_NAME(Rect));
                    caretIds[carets++] = pdf_to_num(ctx, pdf_annot_obj(ctx, a));
                }
            }
            pdf_update_page(ctx, page);
            if (carets > 0) {
                // Each is saved as it's drawn (see "Carets as drawn").
                fz_matrix ctm;
                pdf_page_transform(ctx, page, nullptr, &ctm);
                const fz_matrix back = fz_invert_matrix(ctm);
                fz_stext_page *text = contentText(ctx, &page->super);
                for (int i = 0; i < carets; ++i) {
                    if (pdf_annot *caret = findAnnot(ctx, page, caretIds[i])) {
                        const fz_rect shown = caretDisplayRect(ctx, text, fz_transform_rect(caretRects[i], ctm));
                        fixCaretAppearance(ctx, pdf, caret, fz_transform_rect(shown, back));
                    }
                }
                fz_drop_stext_page(ctx, text);
            }
            for (pdf_annot *a = pdf_first_annot(ctx, page); a; a = pdf_next_annot(ctx, a)) {
                if (isArea(ctx, a)) {
                    fixAreaAppearance(ctx, a);
                    fixAreaFill(ctx, pdf, a);
                }
                else if (pdf_annot_type(ctx, a) == PDF_ANNOT_TEXT)
                    fixNoteAppearance(ctx, pdf, a);
                else if (pdf_annot_type(ctx, a) == PDF_ANNOT_INK)
                    fixLinePoints(ctx, a);
                else if (pdf_annot_type(ctx, a) == PDF_ANNOT_LINE)
                    fixLineAppearance(ctx, pdf, a);
            }
            for (pdf_annot *w = pdf_first_widget(ctx, page); w; w = pdf_next_widget(ctx, w))
                fixListAppearance(ctx, pdf, w, false);
            addMissingResources(ctx, page);
            pdf_end_operation(ctx, pdf);
        } else {
            pdf_abandon_operation(ctx, pdf);
        }
        began = false;
    }
    fz_always(ctx)
        fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
    fz_catch(ctx)
    {
        if (began)
            pdf_abandon_operation(ctx, pdf);
        ok = false;
        qWarning("Could not edit page %d: %s", index, qPrintable(caught(ctx)));
    }
    if (ok)
        pageChanged(index);
    return ok;
}

template<typename Edit>
bool MuDocument::editAnnotation(int index, int id, const char *name, Edit &&edit)
{
    return editPage(index, name, [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = findAnnot(ctx, page, id);
        if (!annot)
            return false;
        adoptStoredStyle(ctx, annot);
        // An area from the Apple app (no /RD): give it one, so MuPDF redraws its line
        // where the Apple app has it.
        if (isArea(ctx, annot) && !pdf_dict_get(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(RD)))
            setAreaGeometry(ctx, annot, areaBox(ctx, annot), pdf_annot_border_width(ctx, annot));
        edit(ctx, annot);
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        return true;
    });
}

int MuDocument::addMarkup(int index, AnnotationKind kind, const QList<QRectF> &lines, const QColor &color,
                          qreal opacity)
{
    enum pdf_annot_type type;
    const char *name;
    switch (kind) {
    case AnnotationKind::Highlight: type = PDF_ANNOT_HIGHLIGHT; name = "Highlight"; break;
    case AnnotationKind::Underline: type = PDF_ANNOT_UNDERLINE; name = "Underline"; break;
    case AnnotationKind::Squiggly: type = PDF_ANNOT_SQUIGGLY; name = "Squiggly"; break;
    case AnnotationKind::StrikeOut: type = PDF_ANNOT_STRIKE_OUT; name = "Strikethrough"; break;
    default: return 0;
    }
    if (lines.isEmpty())
        return 0;
    const QPointF o = origin(index);
    std::vector<fz_quad> quads;
    for (const QRectF &line : lines)
        quads.push_back(lineQuad(*this, index, line, o));
    const Rgb rgb = rgbOf(color);

    int id = 0;
    editPage(index, name, [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = pdf_create_annot(ctx, page, type);
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        pdf_set_annot_quad_points(ctx, annot, int(quads.size()), quads.data());
        putOpacity(ctx, annot, float(opacity));
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

QRectF MuDocument::replaceCaretRect(int index, const QList<QRectF> &lines) const
{
    // After the last struck character (lines come in reading order), sized as an Insert
    // caret placed there: from its line of text, not the strikeout's band, which can be
    // taller, so the two kinds of caret look the same.
    const QRectF last = lines.last();
    qreal x = 0;
    QRectF character;
    const bool found = insertionPoint(index, QPointF(last.right() - 0.5, last.center().y()), &x, &character);
    return caretRect(found ? x : last.right(), found ? character : last);
}

QRectF MuDocument::caretRect(qreal x, const QRectF &line)
{
    // Page points run down: the line's bottom is the PDF's minY.
    const qreal height = std::max<qreal>(4, line.height() * 0.5);
    const qreal width = height * 1.1;
    return QRectF(x - width / 2, line.bottom() - line.height() * 0.22, width, height);
}

int MuDocument::addCaret(int index, QRectF rect, const QColor &color, qreal opacity)
{
    const fz_rect r = fzRect(rect, origin(index));
    const Rgb rgb = rgbOf(color);
    const QByteArray name = QUuid::createUuid().toString(QUuid::WithoutBraces).toUpper().toUtf8();
    int id = 0;
    editPage(index, "Insert Text", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = createCaret(ctx, page, r, name.constData(), rgb.c, float(opacity), false);
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

int MuDocument::replaceText(int index, const QList<QRectF> &lines, const QColor &color, qreal opacity)
{
    if (lines.isEmpty())
        return 0;
    const QPointF o = origin(index);
    std::vector<fz_quad> quads;
    for (const QRectF &line : lines)
        quads.push_back(lineQuad(*this, index, line, o));
    const fz_rect caret = fzRect(replaceCaretRect(index, lines), o);
    const Rgb rgb = rgbOf(color);
    const QByteArray name = QUuid::createUuid().toString(QUuid::WithoutBraces).toUpper().toUtf8();

    int id = 0;
    editPage(index, "Replace Text", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *strike = pdf_create_annot(ctx, page, PDF_ANNOT_STRIKE_OUT);
        pdf_set_annot_color(ctx, strike, 3, rgb.c);
        pdf_set_annot_quad_points(ctx, strike, int(quads.size()), quads.data());
        putOpacity(ctx, strike, float(opacity));
        pdf_set_annot_modification_date(ctx, strike, int64_t(time(nullptr)));
        pdf_annot *annot = createCaret(ctx, page, caret, name.constData(), rgb.c, float(opacity), true);
        pdf_obj *s = pdf_annot_obj(ctx, strike);
        pdf_dict_put(ctx, s, PDF_NAME(IRT), pdf_annot_obj(ctx, annot));
        pdf_dict_put(ctx, s, PDF_NAME(RT), PDF_NAME(Group));
        pdf_dict_put_drop(ctx, s, PDF_NAME(IT), pdf_new_name(ctx, "StrikeOutTextEdit"));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        pdf_drop_annot(ctx, strike);
        return true;
    });
    return id;
}

int MuDocument::addNote(int index, QPointF centre, const QColor &color, const QString &text, qreal opacity)
{
    // MuPDF draws note icons 20 points square and fits the rectangle to that (the Apple
    // app uses 22): use its size so the note stays centred where it was put.
    constexpr qreal size = 20;
    const QPointF o = origin(index);
    const fz_rect rect = fzRect(QRectF(centre.x() - size / 2, centre.y() - size / 2, size, size), o);
    const Rgb rgb = rgbOf(color);
    const QByteArray utf8 = text.toUtf8();

    int id = 0;
    editPage(index, "Add Note", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = pdf_create_annot(ctx, page, PDF_ANNOT_TEXT);
        pdf_set_annot_rect(ctx, annot, rect);
        pdf_set_annot_icon_name(ctx, annot, "Note");
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        pdf_set_annot_contents(ctx, annot, utf8.constData());
        putOpacity(ctx, annot, float(opacity));
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

int MuDocument::addInk(int index, const QList<QList<QPointF>> &strokes, const QColor &color, qreal width,
                       qreal opacity, LineDash dash)
{
    const QPointF o = origin(index);
    std::vector<int> counts;
    std::vector<fz_point> points;
    for (const QList<QPointF> &stroke : strokes) {
        if (stroke.size() < 2)
            continue;
        counts.push_back(int(stroke.size()));
        for (const QPointF &p : stroke)
            points.push_back(fz_make_point(float(p.x() + o.x()), float(p.y() + o.y())));
    }
    if (counts.empty())
        return 0;
    const Rgb rgb = rgbOf(color);

    int id = 0;
    editPage(index, "Draw", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = pdf_create_annot(ctx, page, PDF_ANNOT_INK);
        pdf_set_annot_border_width(ctx, annot, float(width));
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        pdf_set_annot_ink_list(ctx, annot, int(counts.size()), counts.data(), points.data());
        putDash(ctx, annot, dash);
        putOpacity(ctx, annot, float(opacity));
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

int MuDocument::addArea(int index, QRectF rect, const QColor &color, qreal width, qreal opacity,
                        bool filled, qreal fillOpacity, LineDash dash, const QColor &fillColor)
{
    if (rect.isEmpty())
        return 0;
    // The line is centred on `rect` (see "Areas" above).
    const fz_rect box = fzRect(rect, origin(index));
    const Rgb rgb = rgbOf(color);
    const Rgb fill = rgbOf(fillColor.isValid() ? fillColor : color);

    int id = 0;
    editPage(index, "Mark Area", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = pdf_create_annot(ctx, page, PDF_ANNOT_SQUARE);
        putLineWidth(ctx, annot, float(width));
        if (width > 0)
            putDash(ctx, annot, dash);
        setAreaBox(ctx, annot, box);
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        putOpacity(ctx, annot, float(opacity));
        if (filled)
            putFill(ctx, annot, true, float(fillOpacity), fill.c);
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

int MuDocument::addLine(int index, const QList<QPointF> &points, bool closed, const QColor &color, qreal width,
                        qreal opacity, LineDash dash, bool startArrow, bool endArrow)
{
    if (points.size() < 2)
        return 0;
    LineShape shape = lineShape(points, closed, startArrow, endArrow, width, origin(index));
    const bool straight = shape.points.size() == 2;
    const Rgb rgb = rgbOf(color);

    int id = 0;
    editPage(index, "Draw Line", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = pdf_create_annot(ctx, page, straight ? PDF_ANNOT_LINE : PDF_ANNOT_INK);
        pdf_set_annot_border_width(ctx, annot, float(width));
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        writeLine(ctx, annot, shape);
        putDash(ctx, annot, dash);
        putOpacity(ctx, annot, float(opacity));
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

QSizeF MuDocument::textBoxSize(const QString &text, const TextStyle &style, qreal width)
{
    fz_context *ctx = MuContext::forThisThread();
    TextLayout::Drawing drawing;
    TextLayout::lay(ctx, text, style, width, &drawing);
    TextLayout::release(ctx, &drawing);
    return QSizeF(drawing.width, drawing.height);
}

qreal MuDocument::textLineHeight(const TextStyle &style) { return TextLayout::lineHeight(style); }
qreal MuDocument::textBaseline(const TextStyle &style) { return TextLayout::ascent(style); }

void MuDocument::setFontFinder(std::function<QByteArray(const QString &postScriptName)> finder)
{
    TextLayout::setFontFinder(std::move(finder));
}

QList<QByteArray> MuDocument::standardFontFiles()
{
    QList<QByteArray> files;
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx)
        return files;
    for (const char *name : {"Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
                             "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
                             "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique"}) {
        int size = 0;
        // Copied: Qt mixes up fonts registered from memory it doesn't own.
        const unsigned char *data = fz_lookup_base14_font(ctx, name, &size);
        if (data && size > 0)
            files.append(QByteArray(reinterpret_cast<const char *>(data), size));
    }
    return files;
}

int MuDocument::addTextBox(int index, QPointF topLeft, qreal width, const TextStyle &style, const QString &text)
{
    const QSizeF size = textBoxSize(text, style, width);
    const fz_rect rect = fzRect(QRectF(topLeft, size), origin(index));
    const QByteArray font = TextLayout::fileFontName(style);
    const QByteArray utf8 = text.toUtf8();
    const Rgb colour = rgbOf(style.color.isValid() ? style.color : QColor(Qt::black));
    const Rgb background = rgbOf(style.background);
    const bool hasBackground = style.background.isValid();
    const int quadding = quaddingOf(style.align);
    const float fontSize = float(style.size);

    int id = 0;
    editPage(index, "Add Text Box", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = pdf_create_annot(ctx, page, PDF_ANNOT_FREE_TEXT);
        pdf_set_annot_rect(ctx, annot, rect);
        putTextStyle(ctx, annot, font.constData(), fontSize, colour.c, quadding, hasBackground ? background.c : nullptr);
        putGrowsWithText(ctx, annot, width <= 0);
        pdf_set_annot_contents(ctx, annot, utf8.constData());
        pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
        id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        pdf_drop_annot(ctx, annot);
        return true;
    });
    return id;
}

namespace {

/// A text box's rectangle fitted to `text` in `style`, its top-left corner kept.
QRectF fittedTextBox(const MuDocument::Annotation &box, const QString &text, const MuDocument::TextStyle &style,
                     bool grows)
{
    const QSizeF size = MuDocument::textBoxSize(text, style, grows ? 0 : box.rect.width());
    return QRectF(box.rect.topLeft(), size);
}

} // namespace

bool MuDocument::setTextBoxText(int index, int id, const QString &text, const char *name)
{
    const std::optional<Annotation> box = annotation(index, id);
    if (!box || box->kind != AnnotationKind::TextBox)
        return false;
    const fz_rect rect = fzRect(fittedTextBox(*box, text, box->text, box->growsWithText), origin(index));
    const QByteArray utf8 = text.toUtf8();
    return editAnnotation(index, id, name, [&](fz_context *ctx, pdf_annot *annot) {
        pdf_set_annot_contents(ctx, annot, utf8.constData());
        pdf_set_annot_rect(ctx, annot, rect);
        pdf_annot_request_resynthesis(ctx, annot);
    });
}

bool MuDocument::setTextBoxStyle(int index, int id, const TextStyle &style)
{
    const std::optional<Annotation> box = annotation(index, id);
    if (!box || box->kind != AnnotationKind::TextBox)
        return false;
    const fz_rect rect = fzRect(fittedTextBox(*box, box->contents, style, box->growsWithText), origin(index));
    const QByteArray font = TextLayout::fileFontName(style);
    const Rgb colour = rgbOf(style.color.isValid() ? style.color : QColor(Qt::black));
    const Rgb background = rgbOf(style.background);
    const bool hasBackground = style.background.isValid();
    const int quadding = quaddingOf(style.align);
    const float fontSize = float(style.size);
    return editAnnotation(index, id, "Change Text Style", [&](fz_context *ctx, pdf_annot *annot) {
        putTextStyle(ctx, annot, font.constData(), fontSize, colour.c, quadding, hasBackground ? background.c : nullptr);
        pdf_set_annot_rect(ctx, annot, rect);
    });
}

bool MuDocument::setTextBoxWidth(int index, int id, qreal left, qreal width)
{
    const std::optional<Annotation> box = annotation(index, id);
    if (!box || box->kind != AnnotationKind::TextBox || width <= 0)
        return false;
    Annotation resized = *box;
    resized.rect = QRectF(left, box->rect.top(), width, box->rect.height());
    const fz_rect rect = fzRect(fittedTextBox(resized, box->contents, box->text, false), origin(index));
    return editAnnotation(index, id, "Resize", [&](fz_context *ctx, pdf_annot *annot) {
        putGrowsWithText(ctx, annot, false);
        pdf_set_annot_rect(ctx, annot, rect);
        pdf_annot_request_resynthesis(ctx, annot);
    });
}

void MuDocument::setHiddenFromDrawing(int index, int id)
{
    QMutexLocker textLock(&m_textMutex);
    QMutexLocker lock(&m_mutex);
    if (m_hiddenFromDrawing == std::make_pair(index, id))
        return;
    const int before = m_hiddenFromDrawing.first;
    m_hiddenFromDrawing = {index, id};
    if (before >= 0)
        pageChanged(before);
    if (index >= 0 && index != before)
        pageChanged(index);
}

bool MuDocument::setLinePoints(int index, int id, const QList<QPointF> &points, bool closed, const char *name)
{
    const std::optional<Annotation> line = annotation(index, id);
    if (points.size() < 2 || !line || line->linePoints.size() < 2)
        return false;
    LineShape shape = lineShape(points, closed, line->startArrow, line->endArrow, line->width, origin(index));
    return editAnnotation(index, id, name, [&](fz_context *ctx, pdf_annot *annot) {
        writeLine(ctx, annot, shape);
    });
}

bool MuDocument::setLineArrows(int index, int id, bool startArrow, bool endArrow)
{
    const std::optional<Annotation> line = annotation(index, id);
    if (!line || line->linePoints.size() < 2 || line->lineClosed)
        return false;
    LineShape shape = lineShape(line->linePoints, false, startArrow, endArrow, line->width, origin(index));
    return editAnnotation(index, id, "Change Arrows", [&](fz_context *ctx, pdf_annot *annot) {
        writeLine(ctx, annot, shape);
    });
}

bool MuDocument::setAnnotationColor(int index, int id, const QColor &color)
{
    const Rgb rgb = rgbOf(color);
    return editAnnotation(index, id, "Change Colour", [&](fz_context *ctx, pdf_annot *annot) {
        // A text box's colour is its text's (/C is its background).
        if (pdf_annot_type(ctx, annot) == PDF_ANNOT_FREE_TEXT) {
            char font[128] = {};
            float size = 12, old[4];
            int n = 0;
            pdf_annot_default_appearance_unmapped(ctx, annot, font, int(sizeof font), &size, &n, old);
            pdf_set_annot_default_appearance(ctx, annot, font[0] ? font : "Helvetica", size, 3, rgb.c);
            return;
        }
        // A fill in the old colour takes the new one too; a fill of its own keeps it.
        const bool fillFollows = isArea(ctx, annot) && isFilled(ctx, annot) && fillFollowsOutline(ctx, annot);
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        if (fillFollows)
            putFill(ctx, annot, true, fillOpacityOf(ctx, annot), rgb.c);
        // Both halves of a Replace mark.
        if (pdf_annot *partner = partnerOf(ctx, pdf_annot_page(ctx, annot), annot))
            pdf_set_annot_color(ctx, partner, 3, rgb.c);
    });
}

bool MuDocument::setAnnotationOpacity(int index, int id, qreal opacity)
{
    return editAnnotation(index, id, "Change Opacity", [&](fz_context *ctx, pdf_annot *annot) {
        putOpacity(ctx, annot, float(opacity));
        if (pdf_annot *partner = partnerOf(ctx, pdf_annot_page(ctx, annot), annot))
            putOpacity(ctx, partner, float(opacity));
    });
}

bool MuDocument::setAnnotationDash(int index, int id, LineDash dash)
{
    // Only a solid Line has arrows: dashed or dotted, it loses them.
    const std::optional<Annotation> line = annotation(index, id);
    const bool dropsArrows = dash != LineDash::Solid && line && line->linePoints.size() >= 2
        && (line->startArrow || line->endArrow);
    LineShape shape;
    if (dropsArrows)
        shape = lineShape(line->linePoints, line->lineClosed, false, false, line->width, origin(index));
    return editAnnotation(index, id, "Change Line Style", [&](fz_context *ctx, pdf_annot *annot) {
        if (dropsArrows)
            writeLine(ctx, annot, shape);
        if (lineWidthOf(ctx, annot) > 0)
            putDash(ctx, annot, dash);
    });
}

bool MuDocument::setAreaFill(int index, int id, bool filled, qreal fillOpacity, const QColor &fillColor)
{
    const Rgb rgb = rgbOf(fillColor);
    return editAnnotation(index, id, filled ? "Change Fill" : "Remove Fill", [&](fz_context *ctx, pdf_annot *annot) {
        if (!isArea(ctx, annot))
            return;
        const bool adds = filled && !isFilled(ctx, annot) && fillColor.isValid();
        putFill(ctx, annot, filled, float(fillOpacity), adds ? rgb.c : nullptr);
    });
}

bool MuDocument::setAreaFillColor(int index, int id, const QColor &fillColor)
{
    return editAnnotation(index, id, "Change Fill Colour", [&](fz_context *ctx, pdf_annot *annot) {
        if (!isArea(ctx, annot) || !isFilled(ctx, annot))
            return;
        float rgb[3];
        if (fillColor.isValid()) {
            const Rgb own = rgbOf(fillColor);
            std::copy(own.c, own.c + 3, rgb);
        } else {
            const float black[3] = {0, 0, 0};
            annotRgb(ctx, annot, rgb, black);
        }
        putFill(ctx, annot, true, fillOpacityOf(ctx, annot), rgb);
    });
}

bool MuDocument::setAnnotationWidth(int index, int id, qreal width)
{
    // A curved Line's arrowheads are drawn in, at a size that follows the width.
    const std::optional<Annotation> line = annotation(index, id);
    const bool redraws = line && line->linePoints.size() > 2 && (line->startArrow || line->endArrow);
    LineShape shape;
    if (redraws)
        shape = lineShape(line->linePoints, line->lineClosed, line->startArrow, line->endArrow, width, origin(index));
    return editAnnotation(index, id, "Change Width", [&](fz_context *ctx, pdf_annot *annot) {
        if (redraws)
            writeLine(ctx, annot, shape);
        // An area keeps its line centred where it was.
        const fz_rect box = isArea(ctx, annot) ? areaBox(ctx, annot) : fz_empty_rect;
        // A Line's points are relative to /Rect, which grows or shrinks with the width.
        unfixLinePoints(ctx, annot);
        putLineWidth(ctx, annot, float(width));
        if (isArea(ctx, annot))
            setAreaGeometry(ctx, annot, box, float(width));
    });
}

bool MuDocument::setAnnotationContents(int index, int id, const QString &text)
{
    const QByteArray utf8 = text.toUtf8();
    return editAnnotation(index, id, text.trimmed().isEmpty() ? "Delete Note" : "Edit Note",
                          [&](fz_context *ctx, pdf_annot *annot) {
        pdf_set_annot_contents(ctx, annot, utf8.constData());
    });
}

bool MuDocument::moveAnnotation(int index, int id, QPointF delta)
{
    const float dx = float(delta.x()), dy = float(delta.y());
    return editAnnotation(index, id, "Move", [&](fz_context *ctx, pdf_annot *annot) {
        if (pdf_annot_has_ink_list(ctx, annot)) {
            // A Line's points move with it: they're relative to /Rect (here first made
            // absolute, then moved like the stroke, in PDF space).
            if (hasLinePoints(ctx, annot)) {
                unfixLinePoints(ctx, annot);
                const fz_matrix toPdf = fz_invert_matrix(pageTransform(ctx, annot));
                const fz_point d = fz_transform_vector(fz_make_point(dx, dy), toPdf);
                pdf_obj *array = storedGets(ctx, pdf_annot_obj(ctx, annot), kLinePoints);
                const int n = pdf_array_len(ctx, array);
                for (int i = 0; i + 1 < n; i += 2) {
                    pdf_array_put_real(ctx, array, i, pdf_array_get_real(ctx, array, i) + d.x);
                    pdf_array_put_real(ctx, array, i + 1, pdf_array_get_real(ctx, array, i + 1) + d.y);
                }
            }
            // Move every point; MuPDF then fits the rectangle around them.
            const int strokes = pdf_annot_ink_list_count(ctx, annot);
            int total = 0;
            for (int s = 0; s < strokes; ++s)
                total += pdf_annot_ink_list_stroke_count(ctx, annot, s);
            int *counts = static_cast<int *>(fz_malloc(ctx, sizeof(int) * size_t(std::max(strokes, 1))));
            fz_point *points = static_cast<fz_point *>(fz_malloc(ctx, sizeof(fz_point) * size_t(std::max(total, 1))));
            fz_try(ctx)
            {
                int n = 0;
                for (int s = 0; s < strokes; ++s) {
                    counts[s] = pdf_annot_ink_list_stroke_count(ctx, annot, s);
                    for (int k = 0; k < counts[s]; ++k) {
                        const fz_point p = pdf_annot_ink_list_stroke_vertex(ctx, annot, s, k);
                        points[n++] = fz_make_point(p.x + dx, p.y + dy);
                    }
                }
                pdf_set_annot_ink_list(ctx, annot, strokes, counts, points);
            }
            fz_always(ctx)
            {
                fz_free(ctx, counts);
                fz_free(ctx, points);
            }
            fz_catch(ctx)
                fz_rethrow(ctx);
        } else if (pdf_annot_type(ctx, annot) == PDF_ANNOT_LINE) {
            fz_point a, b;
            pdf_annot_line(ctx, annot, &a, &b);
            pdf_set_annot_line(ctx, annot, fz_make_point(a.x + dx, a.y + dy), fz_make_point(b.x + dx, b.y + dy));
        } else if (isArea(ctx, annot)) {
            const fz_rect r = areaRect(ctx, annot);
            const float half = pdf_annot_border_width(ctx, annot) / 2;
            setAreaBox(ctx, annot, fz_make_rect(r.x0 + half + dx, r.y0 + half + dy, r.x1 - half + dx, r.y1 - half + dy));
        } else {
            const fz_rect r = pdf_annot_rect(ctx, annot);
            pdf_set_annot_rect(ctx, annot, fz_make_rect(r.x0 + dx, r.y0 + dy, r.x1 + dx, r.y1 + dy));
        }
    });
}

bool MuDocument::setAreaRect(int index, int id, QRectF rect)
{
    if (rect.isEmpty())
        return false;
    const QPointF o = origin(index);
    return editAnnotation(index, id, "Resize", [&](fz_context *ctx, pdf_annot *annot) {
        // `rect` is the box the line is centred on (see "Areas" above).
        if (isArea(ctx, annot))
            setAreaBox(ctx, annot, fzRect(rect, o));
    });
}

bool MuDocument::setMarkupLines(int index, int id, const QList<QRectF> &lines, const char *name)
{
    if (lines.isEmpty())
        return false;
    const QPointF o = origin(index);
    std::vector<fz_quad> quads;
    for (const QRectF &line : lines)
        quads.push_back(lineQuad(*this, index, line, o));
    // A Replace's caret follows the end of its strikeout (in the same undo step).
    const fz_rect caret = fzRect(replaceCaretRect(index, lines), o);
    return editAnnotation(index, id, name, [&](fz_context *ctx, pdf_annot *annot) {
        if (pdf_annot_has_quad_points(ctx, annot))
            pdf_set_annot_quad_points(ctx, annot, int(quads.size()), quads.data());
        if (pdf_annot_type(ctx, annot) == PDF_ANNOT_STRIKE_OUT) {
            if (pdf_annot *partner = partnerOf(ctx, pdf_annot_page(ctx, annot), annot))
                pdf_set_annot_rect(ctx, partner, caret);
        }
    });
}

// ---- Form fields --------------------------------------------------------------------
//
// Filled in with MuPDF's own form calls, which keep a field's value (/V) and its widgets'
// states and appearances in step, radio groups included. Each change is an undo step.

namespace {

pdf_annot *findWidget(fz_context *ctx, pdf_page *page, int id)
{
    for (pdf_annot *w = pdf_first_widget(ctx, page); w; w = pdf_next_widget(ctx, w)) {
        if (pdf_to_num(ctx, pdf_annot_obj(ctx, w)) == id)
            return w;
    }
    return nullptr;
}

MuDocument::FieldType fieldTypeOf(enum pdf_widget_type type)
{
    switch (type) {
    case PDF_WIDGET_TYPE_CHECKBOX: return MuDocument::FieldType::Checkbox;
    case PDF_WIDGET_TYPE_RADIOBUTTON: return MuDocument::FieldType::Radio;
    case PDF_WIDGET_TYPE_COMBOBOX: return MuDocument::FieldType::Combo;
    case PDF_WIDGET_TYPE_LISTBOX: return MuDocument::FieldType::List;
    case PDF_WIDGET_TYPE_SIGNATURE: return MuDocument::FieldType::Signature;
    case PDF_WIDGET_TYPE_TEXT: return MuDocument::FieldType::Text;
    default: return MuDocument::FieldType::Button;
    }
}

} // namespace

QList<MuDocument::Field> MuDocument::fields(int index) const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf || m_locked || index < 0 || std::size_t(index) >= m_sizes.size())
        return {};
    const QPointF o = m_origins[std::size_t(index)];

    pdf_page *page = nullptr;
    pdf_annot *first = nullptr;
    fz_var(page);
    fz_try(ctx)
    {
        page = pdf_load_page(ctx, pdf, index);
        first = pdf_first_widget(ctx, page);
    }
    fz_catch(ctx)
    {
        fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
        return {};
    }

    QList<Field> result;
    for (pdf_annot *w = first; w;) {
        enum pdf_widget_type type = PDF_WIDGET_TYPE_UNKNOWN;
        fz_rect rect = fz_empty_rect;
        int id = 0, flags = 0, fieldFlags = 0, maxLength = 0, quadding = 0, firstRow = 0;
        float border = 1;
        bool readOnly = false, isSigned = false, on = false;
        char *name = nullptr;
        const char *value = nullptr;
        std::vector<const char *> options;
        float fontSize = 0;
        bool ok = true;
        fz_var(name);
        fz_try(ctx)
        {
            pdf_obj *obj = pdf_annot_obj(ctx, w);
            type = pdf_widget_type(ctx, w);
            id = pdf_to_num(ctx, obj);
            flags = pdf_annot_flags(ctx, w);
            rect = pdf_annot_rect(ctx, w);
            name = pdf_load_field_name(ctx, obj);
            value = pdf_field_value(ctx, obj);
            fieldFlags = pdf_field_flags(ctx, obj);
            readOnly = pdf_widget_is_readonly(ctx, w);
            quadding = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, obj, PDF_NAME(Q)));
            firstRow = std::max(0, pdf_dict_get_int(ctx, obj, PDF_NAME(TI)));
            border = pdf_annot_border_width(ctx, w);
            if (type == PDF_WIDGET_TYPE_TEXT)
                maxLength = pdf_text_widget_max_len(ctx, w);
            if (type == PDF_WIDGET_TYPE_SIGNATURE)
                isSigned = pdf_widget_is_signed(ctx, w);
            if (type == PDF_WIDGET_TYPE_CHECKBOX || type == PDF_WIDGET_TYPE_RADIOBUTTON) {
                const char *state = pdf_to_name(ctx, pdf_dict_get(ctx, obj, PDF_NAME(AS)));
                on = state && *state && strcmp(state, "Off") != 0;
            }
            if (type == PDF_WIDGET_TYPE_COMBOBOX || type == PDF_WIDGET_TYPE_LISTBOX) {
                const int count = pdf_choice_widget_options(ctx, w, 0, nullptr);
                options.resize(std::size_t(std::max(count, 0)));
                if (count > 0)
                    pdf_choice_widget_options(ctx, w, 0, options.data());
            }
        }
        fz_catch(ctx)
            ok = false;
        // A default appearance that can't be read only loses the font size.
        if (ok && type != PDF_WIDGET_TYPE_SIGNATURE) {
            const char *font = nullptr;
            int n = 0;
            float color[4] = {};
            fz_try(ctx)
                pdf_annot_default_appearance(ctx, w, &font, &fontSize, &n, color);
            fz_catch(ctx)
                fontSize = 0;
        }

        if (ok && !(flags & (PDF_ANNOT_IS_HIDDEN | PDF_ANNOT_IS_INVISIBLE))) {
            Field field;
            field.id = id;
            field.type = fieldTypeOf(type);
            field.name = QString::fromUtf8(name ? name : "");
            field.rect = QRectF(rect.x0 - o.x(), rect.y0 - o.y(), rect.x1 - rect.x0, rect.y1 - rect.y0);
            field.value = QString::fromUtf8(value ? value : "");
            field.on = on;
            field.readOnly = readOnly;
            field.multiline = fieldFlags & PDF_TX_FIELD_IS_MULTILINE;
            field.maxLength = std::max(maxLength, 0);
            for (const char *option : options)
                field.options.append(QString::fromUtf8(option ? option : ""));
            field.fontSize = fontSize;
            field.align = std::clamp(quadding, 0, 2);
            field.signedField = isSigned;
            field.firstRow = firstRow;
            field.border = border;
            result.append(field);
        }
        fz_free(ctx, name);

        fz_try(ctx)
            w = pdf_next_widget(ctx, w);
        fz_catch(ctx)
            w = nullptr;
    }
    fz_drop_page(ctx, reinterpret_cast<fz_page *>(page));
    return result;
}

bool MuDocument::hasFormFields() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf || m_locked)
        return false;
    bool found = false;
    fz_try(ctx)
    {
        const int count = pdf_count_pages(ctx, pdf);
        for (int i = 0; i < count && !found; ++i) {
            pdf_obj *annots = pdf_dict_get(ctx, pdf_lookup_page_obj(ctx, pdf, i), PDF_NAME(Annots));
            for (int k = 0; k < pdf_array_len(ctx, annots) && !found; ++k) {
                pdf_obj *annot = pdf_array_get(ctx, annots, k);
                if (!pdf_name_eq(ctx, pdf_dict_get(ctx, annot, PDF_NAME(Subtype)), PDF_NAME(Widget)))
                    continue;
                // As fields() leaves them out, and as the view shows them (no read-only
                // fields, push buttons or signed signature fields to click).
                if (pdf_dict_get_int(ctx, annot, PDF_NAME(F)) & (PDF_ANNOT_IS_HIDDEN | PDF_ANNOT_IS_INVISIBLE))
                    continue;
                if (pdf_field_flags(ctx, annot) & PDF_FIELD_IS_READ_ONLY)
                    continue;
                switch (pdf_field_type(ctx, annot)) {
                case PDF_WIDGET_TYPE_TEXT:
                case PDF_WIDGET_TYPE_CHECKBOX:
                case PDF_WIDGET_TYPE_RADIOBUTTON:
                case PDF_WIDGET_TYPE_COMBOBOX:
                case PDF_WIDGET_TYPE_LISTBOX:
                    found = true;
                    break;
                case PDF_WIDGET_TYPE_SIGNATURE:
                    found = !pdf_signature_is_signed(ctx, pdf, annot);
                    break;
                default:
                    break;
                }
            }
        }
    }
    fz_catch(ctx)
        qWarning("Could not look for form fields: %s", qPrintable(caught(ctx)));
    return found;
}

bool MuDocument::setFieldValue(int index, int id, const QString &value)
{
    const QByteArray utf8 = value.toUtf8();
    bool choice = false;
    for (const Field &f : fields(index)) {
        if (f.id == id)
            choice = f.type == FieldType::Combo || f.type == FieldType::List;
    }
    const bool ok = editPage(index, choice ? "Choose Option" : "Fill Field", [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *w = findWidget(ctx, page, id);
        if (!w || pdf_widget_is_readonly(ctx, w))
            return false;
        const enum pdf_widget_type type = pdf_widget_type(ctx, w);
        if (type == PDF_WIDGET_TYPE_TEXT)
            return pdf_set_text_field_value(ctx, w, utf8.constData()) != 0;
        if (type == PDF_WIDGET_TYPE_COMBOBOX || type == PDF_WIDGET_TYPE_LISTBOX)
            return pdf_set_choice_field_value(ctx, w, utf8.constData()) != 0;
        return false;
    });
    if (ok) {
        // Widgets of the same field on other pages show the value too.
        QMutexLocker textLock(&m_textMutex);
        QMutexLocker lock(&m_mutex);
        pageChanged(-1);
    }
    return ok;
}

bool MuDocument::toggleField(int index, int id)
{
    const char *name = "Tick Box";
    for (const Field &f : fields(index)) {
        if (f.id == id)
            name = f.type == FieldType::Radio ? "Choose Option" : f.on ? "Untick Box" : "Tick Box";
    }
    const bool ok = editPage(index, name, [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *w = findWidget(ctx, page, id);
        if (!w || pdf_widget_is_readonly(ctx, w))
            return false;
        const enum pdf_widget_type type = pdf_widget_type(ctx, w);
        if (type != PDF_WIDGET_TYPE_CHECKBOX && type != PDF_WIDGET_TYPE_RADIOBUTTON)
            return false;
        return pdf_toggle_widget(ctx, w) != 0;
    });
    if (ok) {
        QMutexLocker textLock(&m_textMutex);
        QMutexLocker lock(&m_mutex);
        pageChanged(-1);
    }
    return ok;
}

// ---- Stamps -------------------------------------------------------------------------
//
// Stamps and signatures are /Stamp annotations with their own picture (/AP), as the Apple
// app writes them: text as filled outlines (no fonts to embed), signatures as strokes or
// outlines, images as images. /PostillaStamp says what each is. Moved or resized, a stamp
// keeps its picture, which readers scale to its rectangle (see editPage()).

namespace {

void appendNumber(std::string &out, double v)
{
    char buffer[32];
    fz_snprintf(buffer, sizeof buffer, "%g ", std::abs(v) < 0.0005 ? 0.0 : std::round(v * 1000) / 1000);
    out += buffer;
}

/// Path operators for `path` (y already flipped by the stream's matrix).
std::string pathOperators(const QPainterPath &path)
{
    std::string out;
    for (int i = 0; i < path.elementCount(); ++i) {
        const QPainterPath::Element e = path.elementAt(i);
        switch (e.type) {
        case QPainterPath::MoveToElement:
            appendNumber(out, e.x); appendNumber(out, e.y); out += "m\n";
            break;
        case QPainterPath::LineToElement:
            appendNumber(out, e.x); appendNumber(out, e.y); out += "l\n";
            break;
        case QPainterPath::CurveToElement:
            if (i + 2 < path.elementCount()) {
                const QPainterPath::Element c2 = path.elementAt(i + 1), end = path.elementAt(i + 2);
                appendNumber(out, e.x); appendNumber(out, e.y);
                appendNumber(out, c2.x); appendNumber(out, c2.y);
                appendNumber(out, end.x); appendNumber(out, end.y);
                out += "c\n";
                i += 2;
            }
            break;
        case QPainterPath::CurveToDataElement:
            break;
        }
    }
    return out;
}

std::string colorOperator(const QColor &color, const char *op)
{
    const QColor rgb = color.toRgb();
    std::string out;
    appendNumber(out, rgb.redF());
    appendNumber(out, rgb.greenF());
    appendNumber(out, rgb.blueF());
    return out + op + "\n";
}

} // namespace

namespace {

QByteArray pngOf(const QImage &image)
{
    QByteArray png;
    QBuffer buffer(&png);
    buffer.open(QIODevice::WriteOnly);
    image.save(&buffer, "PNG");
    return png;
}

/// An image XObject made from PNG bytes, added to `pdf` (a new reference).
pdf_obj *addPngImage(fz_context *ctx, pdf_document *pdf, const QByteArray &png)
{
    fz_buffer *data = fz_new_buffer_from_copied_data(ctx, reinterpret_cast<const unsigned char *>(png.constData()),
                                                     std::size_t(png.size()));
    fz_image *image = nullptr;
    pdf_obj *result = nullptr;
    fz_var(image);
    fz_try(ctx)
    {
        image = fz_new_image_from_buffer(ctx, data);
        result = pdf_add_image(ctx, pdf, image);
    }
    fz_always(ctx)
    {
        fz_drop_image(ctx, image);
        fz_drop_buffer(ctx, data);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
    return result;
}

/// A picture signature as an image (a new reference): the ink everywhere, through a
/// soft mask that is the picture (its grey levels, white the ink). Drawn as images with
/// transparency are, by every reader (a luminosity mask group, as before, is drawn at the
/// wrong size by PDFKit when the stamp is scaled). The ink is the only entry of an indexed
/// colour space, so recolouring changes that entry (see setStampColor).
pdf_obj *addInkImage(fz_context *ctx, pdf_document *pdf, const QByteArray &maskPng, const float ink[3])
{
    pdf_obj *mask = nullptr, *dict = nullptr, *result = nullptr;
    fz_buffer *data = nullptr;
    unsigned char *zeros = nullptr;
    fz_var(mask);
    fz_var(dict);
    fz_var(data);
    fz_var(zeros);
    fz_try(ctx)
    {
        mask = addPngImage(ctx, pdf, maskPng);
        const int width = pdf_dict_get_int(ctx, mask, PDF_NAME(Width));
        const int height = pdf_dict_get_int(ctx, mask, PDF_NAME(Height));
        if (width <= 0 || height <= 0)
            fz_throw(ctx, FZ_ERROR_GENERIC, "empty signature picture");
        // One bit a pixel, all index 0: the ink.
        const size_t length = size_t((width + 7) / 8) * size_t(height);
        zeros = static_cast<unsigned char *>(fz_calloc(ctx, length, 1));
        size_t packed = fz_deflate_bound(ctx, length);
        data = fz_new_buffer(ctx, packed);
        fz_deflate(ctx, data->data, &packed, zeros, length, FZ_DEFLATE_BEST);
        data->len = packed;

        dict = pdf_new_dict(ctx, pdf, 9);
        pdf_dict_put(ctx, dict, PDF_NAME(Type), PDF_NAME(XObject));
        pdf_dict_put(ctx, dict, PDF_NAME(Subtype), PDF_NAME(Image));
        pdf_dict_put_int(ctx, dict, PDF_NAME(Width), width);
        pdf_dict_put_int(ctx, dict, PDF_NAME(Height), height);
        pdf_dict_put_int(ctx, dict, PDF_NAME(BitsPerComponent), 1);
        pdf_obj *space = pdf_dict_put_array(ctx, dict, PDF_NAME(ColorSpace), 4);
        pdf_array_push(ctx, space, PDF_NAME(Indexed));
        pdf_array_push(ctx, space, PDF_NAME(DeviceRGB));
        pdf_array_push_int(ctx, space, 0);
        unsigned char rgb[3];
        for (int i = 0; i < 3; ++i)
            rgb[i] = static_cast<unsigned char>(std::clamp(ink[i], 0.0f, 1.0f) * 255 + 0.5f);
        pdf_array_push_drop(ctx, space, pdf_new_string(ctx, reinterpret_cast<const char *>(rgb), 3));
        pdf_dict_put(ctx, dict, PDF_NAME(Filter), PDF_NAME(FlateDecode));
        pdf_dict_put(ctx, dict, PDF_NAME(SMask), mask);
        result = pdf_add_stream(ctx, pdf, data, dict, 1);
    }
    fz_always(ctx)
    {
        fz_free(ctx, zeros);
        fz_drop_buffer(ctx, data);
        pdf_drop_obj(ctx, dict);
        pdf_drop_obj(ctx, mask);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
    return result;
}

/// A picture signature's ink (see addInkImage): its image's colour, now `rgb`.
void setInkImageColor(fz_context *ctx, pdf_obj *appearance, const float rgb[3])
{
    pdf_obj *image = pdf_dict_getp(ctx, appearance, "Resources/XObject/Ink0");
    pdf_obj *space = pdf_dict_get(ctx, image, PDF_NAME(ColorSpace));
    if (!pdf_is_array(ctx, space) || pdf_array_get(ctx, space, 0) != PDF_NAME(Indexed))
        return;
    unsigned char bytes[3];
    for (int i = 0; i < 3; ++i)
        bytes[i] = static_cast<unsigned char>(std::clamp(rgb[i], 0.0f, 1.0f) * 255 + 0.5f);
    pdf_array_put_drop(ctx, space, 3, pdf_new_string(ctx, reinterpret_cast<const char *>(bytes), 3));
}

/// The first page of a PDF in memory as a form XObject of `pdf` (a new reference), and
/// its media box.
pdf_obj *addPageForm(fz_context *ctx, pdf_document *pdf, const QByteArray &data, fz_rect *box)
{
    fz_buffer *buffer = fz_new_buffer_from_copied_data(ctx, reinterpret_cast<const unsigned char *>(data.constData()),
                                                       std::size_t(data.size()));
    fz_stream *stream = nullptr;
    pdf_document *source = nullptr;
    fz_buffer *contents = nullptr, *part = nullptr;
    pdf_obj *res = nullptr, *form = nullptr;
    fz_var(stream);
    fz_var(source);
    fz_var(contents);
    fz_var(part);
    fz_var(res);
    fz_try(ctx)
    {
        stream = fz_open_buffer(ctx, buffer);
        source = pdf_open_document_with_stream(ctx, stream);
        pdf_obj *page = pdf_lookup_page_obj(ctx, source, 0);
        *box = pdf_to_rect(ctx, pdf_dict_get_inheritable(ctx, page, PDF_NAME(MediaBox)));
        res = pdf_graft_object(ctx, pdf, pdf_dict_get_inheritable(ctx, page, PDF_NAME(Resources)));
        contents = fz_new_buffer(ctx, 1024);
        pdf_obj *streams = pdf_dict_get(ctx, page, PDF_NAME(Contents));
        const int count = pdf_is_array(ctx, streams) ? pdf_array_len(ctx, streams) : 1;
        for (int i = 0; i < count; ++i) {
            part = pdf_load_stream(ctx, pdf_is_array(ctx, streams) ? pdf_array_get(ctx, streams, i) : streams);
            fz_append_buffer(ctx, contents, part);
            fz_append_byte(ctx, contents, '\n');
            fz_drop_buffer(ctx, part);
            part = nullptr;
        }
        form = pdf_new_xobject(ctx, pdf, *box, fz_identity, res, contents);
    }
    fz_always(ctx)
    {
        fz_drop_buffer(ctx, part);
        fz_drop_buffer(ctx, contents);
        pdf_drop_obj(ctx, res);
        pdf_drop_document(ctx, source);
        fz_drop_stream(ctx, stream);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        fz_rethrow(ctx);
    return form;
}

/// `stream` with its colour operators ("r g b rg", "r g b RG" lines, as addStamp writes
/// them) set to `rgb`.
fz_buffer *recoloured(fz_context *ctx, fz_buffer *stream, const char *fill, const char *outline)
{
    unsigned char *data = nullptr;
    const std::size_t length = fz_buffer_storage(ctx, stream, &data);
    fz_buffer *out = fz_new_buffer(ctx, length + 64);
    fz_try(ctx)
    {
        std::size_t lineStart = 0;
        for (std::size_t i = 0; i <= length; ++i) {
            if (i < length && data[i] != '\n')
                continue;
            const char *line = reinterpret_cast<const char *>(data + lineStart);
            const std::size_t n = i - lineStart;
            int spaces = 0;
            bool numbers = true;
            for (std::size_t k = 0; k + 3 < n; ++k) {
                const char c = line[k];
                if (c == ' ')
                    ++spaces;
                else if (!(c == '.' || c == '-' || (c >= '0' && c <= '9')))
                    numbers = false;
            }
            const bool fillOp = n >= 3 && std::memcmp(line + n - 3, " rg", 3) == 0;
            const bool strokeOp = n >= 3 && std::memcmp(line + n - 3, " RG", 3) == 0;
            // "r g b rg": three numbers, two spaces between them.
            if ((fillOp || strokeOp) && numbers && spaces == 2)
                fz_append_string(ctx, out, fillOp ? fill : outline);
            else
                fz_append_data(ctx, out, line, n);
            if (i < length)
                fz_append_byte(ctx, out, '\n');
            lineStart = i + 1;
        }
    }
    fz_catch(ctx)
    {
        fz_drop_buffer(ctx, out);
        fz_rethrow(ctx);
    }
    return out;
}

} // namespace

int MuDocument::addStamp(int index, QRectF rect, const StampDrawing &drawing)
{
    if (rect.isEmpty() || drawing.size.isEmpty())
        return 0;
    const fz_rect box = fzRect(rect, origin(index));
    const double w = drawing.size.width(), h = drawing.size.height();
    std::string stream = "q\n";
    if (!drawing.image.isNull()) {
        appendNumber(stream, w); stream += "0 0 "; appendNumber(stream, h); stream += "0 0 cm /Im0 Do Q q\n";
    }
    if (!drawing.mask.isNull()) {
        appendNumber(stream, w); stream += "0 0 "; appendNumber(stream, h); stream += "0 0 cm /Ink0 Do Q q\n";
    }
    stream += "1 0 0 -1 0 "; appendNumber(stream, h); stream += "cm\n";
    if (!drawing.fill.isEmpty())
        stream += colorOperator(drawing.color, "rg") + pathOperators(drawing.fill) + "f\n";
    if (!drawing.stroke.isEmpty()) {
        stream += colorOperator(drawing.color, "RG");
        appendNumber(stream, drawing.strokeWidth);
        stream += "w 1 J 1 j\n" + pathOperators(drawing.stroke) + "S\n";
    }
    stream += "Q\n";
    const QByteArray png = drawing.image.isNull() ? QByteArray()
        : pngOf(drawing.image.convertToFormat(drawing.image.hasAlphaChannel() ? QImage::Format_RGBA8888
                                                                              : QImage::Format_RGB888));
    const QByteArray maskPng = drawing.mask.isNull() ? QByteArray()
        : pngOf(drawing.mask.convertToFormat(QImage::Format_Grayscale8));
    const QByteArray kind = drawing.kind.toUtf8();
    const QByteArray standard = drawing.standardName.toUtf8();
    const Rgb ink = rgbOf(drawing.color);
    const char *action = kind == "Signature" ? "Add Signature" : kind == "Check" ? "Add Checkmark"
                       : kind == "Cross" ? "Add Cross" : kind == "Image" ? "Add Image" : "Add Stamp";

    int id = 0;
    editPage(index, action, [&](fz_context *ctx, pdf_page *page) {
        pdf_document *pdf = page->doc;
        pdf_annot *annot = pdf_create_annot(ctx, page, PDF_ANNOT_STAMP);
        fz_buffer *contents = nullptr;
        pdf_obj *res = nullptr, *form = nullptr, *image = nullptr, *mask = nullptr, *vector = nullptr;
        fz_var(contents);
        fz_var(res);
        fz_var(form);
        fz_var(image);
        fz_var(mask);
        fz_var(vector);
        fz_try(ctx)
        {
            pdf_set_annot_rect(ctx, annot, box);
            if (!standard.isEmpty())
                pdf_set_annot_icon_name(ctx, annot, standard.constData());
            storedPutsDrop(ctx, pdf_annot_obj(ctx, annot), kStamp, pdf_new_name(ctx, kind.constData()));
            // MuPDF gives a new stamp a colour: kept only when it is the ink.
            if (drawing.recolourable)
                pdf_set_annot_color(ctx, annot, 3, ink.c);
            else
                pdf_dict_del(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(C));
            pdf_set_annot_modification_date(ctx, annot, int64_t(time(nullptr)));
            contents = fz_new_buffer(ctx, stream.size() + 64);
            res = pdf_new_dict(ctx, pdf, 2);
            if (!png.isEmpty() || !drawing.vectorPdf.isEmpty() || !maskPng.isEmpty()) {
                pdf_obj *xobjects = pdf_dict_put_dict(ctx, res, PDF_NAME(XObject), 1);
                if (!png.isEmpty()) {
                    image = addPngImage(ctx, pdf, png);
                    pdf_dict_puts(ctx, xobjects, "Im0", image);
                }
                if (!maskPng.isEmpty()) {
                    mask = addInkImage(ctx, pdf, maskPng, ink.c);
                    pdf_dict_puts(ctx, xobjects, "Ink0", mask);
                }
                if (!drawing.vectorPdf.isEmpty()) {
                    fz_rect art;
                    vector = addPageForm(ctx, pdf, drawing.vectorPdf, &art);
                    pdf_dict_puts(ctx, xobjects, "Fm0", vector);
                    // Scaled from its media box to the whole box.
                    fz_append_printf(ctx, contents, "q %g 0 0 %g %g %g cm /Fm0 Do Q\n",
                                     w / std::max(art.x1 - art.x0, 0.001f), h / std::max(art.y1 - art.y0, 0.001f),
                                     -art.x0 * w / std::max(art.x1 - art.x0, 0.001f),
                                     -art.y0 * h / std::max(art.y1 - art.y0, 0.001f));
                }
            }
            fz_append_data(ctx, contents, stream.data(), stream.size());
            form = pdf_new_xobject(ctx, pdf, fz_make_rect(0, 0, float(w), float(h)), fz_identity, res, contents);
            pdf_obj *ap = pdf_dict_put_dict(ctx, pdf_annot_obj(ctx, annot), PDF_NAME(AP), 1);
            pdf_dict_put(ctx, ap, PDF_NAME(N), form);
            pdf_set_annot_resynthesised(ctx, annot);
            id = pdf_to_num(ctx, pdf_annot_obj(ctx, annot));
        }
        fz_always(ctx)
        {
            pdf_drop_obj(ctx, vector);
            pdf_drop_obj(ctx, mask);
            pdf_drop_obj(ctx, image);
            pdf_drop_obj(ctx, form);
            pdf_drop_obj(ctx, res);
            fz_drop_buffer(ctx, contents);
            pdf_drop_annot(ctx, annot);
        }
        fz_catch(ctx)
            fz_rethrow(ctx);
        return true;
    });
    return id;
}

bool MuDocument::setStampColor(int index, int id, const QColor &color)
{
    bool recolourable = false;
    for (const Annotation &a : annotations(index)) {
        if (a.id == id)
            recolourable = a.kind == AnnotationKind::Stamp && a.color.isValid();
    }
    if (!recolourable)
        return false;
    const Rgb rgb = rgbOf(color);
    const std::string fill = colorOperator(color, "rg"), outline = colorOperator(color, "RG");
    // Without their newlines: recoloured() keeps the line's own.
    const std::string fillOp = fill.substr(0, fill.size() - 1), outlineOp = outline.substr(0, outline.size() - 1);
    return editAnnotation(index, id, "Change Colour", [&](fz_context *ctx, pdf_annot *annot) {
        pdf_set_annot_color(ctx, annot, 3, rgb.c);
        pdf_obj *n = pdf_dict_getp(ctx, pdf_annot_obj(ctx, annot), "AP/N");
        if (!pdf_is_stream(ctx, n))
            return;
        setInkImageColor(ctx, n, rgb.c);
        fz_buffer *old = pdf_load_stream(ctx, n), *changed = nullptr;
        fz_var(changed);
        fz_try(ctx)
        {
            changed = recoloured(ctx, old, fillOp.c_str(), outlineOp.c_str());
            pdf_update_stream(ctx, pdf_annot_page(ctx, annot)->doc, n, changed, 0);
        }
        fz_always(ctx)
        {
            fz_drop_buffer(ctx, changed);
            fz_drop_buffer(ctx, old);
        }
        fz_catch(ctx)
            fz_rethrow(ctx);
    });
}

QByteArray MuDocument::vectorArt(const QString &path, QSizeF *size)
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx)
        return {};
    const QByteArray utf8 = path.toUtf8();
    fz_document *doc = nullptr;
    fz_page *page = nullptr;
    fz_buffer *buffer = nullptr;
    fz_document_writer *writer = nullptr;
    QByteArray result;
    fz_var(doc);
    fz_var(page);
    fz_var(buffer);
    fz_var(writer);
    fz_try(ctx)
    {
        doc = fz_open_document(ctx, utf8.constData());
        if (fz_needs_password(ctx, doc) || fz_count_pages(ctx, doc) < 1)
            fz_throw(ctx, FZ_ERROR_GENERIC, "no page to take");
        page = fz_load_page(ctx, doc, 0);
        const fz_rect bounds = fz_bound_page(ctx, page);
        if (fz_is_empty_rect(bounds))
            fz_throw(ctx, FZ_ERROR_GENERIC, "empty page");
        buffer = fz_new_buffer(ctx, 1 << 14);
        writer = fz_new_document_writer_with_buffer(ctx, buffer, "pdf", "compress");
        fz_device *device = fz_begin_page(ctx, writer, fz_make_rect(0, 0, bounds.x1 - bounds.x0, bounds.y1 - bounds.y0));
        fz_run_page(ctx, page, device, fz_translate(-bounds.x0, -bounds.y0), nullptr);
        fz_end_page(ctx, writer);
        fz_close_document_writer(ctx, writer);
        unsigned char *data = nullptr;
        const std::size_t length = fz_buffer_storage(ctx, buffer, &data);
        result = QByteArray(reinterpret_cast<const char *>(data), qsizetype(length));
        if (size)
            *size = QSizeF(bounds.x1 - bounds.x0, bounds.y1 - bounds.y0);
    }
    fz_always(ctx)
    {
        fz_drop_document_writer(ctx, writer);
        fz_drop_buffer(ctx, buffer);
        fz_drop_page(ctx, page);
        fz_drop_document(ctx, doc);
    }
    fz_catch(ctx)
        return {};
    return result;
}

QImage MuDocument::renderVectorArt(const QByteArray &pdf, int height)
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx || pdf.isEmpty())
        return {};
    fz_buffer *buffer = nullptr;
    fz_stream *stream = nullptr;
    fz_document *doc = nullptr;
    fz_pixmap *pixmap = nullptr;
    QImage image;
    fz_var(buffer);
    fz_var(stream);
    fz_var(doc);
    fz_var(pixmap);
    fz_try(ctx)
    {
        buffer = fz_new_buffer_from_copied_data(ctx, reinterpret_cast<const unsigned char *>(pdf.constData()),
                                                std::size_t(pdf.size()));
        stream = fz_open_buffer(ctx, buffer);
        doc = fz_open_document_with_stream(ctx, "application/pdf", stream);
        fz_page *page = fz_load_page(ctx, doc, 0);
        fz_try(ctx)
        {
            const fz_rect bounds = fz_bound_page(ctx, page);
            const float scale = float(height) / std::max(bounds.y1 - bounds.y0, 0.001f);
            // With alpha: transparent round the art.
            pixmap = fz_new_pixmap_from_page(ctx, page, fz_scale(scale, scale), fz_device_rgb(ctx), 1);
        }
        fz_always(ctx)
            fz_drop_page(ctx, page);
        fz_catch(ctx)
            fz_rethrow(ctx);
        image = QImage(fz_pixmap_samples(ctx, pixmap), fz_pixmap_width(ctx, pixmap), fz_pixmap_height(ctx, pixmap),
                       int(fz_pixmap_stride(ctx, pixmap)), QImage::Format_RGBA8888_Premultiplied).copy();
    }
    fz_always(ctx)
    {
        fz_drop_pixmap(ctx, pixmap);
        fz_drop_document(ctx, doc);
        fz_drop_stream(ctx, stream);
        fz_drop_buffer(ctx, buffer);
    }
    fz_catch(ctx)
        return {};
    return image;
}

bool MuDocument::setStampRect(int index, int id, QRectF rect)
{
    if (rect.isEmpty())
        return false;
    const fz_rect box = fzRect(rect, origin(index));
    return editAnnotation(index, id, "Resize", [&](fz_context *ctx, pdf_annot *annot) {
        if (pdf_annot_type(ctx, annot) == PDF_ANNOT_STAMP)
            pdf_set_annot_rect(ctx, annot, box);
    });
}

template<typename Edit>
bool MuDocument::editDocument(const char *name, Edit &&edit)
{
    QMutexLocker textLock(&m_textMutex);
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf || m_locked)
        return false;
    if (m_openChanges == 0 && undoPosition() < m_savedPosition)
        m_savedPosition = -1;

    bool began = false;
    bool ok = false;
    fz_var(began);
    fz_var(ok);
    fz_try(ctx)
    {
        pdf_begin_operation(ctx, pdf, name);
        began = true;
        // `edit` makes MuPDF calls only.
        ok = edit(ctx, pdf);
        if (ok)
            pdf_end_operation(ctx, pdf);
        else
            pdf_abandon_operation(ctx, pdf);
        began = false;
    }
    fz_catch(ctx)
    {
        if (began)
            pdf_abandon_operation(ctx, pdf);
        ok = false;
        qWarning("Could not change the pages: %s", qPrintable(caught(ctx)));
    }
    if (ok) {
        pageChanged(-1);
        QString ignored;
        readLayout(ctx, &ignored);
    }
    return ok;
}

bool MuDocument::rotatePages(const QList<int> &indices, int degrees)
{
    const int count = pageCount();
    std::vector<int> pages;
    for (int index : indices) {
        if (index >= 0 && index < count && std::find(pages.begin(), pages.end(), index) == pages.end())
            pages.push_back(index);
    }
    if (pages.empty() || degrees % 90 != 0)
        return false;
    const char *name = pages.size() == 1 ? "Rotate Page" : "Rotate Pages";
    return editDocument(name, [&](fz_context *ctx, pdf_document *pdf) {
        for (int index : pages) {
            pdf_obj *page = pdf_lookup_page_obj(ctx, pdf, index);
            const int rotation = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, page, PDF_NAME(Rotate)));
            pdf_dict_put_int(ctx, page, PDF_NAME(Rotate), ((rotation + degrees) % 360 + 360) % 360);
        }
        return true;
    });
}

bool MuDocument::deletePages(const QList<int> &indices)
{
    const int count = pageCount();
    std::vector<int> pages;
    for (int index : indices) {
        if (index >= 0 && index < count && std::find(pages.begin(), pages.end(), index) == pages.end())
            pages.push_back(index);
    }
    if (pages.empty() || int(pages.size()) >= count)
        return false;
    // From the last, so the numbers of those still to go don't change.
    std::sort(pages.rbegin(), pages.rend());
    const char *name = pages.size() == 1 ? "Delete Page" : "Delete Pages";
    return editDocument(name, [&](fz_context *ctx, pdf_document *pdf) {
        for (int index : pages)
            pdf_delete_page(ctx, pdf, index);
        dropPageLabels(ctx, pdf);
        return true;
    });
}

QList<int> MuDocument::movePages(const QList<int> &indices, int destination)
{
    const int count = pageCount();
    std::vector<int> pages;
    for (int index : indices) {
        if (index >= 0 && index < count && std::find(pages.begin(), pages.end(), index) == pages.end())
            pages.push_back(index);
    }
    std::sort(pages.begin(), pages.end());
    destination = std::clamp(destination, 0, count);
    // Where the first lands once the moving pages are out: past the pages before
    // `destination` that stay.
    const int at = destination - int(std::count_if(pages.begin(), pages.end(), [&](int p) { return p < destination; }));
    QList<int> moved;
    for (std::size_t k = 0; k < pages.size(); ++k)
        moved.append(at + int(k));
    // Already there, in that order: nothing to do.
    bool unchanged = true;
    for (std::size_t k = 0; k < pages.size(); ++k)
        unchanged = unchanged && pages[k] == moved[qsizetype(k)];
    if (pages.empty() || unchanged)
        return {};

    std::vector<pdf_obj *> objects(pages.size(), nullptr);
    const char *name = pages.size() == 1 ? "Move Page" : "Move Pages";
    const bool ok = editDocument(name, [&](fz_context *ctx, pdf_document *pdf) {
        // The same page objects, taken out and put back: their annotations, and links
        // and outline entries to them, come along.
        int failed = 0;
        fz_var(failed);
        fz_try(ctx)
        {
            for (std::size_t k = 0; k < pages.size(); ++k)
                objects[k] = pdf_keep_obj(ctx, pdf_lookup_page_obj(ctx, pdf, pages[k]));
            for (std::size_t k = pages.size(); k-- > 0;)
                pdf_delete_page(ctx, pdf, pages[k]);
            for (std::size_t k = 0; k < pages.size(); ++k)
                pdf_insert_page(ctx, pdf, at + int(k), objects[k]);
        }
        fz_always(ctx)
        {
            for (pdf_obj *object : objects)
                pdf_drop_obj(ctx, object);
        }
        fz_catch(ctx)
            failed = 1;
        if (failed)
            fz_rethrow(ctx);
        dropPageLabels(ctx, pdf);
        return true;
    });
    return ok ? moved : QList<int>{};
}

bool MuDocument::insertBlankPage(int index)
{
    const int count = pageCount();
    if (count == 0)
        return false;
    index = std::clamp(index, 0, count);
    return editDocument("Insert Blank Page", [&](fz_context *ctx, pdf_document *pdf) {
        pdf_obj *resources = nullptr;
        fz_buffer *contents = nullptr;
        pdf_obj *page = nullptr;
        int failed = 0;
        fz_var(resources);
        fz_var(contents);
        fz_var(page);
        fz_var(failed);
        fz_try(ctx)
        {
            // The visible box of the page it goes before (or the last), from the origin.
            pdf_obj *model = pdf_lookup_page_obj(ctx, pdf, std::min(index, count - 1));
            pdf_obj *box = pdf_dict_get_inheritable(ctx, model, PDF_NAME(CropBox));
            if (!pdf_is_array(ctx, box))
                box = pdf_dict_get_inheritable(ctx, model, PDF_NAME(MediaBox));
            fz_rect rect = pdf_to_rect(ctx, box);
            if (fz_is_empty_rect(rect))
                rect = fz_make_rect(0, 0, 612, 792);
            rect = fz_make_rect(0, 0, rect.x1 - rect.x0, rect.y1 - rect.y0);
            const int rotation = pdf_to_int(ctx, pdf_dict_get_inheritable(ctx, model, PDF_NAME(Rotate)));
            resources = pdf_new_dict(ctx, pdf, 1);
            contents = fz_new_buffer(ctx, 1);
            page = pdf_add_page(ctx, pdf, rect, rotation, resources, contents);
            pdf_insert_page(ctx, pdf, index, page);
        }
        fz_always(ctx)
        {
            pdf_drop_obj(ctx, page);
            fz_drop_buffer(ctx, contents);
            pdf_drop_obj(ctx, resources);
        }
        fz_catch(ctx)
            failed = 1;
        if (failed)
            fz_rethrow(ctx);
        dropPageLabels(ctx, pdf);
        return true;
    });
}

int MuDocument::insertPages(const QList<PageSource> &sourceList, int index, QString *error, const char *verb)
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx || !canAnnotate()) {
        *error = QStringLiteral("Pages can only be added to a PDF.");
        return 0;
    }

    // Open every source first: one that can't be used changes nothing.
    std::vector<pdf_document *> sources;
    std::vector<std::vector<int>> pageLists;
    int total = 0;
    for (const PageSource &entry : sourceList) {
        const QString name = entry.path.isEmpty() ? QStringLiteral("The copied pages")
                                                  : QStringLiteral("“%1”").arg(QFileInfo(entry.path).fileName());
        pdf_document *source = nullptr;
        int count = 0;
        int locked = 0;
        fz_var(source);
        fz_try(ctx)
        {
            source = openSource(ctx, entry);
            locked = pdf_needs_password(ctx, source);
            if (!locked)
                count = pdf_count_pages(ctx, source);
        }
        fz_catch(ctx)
        {
            qWarning("Could not open %s: %s", qPrintable(name), qPrintable(caught(ctx)));
            *error = QStringLiteral("%1 couldn’t be read as a PDF.").arg(name);
        }
        if (source)
            sources.push_back(source);
        if (locked)
            *error = QStringLiteral("%1 is password-protected. Open it and save an unlocked copy to insert its pages.").arg(name);
        if (!source || locked)
            break;
        std::vector<int> pages;
        for (int page : entry.pages) {
            if (page < 0 || page >= count) {
                *error = QStringLiteral("%1 has no page %2.").arg(name).arg(page + 1);
                break;
            }
            pages.push_back(page);
        }
        if (!error->isEmpty())
            break;
        if (entry.pages.isEmpty()) {
            for (int page = 0; page < count; ++page)
                pages.push_back(page);
        }
        total += int(pages.size());
        pageLists.push_back(std::move(pages));
    }

    bool ok = error->isEmpty() && pageLists.size() == std::size_t(sourceList.size()) && total > 0;
    if (ok) {
        const QByteArray name = QByteArray(verb) + (total == 1 ? " Page" : " Pages");
        ok = editDocument(name.constData(), [&](fz_context *ctx, pdf_document *pdf) {
            int at = std::clamp(index, 0, pdf_count_pages(ctx, pdf));
            for (std::size_t s = 0; s < sources.size(); ++s) {
                pdf_document *source = sources[s];
                const std::vector<int> &pages = pageLists[s];
                // A graft map per source, so objects its pages share (fonts, images) are
                // copied once.
                pdf_graft_map *map = pdf_new_graft_map(ctx, pdf);
                int failed = 0;
                fz_var(failed);
                fz_try(ctx)
                {
                    for (int page : pages) {
                        pdf_graft_mapped_page(ctx, map, at, source, page);
                        graftAnnotations(ctx, map, pdf, pdf_lookup_page_obj(ctx, source, page),
                                         pdf_lookup_page_obj(ctx, pdf, at));
                        ++at;
                    }
                }
                fz_always(ctx)
                    pdf_drop_graft_map(ctx, map);
                fz_catch(ctx)
                    failed = 1;
                if (failed)
                    fz_rethrow(ctx);
            }
            dropPageLabels(ctx, pdf);
            return true;
        });
        if (!ok && error->isEmpty())
            *error = QStringLiteral("The pages couldn’t be inserted.");
    }
    for (pdf_document *source : sources)
        pdf_drop_document(ctx, source);
    return ok ? total : 0;
}

QByteArray MuDocument::pagesAsPdf(const QList<int> &indices) const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *source = pdfDocument(ctx, m_doc);
    std::vector<int> pages;
    for (int index : indices) {
        if (index >= 0 && index < int(m_sizes.size()) && std::find(pages.begin(), pages.end(), index) == pages.end())
            pages.push_back(index);
    }
    std::sort(pages.begin(), pages.end());
    if (!source || m_locked || pages.empty())
        return {};

    QByteArray result;
    pdf_document *copy = nullptr;
    pdf_graft_map *map = nullptr;
    fz_buffer *buffer = nullptr;
    fz_output *out = nullptr;
    fz_var(copy);
    fz_var(map);
    fz_var(buffer);
    fz_var(out);
    fz_try(ctx)
    {
        copy = pdf_create_document(ctx);
        map = pdf_new_graft_map(ctx, copy);
        for (std::size_t k = 0; k < pages.size(); ++k) {
            pdf_graft_mapped_page(ctx, map, -1, source, pages[k]);
            graftAnnotations(ctx, map, copy, pdf_lookup_page_obj(ctx, source, pages[k]),
                             pdf_lookup_page_obj(ctx, copy, int(k)));
        }
        buffer = fz_new_buffer(ctx, 64 * 1024);
        out = fz_new_output_with_buffer(ctx, buffer);
        pdf_write_options options = pdf_default_write_options;
        options.do_compress = 1;
        options.do_garbage = 1;
        pdf_write_document(ctx, copy, out, &options);
        fz_close_output(ctx, out);
        unsigned char *bytes = nullptr;
        const size_t size = fz_buffer_storage(ctx, buffer, &bytes);
        result = QByteArray(reinterpret_cast<const char *>(bytes), qsizetype(size));
    }
    fz_always(ctx)
    {
        fz_drop_output(ctx, out);
        fz_drop_buffer(ctx, buffer);
        pdf_drop_graft_map(ctx, map);
        pdf_drop_document(ctx, copy);
    }
    fz_catch(ctx)
    {
        qWarning("Could not copy the pages: %s", qPrintable(caught(ctx)));
        result.clear();
    }
    return result;
}

int MuDocument::countPages(const QString &path)
{
    fz_context *ctx = MuContext::forThisThread();
    if (!ctx)
        return -1;
    const QByteArray utf8Path = path.toUtf8();
    pdf_document *pdf = nullptr;
    int count = -1;
    fz_var(pdf);
    fz_var(count);
    fz_try(ctx)
    {
        pdf = pdf_open_document(ctx, utf8Path.constData());
        count = pdf_needs_password(ctx, pdf) ? -2 : pdf_count_pages(ctx, pdf);
    }
    fz_always(ctx)
        pdf_drop_document(ctx, pdf);
    fz_catch(ctx)
        count = -1;
    return count;
}

bool MuDocument::setAnnotationHidden(int index, int id, bool hidden)
{
    return editAnnotation(index, id, hidden ? "Hide" : "Show", [&](fz_context *ctx, pdf_annot *annot) {
        const int flags = pdf_annot_flags(ctx, annot);
        pdf_set_annot_flags(ctx, annot, hidden ? flags | PDF_ANNOT_IS_HIDDEN : flags & ~PDF_ANNOT_IS_HIDDEN);
    });
}

bool MuDocument::removeAnnotation(int index, int id, const char *name)
{
    return editPage(index, name, [&](fz_context *ctx, pdf_page *page) {
        pdf_annot *annot = findAnnot(ctx, page, id);
        if (!annot)
            return false;
        // A Replace mark's other half goes too (unless MuPDF took it with its reply).
        pdf_annot *partner = partnerOf(ctx, page, annot);
        const int partnerId = partner ? pdf_to_num(ctx, pdf_annot_obj(ctx, partner)) : 0;
        pdf_delete_annot(ctx, page, annot);
        if (partnerId)
            if (pdf_annot *other = findAnnot(ctx, page, partnerId))
                pdf_delete_annot(ctx, page, other);
        return true;
    });
}

void MuDocument::beginChanges(const QString &name)
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf)
        return;
    if (m_openChanges++ == 0) {
        if (undoPosition() < m_savedPosition)
            m_savedPosition = -1;
        m_changesName = name.toUtf8();
        fz_try(ctx)
            pdf_begin_operation(ctx, pdf, m_changesName.constData());
        fz_catch(ctx)
            m_openChanges = 0;
    }
}

void MuDocument::endChanges()
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf || m_openChanges == 0)
        return;
    if (--m_openChanges == 0) {
        fz_try(ctx)
            pdf_end_operation(ctx, pdf);
        fz_catch(ctx)
        {
        }
    }
}

bool MuDocument::canUndo() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    int can = 0;
    if (pdf) {
        fz_try(ctx)
            can = pdf_can_undo(ctx, pdf);
        fz_catch(ctx)
            can = 0;
    }
    return can != 0;
}

bool MuDocument::canRedo() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    int can = 0;
    if (pdf) {
        fz_try(ctx)
            can = pdf_can_redo(ctx, pdf);
        fz_catch(ctx)
            can = 0;
    }
    return can != 0;
}

namespace {
QString stepName(fz_context *ctx, pdf_document *pdf, int step)
{
    const char *name = nullptr;
    fz_try(ctx)
        name = pdf_undoredo_step(ctx, pdf, step);
    fz_catch(ctx)
        name = nullptr;
    return QString::fromUtf8(name);
}
} // namespace

QString MuDocument::undoName() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    const int position = undoPosition();
    return pdf && position > 0 ? stepName(ctx, pdf, position - 1) : QString();
}

QString MuDocument::redoName() const
{
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    if (!pdf)
        return {};
    int steps = 0, position = 0;
    fz_try(ctx)
        position = pdf_undoredo_state(ctx, pdf, &steps);
    fz_catch(ctx)
        return {};
    return position < steps ? stepName(ctx, pdf, position) : QString();
}

bool MuDocument::undo()
{
    QMutexLocker textLock(&m_textMutex);
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    bool ok = false;
    if (pdf && m_openChanges == 0) {
        fz_try(ctx)
        {
            if (pdf_can_undo(ctx, pdf)) {
                pdf_undo(ctx, pdf);
                ok = true;
            }
        }
        fz_catch(ctx)
            ok = false;
    }
    // Which pages it touched isn't known: redraw them all, and it may have been a
    // change to the pages themselves.
    if (ok) {
        pageChanged(-1);
        QString ignored;
        readLayout(ctx, &ignored);
    }
    return ok;
}

bool MuDocument::redo()
{
    QMutexLocker textLock(&m_textMutex);
    QMutexLocker lock(&m_mutex);
    fz_context *ctx = MuContext::forThisThread();
    pdf_document *pdf = pdfDocument(ctx, m_doc);
    bool ok = false;
    if (pdf && m_openChanges == 0) {
        fz_try(ctx)
        {
            if (pdf_can_redo(ctx, pdf)) {
                pdf_redo(ctx, pdf);
                ok = true;
            }
        }
        fz_catch(ctx)
            ok = false;
    }
    if (ok) {
        pageChanged(-1);
        QString ignored;
        readLayout(ctx, &ignored);
    }
    return ok;
}

quint64 MuDocument::pageRevision(int index) const
{
    QMutexLocker lock(&m_mutex);
    const auto found = m_pageRevisions.find(index);
    return m_allPagesRevision + (found != m_pageRevisions.end() ? found->second : 0);
}

bool MuDocument::isModified() const
{
    QMutexLocker lock(&m_mutex);
    return pdfDocument(MuContext::forThisThread(), m_doc) && undoPosition() != m_savedPosition;
}

namespace {
// Writes the open document in full without disturbing its undo history.
// pdf_write_document() ends by marking the incremental xref sections saved
// (num_incremental_sections = 0), but the journal's undo and redo always swap
// objects in the newest section: with none left, the next undo or redo first
// makes a new, empty one and swaps there, so it changes nothing visible and
// the one after it seems to undo two steps. Our edits stay in memory, so the
// sections still hold them: keep the count, as MuPDF does when it reads a
// journal back (pdf_deserialise_journal).
void writeKeepingHistory(fz_context *ctx, pdf_document *pdf, fz_output *out,
                         const pdf_write_options &options)
{
    const int sections = pdf->num_incremental_sections;
    fz_try(ctx)
        pdf_write_document(ctx, pdf, out, &options);
    fz_always(ctx)
        pdf->num_incremental_sections = sections;
    fz_catch(ctx)
        fz_rethrow(ctx);
}
} // namespace

bool MuDocument::save(const QString &path, QString *error, bool markSaved)
{
    QByteArray bytes;
    {
        QMutexLocker lock(&m_mutex);
        fz_context *ctx = MuContext::forThisThread();
        pdf_document *pdf = pdfDocument(ctx, m_doc);
        if (!pdf || m_locked) {
            *error = QStringLiteral("This document can't be saved.");
            return false;
        }
        fz_buffer *buffer = nullptr;
        fz_output *out = nullptr;
        fz_var(buffer);
        fz_var(out);
        bool ok = true;
        fz_try(ctx)
        {
            // A full rewrite that keeps the objects, their compression and any encryption.
            pdf_write_options options = pdf_default_write_options;
            options.do_encrypt = PDF_ENCRYPT_KEEP;
            // Drop what edits left unused (replaced appearances, deleted annotations).
            // Only 1: higher levels renumber objects, which the undo history refers to.
            options.do_garbage = 1;
            buffer = fz_new_buffer(ctx, 1 << 20);
            out = fz_new_output_with_buffer(ctx, buffer);
            writeKeepingHistory(ctx, pdf, out, options);
            fz_close_output(ctx, out);
        }
        fz_always(ctx)
            fz_drop_output(ctx, out);
        fz_catch(ctx)
        {
            *error = caught(ctx);
            ok = false;
        }
        if (ok) {
            unsigned char *data = nullptr;
            const size_t length = fz_buffer_storage(ctx, buffer, &data);
            bytes = QByteArray(reinterpret_cast<const char *>(data), qsizetype(length));
        }
        fz_drop_buffer(ctx, buffer);
        if (!ok)
            return false;
    }

    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() || !file.commit()) {
        *error = file.errorString();
        return false;
    }
    if (markSaved) {
        QMutexLocker lock(&m_mutex);
        m_savedPosition = undoPosition();
    }
    return true;
}

bool MuDocument::saveFlattened(const QString &path, QString *error, bool annotations) const
{
    QByteArray bytes;
    {
        QMutexLocker lock(&m_mutex);
        fz_context *ctx = MuContext::forThisThread();
        pdf_document *pdf = pdfDocument(ctx, m_doc);
        if (!pdf || m_locked) {
            *error = QStringLiteral("This document can't be saved.");
            return false;
        }
        fz_buffer *copy = nullptr;
        fz_buffer *result = nullptr;
        fz_output *out = nullptr;
        fz_stream *stream = nullptr;
        pdf_document *flat = nullptr;
        fz_var(copy);
        fz_var(result);
        fz_var(out);
        fz_var(stream);
        fz_var(flat);
        bool ok = true;
        fz_try(ctx)
        {
            // Baked in a copy, opened from memory (decrypted), so the document is untouched.
            pdf_write_options options = pdf_default_write_options;
            options.do_encrypt = PDF_ENCRYPT_NONE;
            copy = fz_new_buffer(ctx, 1 << 20);
            out = fz_new_output_with_buffer(ctx, copy);
            writeKeepingHistory(ctx, pdf, out, options);
            fz_close_output(ctx, out);
            fz_drop_output(ctx, out);
            out = nullptr;

            stream = fz_open_buffer(ctx, copy);
            flat = pdf_open_document_with_stream(ctx, stream);
            if (!annotations) {
                for (int i = 0, n = pdf_count_pages(ctx, flat); i < n; ++i) {
                    pdf_page *page = pdf_load_page(ctx, flat, i);
                    fz_try(ctx)
                    {
                        while (pdf_annot *annot = pdf_first_annot(ctx, page))
                            pdf_delete_annot(ctx, page, annot);
                    }
                    fz_always(ctx)
                        fz_drop_page(ctx, &page->super);
                    fz_catch(ctx)
                        fz_rethrow(ctx);
                }
            }
            pdf_bake_document(ctx, flat, 1, 1);

            pdf_write_options flatOptions = pdf_default_write_options;
            flatOptions.do_garbage = 1;
            flatOptions.do_compress = 1;
            result = fz_new_buffer(ctx, 1 << 20);
            out = fz_new_output_with_buffer(ctx, result);
            pdf_write_document(ctx, flat, out, &flatOptions);
            fz_close_output(ctx, out);

            unsigned char *data = nullptr;
            const size_t length = fz_buffer_storage(ctx, result, &data);
            bytes = QByteArray(reinterpret_cast<const char *>(data), qsizetype(length));
        }
        fz_always(ctx)
        {
            fz_drop_output(ctx, out);
            pdf_drop_document(ctx, flat);
            fz_drop_stream(ctx, stream);
            fz_drop_buffer(ctx, result);
            fz_drop_buffer(ctx, copy);
        }
        fz_catch(ctx)
        {
            *error = caught(ctx);
            ok = false;
        }
        if (!ok)
            return false;
    }

    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() || !file.commit()) {
        *error = file.errorString();
        return false;
    }
    return true;
}
