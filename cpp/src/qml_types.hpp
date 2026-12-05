#pragma once

#include "core/loaf_core.hpp"
#include "desktop/native_bridge.hpp"
#include "fs/file_pane_model.hpp"
#include "graphics/qr_code_item.hpp"
#include "graphics/selection_overlay_item.hpp"
#include "graphics/throughput_graph_item.hpp"

#include "qqmlengine.h"
#include "qqmlintegration.h"

namespace loaf {

    struct SLoafCoreForeign {
        Q_GADGET
        QML_FOREIGN(CLoafCore)
        QML_NAMED_ELEMENT(LoafCore)
    };

    struct SLoafEngineForeign {
        Q_GADGET
        QML_FOREIGN(CFilePaneModel)
        QML_NAMED_ELEMENT(LoafEngine)
    };

    struct SNativeBridgeForeign {
        Q_GADGET
        QML_FOREIGN(CNativeBridge)
        QML_NAMED_ELEMENT(NativeBridge)
        QML_SINGLETON

      public:
        static CNativeBridge* create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
            return CNativeBridge::create(qmlEngine, jsEngine);
        }
    };

    struct SQrCodeItemForeign {
        Q_GADGET
        QML_FOREIGN(CQrCodeItem)
        QML_NAMED_ELEMENT(QrCodeView)
    };

    struct SSelectionOverlayItemForeign {
        Q_GADGET
        QML_FOREIGN(CSelectionOverlayItem)
        QML_NAMED_ELEMENT(SelectionOverlay)
    };

    struct SThroughputGraphItemForeign {
        Q_GADGET
        QML_FOREIGN(CThroughputGraphItem)
        QML_NAMED_ELEMENT(ThroughputGraph)
    };

} // namespace loaf
