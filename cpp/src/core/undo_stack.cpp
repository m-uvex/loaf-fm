#include "undo_stack.hpp"

#include "../fs/file_operation_runner.hpp"

#include <algorithm>

namespace loaf {

    void CUndoStack::push(SUndoEntry entry) {
        mRedo.clear();
        mUndo.push_back(std::move(entry));
        if (mUndo.size() > kMaxEntries)
            mUndo.erase(mUndo.begin());
    }

    void CUndoStack::clear() {
        mUndo.clear();
        mRedo.clear();
    }

    std::string CUndoStack::undoLabel() const {
        return mUndo.empty() ? std::string{} : mUndo.back().label;
    }

    std::string CUndoStack::redoLabel() const {
        return mRedo.empty() ? std::string{} : mRedo.back().label;
    }

    TResult<std::string> CUndoStack::undo() {
        contract_assert(!mUndo.empty());
        SUndoEntry entry = std::move(mUndo.back());
        mUndo.pop_back();

        CSilentMonitor silent;
        if (const auto* ren = std::get_if<SUndoRename>(&entry.action)) {
            for (auto it = ren->pairs.rbegin(); it != ren->pairs.rend(); ++it) {
                if (auto r = CFileOperationRunner::renameNoReplace(it->second, it->first); !r.has_value())
                    return std::unexpected(r.error());
            }
        } else if (const auto* crt = std::get_if<SUndoCreate>(&entry.action)) {
            std::vector<STrashedItem> trashed;
            for (const auto& p : crt->paths) {
                auto t = CTrashService::trash(p);
                if (!t.has_value())
                    return std::unexpected(t.error());
                trashed.push_back(std::move(*t));
            }
            entry.action = SUndoTrash{std::move(trashed)};
        } else if (const auto* mv = std::get_if<SUndoMove>(&entry.action)) {
            for (auto it = mv->pairs.rbegin(); it != mv->pairs.rend(); ++it) {
                if (auto r = CFileOperationRunner::movePath(it->second, it->first, silent); !r.has_value())
                    return std::unexpected(r.error());
            }
        } else if (const auto* cp = std::get_if<SUndoCopy>(&entry.action)) {
            for (const auto& [src, dst] : cp->pairs) {
                (void)src;
                if (auto r = CFileOperationRunner::removeTree(dst); !r.has_value())
                    return std::unexpected(r.error());
            }
        } else if (auto* tr = std::get_if<SUndoTrash>(&entry.action)) {
            std::vector<std::filesystem::path> restored;
            for (const auto& item : tr->items) {
                auto r = CTrashService::restore(item);
                if (!r.has_value())
                    return std::unexpected(r.error());
                restored.push_back(std::move(*r));
            }
            entry.action = SUndoCreate{std::move(restored)};
        }

        const std::string label = entry.label;
        mRedo.push_back(std::move(entry));
        return label;
    }

    TResult<std::string> CUndoStack::redo() {
        contract_assert(!mRedo.empty());
        SUndoEntry entry = std::move(mRedo.back());
        mRedo.pop_back();

        CSilentMonitor silent;
        if (const auto* ren = std::get_if<SUndoRename>(&entry.action)) {
            for (const auto& [from, to] : ren->pairs) {
                if (auto r = CFileOperationRunner::renameNoReplace(from, to); !r.has_value())
                    return std::unexpected(r.error());
            }
        } else if (const auto* crt = std::get_if<SUndoCreate>(&entry.action)) {
            std::vector<STrashedItem> trashed;
            for (const auto& p : crt->paths) {
                auto t = CTrashService::trash(p);
                if (!t.has_value())
                    return std::unexpected(t.error());
                trashed.push_back(std::move(*t));
            }
            entry.action = SUndoTrash{std::move(trashed)};
        } else if (const auto* mv = std::get_if<SUndoMove>(&entry.action)) {
            for (const auto& [from, to] : mv->pairs) {
                if (auto r = CFileOperationRunner::movePath(from, to, silent); !r.has_value())
                    return std::unexpected(r.error());
            }
        } else if (const auto* cp = std::get_if<SUndoCopy>(&entry.action)) {
            for (const auto& [src, dst] : cp->pairs) {
                if (auto r = CFileOperationRunner::copyTree(src, dst, silent); !r.has_value())
                    return std::unexpected(r.error());
            }
        } else if (const auto* tr = std::get_if<SUndoTrash>(&entry.action)) {
            std::vector<std::filesystem::path> restored;
            for (const auto& item : tr->items) {
                auto r = CTrashService::restore(item);
                if (!r.has_value())
                    return std::unexpected(r.error());
                restored.push_back(std::move(*r));
            }
            entry.action = SUndoCreate{std::move(restored)};
        }

        const std::string label = entry.label;
        mUndo.push_back(std::move(entry));
        return label;
    }

} // namespace loaf
