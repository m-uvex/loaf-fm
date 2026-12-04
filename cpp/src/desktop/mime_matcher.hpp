#pragma once

#include "qlist.h"
#include "qmimedatabase.h"
#include "qmimetype.h"
#include "qstring.h"
#include "qstringlist.h"

namespace loaf {

    class CMimeFilterMatcher {
      public:
        explicit CMimeFilterMatcher(const QStringList& mimeTypes);

        [[nodiscard]] bool matches(const QString& fileName) const;

      private:
        QMimeDatabase    mMimeDb;
        QList<QMimeType> mAcceptedTypes;
    };

} // namespace loaf
