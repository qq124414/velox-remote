#ifndef VX_XCOMPONENT_SURFACE_H
#define VX_XCOMPONENT_SURFACE_H

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <native_buffer/buffer_common.h>
#include <native_window/external_window.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>

#include "vx_core.h"

namespace velox::ohos {

/**
 * Listener notified synchronously across XComponent surface lifecycle events.
 * OnSurfaceDestroyed is guaranteed to finish before OHNativeWindow is released.
 */
class SurfaceLifecycleListener {
public:
    virtual ~SurfaceLifecycleListener() = default;
    virtual void OnSurfaceAvailable(OHNativeWindow* window, uint32_t width, uint32_t height) = 0;
    virtual void OnSurfaceResized(OHNativeWindow* window, uint32_t width, uint32_t height) = 0;
    virtual void OnSurfaceDestroyed() = 0;
};

struct SurfaceSnapshot {
    bool ready = false;
    std::string surfaceId;
    uint32_t width = 0;
    uint32_t height = 0;
    std::string colorSpaceName = "BT709_LIMIT";
};

/**
 * Manages HarmonyOS NEXT OH_NativeXComponent surface attachment, OHNativeWindow
 * reference lifetime, HDR color space configuration, and zero-overhead native touch
 * forwarding directly into libvx_ffi's vx_client_feed_touch().
 */
class VxXComponentSurface {
public:
    static VxXComponentSurface& Instance();

    VxXComponentSurface(const VxXComponentSurface&) = delete;
    VxXComponentSurface& operator=(const VxXComponentSurface&) = delete;

    /** Register OH_NativeXComponent_Callback for the XComponent bound to this NAPI library */
    bool RegisterXComponent(OH_NativeXComponent* component);

    /** Attach engine pointer used by DispatchTouchEvent -> vx_client_feed_touch */
    void SetEngine(VxEngine* engine);

    /** Attach video decoder surface lifecycle listener */
    void SetLifecycleListener(SurfaceLifecycleListener* listener);

    /** Configure touch mode used when forwarding native XComponent touch events */
    void SetTouchMode(uint32_t touchMode);

    /** Toggle direct C++ DispatchTouchEvent -> vx_client_feed_touch forwarding */
    void SetNativeTouchForwarding(bool enabled);

    /**
     * Configure OHNativeWindow color space (e.g., OH_COLORSPACE_BT2020_PQ_LIMIT for HDR10/HDR Vivid,
     * OH_COLORSPACE_BT709_LIMIT for SDR).
     */
    bool ApplyColorSpace(OH_NativeBuffer_ColorSpace colorSpace, const char* label);

    /**
     * Propagate CUVA HDR Vivid / dynamic metadata onto the active OHNativeWindow when supported.
     */
    bool ApplyHdrVividMetadata(const uint8_t* metadata, size_t len);

    /** Snapshot current surface state for diagnostics and late-attaching decoders */
    SurfaceSnapshot GetSnapshot() const;

    /** Returns an incremented-ref OHNativeWindow* (caller must call OH_NativeWindow_NativeObjectUnreference) */
    OHNativeWindow* AcquireNativeWindow(uint32_t* outWidth, uint32_t* outHeight) const;

private:
    VxXComponentSurface() = default;
    ~VxXComponentSurface();

    static void OnSurfaceCreatedCB(OH_NativeXComponent* component, void* window);
    static void OnSurfaceChangedCB(OH_NativeXComponent* component, void* window);
    static void OnSurfaceDestroyedCB(OH_NativeXComponent* component, void* window);
    static void DispatchTouchEventCB(OH_NativeXComponent* component, void* window);

    void HandleSurfaceCreated(OH_NativeXComponent* component, OHNativeWindow* window);
    void HandleSurfaceChanged(OH_NativeXComponent* component, OHNativeWindow* window);
    void HandleSurfaceDestroyed(OH_NativeXComponent* component, OHNativeWindow* window);
    void HandleTouchEvent(OH_NativeXComponent* component, void* window);

    mutable std::mutex mutex_;
    OH_NativeXComponent* xcomponent_ = nullptr;
    OH_NativeXComponent_Callback callback_{};
    OHNativeWindow* nativeWindow_ = nullptr;
    SurfaceLifecycleListener* listener_ = nullptr;

    std::string surfaceId_;
    std::string colorSpaceLabel_ = "BT709_LIMIT";
    std::atomic<uint32_t> width_{0};
    std::atomic<uint32_t> height_{0};
    std::atomic<VxEngine*> engine_{nullptr};
    std::atomic<uint32_t> touchMode_{VX_TOUCH_MODE_TRACKPAD};
    std::atomic<bool> nativeTouchForwarding_{true};
};

} // namespace velox::ohos

#endif // VX_XCOMPONENT_SURFACE_H
