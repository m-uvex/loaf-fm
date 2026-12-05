#include "batch_rename_model.hpp"

#include "../core/core_helpers.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qregularexpression.h"

#include <filesystem>
#include <unordered_map>

namespace loaf {

    namespace {

        struct SNameParts {
            QString base;
            QString ext;
        };

        SNameParts splitName(const QString& name, bool isDir) {
            const qsizetype dot = name.lastIndexOf(QLatin1Char('.'));
            if (isDir || dot <= 0)
                return {name, {}};
            return {name.left(dot), name.mid(dot)};
        }

        QString toTitleCase(const QString& input) {
            QString out       = input.toLower();
            bool    wordStart = true;
            for (qsizetype i = 0; i < out.size(); ++i) {
                const QChar ch = out[i];
                if (ch.isSpace() || ch == QLatin1Char('_') || ch == QLatin1Char('-')) {
                    wordStart = true;
                } else if (wordStart) {
                    out[i]    = ch.toUpper();
                    wordStart = false;
                }
            }
            return out;
        }

        QString applyPattern(const QString& pattern, const SNameParts& parts, int number) {
            static const QRegularExpression hashRe(QStringLiteral("#+"));
            QString                         out;
            qsizetype                       lastPos = 0;
            auto                            it      = hashRe.globalMatch(pattern);
            while (it.hasNext()) {
                const auto m = it.next();
                out.append(pattern.mid(lastPos, m.capturedStart() - lastPos));
                const qsizetype width = m.capturedLength();
                out.append(QString::number(number).rightJustified(width, QLatin1Char('0')));
                lastPos = m.capturedEnd();
            }
            out.append(pattern.mid(lastPos));
            const QString extNoDot = parts.ext.startsWith(QLatin1Char('.')) ? parts.ext.mid(1) : parts.ext;
            out.replace(QStringLiteral("[name]"), parts.base);
            out.replace(QStringLiteral("[ext]"), extNoDot);
            if (!pattern.contains(QStringLiteral("[ext]")))
                out.append(parts.ext);
            return out;
        }

    } // namespace

    CBatchRenameModel::CBatchRenameModel(QObject* parent) : QAbstractListModel(parent) {}

    int CBatchRenameModel::rowCount(const QModelIndex& parent) const {
        if (parent.isValid())
            return 0;
        return static_cast<int>(mRows.size());
    }

    QVariant CBatchRenameModel::data(const QModelIndex& index, int role) const {
        if (!index.isValid() || index.row() < 0 || static_cast<std::size_t>(index.row()) >= mRows.size())
            return {};
        const SPreviewRow& row = mRows[static_cast<std::size_t>(index.row())];
        switch (role) {
            case OriginalPathRole: return row.originalPath;
            case OriginalNameRole: return row.originalName;
            case NewNameRole: return row.newName;
            case ChangedRole: return row.changed;
            case ConflictRole: return row.conflict;
            case ErrorTextRole: return row.errorText;
            default: return {};
        }
    }

    QHash<int, QByteArray> CBatchRenameModel::roleNames() const {
        return {
            {OriginalPathRole, "originalPath"}, {OriginalNameRole, "originalName"}, {NewNameRole, "newName"},
            {ChangedRole, "changed"},           {ConflictRole, "conflict"},         {ErrorTextRole, "errorText"},
        };
    }

    void CBatchRenameModel::setPaths(const QStringList& paths) {
        beginResetModel();
        mRows.clear();
        mRows.reserve(static_cast<std::size_t>(paths.size()));
        for (const QString& p : paths) {
            const std::filesystem::path fsPath(p.toStdString());
            const QString               fname = QString::fromStdString(fsPath.filename().string());
            mRows.push_back(SPreviewRow{p, fname, false, fname, false, false, {}});
        }
        mChangedCount = 0;
        mHasConflict  = false;
        mRegexError.clear();
        endResetModel();
        Q_EMIT previewUpdated();
    }

    void CBatchRenameModel::setItems(const QVariantList& items) {
        beginResetModel();
        mRows.clear();
        mRows.reserve(static_cast<std::size_t>(items.size()));
        for (const QVariant& v : items) {
            const QVariantMap map  = v.toMap();
            const QString     path = map.value(QStringLiteral("path")).toString();
            QString           name = map.value(QStringLiteral("name")).toString();
            if (name.isEmpty() && !path.isEmpty())
                name = QString::fromStdString(std::filesystem::path(path.toStdString()).filename().string());
            const bool isDir = map.value(QStringLiteral("is_dir")).toBool();
            mRows.push_back(SPreviewRow{path, name, isDir, name, false, false, {}});
        }
        mChangedCount = 0;
        mHasConflict  = false;
        mRegexError.clear();
        endResetModel();
        Q_EMIT previewUpdated();
    }

    void CBatchRenameModel::updatePreview(int mode, const QString& findText, const QString& replaceText, bool useRegex, bool matchCase, const QString& pattern, int startNumber,
                                          const QString& caseMode) {
        mRegexError.clear();
        QRegularExpression regex;
        if (mode == 0 && useRegex && !findText.isEmpty()) {
            const auto opts = matchCase ? QRegularExpression::NoPatternOption : QRegularExpression::CaseInsensitiveOption;
            regex           = QRegularExpression(findText, opts);
            if (!regex.isValid())
                mRegexError = regex.errorString();
        }

        std::unordered_map<std::string, int> counts;
        counts.reserve(mRows.size());

        for (std::size_t i = 0; i < mRows.size(); ++i) {
            SPreviewRow&     row   = mRows[i];
            const SNameParts parts = splitName(row.originalName, row.isDir);
            QString          out   = row.originalName;

            if (mode == 0) {
                if (!findText.isEmpty()) {
                    QString base = parts.base;
                    if (useRegex) {
                        if (regex.isValid())
                            base.replace(regex, replaceText);
                    } else {
                        base.replace(findText, replaceText, matchCase ? Qt::CaseSensitive : Qt::CaseInsensitive);
                    }
                    out = base + parts.ext;
                }
            } else if (mode == 1) {
                out = applyPattern(pattern, parts, startNumber + static_cast<int>(i));
            } else {
                QString base = parts.base;
                if (caseMode == QLatin1StringView("lower"))
                    base = base.toLower();
                else if (caseMode == QLatin1StringView("upper"))
                    base = base.toUpper();
                else
                    base = toTitleCase(base);
                out = base + parts.ext;
            }

            row.newName = out.trimmed();
            row.changed = (row.newName != row.originalName);
            row.errorText.clear();
            row.conflict = false;
            if (const auto valid = validateName(row.newName.toStdString()); !valid.has_value()) {
                row.conflict  = true;
                row.errorText = valid.error().toQString();
            }
            const std::filesystem::path parent = std::filesystem::path(row.originalPath.toStdString()).parent_path();
            ++counts[(parent / row.newName.toStdString()).string()];
        }

        mChangedCount = 0;
        mHasConflict  = !mRegexError.isEmpty();
        for (SPreviewRow& row : mRows) {
            const std::filesystem::path parent = std::filesystem::path(row.originalPath.toStdString()).parent_path();
            if (counts[(parent / row.newName.toStdString()).string()] > 1) {
                row.conflict = true;
                if (row.errorText.isEmpty())
                    row.errorText = QStringLiteral("Duplicate target name");
            }
            if (row.changed)
                ++mChangedCount;
            if (row.conflict)
                mHasConflict = true;
        }

        if (!mRows.empty())
            Q_EMIT dataChanged(index(0, 0), index(static_cast<int>(mRows.size()) - 1, 0));
        Q_EMIT previewUpdated();
    }

    QString CBatchRenameModel::pairsJson() const {
        QJsonArray arr;
        for (const SPreviewRow& row : mRows) {
            if (!row.changed || row.conflict)
                continue;
            QJsonObject obj;
            obj.insert(QStringLiteral("from"), row.originalPath);
            obj.insert(QStringLiteral("to"), row.newName);
            arr.append(obj);
        }
        return QString::fromUtf8(QJsonDocument(arr).toJson(QJsonDocument::Compact));
    }

} // namespace loaf
