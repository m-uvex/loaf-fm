#pragma once

#include "qabstractitemmodel.h"
#include "qstring.h"
#include "qstringlist.h"
#include "qvariant.h"

#include <vector>

namespace loaf {

    // Preview & collision model for BatchRenameDialog.
    class CBatchRenameModel : public QAbstractListModel {
        Q_OBJECT
        Q_PROPERTY(int changedCount READ changedCount NOTIFY previewUpdated)
        Q_PROPERTY(bool hasConflict READ hasConflict NOTIFY previewUpdated)
        Q_PROPERTY(bool valid READ valid NOTIFY previewUpdated)
        Q_PROPERTY(QString regexError READ regexError NOTIFY previewUpdated)

      public:
        enum ERole : int {
            OriginalPathRole = Qt::UserRole,
            OriginalNameRole = Qt::UserRole + 1,
            NewNameRole      = Qt::UserRole + 2,
            ChangedRole      = Qt::UserRole + 3,
            ConflictRole     = Qt::UserRole + 4,
            ErrorTextRole    = Qt::UserRole + 5,
        };

        struct SPreviewRow {
            QString originalPath;
            QString originalName;
            bool    isDir = false;
            QString newName;
            bool    changed  = false;
            bool    conflict = false;
            QString errorText;
        };

        explicit CBatchRenameModel(QObject* parent = nullptr);

        [[nodiscard]] int                    rowCount(const QModelIndex& parent = QModelIndex()) const override;
        [[nodiscard]] QVariant               data(const QModelIndex& index, int role = Qt::DisplayRole) const override;
        [[nodiscard]] QHash<int, QByteArray> roleNames() const override;

        [[nodiscard]] int                    changedCount() const {
            return mChangedCount;
        }
        [[nodiscard]] bool hasConflict() const {
            return mHasConflict;
        }
        [[nodiscard]] bool valid() const {
            return !mRows.empty() && !mHasConflict && mChangedCount > 0;
        }
        [[nodiscard]] QString regexError() const {
            return mRegexError;
        }

        Q_INVOKABLE void    setPaths(const QStringList& paths);
        Q_INVOKABLE void    setItems(const QVariantList& items);
        Q_INVOKABLE void    updatePreview(int mode, const QString& findText, const QString& replaceText, bool useRegex, bool matchCase, const QString& pattern, int startNumber,
                                          const QString& caseMode);
        Q_INVOKABLE QString pairsJson() const;

      Q_SIGNALS:
        void previewUpdated();

      private:
        std::vector<SPreviewRow> mRows;
        int                      mChangedCount = 0;
        bool                     mHasConflict  = false;
        QString                  mRegexError;
    };

} // namespace loaf
