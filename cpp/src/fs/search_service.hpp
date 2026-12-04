#pragma once

#include "directory_scanner.hpp"

#include <cstddef>
#include <filesystem>
#include <functional>
#include <string>
#include <vector>

namespace loaf {

    struct SSearchQuery {
        std::string           text;
        std::filesystem::path root;
        bool                  showHidden = false;
        bool                  contents   = false;
        std::size_t           maxResults = 1000;
    };

    class CSearchService {
      public:
        [[nodiscard]] static std::size_t run(const SSearchQuery& query, std::function_ref<bool()> cancelled, std::function_ref<void(std::vector<SFileEntry>)> onBatch);
    };

} // namespace loaf
