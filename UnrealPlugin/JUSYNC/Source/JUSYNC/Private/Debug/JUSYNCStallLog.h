#pragma once

#include "CoreMinimal.h"
#include "HAL/PlatformTime.h"
#include "HAL/IConsoleManager.h"

namespace JUSYNCStallLog
{
	inline float ThresholdMs = 0.0f;

	inline FAutoConsoleVariableRef CVarThresholdMs(
		TEXT("jusync.Debug.StallMs"),
		ThresholdMs,
		TEXT("Log game-thread scopes slower than this many ms (0 = off)."),
		ECVF_Default);
}

struct FJUSYNCStallTimer
{
	explicit FJUSYNCStallTimer(const TCHAR* InName)
		: Name(InName), Start(FPlatformTime::Seconds())
	{
	}

	~FJUSYNCStallTimer()
	{
		const float Threshold = JUSYNCStallLog::ThresholdMs;
		if (Threshold <= 0.0f)
		{
			return;
		}
		const double Ms = (FPlatformTime::Seconds() - Start) * 1000.0;
		if (Ms >= Threshold)
		{
			UE_LOG(LogTemp, Warning, TEXT("[Stall] %s %.1f ms (frame %llu)"), Name, Ms, GFrameCounter);
		}
	}

	const TCHAR* Name;
	double Start;
};

#define JUSYNC_STALL_JOIN_INNER(A, B) A##B
#define JUSYNC_STALL_JOIN(A, B) JUSYNC_STALL_JOIN_INNER(A, B)
#define JUSYNC_STALL_SCOPE(Name) FJUSYNCStallTimer JUSYNC_STALL_JOIN(StallTimer_, __LINE__)(TEXT(Name))
