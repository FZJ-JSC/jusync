#pragma once

#include "CoreMinimal.h"

#if WITH_ANARI_USD_MIDDLEWARE
#include "AnariUsdMiddleware_C.h"
#endif

/**
 * Read-only owner of a download's bytes.
 *
 * A file delivered as a single chunk is aliased straight into the transport
 * frame (no payload copy).  A split file is assembled once by the middleware
 * into an owned buffer.  Either way the bytes stay valid until this view is
 * destroyed, so a parse can read them without an intermediate TArray.
 */
class FJUSYNCFileView
{
public:
    FJUSYNCFileView() = default;
    ~FJUSYNCFileView() { Reset(); }

    FJUSYNCFileView(FJUSYNCFileView&& Other) noexcept
    {
        MoveFrom(MoveTemp(Other));
    }

    FJUSYNCFileView& operator=(FJUSYNCFileView&& Other) noexcept
    {
        if (this != &Other)
        {
            Reset();
            MoveFrom(MoveTemp(Other));
        }
        return *this;
    }

    FJUSYNCFileView(const FJUSYNCFileView&) = delete;
    FJUSYNCFileView& operator=(const FJUSYNCFileView&) = delete;

    bool IsValid() const { return Data != nullptr && NumBytes > 0; }
    const uint8* GetData() const { return Data; }
    int64 Num() const { return NumBytes; }

    /** True when the bytes point straight into the transport frame. */
    bool IsAliased() const
    {
#if WITH_ANARI_USD_MIDDLEWARE
        return Handle != nullptr && FileViewIsAliased_C(Handle) != 0;
#else
        return false;
#endif
    }

    void Reset()
    {
#if WITH_ANARI_USD_MIDDLEWARE
        if (Handle)
        {
            FreeFileView_C(Handle);
            Handle = nullptr;
        }
#endif
        Data = nullptr;
        NumBytes = 0;
    }

#if WITH_ANARI_USD_MIDDLEWARE
    /** Takes ownership of a handle returned by RequestFileView_C. */
    static FJUSYNCFileView Adopt(CFileView* InHandle, const uint8* InData, int64 InSize)
    {
        FJUSYNCFileView View;
        View.Handle = InHandle;
        View.Data = InData;
        View.NumBytes = InSize;
        return View;
    }
#endif

private:
    void MoveFrom(FJUSYNCFileView&& Other)
    {
#if WITH_ANARI_USD_MIDDLEWARE
        Handle = Other.Handle;
        Other.Handle = nullptr;
#endif
        Data = Other.Data;
        NumBytes = Other.NumBytes;
        Other.Data = nullptr;
        Other.NumBytes = 0;
    }

#if WITH_ANARI_USD_MIDDLEWARE
    CFileView* Handle = nullptr;
#endif
    const uint8* Data = nullptr;
    int64 NumBytes = 0;
};
