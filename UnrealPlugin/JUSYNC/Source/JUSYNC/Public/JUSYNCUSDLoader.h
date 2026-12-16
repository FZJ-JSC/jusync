#pragma once

#include "CoreMinimal.h"
#include "JUSYNCTypes.h"
#include "JUSYNCStreamBuilder.h"
#include "JUSYNCFileView.h"

class UJUSYNCSubsystem;

struct FJUSYNCParsedFileResult
{
    FString Filename;
    int32 FileIndex = -1;
    int32 Rank = 0;
    uint64 Generation = 0;
    uint64 HashLo = 0;
    uint64 HashHi = 0;
    uint64 SampleId = 0;
    int64 Size = 0;
    bool bParsed = false;
    uint64 LUTVersion = 0;
    TArray<FJUSYNCMeshData> Meshes;
    TArray<FJUSYNCPointCloudData> PointClouds;
    TArray<FJUSYNCCompactMeshRef> CompactMeshes;
    bool bHasCompactMeshes = false;
    TArray<FJUSYNCPointCloudRef> CompactPointClouds;
    bool bHasCompactPointClouds = false;
    TArray<TUniquePtr<RealtimeMesh::FRealtimeMeshStreamSet>> PrebuiltStreams;
};

class JUSYNC_API FJUSYNCUSDLoader
{
public:
    static void BakeLUTIntoMesh(FJUSYNCMeshData& Mesh, const TArray<FColor>& LUT);
    static void BakeLUTIntoMeshes(TArray<FJUSYNCMeshData>& Meshes, const TArray<FColor>& LUT);

    static void BakeLUTIntoCompactMesh(FJUSYNCCompactMeshData& Mesh, const TArray<FColor>& LUT);
    static void BakeLUTIntoCompactMeshes(TArray<FJUSYNCCompactMeshRef>& Meshes, const TArray<FColor>& LUT);

    static void EnsureCompactMeshesBaked(TArray<FJUSYNCCompactMeshRef>& Meshes, const TArray<FColor>& LUT, uint64 LUTVersion);
    static void EnsureCompactMeshBaked(FJUSYNCCompactMeshRef& Mesh, const TArray<FColor>& LUT, uint64 LUTVersion);

    static bool ParseBuffer(UJUSYNCSubsystem* Subsystem, const TArray<uint8>& Buffer, const FString& Filename,
        TArray<FJUSYNCMeshData>& OutMeshes, TArray<FJUSYNCPointCloudData>& OutPointClouds);

    static bool ParseBufferCompact(UJUSYNCSubsystem* Subsystem, const TArray<uint8>& Buffer, const FString& Filename,
        TArray<FJUSYNCCompactMeshRef>& OutMeshes, TArray<FJUSYNCPointCloudRef>& OutPointClouds);

    /** Parses caller-owned bytes in place (no intermediate TArray copy). */
    static bool ParseBufferCompactMemory(UJUSYNCSubsystem* Subsystem, const uint8* Data, int64 Size, const FString& Filename,
        TArray<FJUSYNCCompactMeshRef>& OutMeshes, TArray<FJUSYNCPointCloudRef>& OutPointClouds);

    static void ParseAsync(
        UJUSYNCSubsystem* Subsystem,
        FJUSYNCFileView&& View,
        FString Filename,
        TArray<FColor> LUT,
        uint64 LUTVersion,
        bool bPrebuildStreams,
        int32 FileIndex,
        int32 Rank,
        uint64 Generation,
        uint64 HashLo,
        uint64 HashHi,
        uint64 SampleId,
        int64 Size,
        TFunction<void(FJUSYNCParsedFileResult&&)>&& OnGameThread);
};
