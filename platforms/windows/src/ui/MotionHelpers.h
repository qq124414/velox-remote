#pragma once

#include <chrono>
#include <cmath>
#include <optional>

#include <wil/com.h>
#include <winrt/Microsoft.UI.Composition.h>
#include <winrt/Microsoft.UI.Xaml.h>
#include <winrt/Microsoft.UI.Xaml.Hosting.h>
#include <winrt/Windows.Foundation.Numerics.h>

namespace VeloxRemote::Motion
{
    /// Canonical damped harmonic oscillator parameters (unit mass m = 1, k = (2*pi / R)^2)
    /// matching docs/DESIGN_SYSTEM.md §4.2 across macOS, HarmonyOS, Windows, and Android.
    struct SpringSpec
    {
        double responseSeconds; // Period R (seconds)
        float dampingRatio;     // Damping ratio zeta (dimensionless)

        constexpr winrt::Windows::Foundation::TimeSpan Period() const noexcept
        {
            return std::chrono::duration_cast<winrt::Windows::Foundation::TimeSpan>(
                std::chrono::duration<double>(responseSeconds));
        }
    };

    /// Exact 5 VeloxMotion presets from DESIGN_SYSTEM.md §4.2
    namespace Presets
    {
        /// Button press scale, copy checkmark morph, PIN refresh 360 spin, chip selection, switch toggle
        inline constexpr SpringSpec Snappy{ 0.28, 0.82f };

        /// Floating Pill <-> Flat 1st-Level Quick Control Drawer morph, modal enter/exit
        inline constexpr SpringSpec Drawer{ 0.38, 0.84f };

        /// Floating Pill magnetic edge snap on drag release (tactile settle bounce with velocity)
        inline constexpr SpringSpec DockSnap{ 0.42, 0.76f };

        /// Active pointer dragging of Floating Pill prior to edge-snap release
        inline constexpr SpringSpec InteractiveDrag{ 0.15, 0.86f };

        /// Live numeric FPS / RTT / Mbps telemetry transitions & transfer progress (critically damped)
        inline constexpr SpringSpec TelemetryTick{ 0.22, 1.00f };
    }

    inline winrt::Microsoft::UI::Composition::Visual GetVisual(
        winrt::Microsoft::UI::Xaml::UIElement const& element)
    {
        return winrt::Microsoft::UI::Xaml::Hosting::ElementCompositionPreview::GetElementVisual(element);
    }

    inline winrt::Microsoft::UI::Composition::Compositor GetCompositor(
        winrt::Microsoft::UI::Xaml::UIElement const& element)
    {
        return GetVisual(element).Compositor();
    }

    /// Creates a native DirectComposition SpringScalarNaturalMotionAnimation.
    inline winrt::Microsoft::UI::Composition::SpringScalarNaturalMotionAnimation CreateSpringScalar(
        winrt::Microsoft::UI::Composition::Compositor const& compositor,
        SpringSpec const& spec,
        float finalValue,
        std::optional<float> initialValue = std::nullopt,
        std::optional<float> initialVelocity = std::nullopt)
    {
        auto anim = compositor.CreateSpringScalarAnimation();
        anim.Period(spec.Period());
        anim.DampingRatio(spec.dampingRatio);
        anim.FinalValue(finalValue);
        if (initialValue.has_value())
        {
            anim.InitialValue(*initialValue);
        }
        if (initialVelocity.has_value())
        {
            anim.InitialVelocity(*initialVelocity);
        }
        return anim;
    }

    /// Creates a native DirectComposition SpringVector3NaturalMotionAnimation.
    inline winrt::Microsoft::UI::Composition::SpringVector3NaturalMotionAnimation CreateSpringVector3(
        winrt::Microsoft::UI::Composition::Compositor const& compositor,
        SpringSpec const& spec,
        winrt::Windows::Foundation::Numerics::float3 finalValue,
        std::optional<winrt::Windows::Foundation::Numerics::float3> initialValue = std::nullopt,
        std::optional<winrt::Windows::Foundation::Numerics::float3> initialVelocity = std::nullopt)
    {
        auto anim = compositor.CreateSpringVector3Animation();
        anim.Period(spec.Period());
        anim.DampingRatio(spec.dampingRatio);
        anim.FinalValue(finalValue);
        if (initialValue.has_value())
        {
            anim.InitialValue(*initialValue);
        }
        if (initialVelocity.has_value())
        {
            anim.InitialVelocity(*initialVelocity);
        }
        return anim;
    }

    /// Updates visual center point to element midpoint for balanced scale/rotation springs.
    inline void CenterVisualPivot(winrt::Microsoft::UI::Xaml::FrameworkElement const& element)
    {
        auto visual = GetVisual(element);
        float const w = static_cast<float>(element.ActualWidth());
        float const h = static_cast<float>(element.ActualHeight());
        if (w > 0.0f && h > 0.0f)
        {
            visual.CenterPoint({ w * 0.5f, h * 0.5f, 0.0f });
        }
    }

    /// Animates uniform 2D Scale on a XAML element via GPU-composited SpringVector3NaturalMotionAnimation.
    inline void AnimateScale(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& element,
        float targetScale,
        SpringSpec const& spec = Presets::Snappy,
        std::optional<float> initialScale = std::nullopt)
    {
        CenterVisualPivot(element);
        auto visual = GetVisual(element);
        auto compositor = visual.Compositor();
        std::optional<winrt::Windows::Foundation::Numerics::float3> initVec;
        if (initialScale.has_value())
        {
            initVec = winrt::Windows::Foundation::Numerics::float3{ *initialScale, *initialScale, 1.0f };
        }
        auto anim = CreateSpringVector3(
            compositor,
            spec,
            { targetScale, targetScale, 1.0f },
            initVec);
        visual.StartAnimation(L"Scale", anim);
    }

    /// Animates element Translation (preserving XAML layout bounds) with optional fling velocity.
    inline void AnimateTranslation(
        winrt::Microsoft::UI::Xaml::UIElement const& element,
        winrt::Windows::Foundation::Numerics::float3 targetTranslation,
        SpringSpec const& spec = Presets::DockSnap,
        std::optional<winrt::Windows::Foundation::Numerics::float3> initialVelocity = std::nullopt)
    {
        winrt::Microsoft::UI::Xaml::Hosting::ElementCompositionPreview::SetIsTranslationEnabled(element, true);
        auto visual = GetVisual(element);
        auto anim = CreateSpringVector3(
            visual.Compositor(),
            spec,
            targetTranslation,
            std::nullopt,
            initialVelocity);
        visual.StartAnimation(L"Translation", anim);
    }

    /// Animates element Opacity using SpringScalarNaturalMotionAnimation.
    inline void AnimateOpacity(
        winrt::Microsoft::UI::Xaml::UIElement const& element,
        float targetOpacity,
        SpringSpec const& spec = Presets::TelemetryTick)
    {
        auto visual = GetVisual(element);
        auto anim = CreateSpringScalar(visual.Compositor(), spec, targetOpacity);
        visual.StartAnimation(L"Opacity", anim);
    }

    /// Animates 360-degree spin (e.g., PIN refresh icon) via SpringScalarNaturalMotionAnimation.
    inline void AnimateSpin360(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& element,
        SpringSpec const& spec = Presets::Snappy)
    {
        CenterVisualPivot(element);
        auto visual = GetVisual(element);
        visual.RotationAxis({ 0.0f, 0.0f, 1.0f });
        auto anim = CreateSpringScalar(visual.Compositor(), spec, 360.0f, 0.0f);
        visual.StartAnimation(L"RotationAngleInDegrees", anim);
    }

    /// Applies subtle esports hover lift + scale on discovered device cards.
    inline void AnimateCardHover(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& element,
        bool isHovered)
    {
        AnimateScale(element, isHovered ? 1.015f : 1.0f, Presets::Snappy);
        AnimateTranslation(
            element,
            isHovered
                ? winrt::Windows::Foundation::Numerics::float3{ 0.0f, -2.5f, 0.0f }
                : winrt::Windows::Foundation::Numerics::float3{ 0.0f, 0.0f, 0.0f },
            Presets::Snappy);
    }

    /// Applies critically damped progress scale animation on horizontal fill bar (X scale 0..1).
    inline void AnimateProgressScaleX(
        winrt::Microsoft::UI::Xaml::FrameworkElement const& barElement,
        float normalizedProgress,
        SpringSpec const& spec = Presets::TelemetryTick)
    {
        float const clamped = normalizedProgress < 0.0f ? 0.0f : (normalizedProgress > 1.0f ? 1.0f : normalizedProgress);
        auto visual = GetVisual(barElement);
        visual.CenterPoint({ 0.0f, static_cast<float>(barElement.ActualHeight()) * 0.5f, 0.0f });
        auto anim = CreateSpringVector3(
            visual.Compositor(),
            spec,
            { clamped, 1.0f, 1.0f });
        visual.StartAnimation(L"Scale", anim);
    }
}
