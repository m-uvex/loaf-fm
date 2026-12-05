#include "external_thumbnail_renderer.hpp"
#include "ffmpeg_thumbnail_renderer.hpp"
#include "pdf_thumbnail_renderers.hpp"
#include "qtmultimedia_thumbnail_renderer.hpp"

#include "qguiapplication.h"
#include "qimage.h"
#include "qprocess.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <malloc.h>
#include <memory>
#include <mutex>
#include <numeric>
#include <sstream>
#include <string>
#include <sys/resource.h>
#include <thread>
#include <vector>

namespace {

    struct SRssSample {
        double rssMb  = 0.0;
        double anonMb = 0.0;
        double fileMb = 0.0;
    };

    SRssSample readSelfRss() {
        SRssSample    out;
        std::ifstream in("/proc/self/status");
        std::string   line;
        while (std::getline(in, line)) {
            auto parseKb = [&](const char* prefix) -> double {
                if (!line.starts_with(prefix))
                    return -1.0;
                std::istringstream ss(line.substr(std::strlen(prefix)));
                double             kb = 0.0;
                ss >> kb;
                return kb / 1024.0;
            };
            if (const double v = parseKb("VmRSS:"); v >= 0.0)
                out.rssMb = v;
            else if (const double v = parseKb("RssAnon:"); v >= 0.0)
                out.anonMb = v;
            else if (const double v = parseKb("RssFile:"); v >= 0.0)
                out.fileMb = v;
        }
        return out;
    }

    double readCpuSeconds(int who) {
        struct rusage ru{};
        if (::getrusage(who, &ru) != 0)
            return 0.0;
        const double u = static_cast<double>(ru.ru_utime.tv_sec) + static_cast<double>(ru.ru_utime.tv_usec) * 1e-6;
        const double s = static_cast<double>(ru.ru_stime.tv_sec) + static_cast<double>(ru.ru_stime.tv_usec) * 1e-6;
        return u + s;
    }

    class CHelperWorkerRenderer final : public loaf::audit::IThumbnailRenderer {
      public:
        CHelperWorkerRenderer(std::string workerBin, std::string backend, int limitAsMb, int recycleEvery) :
            mWorkerBin(std::move(workerBin)), mBackend(std::move(backend)), mLimitAsMb(limitAsMb), mRecycleEvery(recycleEvery) {}

        ~CHelperWorkerRenderer() override {
            stopProcess();
        }

        [[nodiscard]] const char* name() const noexcept override {
            return "helper-worker";
        }

        [[nodiscard]] loaf::audit::SThumbnailResult render(const loaf::audit::SThumbnailRequest& request, const std::atomic<bool>& cancel) override {
            const auto startTime = std::chrono::steady_clock::now();
            auto       finish    = [&](loaf::audit::ERenderStatus status, QImage image = {}, std::string error = {}) {
                const double elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - startTime).count();
                return loaf::audit::SThumbnailResult{status, std::move(image), std::move(error), elapsed};
            };

            if (cancel.load(std::memory_order_relaxed))
                return finish(loaf::audit::ERenderStatus::Cancelled);

            if (!ensureStarted())
                return finish(loaf::audit::ERenderStatus::Transient, {}, "helper failed to start");

            const std::string   pathStr = request.filePath.string();
            const std::uint32_t pathLen = static_cast<std::uint32_t>(pathStr.size());
            const std::uint32_t sizeU32 = static_cast<std::uint32_t>(request.targetSize);
            const std::uint32_t toU32   = static_cast<std::uint32_t>(request.timeoutMs);

            QByteArray          reqBytes;
            reqBytes.append(reinterpret_cast<const char*>(&pathLen), sizeof(pathLen));
            reqBytes.append(reinterpret_cast<const char*>(&sizeU32), sizeof(sizeU32));
            reqBytes.append(reinterpret_cast<const char*>(&toU32), sizeof(toU32));
            reqBytes.append(pathStr.data(), static_cast<qsizetype>(pathLen));

            mProc->write(reqBytes);
            if (!mProc->waitForBytesWritten(3000)) {
                stopProcess();
                return finish(loaf::audit::ERenderStatus::Transient, {}, "helper write timeout");
            }

            auto readN = [&](std::size_t need) -> QByteArray {
                QByteArray acc;
                acc.reserve(static_cast<qsizetype>(need));
                const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(std::max(1000, request.timeoutMs));
                while (static_cast<std::size_t>(acc.size()) < need) {
                    if (mProc->bytesAvailable() == 0) {
                        const auto remMs = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now()).count();
                        if (remMs <= 0 || !mProc->waitForReadyRead(static_cast<int>(std::min<long long>(remMs, 200)))) {
                            if (cancel.load(std::memory_order_relaxed) || std::chrono::steady_clock::now() >= deadline || mProc->state() != QProcess::Running)
                                return {};
                            continue;
                        }
                    }
                    acc.append(mProc->read(static_cast<qint64>(need - static_cast<std::size_t>(acc.size()))));
                }
                return acc;
            };

            const QByteArray hdr = readN(1 + 4 + 4 + 4);
            if (hdr.size() != 13) {
                stopProcess();
                return finish(loaf::audit::ERenderStatus::Failed, {}, "helper crashed or timed out");
            }
            const std::uint8_t statusByte = static_cast<std::uint8_t>(hdr[0]);
            std::uint32_t      w          = 0;
            std::uint32_t      h          = 0;
            std::uint32_t      payloadLen = 0;
            std::memcpy(&w, hdr.constData() + 1, 4);
            std::memcpy(&h, hdr.constData() + 5, 4);
            std::memcpy(&payloadLen, hdr.constData() + 9, 4);

            QImage img;
            if (payloadLen > 0) {
                const QByteArray payload = readN(payloadLen);
                if (static_cast<std::uint32_t>(payload.size()) != payloadLen) {
                    stopProcess();
                    return finish(loaf::audit::ERenderStatus::Failed, {}, "helper truncated payload");
                }
                if (statusByte == 0 && w > 0 && h > 0 && payloadLen == w * h * 4U) {
                    img = QImage(static_cast<int>(w), static_cast<int>(h), QImage::Format_RGBA8888);
                    for (std::uint32_t y = 0; y < h; ++y)
                        std::memcpy(img.scanLine(static_cast<int>(y)), payload.constData() + static_cast<std::size_t>(y) * w * 4U, w * 4U);
                }
            }

            ++mJobsServed;
            if (mRecycleEvery > 0 && mJobsServed >= mRecycleEvery)
                stopProcess();

            if (statusByte != 0 || img.isNull())
                return finish(loaf::audit::ERenderStatus::Failed, {}, "helper render failed");
            return finish(loaf::audit::ERenderStatus::Ok, std::move(img));
        }

        [[nodiscard]] int spawnCount() const noexcept {
            return mSpawns;
        }

      private:
        bool ensureStarted() {
            if (mProc && mProc->state() == QProcess::Running)
                return true;
            stopProcess();
            mProc = std::make_unique<QProcess>();
            mProc->setProgram(QString::fromStdString(mWorkerBin));
            mProc->setArguments({
                QStringLiteral("--backend"),
                QString::fromStdString(mBackend),
                QStringLiteral("--limit-as-mb"),
                QString::number(mLimitAsMb),
            });
            mProc->setStandardErrorFile(QProcess::nullDevice());
            mProc->start();
            if (!mProc->waitForStarted(3000)) {
                mProc.reset();
                return false;
            }
            ++mSpawns;
            mJobsServed = 0;
            return true;
        }

        void stopProcess() {
            if (!mProc)
                return;
            if (mProc->state() != QProcess::NotRunning) {
                mProc->closeWriteChannel();
                if (!mProc->waitForFinished(500)) {
                    mProc->kill();
                    mProc->waitForFinished(500);
                }
            }
            mProc.reset();
        }

        std::string               mWorkerBin;
        std::string               mBackend;
        int                       mLimitAsMb    = 512;
        int                       mRecycleEvery = 32;
        int                       mJobsServed   = 0;
        int                       mSpawns       = 0;
        std::unique_ptr<QProcess> mProc;
    };

    double percentile(std::vector<double> values, double pct) {
        if (values.empty())
            return 0.0;
        std::ranges::sort(values);
        const double      pos = (pct / 100.0) * static_cast<double>(values.size() - 1);
        const std::size_t idx = static_cast<std::size_t>(std::clamp(pos, 0.0, static_cast<double>(values.size() - 1)));
        return values[idx];
    }

} // namespace

int main(int argc, char* argv[]) {
    std::string backend      = "ffmpeg";
    std::string mode         = "inproc";
    std::string inputDir;
    std::string workerBin;
    std::string verifyOutDir;
    int         poolSize     = 2;
    int         targetSize   = 256;
    int         limitAsMb    = 512;
    int         recycleEvery = 32;
    int         timeoutMs    = 5000;
    bool        trimAfter    = false;

    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--backend" && i + 1 < argc)
            backend = argv[++i];
        else if (a == "--mode" && i + 1 < argc)
            mode = argv[++i];
        else if (a == "--input-dir" && i + 1 < argc)
            inputDir = argv[++i];
        else if (a == "--worker-bin" && i + 1 < argc)
            workerBin = argv[++i];
        else if (a == "--verify-dir" && i + 1 < argc)
            verifyOutDir = argv[++i];
        else if (a == "--pool" && i + 1 < argc)
            poolSize = std::max(1, std::atoi(argv[++i]));
        else if (a == "--size" && i + 1 < argc)
            targetSize = std::max(32, std::atoi(argv[++i]));
        else if (a == "--limit-as-mb" && i + 1 < argc)
            limitAsMb = std::max(0, std::atoi(argv[++i]));
        else if (a == "--recycle-every" && i + 1 < argc)
            recycleEvery = std::max(0, std::atoi(argv[++i]));
        else if (a == "--timeout-ms" && i + 1 < argc)
            timeoutMs = std::max(500, std::atoi(argv[++i]));
        else if (a == "--trim-after")
            trimAfter = true;
    }

    QGuiApplication app(argc, argv);

    std::vector<std::filesystem::path> files;
    for (const auto& entry : std::filesystem::recursive_directory_iterator(inputDir)) {
        if (entry.is_regular_file())
            files.push_back(entry.path());
    }
    std::ranges::sort(files);

    if (!verifyOutDir.empty())
        std::filesystem::create_directories(verifyOutDir);

    const SRssSample startRss    = readSelfRss();
    const double     startCpuSelf = readCpuSeconds(RUSAGE_SELF);
    const double     startCpuKid  = readCpuSeconds(RUSAGE_CHILDREN);
    const auto       wallStart    = std::chrono::steady_clock::now();

    std::atomic<std::size_t> nextIndex{0};
    std::atomic<int>         okCount{0};
    std::atomic<int>         failCount{0};
    std::atomic<int>         helperSpawns{0};
    std::mutex               resMutex;
    std::vector<double>      latenciesOk;
    std::vector<double>      latenciesAll;
    double                   peakRssMb  = startRss.rssMb;
    double                   peakAnonMb = startRss.anonMb;
    const std::atomic<bool>  cancel{false};

    auto workerLoop = [&]() {
        std::unique_ptr<loaf::audit::IThumbnailRenderer> renderer;
        CHelperWorkerRenderer*                           helperPtr = nullptr;
        if (mode == "helper") {
            auto h    = std::make_unique<CHelperWorkerRenderer>(workerBin, backend, limitAsMb, recycleEvery);
            helperPtr = h.get();
            renderer  = std::move(h);
        } else if (backend == "ffmpeg") {
            renderer = std::make_unique<loaf::audit::CFfmpegThumbnailRenderer>();
        } else if (backend == "ffmpegthumbnailer") {
            renderer = std::make_unique<loaf::audit::CExternalThumbnailRenderer>(loaf::audit::CExternalThumbnailRenderer::ETool::FfmpegThumbnailer);
        } else if (backend == "evince") {
            renderer = std::make_unique<loaf::audit::CExternalThumbnailRenderer>(loaf::audit::CExternalThumbnailRenderer::ETool::EvinceThumbnailer);
        } else if (backend == "qtmultimedia") {
            renderer = std::make_unique<loaf::audit::CQtMultimediaThumbnailRenderer>();
        } else if (backend == "mupdf") {
            renderer = std::make_unique<loaf::audit::CMupdfThumbnailRenderer>(32ULL * 1024 * 1024);
        } else if (backend == "qtpdf") {
            renderer = std::make_unique<loaf::audit::CQtPdfThumbnailRenderer>();
        } else if (backend == "poppler") {
            renderer = std::make_unique<loaf::audit::CPopplerPdfThumbnailRenderer>();
        }

        for (;;) {
            const std::size_t idx = nextIndex.fetch_add(1, std::memory_order_relaxed);
            if (idx >= files.size())
                break;
            const loaf::audit::SThumbnailRequest req{files[idx], targetSize, timeoutMs};
            const auto                           res = renderer->render(req, cancel);
            if (res.status == loaf::audit::ERenderStatus::Ok) {
                okCount.fetch_add(1, std::memory_order_relaxed);
                if (!verifyOutDir.empty()) {
                    const std::string outName = files[idx].filename().string() + ".png";
                    (void)res.image.save(QString::fromStdString((std::filesystem::path(verifyOutDir) / outName).string()), "PNG");
                }
            } else {
                failCount.fetch_add(1, std::memory_order_relaxed);
            }
            const SRssSample cur = readSelfRss();
            std::scoped_lock lock(resMutex);
            latenciesAll.push_back(res.elapsedMs);
            if (res.status == loaf::audit::ERenderStatus::Ok)
                latenciesOk.push_back(res.elapsedMs);
            peakRssMb  = std::max(peakRssMb, cur.rssMb);
            peakAnonMb = std::max(peakAnonMb, cur.anonMb);
        }
        if (helperPtr != nullptr)
            helperSpawns.fetch_add(helperPtr->spawnCount(), std::memory_order_relaxed);
    };

    if (backend == "qtmultimedia" || poolSize == 1) {
        workerLoop();
    } else {
        std::vector<std::thread> threads;
        threads.reserve(static_cast<std::size_t>(poolSize));
        for (int t = 0; t < poolSize; ++t)
            threads.emplace_back(workerLoop);
        for (auto& th : threads)
            th.join();
    }

    const double wallSec      = std::chrono::duration<double>(std::chrono::steady_clock::now() - wallStart).count();
    const double cpuSelfSec   = readCpuSeconds(RUSAGE_SELF) - startCpuSelf;
    const double cpuKidSec    = readCpuSeconds(RUSAGE_CHILDREN) - startCpuKid;
    const SRssSample preTrim  = readSelfRss();
    if (trimAfter)
        (void)::malloc_trim(0);
    const SRssSample endRss   = readSelfRss();

    const int    totalFiles = static_cast<int>(files.size());
    const double throughput = wallSec > 0.0 ? static_cast<double>(totalFiles) / wallSec : 0.0;
    const double cpuMsItem  = totalFiles > 0 ? ((cpuSelfSec + cpuKidSec) * 1000.0) / static_cast<double>(totalFiles) : 0.0;

    std::cout << std::fixed << std::setprecision(2)
              << "{"
              << "\"backend\":\"" << backend << "\","
              << "\"mode\":\"" << mode << "\","
              << "\"pool\":" << poolSize << ","
              << "\"files\":" << totalFiles << ","
              << "\"ok\":" << okCount.load() << ","
              << "\"failed\":" << failCount.load() << ","
              << "\"wall_s\":" << wallSec << ","
              << "\"throughput_fps\":" << throughput << ","
              << "\"p50_ms\":" << percentile(latenciesOk, 50.0) << ","
              << "\"p95_ms\":" << percentile(latenciesOk, 95.0) << ","
              << "\"max_ms\":" << percentile(latenciesOk, 100.0) << ","
              << "\"start_rss_mb\":" << startRss.rssMb << ","
              << "\"peak_rss_mb\":" << peakRssMb << ","
              << "\"peak_rss_delta_mb\":" << (peakRssMb - startRss.rssMb) << ","
              << "\"pre_trim_rss_mb\":" << preTrim.rssMb << ","
              << "\"end_rss_mb\":" << endRss.rssMb << ","
              << "\"end_rss_delta_mb\":" << (endRss.rssMb - startRss.rssMb) << ","
              << "\"start_anon_mb\":" << startRss.anonMb << ","
              << "\"peak_anon_delta_mb\":" << (peakAnonMb - startRss.anonMb) << ","
              << "\"end_anon_delta_mb\":" << (endRss.anonMb - startRss.anonMb) << ","
              << "\"cpu_self_s\":" << cpuSelfSec << ","
              << "\"cpu_children_s\":" << cpuKidSec << ","
              << "\"cpu_ms_per_item\":" << cpuMsItem << ","
              << "\"helper_spawns\":" << helperSpawns.load()
              << "}\n";
    return 0;
}
