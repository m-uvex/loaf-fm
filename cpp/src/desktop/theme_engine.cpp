#include "theme_engine.hpp"

#include "../core/util.hpp"

#include "qdbusconnection.h"
#include "qdbusextratypes.h"
#include "qdbusmessage.h"
#include "qjsonarray.h"
#include "qjsondocument.h"
#include "qjsonobject.h"

#include <algorithm>
#include <array>
#include <charconv>
#include <cmath>
#include <format>
#include <fstream>
#include <sstream>
#include <utility>
#include <vector>

namespace loaf {

    namespace {

        struct SHsl {
            float h = 0.0F;
            float s = 0.0F;
            float l = 0.0F;
        };

        std::string_view trimView(std::string_view s) {
            while (!s.empty() && std::isspace(static_cast<unsigned char>(s.front())) != 0)
                s.remove_prefix(1);
            while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back())) != 0)
                s.remove_suffix(1);
            return s;
        }

        std::string toLowerAscii(std::string_view s) {
            std::string out(s);
            for (char& ch : out)
                ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            return out;
        }

        std::optional<std::string> readTextFile(const std::filesystem::path& path) {
            std::ifstream in(path, std::ios::binary);
            if (!in)
                return std::nullopt;
            std::ostringstream ss;
            ss << in.rdbuf();
            return ss.str();
        }

        std::optional<std::string> runToolStdout(std::string_view program, const QStringList& args) {
            const auto bin = which(program);
            if (!bin.has_value())
                return std::nullopt;
            const auto res = runCapture(QString::fromStdString(bin->string()), args);
            if (!res.ok)
                return std::nullopt;
            return std::string(trimView(res.stdoutText));
        }

        SHsl rgbToHsl(SRgb rgb) {
            const float rf   = static_cast<float>(rgb.r) / 255.0F;
            const float gf   = static_cast<float>(rgb.g) / 255.0F;
            const float bf   = static_cast<float>(rgb.b) / 255.0F;
            const float maxV = std::max({rf, gf, bf});
            const float minV = std::min({rf, gf, bf});
            const float d    = maxV - minV;
            const float l    = (maxV + minV) / 2.0F;
            if (std::abs(d) < 1e-4F)
                return {0.0F, 0.0F, l};

            const float s = (l > 0.5F) ? (d / (2.0F - maxV - minV)) : (d / (maxV + minV));
            float       h = 0.0F;
            if (std::abs(maxV - rf) < 1e-4F)
                h = (gf - bf) / d + (gf < bf ? 6.0F : 0.0F);
            else if (std::abs(maxV - gf) < 1e-4F)
                h = (bf - rf) / d + 2.0F;
            else
                h = (rf - gf) / d + 4.0F;
            h *= 60.0F;
            return {h, s, l};
        }

        float hueToRgb(float p, float q, float t) {
            if (t < 0.0F)
                t += 1.0F;
            if (t > 1.0F)
                t -= 1.0F;
            if (t < 1.0F / 6.0F)
                return p + (q - p) * 6.0F * t;
            if (t < 1.0F / 2.0F)
                return q;
            if (t < 2.0F / 3.0F)
                return p + (q - p) * (2.0F / 3.0F - t) * 6.0F;
            return p;
        }

        SRgb hslToRgb(SHsl hsl) {
            const float lClamped = std::clamp(hsl.l, 0.0F, 1.0F);
            if (hsl.s <= 1e-4F) {
                const auto val = static_cast<std::uint8_t>(std::lround(lClamped * 255.0F));
                return {val, val, val};
            }
            const float q     = (lClamped < 0.5F) ? (lClamped * (1.0F + hsl.s)) : (lClamped + hsl.s - lClamped * hsl.s);
            const float p     = 2.0F * lClamped - q;
            float       hWrap = std::fmod(hsl.h, 360.0F);
            if (hWrap < 0.0F)
                hWrap += 360.0F;
            const float hNorm = hWrap / 360.0F;
            const auto  r     = static_cast<std::uint8_t>(std::lround(std::clamp(hueToRgb(p, q, hNorm + 1.0F / 3.0F), 0.0F, 1.0F) * 255.0F));
            const auto  g     = static_cast<std::uint8_t>(std::lround(std::clamp(hueToRgb(p, q, hNorm), 0.0F, 1.0F) * 255.0F));
            const auto  b     = static_cast<std::uint8_t>(std::lround(std::clamp(hueToRgb(p, q, hNorm - 1.0F / 3.0F), 0.0F, 1.0F) * 255.0F));
            return {r, g, b};
        }

        float channelLum(std::uint8_t c) {
            const float v = static_cast<float>(c) / 255.0F;
            if (v <= 0.04045F)
                return v / 12.92F;
            return std::pow((v + 0.055F) / 1.055F, 2.4F);
        }

        std::string toCamelCase(std::string_view snake) {
            std::string out;
            out.reserve(snake.size());
            bool upper = false;
            for (const char ch : snake) {
                if (ch == '_') {
                    upper = true;
                    continue;
                }
                out.push_back(upper ? static_cast<char>(std::toupper(static_cast<unsigned char>(ch))) : ch);
                upper = false;
            }
            return out;
        }

        std::optional<std::string> jsonColor(const QJsonObject& obj, std::string_view snakeKey) {
            auto tryKey = [&](const QString& k) -> std::optional<std::string> {
                const QJsonValue v = obj.value(k);
                if (!v.isString())
                    return std::nullopt;
                const std::string raw = v.toString().trimmed().toStdString();
                if (const auto rgb = CThemeEngine::parseHex(raw); rgb.has_value())
                    return CThemeEngine::toHex(*rgb);
                return std::nullopt;
            };
            if (auto s = tryKey(QString::fromUtf8(snakeKey.data(), static_cast<qsizetype>(snakeKey.size()))))
                return s;
            const std::string camel = toCamelCase(snakeKey);
            if (camel != snakeKey) {
                if (auto s = tryKey(QString::fromStdString(camel)))
                    return s;
            }
            return std::nullopt;
        }

        std::optional<bool> darkFromGsettings() {
            const auto out = runToolStdout("gsettings", {QStringLiteral("get"), QStringLiteral("org.gnome.desktop.interface"), QStringLiteral("color-scheme")});
            if (!out.has_value())
                return std::nullopt;
            const std::string low = toLowerAscii(*out);
            if (low.find("prefer-dark") != std::string::npos)
                return true;
            if (low.find("prefer-light") != std::string::npos)
                return false;
            return std::nullopt;
        }

        std::optional<bool> darkFromPortal() {
            QDBusConnection bus = QDBusConnection::sessionBus();
            if (!bus.isConnected())
                return std::nullopt;
            QDBusMessage call = QDBusMessage::createMethodCall(QStringLiteral("org.freedesktop.portal.Desktop"), QStringLiteral("/org/freedesktop/portal/desktop"),
                                                               QStringLiteral("org.freedesktop.portal.Settings"), QStringLiteral("Read"));
            call << QStringLiteral("org.freedesktop.appearance") << QStringLiteral("color-scheme");
            const QDBusMessage reply = bus.call(call, QDBus::Block, 500);
            if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty())
                return std::nullopt;

            QVariant outer = reply.arguments().constFirst();
            if (outer.canConvert<QDBusVariant>())
                outer = outer.value<QDBusVariant>().variant();
            if (outer.canConvert<QDBusVariant>())
                outer = outer.value<QDBusVariant>().variant();
            bool       ok  = false;
            const uint val = outer.toUInt(&ok);
            if (!ok)
                return std::nullopt;
            if (val == 1U)
                return true;
            if (val == 2U)
                return false;
            return std::nullopt;
        }

        std::optional<bool> darkFromGtkSettings() {
            const std::vector<std::filesystem::path> candidates = {
                configHome() / "gtk-3.0/settings.ini",
                configHome() / "gtk-4.0/settings.ini",
                homeDir() / ".config/gtk-3.0/settings.ini",
                homeDir() / ".config/gtk-4.0/settings.ini",
            };
            for (const auto& candidate : candidates) {
                const auto content = readTextFile(candidate);
                if (!content.has_value())
                    continue;
                std::istringstream iss(*content);
                std::string        line;
                while (std::getline(iss, line)) {
                    const std::string_view trimmed = trimView(line);
                    const std::size_t      eq      = trimmed.find('=');
                    if (eq == std::string_view::npos)
                        continue;
                    if (trimView(trimmed.substr(0, eq)) != "gtk-application-prefer-dark-theme")
                        continue;
                    const std::string val = toLowerAscii(trimView(trimmed.substr(eq + 1)));
                    if (val == "1" || val == "true" || val == "yes" || val == "on")
                        return true;
                    if (val == "0" || val == "false" || val == "no" || val == "off")
                        return false;
                }
            }
            return std::nullopt;
        }

    } // namespace

    bool CThemeEngine::detectSystemDarkMode() {
        if (const auto dark = darkFromGsettings(); dark.has_value())
            return *dark;
        if (const auto dark = darkFromPortal(); dark.has_value())
            return *dark;
        if (const auto dark = darkFromGtkSettings(); dark.has_value())
            return *dark;
        return true;
    }

    std::string CThemeEngine::readSystemHostname() {
        if (const auto s = readTextFile("/proc/sys/kernel/hostname"); s.has_value()) {
            const std::string_view trimmed = trimView(*s);
            if (!trimmed.empty())
                return std::string(trimmed);
        }
        return "PC";
    }

    std::string CThemeEngine::detectDeviceType() {
        if (const auto chassis = readTextFile("/sys/class/dmi/id/chassis_type"); chassis.has_value()) {
            const std::string_view t = trimView(*chassis);
            if (t == "8" || t == "9" || t == "10" || t == "11" || t == "14" || t == "30" || t == "31" || t == "32")
                return "laptop";
        }
        std::error_code ec;
        if (std::filesystem::exists("/sys/class/power_supply/BAT0", ec) || std::filesystem::exists("/sys/class/power_supply/BAT1", ec))
            return "laptop";
        return "desktop";
    }

    std::optional<SRgb> CThemeEngine::parseHex(std::string_view hex) {
        hex = trimView(hex);
        if (!hex.empty() && hex.front() == '#')
            hex.remove_prefix(1);

        auto parseByte = [](std::string_view sv) -> std::optional<std::uint8_t> {
            unsigned int val = 0;
            const auto   res = std::from_chars(sv.data(), sv.data() + sv.size(), val, 16);
            if (res.ec != std::errc{} || res.ptr != sv.data() + sv.size() || val > 255U)
                return std::nullopt;
            return static_cast<std::uint8_t>(val);
        };

        if (hex.size() == 3) {
            const auto r = parseByte(hex.substr(0, 1));
            const auto g = parseByte(hex.substr(1, 1));
            const auto b = parseByte(hex.substr(2, 1));
            if (!r || !g || !b)
                return std::nullopt;
            return SRgb{static_cast<std::uint8_t>(*r * 17U), static_cast<std::uint8_t>(*g * 17U), static_cast<std::uint8_t>(*b * 17U)};
        }
        if (hex.size() == 6) {
            const auto r = parseByte(hex.substr(0, 2));
            const auto g = parseByte(hex.substr(2, 2));
            const auto b = parseByte(hex.substr(4, 2));
            if (!r || !g || !b)
                return std::nullopt;
            return SRgb{*r, *g, *b};
        }
        return std::nullopt;
    }

    std::string CThemeEngine::toHex(SRgb rgb) {
        return std::format("#{:02x}{:02x}{:02x}", rgb.r, rgb.g, rgb.b);
    }

    float CThemeEngine::relativeLuminance(SRgb rgb) {
        return 0.2126F * channelLum(rgb.r) + 0.7152F * channelLum(rgb.g) + 0.0722F * channelLum(rgb.b);
    }

    float CThemeEngine::contrastRatio(SRgb c1, SRgb c2) {
        const float l1     = relativeLuminance(c1);
        const float l2     = relativeLuminance(c2);
        const float bright = std::max(l1, l2);
        const float dark   = std::min(l1, l2);
        return (bright + 0.05F) / (dark + 0.05F);
    }

    std::string CThemeEngine::ensureContrast(std::string_view textHex, std::string_view bgHex, float minContrast, bool preferLight) {
        const auto bgRgb   = parseHex(bgHex);
        const auto textRgb = parseHex(textHex);
        if (!bgRgb || !textRgb)
            return std::string(textHex);
        if (contrastRatio(*textRgb, *bgRgb) >= minContrast)
            return std::string(textHex);

        const auto [h, s, lUnused] = rgbToHsl(*textRgb);
        (void)lUnused;
        for (int i = 1; i < 25; ++i) {
            const float candidateL = preferLight ? std::clamp(0.5F + static_cast<float>(i) * 0.02F, 0.04F, 0.98F) : std::clamp(0.5F - static_cast<float>(i) * 0.02F, 0.04F, 0.98F);
            const SRgb  candidateRgb = hslToRgb({h, s * 0.7F, candidateL});
            if (contrastRatio(candidateRgb, *bgRgb) >= minContrast)
                return toHex(candidateRgb);
        }
        const float fallbackL = preferLight ? 0.96F : 0.08F;
        return toHex(hslToRgb({h, s * 0.5F, fallbackL}));
    }

    std::filesystem::path CThemeEngine::colorsFilePath() {
        return configHome() / "loaf" / "colors.json";
    }

    std::string CThemeEngine::normalizeWallpaperColors(std::string_view content) {
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray(content.data(), static_cast<qsizetype>(content.size())));
        if (!doc.isObject() || doc.object().isEmpty())
            return "{}";
        const QJsonObject val = doc.object();

        const QJsonObject colorsObj = val.contains(QStringLiteral("colors")) ? val.value(QStringLiteral("colors")).toObject() : val.value(QStringLiteral("colours")).toObject();
        const QJsonObject darkObj   = val.contains(QStringLiteral("dark")) ? val.value(QStringLiteral("dark")).toObject() : colorsObj.value(QStringLiteral("dark")).toObject();
        const QJsonObject lightObj  = val.contains(QStringLiteral("light")) ? val.value(QStringLiteral("light")).toObject() : colorsObj.value(QStringLiteral("light")).toObject();

        auto              pick = [](std::initializer_list<std::optional<std::string>> opts, std::string fallback) -> std::string {
            for (const auto& opt : opts) {
                if (opt.has_value())
                    return *opt;
            }
            return fallback;
        };

        const std::string rawPrimary = pick(
            {
                jsonColor(val, "primary"),
                jsonColor(darkObj, "primary"),
                jsonColor(lightObj, "primary"),
                jsonColor(colorsObj, "primary"),
            },
            "#cfc6ab");

        const std::string rawBg = pick(
            {
                jsonColor(val, "background"),
                jsonColor(darkObj, "background"),
                jsonColor(colorsObj, "background"),
            },
            "#141311");

        const SRgb  primaryRgb = parseHex(rawPrimary).value_or(SRgb{207, 198, 171});
        const SHsl  pHsl       = rgbToHsl(primaryRgb);
        const SRgb  bgRgb      = parseHex(rawBg).value_or(SRgb{20, 19, 17});
        const SHsl  bgHsl      = rgbToHsl(bgRgb);
        const float tintH      = (bgHsl.s > 0.05F) ? bgHsl.h : pHsl.h;
        const float tintS      = std::clamp(bgHsl.s, 0.04F, 0.25F);
        const bool  srcLight   = darkObj.isEmpty() && relativeLuminance(bgRgb) > 0.40F;

        auto        darkToken = [&](std::string_view k, std::string fallback) -> std::string {
            if (srcLight)
                return pick({jsonColor(darkObj, k)}, std::move(fallback));
            return pick({jsonColor(darkObj, k), jsonColor(val, k), jsonColor(colorsObj, k)}, std::move(fallback));
        };
        auto lightToken = [&](std::string_view k, std::string fallback) -> std::string {
            if (srcLight)
                return pick({jsonColor(lightObj, k), jsonColor(val, k), jsonColor(colorsObj, k)}, std::move(fallback));
            return pick({jsonColor(lightObj, k)}, std::move(fallback));
        };

        const std::string darkBg =
            srcLight ? pick({jsonColor(darkObj, "background"), jsonColor(val, "inverse_surface")}, toHex(hslToRgb({tintH, tintS * 0.8F, 0.07F}))) : darkToken("background", rawBg);
        const std::string darkSurfLowest = darkToken("surface_container_lowest", toHex(hslToRgb({tintH, srcLight ? tintS * 0.8F : tintS, 0.04F})));
        const std::string darkSurfLow    = darkToken("surface_container_low", toHex(hslToRgb({tintH, srcLight ? tintS * 0.8F : tintS, 0.09F})));
        const std::string darkSurf = srcLight ? pick({jsonColor(darkObj, "surface_container"), jsonColor(val, "inverse_surface")}, toHex(hslToRgb({tintH, tintS * 0.8F, 0.13F}))) :
                                                darkToken("surface_container", toHex(hslToRgb({tintH, tintS, 0.13F})));
        const std::string darkSurfHigh    = darkToken("surface_container_high", toHex(hslToRgb({tintH, srcLight ? tintS * 0.8F : tintS, 0.17F})));
        const std::string darkSurfHighest = darkToken("surface_container_highest", toHex(hslToRgb({tintH, srcLight ? tintS * 0.8F : tintS, 0.22F})));
        const std::string darkPrimary     = srcLight ?
                pick({jsonColor(darkObj, "primary"), jsonColor(val, "inverse_primary")}, toHex(hslToRgb({pHsl.h, std::max(pHsl.s, 0.4F), 0.76F}))) :
                darkToken("primary", rawPrimary);
        const std::string darkOnPrimary   = darkToken("on_primary", toHex(hslToRgb({pHsl.h, pHsl.s * 0.7F, 0.14F})));
        const std::string darkContainer   = darkToken("primary_container", toHex(hslToRgb({pHsl.h, pHsl.s * 0.6F, 0.28F})));
        const std::string darkOnContainer = darkToken("on_primary_container", toHex(hslToRgb({pHsl.h, pHsl.s * 0.5F, 0.92F})));
        const std::string darkSecCont     = darkToken("secondary_container", toHex(hslToRgb({std::fmod(pHsl.h + 25.0F, 360.0F), std::max(pHsl.s * 0.5F, 0.12F), 0.24F})));
        const std::string darkOnSecCont   = darkToken("on_secondary_container", toHex(hslToRgb({std::fmod(pHsl.h + 25.0F, 360.0F), std::max(pHsl.s * 0.4F, 0.10F), 0.90F})));
        const std::string darkTertCont    = darkToken("tertiary_container", toHex(hslToRgb({std::fmod(pHsl.h + 50.0F, 360.0F), std::max(pHsl.s * 0.4F, 0.10F), 0.22F})));
        const std::string rawDarkText     = srcLight ? pick({jsonColor(darkObj, "on_surface"), jsonColor(val, "inverse_on_surface")}, "#e6e2dd") :
                                                       darkToken("on_surface", pick({jsonColor(val, "foreground"), jsonColor(colorsObj, "foreground")}, "#e6e2dd"));
        const std::string rawDarkMuted    = darkToken("on_surface_variant", toHex(hslToRgb({tintH, 0.12F, 0.72F})));
        const std::string darkText        = ensureContrast(rawDarkText, darkSurf, 9.0F, true);
        const std::string darkMuted       = ensureContrast(rawDarkMuted, darkSurf, 4.5F, true);
        const std::string darkOutline     = darkToken("outline", toHex(hslToRgb({tintH, 0.10F, 0.56F})));
        const std::string darkOutlineVar  = darkToken("outline_variant", toHex(hslToRgb({tintH, 0.15F, 0.28F})));

        const std::string lightBg          = lightToken("background", toHex(hslToRgb({tintH, tintS * 0.6F, 0.98F})));
        const std::string lightSurfLowest  = lightToken("surface_container_lowest", "#ffffff");
        const std::string lightSurfLow     = lightToken("surface_container_low", toHex(hslToRgb({tintH, tintS * 0.6F, 0.96F})));
        const std::string lightSurf        = lightToken("surface_container", toHex(hslToRgb({tintH, tintS * 0.6F, 0.93F})));
        const std::string lightSurfHigh    = lightToken("surface_container_high", toHex(hslToRgb({tintH, tintS * 0.6F, 0.89F})));
        const std::string lightSurfHighest = lightToken("surface_container_highest", toHex(hslToRgb({tintH, tintS * 0.6F, 0.85F})));
        const std::string lightPrimary =
            srcLight ? rawPrimary : pick({jsonColor(lightObj, "primary"), jsonColor(val, "inverse_primary")}, toHex(hslToRgb({pHsl.h, std::max(pHsl.s, 0.65F), 0.38F})));
        const std::string lightOnPrimary   = lightToken("on_primary", "#ffffff");
        const std::string lightContainer   = lightToken("primary_container", toHex(hslToRgb({pHsl.h, std::max(pHsl.s * 0.55F, 0.15F), 0.88F})));
        const std::string lightOnContainer = lightToken("on_primary_container", toHex(hslToRgb({pHsl.h, std::max(pHsl.s * 0.75F, 0.30F), 0.14F})));
        const std::string lightSecCont     = lightToken("secondary_container", toHex(hslToRgb({std::fmod(pHsl.h + 25.0F, 360.0F), std::max(pHsl.s * 0.45F, 0.12F), 0.87F})));
        const std::string lightOnSecCont   = lightToken("on_secondary_container", toHex(hslToRgb({std::fmod(pHsl.h + 25.0F, 360.0F), std::max(pHsl.s * 0.70F, 0.25F), 0.15F})));
        const std::string lightTertCont    = lightToken("tertiary_container", toHex(hslToRgb({std::fmod(pHsl.h + 50.0F, 360.0F), std::max(pHsl.s * 0.35F, 0.10F), 0.88F})));
        const std::string rawLightText     = lightToken("on_surface", srcLight ? "#1d1b19" : toHex(hslToRgb({tintH, 0.12F, 0.12F})));
        const std::string rawLightMuted    = lightToken("on_surface_variant", toHex(hslToRgb({tintH, 0.15F, 0.36F})));
        const std::string lightText        = ensureContrast(rawLightText, lightSurf, 9.0F, false);
        const std::string lightMuted       = ensureContrast(rawLightMuted, lightSurf, 4.5F, false);
        const std::string lightOutline     = lightToken("outline", toHex(hslToRgb({tintH, 0.12F, 0.48F})));
        const std::string lightOutlineVar  = lightToken("outline_variant", toHex(hslToRgb({tintH, 0.15F, 0.78F})));

        auto makeMap = [](const std::string& bg, const std::string& lowest, const std::string& low, const std::string& surf, const std::string& high, const std::string& highest,
                          const std::string& prim, const std::string& onPrim, const std::string& cont, const std::string& onCont, const std::string& sec, const std::string& onSec,
                          const std::string& tert, const std::string& text, const std::string& muted, const std::string& outline, const std::string& outlineVar) -> QJsonObject {
            QJsonObject m;
            m.insert(QStringLiteral("background"), QString::fromStdString(bg));
            m.insert(QStringLiteral("surface_container_lowest"), QString::fromStdString(lowest));
            m.insert(QStringLiteral("surface_container_low"), QString::fromStdString(low));
            m.insert(QStringLiteral("surface_container"), QString::fromStdString(surf));
            m.insert(QStringLiteral("surface_container_high"), QString::fromStdString(high));
            m.insert(QStringLiteral("surface_container_highest"), QString::fromStdString(highest));
            m.insert(QStringLiteral("primary"), QString::fromStdString(prim));
            m.insert(QStringLiteral("on_primary"), QString::fromStdString(onPrim));
            m.insert(QStringLiteral("primary_container"), QString::fromStdString(cont));
            m.insert(QStringLiteral("on_primary_container"), QString::fromStdString(onCont));
            m.insert(QStringLiteral("secondary_container"), QString::fromStdString(sec));
            m.insert(QStringLiteral("on_secondary_container"), QString::fromStdString(onSec));
            m.insert(QStringLiteral("tertiary_container"), QString::fromStdString(tert));
            m.insert(QStringLiteral("on_surface"), QString::fromStdString(text));
            m.insert(QStringLiteral("on_surface_variant"), QString::fromStdString(muted));
            m.insert(QStringLiteral("outline"), QString::fromStdString(outline));
            m.insert(QStringLiteral("outline_variant"), QString::fromStdString(outlineVar));
            return m;
        };

        const QJsonObject darkMap  = makeMap(darkBg, darkSurfLowest, darkSurfLow, darkSurf, darkSurfHigh, darkSurfHighest, darkPrimary, darkOnPrimary, darkContainer,
                                             darkOnContainer, darkSecCont, darkOnSecCont, darkTertCont, darkText, darkMuted, darkOutline, darkOutlineVar);
        const QJsonObject lightMap = makeMap(lightBg, lightSurfLowest, lightSurfLow, lightSurf, lightSurfHigh, lightSurfHighest, lightPrimary, lightOnPrimary, lightContainer,
                                             lightOnContainer, lightSecCont, lightOnSecCont, lightTertCont, lightText, lightMuted, lightOutline, lightOutlineVar);

        QJsonObject       out = darkMap;
        out.insert(QStringLiteral("dark"), darkMap);
        out.insert(QStringLiteral("light"), lightMap);
        return QJsonDocument(out).toJson(QJsonDocument::Compact).toStdString();
    }

    std::string CThemeEngine::readWallpaperColorsFrom(const std::filesystem::path& path) {
        const auto raw = readTextFile(path);
        if (!raw.has_value())
            return "{}";
        return normalizeWallpaperColors(*raw);
    }

    std::string CThemeEngine::readWallpaperColors() {
        return readWallpaperColorsFrom(colorsFilePath());
    }

    std::string CThemeEngine::wallpaperColorSourcesJson() {
        return "[]";
    }

} // namespace loaf
