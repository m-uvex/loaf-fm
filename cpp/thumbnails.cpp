#include "loaf/thumbnails.h"

#include "m3shapes/shapes.h"

#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QImage>
#include <QImageReader>
#include <QMetaObject>
#include <QMimeDatabase>
#include <QMutex>
#include <QPainter>
#include <QPainterPath>
#include <QProcess>
#include <QQuickImageResponse>
#include <QRunnable>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUrl>

#include <QThread>
#include <QTransform>
#include <QWaitCondition>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <list>
#include <string_view>
#include <unordered_map>
#include <vector>

#ifdef __GLIBC__
#include <malloc.h>
#endif

namespace loaf {
namespace {

QString cacheRoot()
{
    QString base = qEnvironmentVariable("XDG_CACHE_HOME");
    if (base.isEmpty())
        base = QDir::homePath() + QStringLiteral("/.cache");
    return base + QStringLiteral("/thumbnails");
}

struct Flavor {
    const char *dir;
    int size;
};

Flavor flavorFor(int wanted)
{
    if (wanted <= 128)
        return {"normal", 128};
    if (wanted <= 256)
        return {"large", 256};
    if (wanted <= 512)
        return {"x-large", 512};
    return {"xx-large", 1024};
}

// One parsed $XDG_DATA_DIRS/thumbnailers/*.thumbnailer entry.
struct Thumbnailer {
    QString exec;
    QStringList mimes;
};

QList<Thumbnailer> loadThumbnailers()
{
    QList<Thumbnailer> out;
    QStringList dirs = QStandardPaths::locateAll(QStandardPaths::GenericDataLocation, QStringLiteral("thumbnailers"),
                                                 QStandardPaths::LocateDirectory);
    QSet<QString> seen;
    for (const QString &dir : dirs) {
        const QFileInfoList files = QDir(dir).entryInfoList({QStringLiteral("*.thumbnailer")}, QDir::Files);
        for (const QFileInfo &fi : files) {
            if (seen.contains(fi.fileName()))
                continue;
            seen.insert(fi.fileName());
            QFile f(fi.absoluteFilePath());
            if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
                continue;
            Thumbnailer t;
            QString tryExec;
            bool inGroup = false;
            while (!f.atEnd()) {
                const QString line = QString::fromUtf8(f.readLine()).trimmed();
                if (line.startsWith(QLatin1Char('['))) {
                    inGroup = line == QLatin1String("[Thumbnailer Entry]");
                    continue;
                }
                if (!inGroup)
                    continue;
                const int eq = line.indexOf(QLatin1Char('='));
                if (eq < 0)
                    continue;
                const QString key = line.left(eq).trimmed();
                const QString value = line.mid(eq + 1).trimmed();
                if (key == QLatin1String("Exec"))
                    t.exec = value;
                else if (key == QLatin1String("TryExec"))
                    tryExec = value;
                else if (key == QLatin1String("MimeType"))
                    t.mimes = value.split(QLatin1Char(';'), Qt::SkipEmptyParts);
            }
            if (!tryExec.isEmpty() && QStandardPaths::findExecutable(tryExec).isEmpty() && !QFileInfo(tryExec).isExecutable())
                continue;
            if (!t.exec.isEmpty() && !t.mimes.isEmpty())
                out.append(t);
        }
    }
    return out;
}

const QList<Thumbnailer> &thumbnailers()
{
    static const QList<Thumbnailer> list = loadThumbnailers();
    return list;
}

const Thumbnailer *thumbnailerFor(const QMimeType &mime)
{
    for (const Thumbnailer &t : thumbnailers()) {
        for (const QString &m : t.mimes) {
            if (mime.inherits(m))
                return &t;
        }
    }
    return nullptr;
}

// Splits an Exec line, honouring quotes, and substitutes %i %u %o %s.
QStringList expandExec(const QString &exec, const QString &input, const QString &uri, const QString &output, int size)
{
    QStringList args;
    QString cur;
    bool inQuote = false;
    bool has = false;
    for (int i = 0; i < exec.size(); ++i) {
        const QChar c = exec.at(i);
        if (c == QLatin1Char('"')) {
            inQuote = !inQuote;
            has = true;
        } else if (c.isSpace() && !inQuote) {
            if (has || !cur.isEmpty())
                args << cur;
            cur.clear();
            has = false;
        } else if (c == QLatin1Char('%') && i + 1 < exec.size()) {
            const QChar code = exec.at(++i);
            switch (code.toLatin1()) {
            case 'i': cur += input; break;
            case 'u': cur += uri; break;
            case 'o': cur += output; break;
            case 's': cur += QString::number(size); break;
            case '%': cur += QLatin1Char('%'); break;
            default: break;
            }
            has = true;
        } else {
            cur += c;
        }
    }
    if (has || !cur.isEmpty())
        args << cur;
    return args;
}

// Avoid launching several heavy thumbnailers for the same file at once;
// a second request waits for the first and then reads the cache.
QMutex g_inflightMutex;
QWaitCondition g_inflightDone;
QSet<QString> g_inflight;
// Set when the provider is destroyed: queued jobs return immediately.
std::atomic<bool> g_shutdown{false};
std::atomic<std::int64_t> g_activeThumbJobs{0};
std::atomic<bool> g_needsHeapTrim{false};
std::atomic<std::int64_t> g_lastHeapTrimMs{0};
constexpr std::size_t kMaxMemoryCacheBytes = 16ULL * 1024ULL * 1024ULL;
constexpr std::int64_t kHeapTrimCooldownMs = 2000;

struct ActiveThumbRequest {
    QByteArray directory;
    std::weak_ptr<std::atomic<bool>> cancelled;
};

QMutex g_activeRequestsMutex;
std::vector<ActiveThumbRequest> g_activeRequests;

QByteArray parentDirectoryBytes(const QByteArray &rawPath)
{
    const qsizetype slash = rawPath.lastIndexOf('/');
    if (slash < 0)
        return {};
    if (slash == 0)
        return QByteArrayLiteral("/");
    return rawPath.left(slash);
}

void registerActiveRequest(const QByteArray &rawPath, const std::shared_ptr<std::atomic<bool>> &cancelled)
{
    QMutexLocker lock(&g_activeRequestsMutex);
    if (g_activeRequests.size() >= 128U) {
        g_activeRequests.erase(
            std::remove_if(g_activeRequests.begin(), g_activeRequests.end(),
                           [](const ActiveThumbRequest &req) { return req.cancelled.expired(); }),
            g_activeRequests.end());
    }
    g_activeRequests.push_back(ActiveThumbRequest{parentDirectoryBytes(rawPath), cancelled});
}

struct MemoryCacheKey {
    QByteArray rawPath;
    qint64 mtime = 0;
    int width = 0;
    int height = 0;
    bool cover = false;
    bool round = false;
    int shape = -1;

    bool operator==(const MemoryCacheKey &other) const noexcept
    {
        return mtime == other.mtime && width == other.width && height == other.height
            && cover == other.cover && round == other.round && shape == other.shape
            && rawPath == other.rawPath;
    }
};

struct MemoryCacheKeyHash {
    std::size_t operator()(const MemoryCacheKey &key) const noexcept
    {
        std::size_t hash = std::hash<std::string_view>{}(
            std::string_view(key.rawPath.constData(), static_cast<std::size_t>(key.rawPath.size())));
        auto mix = [&](std::size_t v) {
            hash ^= v + 0x9e3779b9U + (hash << 6U) + (hash >> 2U);
        };
        mix(std::hash<qint64>{}(key.mtime));
        mix(std::hash<int>{}(key.width));
        mix(std::hash<int>{}(key.height));
        mix(static_cast<std::size_t>((key.cover ? 1 : 0) | (key.round ? 2 : 0)));
        mix(std::hash<int>{}(key.shape));
        return hash;
    }
};

struct MemoryCacheEntry {
    MemoryCacheKey key;
    QImage image;
    std::size_t bytes = 0;
};

QMutex g_memoryCacheMutex;
std::list<MemoryCacheEntry> g_memoryCacheLru;
std::unordered_map<MemoryCacheKey, std::list<MemoryCacheEntry>::iterator, MemoryCacheKeyHash> g_memoryCacheIndex;
std::size_t g_memoryCacheBytes = 0;

bool lookupMemoryCache(const MemoryCacheKey &key, QImage &outImage)
{
    QMutexLocker lock(&g_memoryCacheMutex);
    const auto it = g_memoryCacheIndex.find(key);
    if (it == g_memoryCacheIndex.end())
        return false;
    g_memoryCacheLru.splice(g_memoryCacheLru.begin(), g_memoryCacheLru, it->second);
    outImage = it->second->image;
    return true;
}

void insertMemoryCache(const MemoryCacheKey &key, const QImage &image)
{
    if (image.isNull() || image.width() <= 1 || image.height() <= 1)
        return;
    const std::size_t bytes = static_cast<std::size_t>(image.sizeInBytes());
    if (bytes == 0U || bytes > kMaxMemoryCacheBytes / 4U)
        return;
    QMutexLocker lock(&g_memoryCacheMutex);
    const auto it = g_memoryCacheIndex.find(key);
    if (it != g_memoryCacheIndex.end()) {
        g_memoryCacheBytes -= it->second->bytes;
        it->second->image = image;
        it->second->bytes = bytes;
        g_memoryCacheBytes += bytes;
        g_memoryCacheLru.splice(g_memoryCacheLru.begin(), g_memoryCacheLru, it->second);
    } else {
        g_memoryCacheLru.push_front(MemoryCacheEntry{key, image, bytes});
        g_memoryCacheIndex.emplace(g_memoryCacheLru.front().key, g_memoryCacheLru.begin());
        g_memoryCacheBytes += bytes;
    }
    while (g_memoryCacheBytes > kMaxMemoryCacheBytes && !g_memoryCacheLru.empty()) {
        g_memoryCacheBytes -= g_memoryCacheLru.back().bytes;
        g_memoryCacheIndex.erase(g_memoryCacheLru.back().key);
        g_memoryCacheLru.pop_back();
    }
}

std::int64_t monotonicMillis()
{
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

void releaseUnusedHeap()
{
#ifdef __GLIBC__
    (void)::malloc_trim(0);
#endif
}

// file:// URI exactly as GLib's g_filename_to_uri() builds it, so the md5
// cache key and Thumb::URI match Nautilus, Dolphin and friends. Works on the
// raw file name bytes (non-UTF-8 names included).
QByteArray glibFileUri(const QByteArray &rawPath)
{
    static const char *safe = "-_.!~*'()/&=:@+$,";
    QByteArray out("file://");
    for (unsigned char c : rawPath) {
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || (c && std::strchr(safe, c))) {
            out.append(char(c));
        } else {
            out.append('%');
            out.append(QByteArray::number(c, 16).toUpper().rightJustified(2, '0'));
        }
    }
    return out;
}

// Creates `dir` and missing parents with mode 0700 (thumbnail spec).
void makePrivateDir(const QString &dir)
{
    if (QFileInfo(dir).isDir())
        return;
    makePrivateDir(QFileInfo(dir).absolutePath());
    QDir().mkdir(dir, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
}

enum class GenResult { Ok, Failed, NoTool, Transient };

// 1x1 transparent sentinel returned for expected "no thumbnail" misses so Qt's
// QQuickImage does not spam stderr warnings on every non-thumbnailable file;
// QML treats <= 1x1 as missing and falls back to the file icon.
const QImage &emptySentinel()
{
    static const QImage img = [] {
        QImage i(1, 1, QImage::Format_ARGB32);
        i.fill(Qt::transparent);
        return i;
    }();
    return img;
}

class ThumbResponse : public QQuickImageResponse
{
public:
    explicit ThumbResponse(std::shared_ptr<std::atomic<bool>> cancelled)
        : m_cancelled(std::move(cancelled)) {}

    explicit ThumbResponse(QImage readyImage)
        : m_image(std::move(readyImage)) {}

    QQuickTextureFactory *textureFactory() const override
    {
        return QQuickTextureFactory::textureFactoryForImage(m_image);
    }
    QString errorString() const override { return m_error; }
    void cancel() override
    {
        if (m_cancelled)
            m_cancelled->store(true, std::memory_order_relaxed);
    }

    void handleDone(const QImage &image, const QString &error)
    {
        m_image = image;
        m_error = image.isNull() && error.isEmpty() ? QStringLiteral("no thumbnail") : error;
        emit finished();
    }

    void emitFinished() { emit finished(); }

private:
    std::shared_ptr<std::atomic<bool>> m_cancelled;
    QImage m_image;
    QString m_error;
};

// The actual work, kept out of the QObject so it is easy to follow.
class ThumbWork
{
public:
    ThumbWork(const QByteArray &rawPath, qint64 mtimeHint, const QSize &requested, bool cover, bool round, int shape,
              const std::atomic<bool> &cancelled)
        : m_raw(rawPath), m_mtimeHint(mtimeHint), m_path(QFile::decodeName(rawPath)), m_requested(requested),
          m_cover(cover), m_round(round), m_shape(shape), m_cancelled(cancelled) {}

    bool stopped() const { return m_cancelled.load(std::memory_order_relaxed) || g_shutdown.load(std::memory_order_relaxed); }

    QImage m_image;
    QString m_error;
    bool m_didUncachedDecode = false;

    void produce()
    {
        const QFileInfo fi(m_path);
        if (!fi.isFile() || !fi.isReadable()) {
            m_image = emptySentinel();
            return;
        }
        const QString root = cacheRoot();
        // Never thumbnail the thumbnail cache itself (spec).
        if (fi.absoluteFilePath().startsWith(root + QLatin1Char('/'))) {
            m_didUncachedDecode = true;
            return loadPlain(fi);
        }

        const int wanted = qMax(m_requested.width(), m_requested.height()) > 0
            ? qMax(m_requested.width(), m_requested.height()) : 128;
        // A cropped thumbnail needs its short side to fill the box: one flavor
        // up still covers it for images up to 2:1.
        const Flavor flavor = flavorFor(m_cover ? wanted * 2 : wanted);
        const QByteArray uri = glibFileUri(m_raw);
        const QString md5 = QString::fromLatin1(QCryptographicHash::hash(uri, QCryptographicHash::Md5).toHex());
        const qint64 mtimeSecs = fi.lastModified().toSecsSinceEpoch();
        const QString mtime = QString::number(mtimeSecs);
        const QString cached = root + QLatin1Char('/') + QLatin1String(flavor.dir) + QLatin1Char('/') + md5 + QStringLiteral(".png");
        const QString failMarker = root + QStringLiteral("/fail/loaf-1.0/") + md5 + QStringLiteral(".png");

        auto cacheFinished = [&]() {
            if (stopped() || m_image.isNull() || m_image.width() <= 1 || m_image.height() <= 1)
                return;
            const qint64 cacheMtime = m_mtimeHint > 0 ? m_mtimeHint : mtimeSecs;
            insertMemoryCache(MemoryCacheKey{m_raw, cacheMtime, m_requested.width(), m_requested.height(),
                                             m_cover, m_round, m_shape},
                              m_image);
        };

        // 1. Valid cached thumbnail?
        {
            QImageReader r(cached);
            if (r.canRead() && r.text(QStringLiteral("Thumb::MTime")) == mtime) {
                QImage img = r.read();
                if (!img.isNull()) {
                    finish(img);
                    cacheFinished();
                    return;
                }
            }
        }
        // 2. Known failure for this version of the file?
        {
            QImageReader r(failMarker);
            if (r.canRead() && r.text(QStringLiteral("Thumb::MTime")) == mtime) {
                m_image = emptySentinel();
                return;
            }
        }
        if (stopped())
            return;

        // Only one job generates a given file at a time; others wait for it.
        {
            QMutexLocker lock(&g_inflightMutex);
            bool waited = false;
            while (g_inflight.contains(cached) && !stopped()) {
                g_inflightDone.wait(&g_inflightMutex, 200);
                waited = true;
            }
            if (waited) {
                lock.unlock();
                QImageReader r(cached);
                if (r.canRead() && r.text(QStringLiteral("Thumb::MTime")) == mtime) {
                    finish(r.read());
                    cacheFinished();
                    return;
                }
                m_image = emptySentinel();
                return;
            }
            g_inflight.insert(cached);
        }
        m_didUncachedDecode = true;
        QImage img;
        const GenResult result = generate(fi, flavor.size, uri, img);
        {
            QMutexLocker lock(&g_inflightMutex);
            g_inflight.remove(cached);
            g_inflightDone.wakeAll();
        }
        if (stopped())
            return; // not a real failure: don't write a fail marker

        if (result != GenResult::Ok) {
            // Only remember real failures on disk; timeouts and missing tools may work later.
            if (result == GenResult::Failed)
                store(emptySentinel(), failMarker, uri, mtime);
            if (result != GenResult::Transient)
                m_image = emptySentinel();
            else
                m_error = QStringLiteral("thumbnailer timed out");
            return;
        }
        if (img.width() > flavor.size || img.height() > flavor.size)
            img = img.scaled(flavor.size, flavor.size, Qt::KeepAspectRatio, Qt::SmoothTransformation);
        store(img, cached, uri, mtime);
        finish(img);
        cacheFinished();
    }

    GenResult generate(const QFileInfo &fi, int size, const QByteArray &uri, QImage &img)
    {
        constexpr int kMaxImageDim = 16384;
        thread_local const bool kLimitSet = []() {
            QImageReader::setAllocationLimit(64);
            return true;
        }();
        (void)kLimitSet;

        thread_local QMimeDatabase db;
        const QMimeType mime = db.mimeTypeForFile(fi);

        // Qt can decode it: scale while reading (JPEG decodes at 1/2..1/8).
        QImageReader reader(fi.absoluteFilePath());
        reader.setAutoTransform(true);
        const bool qtFormat = reader.canRead();
        if (qtFormat) {
            QSize full = reader.size();
            if (full.isValid() && (full.width() > kMaxImageDim || full.height() > kMaxImageDim))
                return GenResult::Failed;
            if (full.isValid() && (full.width() > size || full.height() > size))
                reader.setScaledSize(full.scaled(size, size, Qt::KeepAspectRatio));
            img = reader.read();
            if (!img.isNull())
                return GenResult::Ok;
        }
        if (stopped())
            return GenResult::Transient;

        // Layered image formats: extract embedded preview.
        const QString ext = fi.suffix().toLower();
        if (ext == QLatin1String("kra") || ext == QLatin1String("krz") || ext == QLatin1String("ora")) {
            QProcess proc;
            proc.start(QStringLiteral("python3"), {QStringLiteral("-c"),
                QStringLiteral("import sys,zipfile\nz=zipfile.ZipFile(sys.argv[1])\nfor n in ('mergedimage.png','preview.png'):\n  try:\n    sys.stdout.buffer.write(z.read(n)); break\n  except Exception:\n    pass\n"),
                fi.absoluteFilePath()});
            if (proc.waitForStarted(3000) && proc.waitForFinished(10000)) {
                if (proc.exitStatus() == QProcess::NormalExit && proc.exitCode() == 0) {
                    const QByteArray bytes = proc.readAllStandardOutput();
                    if (!bytes.isEmpty()) {
                        QImage qi;
                        if (qi.loadFromData(bytes)) {
                            img = qi;
                            return GenResult::Ok;
                        }
                    }
                }
            }
            if (stopped())
                return GenResult::Transient;
        }
        if (ext == QLatin1String("psd") || ext == QLatin1String("psb") || ext == QLatin1String("xcf")
            || ext == QLatin1String("afphoto") || ext == QLatin1String("afdesign") || ext == QLatin1String("afpub")
            || ext == QLatin1String("clip") || ext == QLatin1String("pdn")) {
            QTemporaryDir tmp;
            if (tmp.isValid()) {
                const QString out = tmp.filePath(QStringLiteral("preview.png"));
                const QString in = fi.absoluteFilePath();
                const QList<QStringList> cmds = {
                    {QStringLiteral("magick"), in + QStringLiteral("[0]"), QStringLiteral("-flatten"), out},
                    {QStringLiteral("convert"), in + QStringLiteral("[0]"), QStringLiteral("-flatten"), out},
                    {QStringLiteral("ffmpeg"), QStringLiteral("-y"), QStringLiteral("-i"), in, QStringLiteral("-frames:v"), QStringLiteral("1"), out}
                };
                for (const QStringList &cmd : cmds) {
                    if (stopped())
                        return GenResult::Transient;
                    QProcess proc;
                    QStringList args = cmd;
                    proc.setProgram(args.takeFirst());
                    proc.setArguments(args);
                    proc.setStandardOutputFile(QProcess::nullDevice());
                    proc.setStandardErrorFile(QProcess::nullDevice());
                    proc.start();
                    if (!proc.waitForStarted(3000))
                        continue;
                    proc.waitForFinished(15000);
                    if (proc.exitStatus() == QProcess::NormalExit && proc.exitCode() == 0) {
                        QImage qi(out);
                        if (!qi.isNull()) {
                            img = qi;
                            return GenResult::Ok;
                        }
                    }
                }
            }
            if (stopped())
                return GenResult::Transient;
        }

        // A system thumbnailer (ffmpegthumbnailer, evince, gdk-pixbuf, ...).
        const Thumbnailer *t = thumbnailerFor(mime);
        if (!t)
            return GenResult::NoTool;
        QTemporaryDir tmp;
        if (!tmp.isValid())
            return GenResult::Transient;
        const QString out = tmp.filePath(QStringLiteral("thumb.png"));
        QStringList args = expandExec(t->exec, fi.absoluteFilePath(), QString::fromLatin1(uri), out, size);
        if (args.isEmpty())
            return GenResult::Failed;
        QProcess proc;
        proc.setProgram(args.takeFirst());
        proc.setArguments(args);
        proc.setStandardOutputFile(QProcess::nullDevice());
        proc.setStandardErrorFile(QProcess::nullDevice());
        proc.start();
        if (!proc.waitForStarted(3000))
            return GenResult::Transient;
        // Poll so a cancelled request (scrolled away, quitting) stops the tool.
        for (int waited = 0; waited < 15000; waited += 100) {
            if (proc.waitForFinished(100))
                break;
            if (stopped()) {
                proc.kill();
                proc.waitForFinished(1000);
                return GenResult::Transient;
            }
        }
        if (proc.state() != QProcess::NotRunning) {
            proc.kill();
            proc.waitForFinished(1000);
            return GenResult::Transient; // too slow (e.g. a network disk): retry later
        }
        if (proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0)
            return GenResult::Failed;
        QImageReader outReader(out);
        const QSize outSize = outReader.size();
        if (outSize.isValid() && (outSize.width() > kMaxImageDim || outSize.height() > kMaxImageDim))
            return GenResult::Failed;
        img = outReader.read();
        return img.isNull() ? GenResult::Failed : GenResult::Ok;
    }

    static void store(const QImage &src, const QString &file, const QByteArray &uri, const QString &mtime)
    {
        QImage img;
        if (!src.textKeys().isEmpty()) {
            // Strip foreign source PNG text chunks before writing the cache file.
            img = QImage(src.size(), src.format());
            if (src.colorCount() > 0)
                img.setColorTable(src.colorTable());
            const qsizetype rowBytes = std::min(src.bytesPerLine(), img.bytesPerLine());
            for (int y = 0; y < src.height(); ++y)
                std::memcpy(img.scanLine(y), src.constScanLine(y), static_cast<std::size_t>(rowBytes));
        } else {
            img = src;
        }
        img.setText(QStringLiteral("Thumb::URI"), QString::fromLatin1(uri));
        img.setText(QStringLiteral("Thumb::MTime"), mtime);
        img.setText(QStringLiteral("Software"), QStringLiteral("Loaf"));
        makePrivateDir(QFileInfo(file).absolutePath());
        QSaveFile out(file);
        if (!out.open(QIODevice::WriteOnly))
            return;
        out.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        if (img.save(&out, "PNG"))
            out.commit();
        else
            out.cancelWriting();
    }

    void loadPlain(const QFileInfo &fi)
    {
        QImageReader::setAllocationLimit(64);
        QImageReader r(fi.absoluteFilePath());
        const QSize sz = r.size();
        if (sz.isValid() && (sz.width() > 16384 || sz.height() > 16384))
            return;
        finish(r.read());
    }

    void finish(const QImage &img)
    {
        if (img.isNull())
            return;
        if (m_cover && m_requested.isValid() && !m_requested.isEmpty()) {
            // Scale to cover the box and keep its centre, so the QML crop
            // never has to upscale.
            QImage out = img;
            if (img.width() > m_requested.width() && img.height() > m_requested.height())
                out = img.scaled(m_requested, Qt::KeepAspectRatioByExpanding, Qt::SmoothTransformation);
            // Keep the box's shape even for a small image, so rounded corners
            // aren't cut off by the QML crop.
            const QSize crop = m_requested.scaled(out.size(), Qt::KeepAspectRatio).boundedTo(m_requested);
            m_image = rounded(out.copy((out.width() - crop.width()) / 2, (out.height() - crop.height()) / 2,
                                       crop.width(), crop.height()));
            return;
        }
        if (m_requested.isValid() && !m_requested.isEmpty()
            && (img.width() > m_requested.width() || img.height() > m_requested.height()))
            m_image = rounded(img.scaled(m_requested, Qt::KeepAspectRatio, Qt::SmoothTransformation));
        else
            m_image = rounded(img);
    }

    // Cuts the image to a Material shape, fitted to its short side.
    QImage masked(const QImage &img) const
    {
        const auto &cubics = m3shapes::MaterialShapes::get(static_cast<m3shapes::ShapeType>(m_shape)).cubics();
        if (cubics.empty())
            return img;
        QPainterPath path;
        path.moveTo(cubics.front().anchor0X(), cubics.front().anchor0Y());
        for (const m3shapes::Cubic &c : cubics)
            path.cubicTo(c.control0X(), c.control0Y(), c.control1X(), c.control1Y(), c.anchor1X(), c.anchor1Y());
        path.closeSubpath();
        const QRectF bounds = path.boundingRect();
        const qreal scale = qMin(img.width(), img.height()) / qMax(bounds.width(), bounds.height());
        // The path is mapped, not the painter, so the image brush stays put.
        QTransform fit;
        fit.translate(img.width() / 2.0, img.height() / 2.0);
        fit.scale(scale, scale);
        fit.translate(-bounds.center().x(), -bounds.center().y());

        QImage out(img.size(), QImage::Format_ARGB32_Premultiplied);
        out.fill(Qt::transparent);
        QPainter p(&out);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Qt::NoPen);
        p.setBrush(QBrush(img));
        p.drawPath(fit.map(path));
        return out;
    }

    // Corner radius ~1/6 of the short side, matching the frame drawn in QML.
    // Drawn with an image brush: unlike a clip path, it is antialiased.
    QImage rounded(const QImage &img) const
    {
        if (img.isNull())
            return img;
        if (m_shape >= 0)
            return masked(img);
        if (!m_round)
            return img;
        QImage out(img.size(), QImage::Format_ARGB32_Premultiplied);
        out.fill(Qt::transparent);
        QPainter p(&out);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Qt::NoPen);
        p.setBrush(QBrush(img));
        const qreal r = qMin(img.width(), img.height()) / 6.0;
        p.drawRoundedRect(QRectF(0, 0, img.width(), img.height()), r, r);
        return out;
    }

    QByteArray m_raw;
    qint64 m_mtimeHint = 0;
    QString m_path;
    QSize m_requested;
    bool m_cover;
    bool m_round;
    int m_shape;
    const std::atomic<bool> &m_cancelled;
};

} // namespace

ThumbnailProvider::ThumbnailProvider()
{
    // Thumbnailing is I/O and CPU heavy: two workers keep scrolling smooth
    // on low-end machines without starving the UI.
    m_pool.setMaxThreadCount(qBound(1, QThread::idealThreadCount() / 2, 2));
    m_pool.setExpiryTimeout(30000);
}

ThumbnailProvider::~ThumbnailProvider()
{
    // Don't make quitting wait for queued thumbnails.
    g_shutdown.store(true);
    m_pool.clear();
    m_pool.waitForDone();
}

ThumbRunnable::ThumbRunnable(const QByteArray &path, qint64 mtimeHint, const QSize &requested, bool cover, bool round,
                             int shape, std::shared_ptr<std::atomic<bool>> cancelled)
    : m_path(path), m_mtimeHint(mtimeHint), m_requested(requested), m_cover(cover), m_round(round), m_shape(shape),
      m_cancelled(std::move(cancelled))
{
    setAutoDelete(true);
}

void ThumbRunnable::run()
{
    g_activeThumbJobs.fetch_add(1, std::memory_order_relaxed);
    ThumbWork work(m_path, m_mtimeHint, m_requested, m_cover, m_round, m_shape, *m_cancelled);
    if (!m_cancelled->load(std::memory_order_relaxed) && !g_shutdown.load(std::memory_order_relaxed))
        work.produce();
    if (work.m_didUncachedDecode)
        g_needsHeapTrim.store(true, std::memory_order_relaxed);
    Q_EMIT done(work.m_image, work.m_error);
    if (g_activeThumbJobs.fetch_sub(1, std::memory_order_acq_rel) == 1
        && g_needsHeapTrim.load(std::memory_order_relaxed)) {
        const std::int64_t nowMs = monotonicMillis();
        std::int64_t lastMs = g_lastHeapTrimMs.load(std::memory_order_relaxed);
        if (nowMs - lastMs >= kHeapTrimCooldownMs
            && g_lastHeapTrimMs.compare_exchange_strong(lastMs, nowMs, std::memory_order_acq_rel)) {
            g_needsHeapTrim.store(false, std::memory_order_relaxed);
            releaseUnusedHeap();
        }
    }
}

// id = hex(UTF-8/raw path bytes) "-" mtime ["/cover"]["/round" | "/shape-<n>"]; hex keeps any
// byte sequence (spaces, '%', '#', non-UTF-8) unambiguous inside an image URL.
// "/cover" asks for an image that fills the requested size (cropped tiles)
// instead of fitting inside it. "/round" rounds the corners here, once, so
// QML needs no offscreen mask layer per thumbnail. "/shape-<n>" cuts them to
// the Material shape numbered n instead.
static int shapeFromId(const QString &id)
{
    const QLatin1String flag("/shape-");
    const int at = id.indexOf(flag);
    if (at < 0)
        return -1;
    bool ok = false;
    const int shape = id.mid(at + flag.size()).toInt(&ok);
    return ok && shape >= 0 && shape <= static_cast<int>(m3shapes::ShapeType::Heart) ? shape : -1;
}

struct ParsedThumbId {
    QByteArray rawPath;
    qint64 mtime = 0;
    bool cover = false;
    bool round = false;
    int shape = -1;
};

static ParsedThumbId parseThumbId(const QString &id)
{
    ParsedThumbId parsed;
    parsed.cover = id.contains(QLatin1String("/cover"));
    parsed.round = id.endsWith(QLatin1String("/round"));
    parsed.shape = shapeFromId(id);
    const int slash = id.indexOf(QLatin1Char('/'));
    const QString head = slash >= 0 ? id.left(slash) : id;
    const int dash = head.indexOf(QLatin1Char('-'));
    const QByteArray hex = (dash >= 0 ? head.left(dash) : head).toLatin1();
    parsed.rawPath = QByteArray::fromHex(hex);
    if (dash >= 0 && dash + 1 < head.size()) {
        bool ok = false;
        const qint64 mt = head.mid(dash + 1).toLongLong(&ok);
        if (ok && mt > 0)
            parsed.mtime = mt;
    }
    return parsed;
}

QQuickImageResponse *ThumbnailProvider::requestImageResponse(const QString &id, const QSize &requestedSize)
{
    const ParsedThumbId parsed = parseThumbId(id);
    if (parsed.mtime > 0) {
        QImage cached;
        if (lookupMemoryCache(MemoryCacheKey{parsed.rawPath, parsed.mtime, requestedSize.width(),
                                             requestedSize.height(), parsed.cover, parsed.round, parsed.shape},
                              cached)) {
            auto *response = new ThumbResponse(std::move(cached));
            QMetaObject::invokeMethod(response, &ThumbResponse::emitFinished, Qt::QueuedConnection);
            return response;
        }
    }
    auto cancelled = std::make_shared<std::atomic<bool>>(false);
    registerActiveRequest(parsed.rawPath, cancelled);
    auto *response = new ThumbResponse(cancelled);
    auto *runnable = new ThumbRunnable(parsed.rawPath, parsed.mtime, requestedSize, parsed.cover, parsed.round,
                                       parsed.shape, cancelled);
    QObject::connect(runnable, &ThumbRunnable::done, response, &ThumbResponse::handleDone, Qt::QueuedConnection);
    m_pool.start(runnable);
    return response;
}

void ThumbnailProvider::cancelDirectory(std::string_view directoryPath)
{
    while (directoryPath.size() > 1U && directoryPath.back() == '/')
        directoryPath.remove_suffix(1);
    if (directoryPath.empty())
        return;
    const QByteArray target(directoryPath.data(), static_cast<qsizetype>(directoryPath.size()));
    QMutexLocker lock(&g_activeRequestsMutex);
    g_activeRequests.erase(
        std::remove_if(g_activeRequests.begin(), g_activeRequests.end(),
                       [&](const ActiveThumbRequest &req) {
                           const auto flag = req.cancelled.lock();
                           if (!flag)
                               return true;
                           if (req.directory == target) {
                               flag->store(true, std::memory_order_relaxed);
                               return true;
                           }
                           return false;
                       }),
        g_activeRequests.end());
}

void ThumbnailProvider::clearMemoryCache()
{
    QMutexLocker lock(&g_memoryCacheMutex);
    g_memoryCacheIndex.clear();
    g_memoryCacheLru.clear();
    g_memoryCacheBytes = 0;
}

std::size_t ThumbnailProvider::memoryCacheBytes()
{
    QMutexLocker lock(&g_memoryCacheMutex);
    return g_memoryCacheBytes;
}

} // namespace loaf
