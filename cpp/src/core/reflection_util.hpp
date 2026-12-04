#pragma once

#include <meta>
#include <optional>
#include <string_view>

namespace loaf {

    // Isolated from moc headers: GCC 16 expands `template for` iterations in one scope,
    // which triggers -Wshadow on the loop variable.
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wshadow"

    template <typename EnumType>
        requires std::is_enum_v<EnumType>
    [[nodiscard]] constexpr std::string_view enumToString(EnumType value) {
        template for (constexpr auto enumerator : std::define_static_array(std::meta::enumerators_of(^^EnumType))) {
            if (std::meta::extract<EnumType>(enumerator) == value)
                return std::meta::identifier_of(enumerator);
        }
        return {};
    }

    template <typename EnumType>
        requires std::is_enum_v<EnumType>
    [[nodiscard]] constexpr std::optional<EnumType> enumFromString(std::string_view name) {
        template for (constexpr auto enumerator : std::define_static_array(std::meta::enumerators_of(^^EnumType))) {
            if (std::meta::identifier_of(enumerator) == name)
                return std::meta::extract<EnumType>(enumerator);
        }
        return std::nullopt;
    }

#pragma GCC diagnostic pop

} // namespace loaf
