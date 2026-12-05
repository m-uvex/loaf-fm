#pragma once

#include "core/loaf_core.hpp"
#include "desktop/native_bridge.hpp"
#include "fs/file_pane_model.hpp"
#include "graphics/qr_code_item.hpp"
#include "graphics/selection_overlay_item.hpp"
#include "ui/batch_rename_model.hpp"
#include "ui/keymap_registry.hpp"
#include "ui/loaf_format.hpp"
#include "ui/theme_palette.hpp"

#include "qqmlengine.h"
#include "qqmlintegration.h"

namespace loaf {

    struct SLoafFormatForeign {
        Q_GADGET
        QML_FOREIGN(CLoafFormat)
        QML_NAMED_ELEMENT(LoafFormat)
        QML_SINGLETON

      public:
        static CLoafFormat* create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
            return CLoafFormat::create(qmlEngine, jsEngine);
        }
    };

    struct SKeymapRegistryForeign {
        Q_GADGET
        QML_FOREIGN(CKeymapRegistry)
        QML_NAMED_ELEMENT(KeymapRegistry)
        QML_SINGLETON

      public:
        static CKeymapRegistry* create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
            return CKeymapRegistry::create(qmlEngine, jsEngine);
        }
    };

    struct SThemePaletteForeign {
        Q_GADGET
        QML_FOREIGN(CThemePalette)
        QML_NAMED_ELEMENT(ThemePalette)
        QML_SINGLETON

      public:
        static CThemePalette* create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
            return CThemePalette::create(qmlEngine, jsEngine);
        }
    };

    struct SBatchRenameModelForeign {
        Q_GADGET
        QML_FOREIGN(CBatchRenameModel)
        QML_NAMED_ELEMENT(BatchRenameModel)
    };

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

} // namespace loaf
