#pragma once

#include "../fs/trash_service.hpp"
#include "error.hpp"
#include "message.hpp"

#include <cstddef>
#include <filesystem>
#include <optional>
#include <string>
#include <utility>
#include <variant>
#include <vector>

namespace loaf {

    struct SUndoRename {
        std::vector<std::pair<std::filesystem::path, std::filesystem::path>> pairs;
    };

    struct SUndoCreate {
        std::vector<std::filesystem::path> paths;
    };

    struct SUndoMove {
        std::vector<std::pair<std::filesystem::path, std::filesystem::path>> pairs;
    };

    struct SUndoCopy {
        std::vector<std::pair<std::filesystem::path, std::filesystem::path>> pairs;
    };

    struct SUndoTrash {
        std::vector<STrashedItem> items;
    };

    using UndoActionVariant = std::variant<SUndoRename, SUndoCreate, SUndoMove, SUndoCopy, SUndoTrash>;

    struct SUndoEntry {
        std::string       label;
        UndoActionVariant action;
    };

    class CUndoStack {
      public:
        static constexpr std::size_t kMaxEntries = 100;

        void                         push(SUndoEntry entry);
        void                         clear();

        [[nodiscard]] bool           canUndo() const {
            return !mUndo.empty();
        }
        [[nodiscard]] bool canRedo() const {
            return !mRedo.empty();
        }
        [[nodiscard]] std::string          undoLabel() const;
        [[nodiscard]] std::string          redoLabel() const;

        [[nodiscard]] TResult<std::string> undo();
        [[nodiscard]] TResult<std::string> redo();

      private:
        std::vector<SUndoEntry> mUndo;
        std::vector<SUndoEntry> mRedo;
    };

} // namespace loaf
