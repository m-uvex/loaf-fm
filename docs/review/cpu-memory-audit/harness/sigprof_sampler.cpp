#include <algorithm>
#include <atomic>
#include <cstdint>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <execinfo.h>
#include <sys/time.h>
#include <unistd.h>

namespace {
    constexpr int kMaxSamples = 16384;
    constexpr int kMaxDepth   = 12;
    struct SSample {
        void* frames[kMaxDepth];
        int   depth;
    };
    SSample          gSamples[kMaxSamples];
    std::atomic<int> gCount{0};

    void onSigprof(int) {
        const int idx = gCount.fetch_add(1, std::memory_order_relaxed);
        if (idx >= kMaxSamples)
            return;
        gSamples[idx].depth = ::backtrace(gSamples[idx].frames, kMaxDepth);
    }

    __attribute__((constructor)) void initSampler() {
        struct sigaction sa{};
        sa.sa_handler = &onSigprof;
        sa.sa_flags   = SA_RESTART;
        ::sigemptyset(&sa.sa_mask);
        ::sigaction(SIGPROF, &sa, nullptr);
        struct itimerval it{};
        it.it_interval.tv_usec = 10000; // 100 Hz
        it.it_value.tv_usec    = 10000;
        ::setitimer(ITIMER_PROF, &it, nullptr);
    }

    __attribute__((destructor)) void dumpSamples() {
        struct itimerval off{};
        ::setitimer(ITIMER_PROF, &off, nullptr);
        const char* outPath = std::getenv("LOAF_SIGPROF_OUT");
        if (outPath == nullptr || outPath[0] == '\0')
            return;
        std::FILE* fp = std::fopen(outPath, "w");
        if (fp == nullptr)
            return;
        const int total = std::min(gCount.load(std::memory_order_relaxed), kMaxSamples);
        for (int i = 0; i < total; ++i) {
            for (int d = 1; d < gSamples[i].depth; ++d) {
                Dl_info info{};
                if (::dladdr(gSamples[i].frames[d], &info) != 0 && info.dli_sname != nullptr)
                    std::fprintf(fp, "%s%s(%s)", d == 1 ? "" : ";", info.dli_sname, info.dli_fname ? info.dli_fname : "?");
                else if (info.dli_fname != nullptr)
                    std::fprintf(fp, "%s[%s+%p]", d == 1 ? "" : ";", info.dli_fname,
                                 reinterpret_cast<void*>(reinterpret_cast<std::uintptr_t>(gSamples[i].frames[d]) - reinterpret_cast<std::uintptr_t>(info.dli_fbase)));
                else
                    std::fprintf(fp, "%s%p", d == 1 ? "" : ";", gSamples[i].frames[d]);
            }
            std::fprintf(fp, "\n");
        }
        std::fclose(fp);
    }
} // namespace
