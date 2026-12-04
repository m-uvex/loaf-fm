#pragma once

#include "qstring.h"

#include <expected>
#include <string>

namespace loaf {

    enum class EErrorCode {
        InvalidArgument,
        NotFound,
        PermissionDenied,
        AlreadyExists,
        Cancelled,
        NeedPassword,
        MissingTool,
        IoError,
        DBusError,
        ParseError,
        Unsupported,
    };

    struct SError {
        EErrorCode                  code = EErrorCode::IoError;
        std::string                 message;

        [[nodiscard]] static SError io(std::string msg) {
            return {EErrorCode::IoError, std::move(msg)};
        }
        [[nodiscard]] static SError invalidArgument(std::string msg) {
            return {EErrorCode::InvalidArgument, std::move(msg)};
        }
        [[nodiscard]] static SError notFound(std::string msg) {
            return {EErrorCode::NotFound, std::move(msg)};
        }

        [[nodiscard]] QString toQString() const {
            return QString::fromUtf8(message);
        }
    };

    template <typename T>
    using TResult = std::expected<T, SError>;

} // namespace loaf
