#pragma once

#include <atomic>
#include <string>
#include <string_view>

#include <windows.h>
#include <winrt/base.h>

namespace VeloxRemote::Localize
{
    enum class LanguageMode : uint8_t
    {
        System = 0,
        ZhHans = 1,
        English = 2,
    };

    namespace detail
    {
        inline std::atomic<uint8_t>& ModeStorage() noexcept
        {
            static std::atomic<uint8_t> mode{ static_cast<uint8_t>(LanguageMode::System) };
            return mode;
        }

        inline bool DetectSystemChinese() noexcept
        {
            wchar_t localeName[LOCALE_NAME_MAX_LENGTH]{};
            if (GetUserDefaultLocaleName(localeName, LOCALE_NAME_MAX_LENGTH) > 0)
            {
                std::wstring_view loc(localeName);
                if (loc.size() >= 2 &&
                    (loc[0] == L'z' || loc[0] == L'Z') &&
                    (loc[1] == L'h' || loc[1] == L'H'))
                {
                    return true;
                }
                return false;
            }
            LANGID const lang = GetUserDefaultUILanguage();
            return PRIMARYLANGID(lang) == LANG_CHINESE;
        }
    }

    inline void SetLanguageMode(std::string_view modeKey) noexcept
    {
        if (modeKey == "zh")
        {
            detail::ModeStorage().store(static_cast<uint8_t>(LanguageMode::ZhHans), std::memory_order_release);
        }
        else if (modeKey == "en")
        {
            detail::ModeStorage().store(static_cast<uint8_t>(LanguageMode::English), std::memory_order_release);
        }
        else
        {
            detail::ModeStorage().store(static_cast<uint8_t>(LanguageMode::System), std::memory_order_release);
        }
    }

    inline std::string GetLanguageModeKey()
    {
        switch (static_cast<LanguageMode>(detail::ModeStorage().load(std::memory_order_acquire)))
        {
        case LanguageMode::ZhHans:  return "zh";
        case LanguageMode::English: return "en";
        default:                    return "system";
        }
    }

    inline bool IsChinese() noexcept
    {
        switch (static_cast<LanguageMode>(detail::ModeStorage().load(std::memory_order_acquire)))
        {
        case LanguageMode::ZhHans:  return true;
        case LanguageMode::English: return false;
        default:                    return detail::DetectSystemChinese();
        }
    }

    /// Pure single-language selector following OS locale or Settings override (RokBot RBL pattern).
    /// NEVER mixes bilingual "中文 · English" strings in UI labels.
    inline winrt::hstring Text(wchar_t const* zhHans, wchar_t const* enUs)
    {
        return winrt::hstring{ IsChinese() ? zhHans : enUs };
    }
}

/// Concise macro matching RokBot's RBL / Velox VXL single-language pattern.
#define VXL(zhText, enText) (::VeloxRemote::Localize::Text((zhText), (enText)))
