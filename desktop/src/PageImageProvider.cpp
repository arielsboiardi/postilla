// SPDX-License-Identifier: GPL-3.0-or-later
#include "PageImageProvider.h"

#include "DocumentRegistry.h"
#include "PageAppearance.h"
#include "engine/AnnotationExport.h"
#include "engine/MuDocument.h"

#include <QImage>
#include <QRectF>
#include <QPointer>
#include <QRunnable>

#include <algorithm>
#include <atomic>

namespace {

/// Larger images exceed the texture size limit of many GPUs. Deep zoom needs tiles
/// (a later step); until then very large pages are drawn at this size and scaled up.
constexpr int kMaxPixels = 8192;

class PageResponse : public QQuickImageResponse, public QRunnable
{
public:
    PageResponse(int docId, int page, QString appearance, QRectF clip, QString print, QSize requestedSize)
        : m_docId(docId), m_page(page), m_appearance(std::move(appearance)), m_clip(clip),
          m_print(std::move(print)), m_requestedSize(requestedSize)
    {
        setAutoDelete(false);
    }

    void run() override
    {
        if (!m_cancelled.load())
            render();
        // finished() must be emitted from the response's own thread.
        QMetaObject::invokeMethod(this, &QQuickImageResponse::finished, Qt::QueuedConnection);
    }

    void cancel() override { m_cancelled.store(true); }

    QQuickTextureFactory *textureFactory() const override
    {
        return QQuickTextureFactory::textureFactoryForImage(m_image);
    }

    QString errorString() const override { return m_error; }

private:
    void render()
    {
        auto doc = DocumentRegistry::get(m_docId);
        if (!doc) {
            m_error = QStringLiteral("The document was closed.");
            return;
        }
        int page = m_page;
        if (m_print == QLatin1String("margin")) {
            // The page as "Notes in margin" prints it: the first page of its proof.
            const QByteArray proof = AnnotationExport::marginPdf(*doc, &m_error, { m_page });
            doc = proof.isEmpty() ? nullptr : MuDocument::openData(proof, &m_error);
            if (!doc)
                return;
            page = 0;
        }
        const QSizeF points = doc->pageSize(page);
        if (points.isEmpty()) {
            m_error = QStringLiteral("No such page.");
            return;
        }
        // With a clip, the requested width is the clip's.
        const qreal width = m_clip.isEmpty() ? points.width() : m_clip.width();
        double scale = m_requestedSize.width() > 0 ? m_requestedSize.width() / width : 1.0;
        scale = std::min(scale, kMaxPixels / std::max(points.width(), points.height()));
        m_image = doc->render(page, scale, &m_error, m_print != QLatin1String("plain"));
        if (!m_clip.isEmpty() && !m_image.isNull()) {
            const QRect pixels = QRectF(m_clip.topLeft() * scale, m_clip.size() * scale).toAlignedRect();
            m_image = m_image.copy(pixels.intersected(m_image.rect()));
        }
        if (!m_cancelled.load())
            PageAppearance::apply(m_image, m_appearance);
    }

    const int m_docId;
    const int m_page;
    const QString m_appearance;
    const QRectF m_clip;
    /// "" (on screen), "annotated", "plain" (no annotations) or "margin" (the proof).
    const QString m_print;
    const QSize m_requestedSize;
    std::atomic_bool m_cancelled{false};
    QImage m_image;
    QString m_error;
};

} // namespace

PageImageProvider::PageImageProvider()
{
    m_pool.setMaxThreadCount(std::max(2, QThread::idealThreadCount() - 1));
}

QQuickImageResponse *PageImageProvider::requestImageResponse(const QString &id, const QSize &requestedSize)
{
    // id: "<docId>/<page>[/<appearance>[/<revision>]]", optionally followed by "?…" and
    // "&"-separated options: "clip=x,y,w,h" draws only that part of the page (in points);
    // "print=annotated", "print=plain" or "print=margin" draws it as File ▸ Print would,
    // with annotations, without, or beside its notes. The revision, and anything else
    // after "?", only make a distinct cache key.
    const QString path = id.section(QLatin1Char('?'), 0, 0);
    QRectF clip;
    QString print;
    for (const QString &option : id.section(QLatin1Char('?'), 1).split(QLatin1Char('&'))) {
        if (option.startsWith(QLatin1String("clip="))) {
            const QStringList parts = option.mid(5).split(QLatin1Char(','));
            if (parts.size() == 4)
                clip = QRectF(parts[0].toDouble(), parts[1].toDouble(), parts[2].toDouble(), parts[3].toDouble());
        } else if (option.startsWith(QLatin1String("print="))) {
            print = option.mid(6);
        }
    }
    const int docId = path.section(QLatin1Char('/'), 0, 0).toInt();
    const int page = path.section(QLatin1Char('/'), 1, 1).toInt();
    const QString appearance = path.section(QLatin1Char('/'), 2, 2);

    auto *response = new PageResponse(docId, page, appearance, clip, print, requestedSize);
    m_pool.start(response);
    return response;
}
