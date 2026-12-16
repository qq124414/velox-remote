#include "vx_xcomponent_surface.h"

#include <hilog/log.h>

#include <algorithm>
#include <cstring>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0xD002B00
#define LOG_TAG "VeloxXComponent"

namespace velox::ohos {

namespace {

int32_t MapOhosTouchPhase(OH_NativeXComponent_TouchEventType type) {
    switch (type) {
        case OH_NATIVEXCOMPONENT_DOWN:
            return VX_TOUCH_DOWN;
        case OH_NATIVEXCOMPONENT_MOVE:
            return VX_TOUCH_MOVE;
        case OH_NATIVEXCOMPONENT_UP:
            return VX_TOUCH_UP;
        case OH_NATIVEXCOMPONENT_CANCEL:
        default:
            return VX_TOUCH_CANCEL;
    }
}
} // namespace

VxXComponentSurface& VxXComponentSurface::Instance() {
    static VxXComponentSurface instance;
    return instance;
}

VxXComponentSurface::~VxXComponentSurface() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (nativeWindow_ != nullptr) {
        OH_NativeWindow_NativeObjectUnreference(nativeWindow_);
        nativeWindow_ = nullptr;
    }
}

bool VxXComponentSurface::RegisterXComponent(OH_NativeXComponent* component) {
    if (component == nullptr) {
        OH_LOG_ERROR(LOG_APP, "RegisterXComponent failed: null OH_NativeXComponent");
        return false;
    }

    char idBuf[OH_XCOMPONENT_ID_LEN_MAX + 1] = {0};
    uint64_t idSize = OH_XCOMPONENT_ID_LEN_MAX + 1;
    if (OH_NativeXComponent_GetXComponentId(component, idBuf, &idSize) !=
        OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        OH_LOG_ERROR(LOG_APP, "OH_NativeXComponent_GetXComponentId failed");
        return false;
    }

    std::lock_guard<std::mutex> lock(mutex_);
    xcomponent_ = component;
    surfaceId_ = std::string(idBuf);

    callback_.OnSurfaceCreated = &VxXComponentSurface::OnSurfaceCreatedCB;
    callback_.OnSurfaceChanged = &VxXComponentSurface::OnSurfaceChangedCB;
    callback_.OnSurfaceDestroyed = &VxXComponentSurface::OnSurfaceDestroyedCB;
    callback_.DispatchTouchEvent = &VxXComponentSurface::DispatchTouchEventCB;

    const int32_t ret = OH_NativeXComponent_RegisterCallback(component, &callback_);
    if (ret != OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        OH_LOG_ERROR(LOG_APP, "OH_NativeXComponent_RegisterCallback failed: %{public}d", ret);
        return false;
    }

    OH_LOG_INFO(LOG_APP, "Registered OH_NativeXComponent callbacks for id=%{public}s",
                surfaceId_.c_str());
    return true;
}

void VxXComponentSurface::SetEngine(VxEngine* engine) {
    engine_.store(engine, std::memory_order_release);
}

void VxXComponentSurface::SetLifecycleListener(SurfaceLifecycleListener* listener) {
    OHNativeWindow* existingWindow = nullptr;
    uint32_t width = 0;
    uint32_t height = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        listener_ = listener;
        if (listener_ != nullptr && nativeWindow_ != nullptr) {
            existingWindow = nativeWindow_;
            OH_NativeWindow_NativeObjectReference(existingWindow);
            width = width_.load(std::memory_order_acquire);
            height = height_.load(std::memory_order_acquire);
        }
    }
    if (existingWindow != nullptr && listener != nullptr) {
        listener->OnSurfaceAvailable(existingWindow, width, height);
        OH_NativeWindow_NativeObjectUnreference(existingWindow);
    }
}

void VxXComponentSurface::SetTouchMode(uint32_t touchMode) {
    touchMode_.store(touchMode == VX_TOUCH_MODE_DIRECT ? VX_TOUCH_MODE_DIRECT
                                                       : VX_TOUCH_MODE_TRACKPAD,
                     std::memory_order_release);
}

void VxXComponentSurface::SetNativeTouchForwarding(bool enabled) {
    nativeTouchForwarding_.store(enabled, std::memory_order_release);
}

bool VxXComponentSurface::ApplyColorSpace(OH_NativeBuffer_ColorSpace colorSpace,
                                          const char* label) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (nativeWindow_ == nullptr) {
        return false;
    }
    const int32_t ret = OH_NativeWindow_SetColorSpace(nativeWindow_, colorSpace);
    if (ret != 0) {
        OH_LOG_WARN(LOG_APP,
                    "OH_NativeWindow_SetColorSpace(%{public}s) returned %{public}d",
                    label != nullptr ? label : "unknown", ret);
        return false;
    }
    colorSpaceLabel_ = (label != nullptr) ? label : "CUSTOM";
    OH_LOG_INFO(LOG_APP, "Configured OHNativeWindow color space: %{public}s",
                colorSpaceLabel_.c_str());
    return true;
}

bool VxXComponentSurface::ApplyHdrVividMetadata(const uint8_t* metadata, size_t len) {
    if (metadata == nullptr || len == 0) {
        return false;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    if (nativeWindow_ == nullptr) {
        return false;
    }
#ifdef OH_HDR_DYNAMIC_METADATA
    const int32_t ret = OH_NativeWindow_SetMetaDataSet(
        nativeWindow_, 0, OH_HDR_DYNAMIC_METADATA, static_cast<int32_t>(len), metadata);
    if (ret != 0) {
        OH_LOG_WARN(LOG_APP, "OH_NativeWindow_SetMetaDataSet(HDR Vivid) returned %{public}d", ret);
        return false;
    }
    return true;
#else
    (void)metadata;
    (void)len;
    return false;
#endif
}

SurfaceSnapshot VxXComponentSurface::GetSnapshot() const {
    std::lock_guard<std::mutex> lock(mutex_);
    SurfaceSnapshot snap;
    snap.ready = (nativeWindow_ != nullptr);
    snap.surfaceId = surfaceId_;
    snap.width = width_.load(std::memory_order_acquire);
    snap.height = height_.load(std::memory_order_acquire);
    snap.colorSpaceName = colorSpaceLabel_;
    return snap;
}

OHNativeWindow* VxXComponentSurface::AcquireNativeWindow(uint32_t* outWidth,
                                                         uint32_t* outHeight) const {
    std::lock_guard<std::mutex> lock(mutex_);
    if (nativeWindow_ == nullptr) {
        if (outWidth != nullptr) {
            *outWidth = 0;
        }
        if (outHeight != nullptr) {
            *outHeight = 0;
        }
        return nullptr;
    }
    OH_NativeWindow_NativeObjectReference(nativeWindow_);
    if (outWidth != nullptr) {
        *outWidth = width_.load(std::memory_order_acquire);
    }
    if (outHeight != nullptr) {
        *outHeight = height_.load(std::memory_order_acquire);
    }
    return nativeWindow_;
}

void VxXComponentSurface::OnSurfaceCreatedCB(OH_NativeXComponent* component, void* window) {
    Instance().HandleSurfaceCreated(component, static_cast<OHNativeWindow*>(window));
}

void VxXComponentSurface::OnSurfaceChangedCB(OH_NativeXComponent* component, void* window) {
    Instance().HandleSurfaceChanged(component, static_cast<OHNativeWindow*>(window));
}

void VxXComponentSurface::OnSurfaceDestroyedCB(OH_NativeXComponent* component, void* window) {
    Instance().HandleSurfaceDestroyed(component, static_cast<OHNativeWindow*>(window));
}

void VxXComponentSurface::DispatchTouchEventCB(OH_NativeXComponent* component, void* window) {
    Instance().HandleTouchEvent(component, window);
}

void VxXComponentSurface::HandleSurfaceCreated(OH_NativeXComponent* component,
                                               OHNativeWindow* window) {
    if (component == nullptr || window == nullptr) {
        return;
    }

    uint64_t surfaceW = 0;
    uint64_t surfaceH = 0;
    OH_NativeXComponent_GetXComponentSize(component, window, &surfaceW, &surfaceH);

    const uint32_t w = static_cast<uint32_t>(std::max<uint64_t>(surfaceW, 1));
    const uint32_t h = static_cast<uint32_t>(std::max<uint64_t>(surfaceH, 1));

    // Preserve aspect ratio cleanly across phone, foldable unfold, tablet, and 2in1 windows.
    OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY, static_cast<int>(w),
                                          static_cast<int>(h));
    OH_NativeWindow_NativeWindowSetScalingModeV2(window, OH_SCALING_MODE_SCALE_FIT_V2);
    OH_NativeWindow_SetColorSpace(window, OH_COLORSPACE_BT709_LIMIT);

    SurfaceLifecycleListener* listener = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (nativeWindow_ != nullptr) {
            OH_NativeWindow_NativeObjectUnreference(nativeWindow_);
        }
        nativeWindow_ = window;
        OH_NativeWindow_NativeObjectReference(nativeWindow_);
        width_.store(w, std::memory_order_release);
        height_.store(h, std::memory_order_release);
        colorSpaceLabel_ = "BT709_LIMIT";
        listener = listener_;
    }

    OH_LOG_INFO(LOG_APP, "XComponent surface created: %{public}ux%{public}u", w, h);
    if (listener != nullptr) {
        listener->OnSurfaceAvailable(window, w, h);
    }
}

void VxXComponentSurface::HandleSurfaceChanged(OH_NativeXComponent* component,
                                               OHNativeWindow* window) {
    if (component == nullptr || window == nullptr) {
        return;
    }

    uint64_t surfaceW = 0;
    uint64_t surfaceH = 0;
    OH_NativeXComponent_GetXComponentSize(component, window, &surfaceW, &surfaceH);

    const uint32_t w = static_cast<uint32_t>(std::max<uint64_t>(surfaceW, 1));
    const uint32_t h = static_cast<uint32_t>(std::max<uint64_t>(surfaceH, 1));

    width_.store(w, std::memory_order_release);
    height_.store(h, std::memory_order_release);

    SurfaceLifecycleListener* listener = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        listener = listener_;
    }

    OH_LOG_INFO(LOG_APP, "XComponent surface resized: %{public}ux%{public}u", w, h);
    if (listener != nullptr) {
        listener->OnSurfaceResized(window, w, h);
    }
}

void VxXComponentSurface::HandleSurfaceDestroyed(OH_NativeXComponent* component,
                                                 OHNativeWindow* window) {
    (void)component;
    SurfaceLifecycleListener* listener = nullptr;
    OHNativeWindow* toRelease = nullptr;

    {
        std::lock_guard<std::mutex> lock(mutex_);
        listener = listener_;
    }

    // Synchronously detach and stop AVCodec before releasing OHNativeWindow so
    // RenderService / hardware decoder never writes to a destroyed native buffer queue.
    if (listener != nullptr) {
        listener->OnSurfaceDestroyed();
    }

    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (nativeWindow_ == window || window == nullptr) {
            toRelease = nativeWindow_;
            nativeWindow_ = nullptr;
        }
        width_.store(0, std::memory_order_release);
        height_.store(0, std::memory_order_release);
    }

    if (toRelease != nullptr) {
        OH_NativeWindow_NativeObjectUnreference(toRelease);
    }
    OH_LOG_INFO(LOG_APP, "XComponent surface destroyed cleanly");
}

void VxXComponentSurface::HandleTouchEvent(OH_NativeXComponent* component, void* window) {
    if (!nativeTouchForwarding_.load(std::memory_order_acquire)) {
        return;
    }
    VxEngine* engine = engine_.load(std::memory_order_acquire);
    if (engine == nullptr || component == nullptr || window == nullptr) {
        return;
    }

    OH_NativeXComponent_TouchEvent touchEvent{};
    if (OH_NativeXComponent_GetTouchEvent(component, window, &touchEvent) !=
        OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        return;
    }

    const float viewW = static_cast<float>(std::max<uint32_t>(width_.load(std::memory_order_acquire), 1));
    const float viewH = static_cast<float>(std::max<uint32_t>(height_.load(std::memory_order_acquire), 1));
    const uint32_t mode = touchMode_.load(std::memory_order_acquire);

    // Forward every raw contact directly into Rust vx-input physics (ZERO duplicated touch math).
    const uint32_t pointCount = std::min<uint32_t>(touchEvent.numPoints, OH_MAX_TOUCH_POINTS_NUMBER);
    if (pointCount == 0) {
        const uint64_t tsMs = static_cast<uint64_t>(touchEvent.timeStamp) / 1000000ULL;
        vx_client_feed_touch(engine, mode, touchEvent.id, MapOhosTouchPhase(touchEvent.type),
                             touchEvent.x, touchEvent.y, viewW, viewH, tsMs);
        return;
    }

    for (uint32_t i = 0; i < pointCount; ++i) {
        const OH_NativeXComponent_TouchPoint& pt = touchEvent.touchPoints[i];
        const uint64_t tsMs = static_cast<uint64_t>(pt.timeStamp) / 1000000ULL;
        vx_client_feed_touch(engine, mode, pt.id, MapOhosTouchPhase(pt.type),
                             pt.x, pt.y, viewW, viewH, tsMs);
    }
}

} // namespace velox::ohos
