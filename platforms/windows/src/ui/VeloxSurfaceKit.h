#pragma once

#include "pch.h"

namespace VeloxRemote::SurfaceKit
{
    enum class BadgeTone : uint8_t
    {
        Neutral = 0,
        Accent = 1,
        Info = 2,
        Success = 3,
        Warning = 4,
        Danger = 5,
    };

    /// Resolves an adaptive brush from the active WinUI 3 ThemeDictionary so dynamic controls
    /// stay 100% synced across RokBot Sand Light & Dark themes.
    inline winrt::Microsoft::UI::Xaml::Media::Brush ThemeBrush(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& scope,
        wchar_t const* resourceKey)
    {
        auto key = winrt::box_value(resourceKey);
        if (scope && scope.Resources().HasKey(key))
        {
            if (auto b = scope.Resources().Lookup(key).try_as<winrt::Microsoft::UI::Xaml::Media::Brush>())
            {
                return b;
            }
        }
        auto appRes = winrt::Microsoft::UI::Xaml::Application::Current().Resources();
        if (appRes.HasKey(key))
        {
            if (auto b = appRes.Lookup(key).try_as<winrt::Microsoft::UI::Xaml::Media::Brush>())
            {
                return b;
            }
        }
        return winrt::Microsoft::UI::Xaml::Media::SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent());
    }

    inline winrt::Microsoft::UI::Xaml::Style ThemeStyle(wchar_t const* styleKey)
    {
        auto key = winrt::box_value(styleKey);
        auto appRes = winrt::Microsoft::UI::Xaml::Application::Current().Resources();
        if (appRes.HasKey(key))
        {
            if (auto s = appRes.Lookup(key).try_as<winrt::Microsoft::UI::Xaml::Style>())
            {
                return s;
            }
        }
        return nullptr;
    }

    inline wchar_t const* BadgeForegroundKey(BadgeTone tone) noexcept
    {
        switch (tone)
        {
        case BadgeTone::Accent:  return L"VeloxAccentTextBrush";
        case BadgeTone::Info:    return L"VeloxBlueAccentBrush";
        case BadgeTone::Success: return L"VeloxSuccessBrush";
        case BadgeTone::Warning: return L"VeloxWarningBrush";
        case BadgeTone::Danger:  return L"VeloxDangerBrush";
        default:                 return L"VeloxTextSecondaryBrush";
        }
    }

    inline wchar_t const* BadgeBackgroundKey(BadgeTone tone) noexcept
    {
        switch (tone)
        {
        case BadgeTone::Accent:  return L"VeloxAccentBrush";
        case BadgeTone::Info:    return L"VeloxBlueTintBrush";
        case BadgeTone::Success: return L"VeloxSuccessSoftBrush";
        case BadgeTone::Warning: return L"VeloxWarningSoftBrush";
        case BadgeTone::Danger:  return L"VeloxDangerSoftBrush";
        default:                 return L"VeloxInputBgBrush";
        }
    }

    /// Creates a RokBot Sand hairline card (16px radius, 1px hairline border, zero glow).
    inline winrt::Microsoft::UI::Xaml::Controls::Border MakeSandCard(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& scope,
        double padding = 16.0,
        double radius = 16.0)
    {
        winrt::Microsoft::UI::Xaml::Controls::Border card;
        card.Padding({ padding, padding, padding, padding });
        card.CornerRadius({ radius, radius, radius, radius });
        card.Background(ThemeBrush(scope, L"VeloxCardBgBrush"));
        card.BorderBrush(ThemeBrush(scope, L"VeloxCardBorderBrush"));
        card.BorderThickness({ 1, 1, 1, 1 });
        return card;
    }

    /// Creates a restrained soft-filled pill StatusBadge (max 1 per item in Lobby cards).
    inline winrt::Microsoft::UI::Xaml::Controls::Border MakeStatusBadge(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& scope,
        winrt::hstring const& text,
        BadgeTone tone = BadgeTone::Neutral,
        bool compact = false)
    {
        winrt::Microsoft::UI::Xaml::Controls::Border pill;
        pill.Padding(compact
            ? winrt::Microsoft::UI::Xaml::Thickness{ 8, 2, 8, 2 }
            : winrt::Microsoft::UI::Xaml::Thickness{ 10, 4, 10, 4 });
        pill.CornerRadius({ 999, 999, 999, 999 });
        pill.Background(ThemeBrush(scope, BadgeBackgroundKey(tone)));

        winrt::Microsoft::UI::Xaml::Controls::TextBlock label;
        label.Text(text);
        label.FontSize(compact ? 11.0 : 11.5);
        label.FontWeight(winrt::Microsoft::UI::Text::FontWeights::SemiBold());
        winrt::Microsoft::UI::Xaml::Documents::Typography::SetNumeralAlignment(
            label, winrt::Microsoft::UI::Xaml::FontNumeralAlignment::Tabular);
        label.Foreground(ThemeBrush(scope, BadgeForegroundKey(tone)));
        pill.Child(label);
        return pill;
    }

    /// Creates a RokBot tactile CircleIconButton (36x36, radius 18, hairline border).
    inline winrt::Microsoft::UI::Xaml::Controls::Button MakeCircleIconButton(
        winrt::hstring const& glyph,
        winrt::hstring const& tooltip,
        double size = 36.0,
        bool glass = false)
    {
        winrt::Microsoft::UI::Xaml::Controls::Button btn;
        if (auto style = ThemeStyle(glass ? L"VeloxGlassCircleIconButtonStyle" : L"VeloxCircleIconButtonStyle"))
        {
            btn.Style(style);
        }
        btn.Width(size);
        btn.Height(size);
        btn.CornerRadius({ size * 0.5, size * 0.5, size * 0.5, size * 0.5 });

        winrt::Microsoft::UI::Xaml::Controls::FontIcon icon;
        icon.Glyph(glyph);
        icon.FontSize(size >= 36.0 ? 14.0 : 13.0);
        btn.Content(icon);

        if (!tooltip.empty())
        {
            winrt::Microsoft::UI::Xaml::Controls::ToolTipService::SetToolTip(btn, winrt::box_value(tooltip));
        }
        return btn;
    }

    /// Creates a monochrome primary capsule CTA button (#F5F5F7/#141414 in Dark, #141414/#FFFFFF in Light).
    inline winrt::Microsoft::UI::Xaml::Controls::Button MakePrimaryCapsuleButton(
        winrt::hstring const& label,
        double minHeight = 36.0)
    {
        winrt::Microsoft::UI::Xaml::Controls::Button btn;
        if (auto style = ThemeStyle(L"VeloxPrimaryCapsuleButtonStyle"))
        {
            btn.Style(style);
        }
        btn.Content(winrt::box_value(label));
        btn.MinHeight(minHeight);
        return btn;
    }

    /// Creates a quiet secondary capsule button.
    inline winrt::Microsoft::UI::Xaml::Controls::Button MakeSecondaryCapsuleButton(
        winrt::hstring const& label,
        double minHeight = 36.0)
    {
        winrt::Microsoft::UI::Xaml::Controls::Button btn;
        if (auto style = ThemeStyle(L"VeloxSecondaryCapsuleButtonStyle"))
        {
            btn.Style(style);
        }
        btn.Content(winrt::box_value(label));
        btn.MinHeight(minHeight);
        return btn;
    }

    /// Creates a pill segment button matching RokSegmentControl styling.
    inline winrt::Microsoft::UI::Xaml::Controls::Button MakeSegmentButton(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& scope,
        winrt::hstring const& label,
        bool selected)
    {
        winrt::Microsoft::UI::Xaml::Controls::Button btn;
        if (auto style = ThemeStyle(L"VeloxSegmentButtonStyle"))
        {
            btn.Style(style);
        }
        btn.Content(winrt::box_value(label));
        btn.Background(selected
            ? ThemeBrush(scope, L"VeloxBgElevatedBrush")
            : winrt::Microsoft::UI::Xaml::Media::SolidColorBrush(winrt::Microsoft::UI::Colors::Transparent()));
        btn.Foreground(ThemeBrush(scope, selected ? L"VeloxTextPrimaryBrush" : L"VeloxTextSecondaryBrush"));
        if (selected)
        {
            btn.BorderBrush(ThemeBrush(scope, L"VeloxCardBorderBrush"));
            btn.BorderThickness({ 1, 1, 1, 1 });
        }
        return btn;
    }
}
