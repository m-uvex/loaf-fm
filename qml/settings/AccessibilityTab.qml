import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Components

ColumnLayout {
    id: root

    property string searchQuery: ""

    function matches(keywords) {
        return SettingsSearch.matches(searchQuery, keywords);
    }

    readonly property bool matchHighContrast: matches("high contrast contrast visibility accessibility wcag theme legibility")
    readonly property bool matchTooltips: matches("tooltips tooltip hover hint label help discoverability")
    readonly property bool matchMotion: matches("reduce motion animations transitions springs accessibility")
    readonly property bool matchShapes: matches("decorative background shapes blobs ambient bubbles")
    readonly property bool matchLowPower: matches("performance low power mode battery old slow computer gpu")

    readonly property int matchCount: (searchQuery && searchQuery.trim().length > 0) ? ((matchHighContrast ? 1 : 0) + (matchTooltips ? 1 : 0) + (matchMotion ? 1 : 0) + (matchShapes ? 1 : 0) + (matchLowPower ? 1 : 0)) : 0

    Layout.fillWidth: true
    spacing: 16

    // Vision
    SettingCard {
        visible: root.matchHighContrast || root.matchTooltips
        title: qsTr("Vision")
        subtitle: qsTr("Contrast and hover labels")
        icon: "eye"

        SettingRow {
            visible: root.matchHighContrast
            icon: "circle-half"
            title: qsTr("High contrast")

            LoafSwitch {
                checked: theme.highContrast
                onToggled: function (c) {
                    theme.highContrast = c;
                }
            }
        }

        SettingDivider {
            visible: root.matchHighContrast && root.matchTooltips
        }

        SettingRow {
            visible: root.matchTooltips
            icon: "chat-teardrop-text"
            title: qsTr("Show tooltips")
            subtitle: qsTr("On icon-only buttons")

            LoafSwitch {
                checked: theme.showTooltips
                onToggled: function (c) {
                    theme.showTooltips = c;
                }
            }
        }
    }

    // Motion
    SettingCard {
        visible: root.matchMotion || root.matchShapes
        title: qsTr("Motion")
        subtitle: qsTr("Animations and moving background effects")
        icon: "sparkle"

        SettingRow {
            visible: root.matchMotion
            icon: "sparkle"
            title: qsTr("Reduce motion")

            LoafSwitch {
                checked: theme.reduceMotionSetting
                onToggled: function (c) {
                    theme.reduceMotionSetting = c;
                }
            }
        }

        SettingDivider {
            visible: root.matchMotion && root.matchShapes
        }

        SettingRow {
            visible: root.matchShapes
            icon: "shapes"
            title: qsTr("Background decorative shapes")

            LoafSwitch {
                checked: theme.showBackgroundShapes
                onToggled: function (c) {
                    theme.showBackgroundShapes = c;
                }
            }
        }
    }

    // Performance
    SettingCard {
        visible: root.matchLowPower
        title: qsTr("Performance")
        subtitle: qsTr("Trade visual effects for speed on older hardware")
        icon: "lightning"

        SettingRow {
            visible: root.matchLowPower
            icon: "battery-charging"
            title: qsTr("Low-power mode")
            subtitle: (theme.softwareRendering || (typeof core !== "undefined" && core && core.low_end_hardware)) ? qsTr("Low-end hardware detected (software rendering or constrained resources). Auto keeps performance mode active.") : qsTr("Disables background effects, blur masks, and complex transitions for older machines and battery savings")

            LoafSegmented {
                segmentWidth: (typeof settingsView !== "undefined" ? settingsView.segmentWidth : 92)
                options: [
                    //: Short label for Auto in low-power segment control. Must stay short.
                    {
                        value: "auto",
                        label: qsTr("Auto"),
                        shortLabel: qsTr("A"),
                        icon: "gauge"
                    },
                    //: Short label for On in low-power segment control. Must stay short.
                    {
                        value: "on",
                        label: qsTr("On"),
                        shortLabel: qsTr("On"),
                        icon: "toggle-right"
                    },
                    //: Short label for Off in low-power segment control. Must stay short.
                    {
                        value: "off",
                        label: qsTr("Off"),
                        shortLabel: qsTr("Off"),
                        icon: "toggle-left"
                    }
                ]
                value: theme.lowPowerSetting
                onSelected: function (v) {
                    theme.lowPowerSetting = v;
                }
            }
        }
    }
}
