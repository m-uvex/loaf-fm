#include "thumbnail_provider.hpp"

#include "qbrush.h"
#include "qcryptographichash.h"
#include "qdatetime.h"
#include "qdir.h"
#include "qdiriterator.h"
#include "qfile.h"
#include "qfileinfo.h"
#include "qimagereader.h"
#include "qmimedatabase.h"
#include "qmutex.h"
#include "qpainter.h"
#include "qprocess.h"
#include "qsavefile.h"
#include "qset.h"
#include "qstandardpaths.h"
#include "qtemporarydir.h"
#include "qthread.h"
#include "qwaitcondition.h"

#include <algorithm>
#include <cstring>
#include <vector>

namespace loaf {
    namespace {

        QString cacheRoot() {
            QString base = qEnvironmentVariable("XDG_CACHE_HOME");
            if (base.isEmpty())
                base = QDir::homePath() + QStringLiteral("/.cache");
            return base + QStringLiteral("/thumbnails");
        }

        struct SFlavor {
            const char* directory = "normal";
            int         size      = 128;
        };

        SFlavor flavorFor(int wanted) {
            if (wanted <= 128)
                return {"normal", 128};
            if (wanted <= 256)
                return {"large", 256};
            if (wanted <= 512)
                return {"x-large", 512};
            return {"xx-large", 1024};
        }

        struct SThumbnailer {
            QString     exec;
            QStringList mimes;
        };

        QList<SThumbnailer> loadThumbnailers() {
            QList<SThumbnailer> out;
            const QStringList   dirs = QStandardPaths::locateAll(QStandardPaths::GenericDataLocation, QStringLiteral("thumbnailers"), QStandardPaths::LocateDirectory);
            QSet<QString>       seen;
            for (const QString& dir : dirs) {
                const QFileInfoList files = QDir(dir).entryInfoList({QStringLiteral("*.thumbnailer")}, QDir::Files);
                for (const QFileInfo& info : files) {
                    if (seen.contains(info.fileName()))
                        continue;
                    seen.insert(info.fileName());
                    QFile file(info.absoluteFilePath());
                    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
                        continue;
                    SThumbnailer thumbnailer;
                    QString      tryExec;
                    bool         inGroup = false;
                    while (!file.atEnd()) {
                        const QString line = QString::fromUtf8(file.readLine()).trimmed();
                        if (line.startsWith(QLatin1Char('['))) {
                            inGroup = line == QLatin1StringView("[Thumbnailer Entry]");
                            continue;
                        }
                        if (!inGroup)
                            continue;
                        const qsizetype eq = line.indexOf(QLatin1Char('='));
                        if (eq < 0)
                            continue;
                        const QString key   = line.left(eq).trimmed();
                        const QString value = line.mid(eq + 1).trimmed();
                        if (key == QLatin1StringView("Exec"))
                            thumbnailer.exec = value;
                        else if (key == QLatin1StringView("TryExec"))
                            tryExec = value;
                        else if (key == QLatin1StringView("MimeType"))
                            thumbnailer.mimes = value.split(QLatin1Char(';'), Qt::SkipEmptyParts);
                    }
                    if (!tryExec.isEmpty() && QStandardPaths::findExecutable(tryExec).isEmpty() && !QFileInfo(tryExec).isExecutable())
                        continue;
                    if (!thumbnailer.exec.isEmpty() && !thumbnailer.mimes.isEmpty())
                        out.append(thumbnailer);
                }
            }
            return out;
        }

        const QList<SThumbnailer>& thumbnailers() {
            static const QList<SThumbnailer> list = loadThumbnailers();
            return list;
        }

        const SThumbnailer* thumbnailerFor(const QMimeType& mime) {
            for (const SThumbnailer& t : thumbnailers()) {
                for (const QString& m : t.mimes) {
                    if (mime.inherits(m))
                        return &t;
                }
            }
            return nullptr;
        }

        QStringList expandExec(const QString& exec, const QString& input, const QString& uri, const QString& output, int size) {
            QStringList args;
            QString     current;
            bool        inQuote  = false;
            bool        hasToken = false;
            for (qsizetype i = 0; i < exec.size(); ++i) {
                const QChar c = exec.at(i);
                if (c == QLatin1Char('"')) {
                    inQuote  = !inQuote;
                    hasToken = true;
                } else if (c.isSpace() && !inQuote) {
                    if (hasToken || !current.isEmpty())
                        args << current;
                    current.clear();
                    hasToken = false;
                } else if (c == QLatin1Char('%') && i + 1 < exec.size()) {
                    const QChar code = exec.at(++i);
                    switch (code.toLatin1()) {
                        case 'i': current += input; break;
                        case 'u': current += uri; break;
                        case 'o': current += output; break;
                        case 's': current += QString::number(size); break;
                        case '%': current += QLatin1Char('%'); break;
                        default: break;
                    }
                    hasToken = true;
                } else {
                    current += c;
                }
            }
            if (hasToken || !current.isEmpty())
                args << current;
            return args;
        }

        QMutex                     gInflightMutex;
        QWaitCondition             gInflightDone;
        QSet<QString>              gInflight;
        std::atomic<std::uint64_t> gThumbnailStoreCount{0};
        std::atomic<bool>          gThumbnailEvictRunning{false};
        constexpr std::uint64_t    kEvictEveryNStores = 256;

        QByteArray                 glibFileUri(const QByteArray& rawPath) {
            static constexpr const char* kSafe = "-_.!~*'()/&=:@+$,";
            QByteArray                   out("file://");
            for (const char raw : rawPath) {
                const auto c = static_cast<unsigned char>(raw);
                if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || (c != 0 && std::strchr(kSafe, c) != nullptr)) {
                    out.append(static_cast<char>(c));
                } else {
                    out.append('%');
                    out.append(QByteArray::number(c, 16).toUpper().rightJustified(2, '0'));
                }
            }
            return out;
        }

        void makePrivateDir(const QString& dir) {
            if (QFileInfo(dir).isDir())
                return;
            makePrivateDir(QFileInfo(dir).absolutePath());
            QDir().mkdir(dir, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        }

        enum class EGenResult {
            Ok,
            Failed,
            Transient,
        };

        class CThumbnailResponse : public QQuickImageResponse {
          public:
            explicit CThumbnailResponse(std::shared_ptr<std::atomic<bool>> cancelled) : mCancelled(std::move(cancelled)) {}

            QQuickTextureFactory* textureFactory() const override {
                return QQuickTextureFactory::textureFactoryForImage(mImage);
            }

            QString errorString() const override {
                return mError;
            }

            void cancel() override {
                mCancelled->store(true);
            }

            void handleDone(const QImage& image, const QString& error) {
                mImage = image;
                mError = image.isNull() && error.isEmpty() ? QStringLiteral("no thumbnail") : error;
                Q_EMIT finished();
            }

          private:
            std::shared_ptr<std::atomic<bool>> mCancelled;
            QImage                             mImage;
            QString                            mError;
        };

        class CThumbnailWork {
          public:
            CThumbnailWork(const QByteArray& rawPath, const QSize& requested, bool cover, bool roundCorners, const std::atomic<bool>& cancelled,
                           const std::atomic<bool>& shutdown) :
                mRawPath(rawPath), mPath(QFile::decodeName(rawPath)), mRequested(requested), mCover(cover), mRoundCorners(roundCorners), mCancelled(cancelled),
                mShutdown(shutdown) {}

            [[nodiscard]] bool stopped() const {
                return mCancelled.load(std::memory_order_relaxed) || mShutdown.load(std::memory_order_relaxed);
            }

            QImage  mImage;
            QString mError;

            void    setEmptyFallback() {
                // 1x1 transparent sentinel keeps QQuickImage silent while FileGridCard falls back to the icon.
                mImage = QImage(1, 1, QImage::Format_ARGB32);
                mImage.fill(Qt::transparent);
                mError.clear();
            }

            void produce() {
                const QFileInfo info(mPath);
                if (!info.isFile() || !info.isReadable()) {
                    setEmptyFallback();
                    return;
                }
                const QString root = cacheRoot();
                if (info.absoluteFilePath().startsWith(root + QLatin1Char('/'))) {
                    loadPlain(info);
                    return;
                }

                const int        wanted     = qMax(mRequested.width(), mRequested.height()) > 0 ? qMax(mRequested.width(), mRequested.height()) : 128;
                const SFlavor    flavor     = flavorFor(mCover ? wanted * 2 : wanted);
                const QByteArray uri        = glibFileUri(mRawPath);
                const QString    md5        = QString::fromLatin1(QCryptographicHash::hash(uri, QCryptographicHash::Md5).toHex());
                const QString    mtime      = QString::number(info.lastModified().toSecsSinceEpoch());
                const QString    cached     = root + QLatin1Char('/') + QLatin1StringView(flavor.directory) + QLatin1Char('/') + md5 + QStringLiteral(".png");
                const QString    failMarker = root + QStringLiteral("/fail/loaf-1.0/") + md5 + QStringLiteral(".png");

                {
                    QImageReader reader(cached);
                    if (reader.canRead() && reader.text(QStringLiteral("Thumb::MTime")) == mtime) {
                        const QImage img = reader.read();
                        if (!img.isNull()) {
                            finish(img);
                            return;
                        }
                    }
                }
                {
                    QImageReader reader(failMarker);
                    if (reader.canRead() && reader.text(QStringLiteral("Thumb::MTime")) == mtime) {
                        setEmptyFallback();
                        return;
                    }
                }
                if (stopped())
                    return;

                {
                    QMutexLocker lock(&gInflightMutex);
                    bool         waited = false;
                    while (gInflight.contains(cached) && !stopped()) {
                        gInflightDone.wait(&gInflightMutex, 200);
                        waited = true;
                    }
                    if (waited) {
                        lock.unlock();
                        QImageReader reader(cached);
                        if (reader.canRead() && reader.text(QStringLiteral("Thumb::MTime")) == mtime) {
                            finish(reader.read());
                            return;
                        }
                        setEmptyFallback();
                        return;
                    }
                    gInflight.insert(cached);
                }

                QImage           img;
                const EGenResult result = generate(info, flavor.size, uri, img);
                {
                    QMutexLocker lock(&gInflightMutex);
                    gInflight.remove(cached);
                    gInflightDone.wakeAll();
                }
                if (stopped())
                    return;

                if (result != EGenResult::Ok) {
                    if (result == EGenResult::Failed) {
                        QImage marker(1, 1, QImage::Format_ARGB32);
                        marker.fill(Qt::transparent);
                        store(marker, failMarker, uri, mtime);
                    }
                    setEmptyFallback();
                    return;
                }
                if (img.width() > flavor.size || img.height() > flavor.size)
                    img = img.scaled(flavor.size, flavor.size, Qt::KeepAspectRatio, Qt::SmoothTransformation);
                store(img, cached, uri, mtime);
                finish(img);
            }

            EGenResult generate(const QFileInfo& info, int size, const QByteArray& uri, QImage& img) {
                constexpr int     kMaxImageDim = 16384;
                static const bool kLimitSet    = []() {
                    QImageReader::setAllocationLimit(64);
                    return true;
                }();
                (void)kLimitSet;

                thread_local QMimeDatabase mimeDb;
                const QMimeType            mime = mimeDb.mimeTypeForFile(info);

                QImageReader               reader(info.absoluteFilePath());
                reader.setAutoTransform(true);
                if (reader.canRead()) {
                    const QSize full = reader.size();
                    if (full.isValid() && (full.width() > kMaxImageDim || full.height() > kMaxImageDim))
                        return EGenResult::Failed;
                    if (full.isValid() && (full.width() > size || full.height() > size))
                        reader.setScaledSize(full.scaled(size, size, Qt::KeepAspectRatio));
                    img = reader.read();
                    if (!img.isNull())
                        return EGenResult::Ok;
                }
                if (stopped())
                    return EGenResult::Transient;

                const SThumbnailer* thumbnailer = thumbnailerFor(mime);
                if (!thumbnailer)
                    return EGenResult::Failed;
                QTemporaryDir tempDir;
                if (!tempDir.isValid())
                    return EGenResult::Transient;
                const QString outPath = tempDir.filePath(QStringLiteral("thumb.png"));
                QStringList   args    = expandExec(thumbnailer->exec, info.absoluteFilePath(), QString::fromLatin1(uri), outPath, size);
                if (args.isEmpty())
                    return EGenResult::Failed;

                QProcess proc;
                proc.setProgram(args.takeFirst());
                proc.setArguments(args);
                proc.setStandardOutputFile(QProcess::nullDevice());
                proc.setStandardErrorFile(QProcess::nullDevice());
                proc.start();
                if (!proc.waitForStarted(3000))
                    return EGenResult::Transient;
                for (int waited = 0; waited < 15000; waited += 100) {
                    if (proc.waitForFinished(100))
                        break;
                    if (stopped()) {
                        proc.kill();
                        proc.waitForFinished(1000);
                        return EGenResult::Transient;
                    }
                }
                if (proc.state() != QProcess::NotRunning) {
                    proc.kill();
                    proc.waitForFinished(1000);
                    return EGenResult::Transient;
                }
                if (proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0)
                    return EGenResult::Failed;
                QImageReader outReader(outPath);
                const QSize  outSize = outReader.size();
                if (outSize.isValid() && (outSize.width() > kMaxImageDim || outSize.height() > kMaxImageDim))
                    return EGenResult::Failed;
                img = outReader.read();
                return img.isNull() ? EGenResult::Failed : EGenResult::Ok;
            }

            static void store(const QImage& src, const QString& file, const QByteArray& uri, const QString& mtime) {
                QImage img = src;
                img.setText(QStringLiteral("Thumb::URI"), QString::fromLatin1(uri));
                img.setText(QStringLiteral("Thumb::MTime"), mtime);
                img.setText(QStringLiteral("Software"), QStringLiteral("Loaf"));
                makePrivateDir(QFileInfo(file).absolutePath());
                QSaveFile out(file);
                if (!out.open(QIODevice::WriteOnly))
                    return;
                out.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
                if (img.save(&out, "PNG")) {
                    out.commit();
                    const std::uint64_t count = gThumbnailStoreCount.fetch_add(1, std::memory_order_relaxed) + 1;
                    if (count % kEvictEveryNStores == 0 && !gThumbnailEvictRunning.exchange(true, std::memory_order_acq_rel)) {
                        CThumbnailProvider::evictCache(cacheRoot());
                        gThumbnailEvictRunning.store(false, std::memory_order_release);
                    }
                } else {
                    out.cancelWriting();
                }
            }

            void loadPlain(const QFileInfo& info) {
                QImageReader::setAllocationLimit(64);
                QImageReader reader(info.absoluteFilePath());
                const QSize  sz = reader.size();
                if (sz.isValid() && (sz.width() > 16384 || sz.height() > 16384))
                    return;
                finish(reader.read());
            }

            void finish(const QImage& img) {
                if (img.isNull())
                    return;
                if (mCover && mRequested.isValid() && !mRequested.isEmpty()) {
                    QImage out = img;
                    if (img.width() > mRequested.width() && img.height() > mRequested.height())
                        out = img.scaled(mRequested, Qt::KeepAspectRatioByExpanding, Qt::SmoothTransformation);
                    const QSize crop = mRequested.scaled(out.size(), Qt::KeepAspectRatio).boundedTo(mRequested);
                    mImage           = rounded(out.copy((out.width() - crop.width()) / 2, (out.height() - crop.height()) / 2, crop.width(), crop.height()));
                    return;
                }
                if (mRequested.isValid() && !mRequested.isEmpty() && (img.width() > mRequested.width() || img.height() > mRequested.height()))
                    mImage = rounded(img.scaled(mRequested, Qt::KeepAspectRatio, Qt::SmoothTransformation));
                else
                    mImage = rounded(img);
            }

            [[nodiscard]] QImage rounded(const QImage& img) const {
                if (!mRoundCorners || img.isNull())
                    return img;
                QImage out(img.size(), QImage::Format_ARGB32_Premultiplied);
                out.fill(Qt::transparent);
                QPainter painter(&out);
                painter.setRenderHint(QPainter::Antialiasing);
                painter.setPen(Qt::NoPen);
                painter.setBrush(QBrush(img));
                const qreal radius = qMin(img.width(), img.height()) / 6.0;
                painter.drawRoundedRect(QRectF(0, 0, img.width(), img.height()), radius, radius);
                return out;
            }

            QByteArray               mRawPath;
            QString                  mPath;
            QSize                    mRequested;
            bool                     mCover        = false;
            bool                     mRoundCorners = false;
            const std::atomic<bool>& mCancelled;
            const std::atomic<bool>& mShutdown;
        };

        QByteArray pathFromId(const QString& id) {
            const qsizetype  dash = id.indexOf(QLatin1Char('-'));
            const QByteArray hex  = (dash >= 0 ? id.left(dash) : id).toLatin1();
            return QByteArray::fromHex(hex);
        }

    } // namespace

    CThumbnailProvider::CThumbnailProvider() : mShutdown(std::make_shared<std::atomic<bool>>(false)) {
        mPool.setMaxThreadCount(qBound(1, QThread::idealThreadCount() / 2, 2));
        mPool.setExpiryTimeout(30000);
    }

    CThumbnailProvider::~CThumbnailProvider() {
        mShutdown->store(true, std::memory_order_seq_cst);
        {
            QMutexLocker lock(&gInflightMutex);
            gInflightDone.wakeAll();
        }
        mPool.clear();
        mPool.waitForDone();
    }

    CThumbnailRunnable::CThumbnailRunnable(const QByteArray& rawPath, const QSize& requestedSize, bool cover, bool roundCorners, std::shared_ptr<std::atomic<bool>> cancelled,
                                           std::shared_ptr<std::atomic<bool>> shutdown) :
        mRawPath(rawPath), mRequestedSize(requestedSize), mCover(cover), mRoundCorners(roundCorners), mCancelled(std::move(cancelled)), mShutdown(std::move(shutdown)) {
        setAutoDelete(true);
    }

    void CThumbnailRunnable::run() {
        CThumbnailWork work(mRawPath, mRequestedSize, mCover, mRoundCorners, *mCancelled, *mShutdown);
        if (!mCancelled->load(std::memory_order_relaxed) && !mShutdown->load(std::memory_order_relaxed))
            work.produce();
        Q_EMIT done(work.mImage, work.mError);
    }

    QQuickImageResponse* CThumbnailProvider::requestImageResponse(const QString& id, const QSize& requestedSize) {
        auto       cancelled    = std::make_shared<std::atomic<bool>>(false);
        auto*      response     = new CThumbnailResponse(cancelled);
        const bool cover        = id.contains(QLatin1StringView("/cover"));
        const bool roundCorners = id.endsWith(QLatin1StringView("/round"));
        auto*      runnable     = new CThumbnailRunnable(pathFromId(id), requestedSize, cover, roundCorners, cancelled, mShutdown);
        QObject::connect(runnable, &CThumbnailRunnable::done, response, &CThumbnailResponse::handleDone, Qt::QueuedConnection);
        mPool.start(runnable);
        return response;
    }

    void CThumbnailProvider::evictCache(const QString& root, qint64 maxBytes, qint64 targetBytes) {
        if (root.isEmpty() || maxBytes <= 0)
            return;
        const qint64 effectiveTarget = std::clamp<qint64>(targetBytes, 0, maxBytes);

        struct SCachedEntry {
            QString path;
            qint64  mtime = 0;
            qint64  size  = 0;
        };

        std::vector<SCachedEntry>    entries;
        qint64                       totalBytes = 0;

        static constexpr const char* kSubDirs[] = {"normal", "large", "x-large", "xx-large", "fail/loaf-1.0"};
        for (const char* sub : kSubDirs) {
            const QString dirPath = root + QLatin1Char('/') + QLatin1StringView(sub);
            QDirIterator  it(dirPath, {QStringLiteral("*.png")}, QDir::Files);
            while (it.hasNext()) {
                it.next();
                const QFileInfo fi = it.fileInfo();
                const qint64    sz = fi.size();
                if (sz <= 0)
                    continue;
                totalBytes += sz;
                entries.push_back(SCachedEntry{fi.absoluteFilePath(), fi.lastModified().toMSecsSinceEpoch(), sz});
            }
        }

        if (totalBytes <= maxBytes)
            return;

        std::ranges::sort(entries, [](const SCachedEntry& a, const SCachedEntry& b) { return a.mtime < b.mtime; });
        for (const SCachedEntry& entry : entries) {
            if (totalBytes <= effectiveTarget)
                break;
            if (QFile::remove(entry.path))
                totalBytes -= entry.size;
        }
    }

} // namespace loaf
