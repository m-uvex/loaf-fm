#include "mime_matcher.hpp"

namespace loaf {

    CMimeFilterMatcher::CMimeFilterMatcher(const QStringList& mimeTypes) {
        for (const QString& name : mimeTypes) {
            const QMimeType mt = mMimeDb.mimeTypeForName(name.trimmed());
            if (mt.isValid())
                mAcceptedTypes.append(mt);
        }
    }

    bool CMimeFilterMatcher::matches(const QString& fileName) const {
        if (mAcceptedTypes.isEmpty())
            return false;
        const QMimeType detected = mMimeDb.mimeTypeForFile(fileName, QMimeDatabase::MatchExtension);
        if (!detected.isValid())
            return false;
        for (const QMimeType& target : mAcceptedTypes) {
            if (detected.inherits(target.name()))
                return true;
        }
        return false;
    }

} // namespace loaf
