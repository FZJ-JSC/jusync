#pragma once

#include "CoreMinimal.h"
#include "JUSYNCTypes.h"
#include "RealtimeMeshSimple.h"

JUSYNC_API bool JUSYNCBuildRealtimeMeshStreams(const FJUSYNCMeshData& MeshData, RealtimeMesh::FRealtimeMeshStreamSet& OutStreams);

JUSYNC_API bool JUSYNCBuildRealtimeMeshStreams(const FJUSYNCCompactMeshData& MeshData, RealtimeMesh::FRealtimeMeshStreamSet& OutStreams);

JUSYNC_API bool JUSYNCBuildRealtimeMeshStreams(const FJUSYNCCompactMeshData& MeshData, RealtimeMesh::FRealtimeMeshStreamSet& OutStreams, const TArray<FVector3f>* PrevPositions);

/**
 * Structural fingerprint of a streamed mesh: vertex/index counts, index values
 * and present attributes (not vertex values). A frame whose points merely moved
 * keeps its signature, which is what allows the in-place stream update.
 */
struct JUSYNC_API FJUSYNCMeshTopologySignature
{
    int32 VertexCount = 0;
    int32 IndexCount = 0;
    uint32 IndexHash = 0;

    /** Bit 0: normals, bit 1: UVs, bit 2: vertex colours. */
    uint32 AttributeMask = 0;

    bool IsValid() const { return VertexCount > 0 && IndexCount >= 3; }

    bool operator==(const FJUSYNCMeshTopologySignature& Other) const
    {
        return VertexCount == Other.VertexCount
            && IndexCount == Other.IndexCount
            && IndexHash == Other.IndexHash
            && AttributeMask == Other.AttributeMask;
    }

    bool operator!=(const FJUSYNCMeshTopologySignature& Other) const { return !(*this == Other); }

    FString ToString() const;
};

/** Builds the signature described above. */
JUSYNC_API FJUSYNCMeshTopologySignature JUSYNCComputeMeshTopologySignature(const FJUSYNCCompactMeshData& MeshData);

/**
 * Writes a frame into streams with the same topology, leaving index/polygroup
 * streams (and the section layout) untouched.
 *
 * @param Streams          Streams previously produced by JUSYNCBuildRealtimeMeshStreams.
 * @param MeshData         New frame. Vertex count and attribute layout must match the streams.
 * @param PrevPositions    Optional morph source; when set the (prev - new) delta is
 *                         written into texcoord channels 1 and 2, matching the
 *                         full morph build.
 * @param OutChangedStreams Receives the stream keys that were written, so the
 *                         caller can hand exactly those to RealtimeMesh's
 *                         EditMeshInPlace and avoid re-uploading the rest.
 * @return false when the streams do not match the frame (caller must rebuild).
 */
JUSYNC_API bool JUSYNCUpdateRealtimeMeshStreamsInPlace(
    RealtimeMesh::FRealtimeMeshStreamSet& Streams,
    const FJUSYNCCompactMeshData& MeshData,
    const TArray<FVector3f>* PrevPositions,
    TSet<FRealtimeMeshStreamKey>& OutChangedStreams);
