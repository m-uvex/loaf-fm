pragma Singleton

import QtQuick

QtObject {
    function matches(query, keywords) {
        var q = String(query || "").trim().toLowerCase();
        if (q.length === 0)
            return true;
        var hay = String(keywords || "").toLowerCase();
        var terms = q.split(/\s+/);
        for (var i = 0; i < terms.length; ++i) {
            if (terms[i].length > 0 && hay.indexOf(terms[i]) === -1)
                return false;
        }
        return true;
    }
}
