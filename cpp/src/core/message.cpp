#include "message.hpp"

#include "reflection_util.hpp"

#include "qjsonarray.h"
#include "qjsondocument.h"

#include <cctype>
#include <meta>

namespace loaf {

    namespace {

        std::string identifierToWireKey(std::string_view ident) {
            std::string out;
            out.reserve(ident.size() + 4);
            bool seenFirstWord = false;
            for (std::size_t i = 0; i < ident.size(); ++i) {
                const unsigned char ch = static_cast<unsigned char>(ident[i]);
                if (std::isupper(ch) != 0) {
                    if (i > 0) {
                        if (!seenFirstWord) {
                            out.push_back('.');
                            seenFirstWord = true;
                        } else {
                            out.push_back('-');
                        }
                    }
                    out.push_back(static_cast<char>(std::tolower(ch)));
                } else {
                    out.push_back(static_cast<char>(ch));
                }
            }
            return out;
        }

    } // namespace

    std::string messageKeyToString(EMessageKey key) {
        return identifierToWireKey(enumToString(key));
    }

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wshadow"
    std::vector<std::string> allMessageKeyStrings() {
        std::vector<std::string> out;
        template for (constexpr auto enumerator : std::define_static_array(std::meta::enumerators_of(^^EMessageKey))) {
            out.push_back(identifierToWireKey(std::meta::identifier_of(enumerator)));
        }
        return out;
    }
#pragma GCC diagnostic pop

    SMessage SMessage::key(EMessageKey key) {
        SMessage msg;
        msg.keyId = key;
        return msg;
    }

    SMessage SMessage::raw(std::string text) {
        SMessage msg;
        msg.isRaw   = true;
        msg.rawText = std::move(text);
        return msg;
    }

    SMessage SMessage::list(std::vector<SMessage> items) {
        SMessage msg = SMessage::key(EMessageKey::ListJoin);
        for (auto& item : items)
            msg.nested(std::move(item));
        return msg;
    }

    SMessage&& SMessage::text(std::string value) && {
        if (!isRaw)
            args.emplace_back(std::move(value));
        return std::move(*this);
    }

    SMessage&& SMessage::count(std::size_t value) && {
        if (!isRaw)
            args.emplace_back(value);
        return std::move(*this);
    }

    SMessage&& SMessage::nested(SMessage value) && {
        if (!isRaw)
            args.emplace_back(std::make_shared<SMessage>(std::move(value)));
        return std::move(*this);
    }

    SMessage& SMessage::text(std::string value) & {
        if (!isRaw)
            args.emplace_back(std::move(value));
        return *this;
    }

    SMessage& SMessage::count(std::size_t value) & {
        if (!isRaw)
            args.emplace_back(value);
        return *this;
    }

    SMessage& SMessage::nested(SMessage value) & {
        if (!isRaw)
            args.emplace_back(std::make_shared<SMessage>(std::move(value)));
        return *this;
    }

    QJsonObject SMessage::toJsonObject() const {
        QJsonObject obj;
        if (isRaw) {
            obj.insert(QStringLiteral("raw"), QString::fromStdString(rawText));
            obj.insert(QStringLiteral("v"), static_cast<int>(version));
            return obj;
        }

        if (!args.empty()) {
            QJsonArray arr;
            for (const auto& arg : args) {
                if (const auto* str = std::get_if<std::string>(&arg))
                    arr.append(QString::fromStdString(*str));
                else if (const auto* cnt = std::get_if<std::size_t>(&arg))
                    arr.append(QString::number(static_cast<qulonglong>(*cnt)));
                else if (const auto* sub = std::get_if<std::shared_ptr<SMessage>>(&arg))
                    arr.append((*sub)->toJsonObject());
            }
            obj.insert(QStringLiteral("args"), arr);
        }
        obj.insert(QStringLiteral("key"), QString::fromStdString(messageKeyToString(keyId)));
        obj.insert(QStringLiteral("v"), static_cast<int>(version));
        return obj;
    }

    std::string SMessage::toJsonString() const {
        return QJsonDocument(toJsonObject()).toJson(QJsonDocument::Compact).toStdString();
    }

    QString SMessage::toQString() const {
        return QString::fromUtf8(QJsonDocument(toJsonObject()).toJson(QJsonDocument::Compact));
    }

} // namespace loaf
