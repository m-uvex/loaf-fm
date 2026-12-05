#pragma once

#include "qmetaobject.h"
#include "qobject.h"

#include <memory>
#include <mutex>
#include <utility>

namespace loaf {

    // Thread-safe bridge for posting callbacks from worker threads to a GUI-thread QObject.
    // Calling invalidate() at the start of the owner's destructor synchronizes with any in-flight
    // post() call and prevents cross-thread QPointer UAF / races.
    class CGuiDispatcher {
      public:
        struct SState {
            std::mutex mutex;
            QObject*   target = nullptr;
        };

        using Token = std::shared_ptr<SState>;

        explicit CGuiDispatcher(QObject* target) : mState(std::make_shared<SState>()) {
            mState->target = target;
        }

        ~CGuiDispatcher() {
            invalidate();
        }

        CGuiDispatcher(const CGuiDispatcher&)            = delete;
        CGuiDispatcher& operator=(const CGuiDispatcher&) = delete;

        void            invalidate() noexcept {
            std::scoped_lock lock(mState->mutex);
            mState->target = nullptr;
        }

        [[nodiscard]] Token token() const noexcept {
            return mState;
        }

        template <typename Fn>
        static void post(const Token& token, Fn&& fn) {
            if (!token)
                return;
            std::scoped_lock lock(token->mutex);
            if (token->target == nullptr)
                return;
            QMetaObject::invokeMethod(
                token->target,
                [token, func = std::forward<Fn>(fn)]() mutable {
                    {
                        std::scoped_lock innerLock(token->mutex);
                        if (token->target == nullptr)
                            return;
                    }
                    func();
                },
                Qt::QueuedConnection);
        }

      private:
        Token mState;
    };

} // namespace loaf
