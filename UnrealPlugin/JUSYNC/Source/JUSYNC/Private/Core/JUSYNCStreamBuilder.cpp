#include "JUSYNCStreamBuilder.h"

#include "Misc/Crc.h"

namespace
{
    // Grow the builder streams to their final size in one shot and write the
    // positions straight into the position stream.  Growing through AddVertex
    // made every vertex resize/fill the linked tangent, texcoord and colour
    // streams, which is the dominant cost for large meshes.
    template <typename BuilderType, typename PositionArrayType>
    void JUSYNCSetVertexPositions(BuilderType& Builder,
                                  RealtimeMesh::FRealtimeMeshStreamSet& OutStreams,
                                  const PositionArrayType& Points)
    {
        const int32 VertexCount = Points.Num();
        Builder.SetNumVertices(VertexCount);

        auto Positions = OutStreams.FindChecked(RealtimeMesh::FRealtimeMeshStreams::Position)
                             .GetArrayView<FVector3f>();
        check(Positions.Num() == VertexCount);
        if constexpr (std::is_same<typename PositionArrayType::ElementType, FVector3f>::value)
        {
            // Source and destination are the same type: one bulk copy instead
            // of a per-vertex convert-and-store loop.
            if (VertexCount > 0)
            {
                FMemory::Memcpy(Positions.GetData(), Points.GetData(),
                                VertexCount * sizeof(FVector3f));
            }
        }
        else
        {
            for (int32 i = 0; i < VertexCount; ++i)
            {
                Positions[i] = FVector3f(Points[i]);
            }
        }
    }

    // Writes the FColor stream in one pass: memcpy when the mesh has colours,
    // otherwise fill with white (the per-vertex fallback value).
    void JUSYNCSetVertexColors(RealtimeMesh::FRealtimeMeshStreamSet& OutStreams,
                              const TArray<FColor>& Colors,
                              bool bHasColors,
                              int32 VertexCount)
    {
        auto Colours = OutStreams.FindChecked(RealtimeMesh::FRealtimeMeshStreams::Color)
                           .GetArrayView<FColor>();
        check(Colours.Num() == VertexCount);
        if (VertexCount == 0)
        {
            return;
        }
        if (bHasColors)
        {
            FMemory::Memcpy(Colours.GetData(), Colors.GetData(),
                            VertexCount * sizeof(FColor));
        }
        else
        {
            FMemory::Memset(Colours.GetData(), 0xFF, VertexCount * sizeof(FColor));
        }
    }

    // Mirrors Builder.AddTriangle for every valid face, but sizes the triangle
    // stream (and its linked polygroup stream) once instead of per triangle.
    template <typename BuilderType>
    void JUSYNCSetTriangleIndices(BuilderType& Builder,
                                  RealtimeMesh::FRealtimeMeshStreamSet& OutStreams,
                                  const TArray<int32>& Triangles,
                                  int32 VertexCount)
    {
        const int32 TriCount = Triangles.Num() / 3;
        const int32* TrianglesPtr = Triangles.GetData();

        int32 ValidCount = 0;
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            const int32 BaseIdx = Face * 3;
            const int32 i0 = TrianglesPtr[BaseIdx];
            const int32 i1 = TrianglesPtr[BaseIdx + 1];
            const int32 i2 = TrianglesPtr[BaseIdx + 2];
            if (i0 >= 0 && i1 >= 0 && i2 >= 0 &&
                i0 < VertexCount && i1 < VertexCount && i2 < VertexCount)
            {
                ++ValidCount;
            }
        }

        if (ValidCount == 0)
        {
            return;
        }

        Builder.SetNumTriangles(ValidCount);
        auto Indices = OutStreams.FindChecked(RealtimeMesh::FRealtimeMeshStreams::Triangles)
                           .GetArrayView<RealtimeMesh::TIndex3<uint32>>();
        check(Indices.Num() == ValidCount);

        int32 Out = 0;
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            const int32 BaseIdx = Face * 3;
            const int32 i0 = TrianglesPtr[BaseIdx];
            const int32 i1 = TrianglesPtr[BaseIdx + 1];
            const int32 i2 = TrianglesPtr[BaseIdx + 2];
            if (i0 >= 0 && i1 >= 0 && i2 >= 0 &&
                i0 < VertexCount && i1 < VertexCount && i2 < VertexCount)
            {
                Indices[Out++] = RealtimeMesh::TIndex3<uint32>(i0, i1, i2);
            }
        }
    }
}

bool JUSYNCBuildRealtimeMeshStreams(const FJUSYNCMeshData& MeshData, RealtimeMesh::FRealtimeMeshStreamSet& OutStreams)
{
    if (!MeshData.IsValid() || MeshData.Vertices.Num() == 0 ||
        MeshData.Triangles.Num() < 3 || (MeshData.Triangles.Num() % 3) != 0)
    {
        return false;
    }

    auto Builder = RealtimeMesh::TRealtimeMeshBuilderLocal<uint32>(OutStreams);
    Builder.EnableTangents();
    Builder.EnableTexCoords();
    Builder.EnableColors();
    Builder.EnablePolyGroups();

    const int32 VertexCount = MeshData.Vertices.Num();
    const int32 TriCount = MeshData.Triangles.Num() / 3;
    Builder.ReserveNumVertices(VertexCount);
    Builder.ReserveNumTriangles(TriCount);
    const bool bHasNormals = MeshData.HasNormals() && MeshData.Normals.Num() == VertexCount;
    const bool bHasUVs = MeshData.HasUVs();
    const bool bHasVertexColors = MeshData.HasVertexColors();

    TArray<FVector3f> ComputedNormals;
    if (!bHasNormals)
    {
        ComputedNormals.Init(FVector3f::ZeroVector, VertexCount);

        const int32* TrianglesPtr = MeshData.Triangles.GetData();
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            int32 baseIdx = Face * 3;
            int32 i0 = TrianglesPtr[baseIdx];
            int32 i1 = TrianglesPtr[baseIdx + 1];
            int32 i2 = TrianglesPtr[baseIdx + 2];

            if (i0 < 0 || i1 < 0 || i2 < 0 || i0 >= VertexCount || i1 >= VertexCount || i2 >= VertexCount)
            {
                continue;
            }

            const FVector3f V0(MeshData.Vertices[i0]);
            const FVector3f V1(MeshData.Vertices[i1]);
            const FVector3f V2(MeshData.Vertices[i2]);
            const FVector3f FaceNormal = FVector3f::CrossProduct(V1 - V0, V2 - V0);

            if (FaceNormal.SquaredLength() > 1.e-12f)
            {
                ComputedNormals[i0] += FaceNormal;
                ComputedNormals[i1] += FaceNormal;
                ComputedNormals[i2] += FaceNormal;
            }
        }

        for (FVector3f& N : ComputedNormals)
        {
            N = N.GetSafeNormal();
            if (N.SquaredLength() < 1.e-12f)
            {
                N = FVector3f(0.0f, 0.0f, 1.0f);
            }
        }
    }

    JUSYNCSetVertexPositions(Builder, OutStreams, MeshData.Vertices);

    for (int32 i = 0; i < VertexCount; ++i)
    {
        FVector3f N = bHasNormals && MeshData.Normals.IsValidIndex(i)
            ? FVector3f(MeshData.Normals[i])
            : ComputedNormals[i];
        if (N.SquaredLength() < 1.e-12f)
        {
            N = FVector3f(0.0f, 0.0f, 1.0f);
        }
        Builder.SetNormal(i, N);

        if (bHasUVs && MeshData.UVs.IsValidIndex(i))
        {
            Builder.SetTexCoord(i, 0, FVector2DHalf(FVector2f(MeshData.UVs[i])));
        }
        else
        {
            Builder.SetTexCoord(i, 0, FVector2DHalf(FVector2f::ZeroVector));
        }
    }

    JUSYNCSetVertexColors(OutStreams, MeshData.VertexColors, bHasVertexColors, VertexCount);

    JUSYNCSetTriangleIndices(Builder, OutStreams, MeshData.Triangles, VertexCount);

    return true;
}

bool JUSYNCBuildRealtimeMeshStreams(const FJUSYNCCompactMeshData& MeshData, RealtimeMesh::FRealtimeMeshStreamSet& OutStreams)
{
    if (!MeshData.IsValid() || MeshData.Points.Num() == 0 ||
        MeshData.Triangles.Num() < 3 || (MeshData.Triangles.Num() % 3) != 0)
    {
        return false;
    }

    auto Builder = RealtimeMesh::TRealtimeMeshBuilderLocal<uint32, FPackedNormal, FVector2f, 3>(OutStreams);
    Builder.EnableTangents();
    Builder.EnableTexCoords();
    Builder.EnableColors();
    Builder.EnablePolyGroups();

    const int32 VertexCount = MeshData.Points.Num();
    const int32 TriCount = MeshData.Triangles.Num() / 3;
    Builder.ReserveNumVertices(VertexCount);
    Builder.ReserveNumTriangles(TriCount);
    const bool bHasNormals = MeshData.HasNormals();
    const bool bHasUVs = MeshData.HasUVs();
    const bool bHasVertexColors = MeshData.HasVertexColors();

    TArray<FVector3f> ComputedNormals;
    if (!bHasNormals)
    {
        ComputedNormals.Init(FVector3f::ZeroVector, VertexCount);

        const int32* TrianglesPtr = MeshData.Triangles.GetData();
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            int32 baseIdx = Face * 3;
            int32 i0 = TrianglesPtr[baseIdx];
            int32 i1 = TrianglesPtr[baseIdx + 1];
            int32 i2 = TrianglesPtr[baseIdx + 2];

            if (i0 < 0 || i1 < 0 || i2 < 0 || i0 >= VertexCount || i1 >= VertexCount || i2 >= VertexCount)
            {
                continue;
            }

            const FVector3f V0(MeshData.Points[i0]);
            const FVector3f V1(MeshData.Points[i1]);
            const FVector3f V2(MeshData.Points[i2]);
            const FVector3f FaceNormal = FVector3f::CrossProduct(V1 - V0, V2 - V0);

            if (FaceNormal.SquaredLength() > 1.e-12f)
            {
                ComputedNormals[i0] += FaceNormal;
                ComputedNormals[i1] += FaceNormal;
                ComputedNormals[i2] += FaceNormal;
            }
        }

        for (FVector3f& N : ComputedNormals)
        {
            N = N.GetSafeNormal();
            if (N.SquaredLength() < 1.e-12f)
            {
                N = FVector3f(0.0f, 0.0f, 1.0f);
            }
        }
    }

    JUSYNCSetVertexPositions(Builder, OutStreams, MeshData.Points);

    for (int32 i = 0; i < VertexCount; ++i)
    {
        FVector3f N = bHasNormals && MeshData.Normals.IsValidIndex(i)
            ? MeshData.Normals[i]
            : ComputedNormals[i];
        if (N.SquaredLength() < 1.e-12f)
        {
            N = FVector3f(0.0f, 0.0f, 1.0f);
        }
        Builder.SetNormal(i, N);
    }

    // Three interleaved FVector2f channels: channels 1 and 2 are always zero
    // on this path, so clear the stream once and write channel 0 only.
    {
        auto& TexCoords = OutStreams.FindChecked(RealtimeMesh::FRealtimeMeshStreams::TexCoords);
        check(TexCoords.GetStride() == sizeof(FVector2f) * 3);
        FVector2f* Raw = reinterpret_cast<FVector2f*>(TexCoords.GetData());
        if (VertexCount > 0)
        {
            FMemory::Memzero(Raw, static_cast<SIZE_T>(TexCoords.GetResourceDataSize()));
        }
        if (bHasUVs)
        {
            const FVector2f* Src = MeshData.UVs.GetData();
            for (int32 i = 0; i < VertexCount; ++i)
            {
                Raw[i * 3] = Src[i];
            }
        }
    }

    JUSYNCSetVertexColors(OutStreams, MeshData.VertexColors, bHasVertexColors, VertexCount);

    JUSYNCSetTriangleIndices(Builder, OutStreams, MeshData.Triangles, VertexCount);

    return true;
}

bool JUSYNCBuildRealtimeMeshStreams(const FJUSYNCCompactMeshData& MeshData, RealtimeMesh::FRealtimeMeshStreamSet& OutStreams, const TArray<FVector3f>* PrevPositions)
{
    if (!PrevPositions || PrevPositions->Num() == 0)
    {
        return JUSYNCBuildRealtimeMeshStreams(MeshData, OutStreams);
    }

    if (!MeshData.IsValid() || MeshData.Points.Num() == 0 ||
        MeshData.Triangles.Num() < 3 || (MeshData.Triangles.Num() % 3) != 0)
    {
        return false;
    }

    auto Builder = RealtimeMesh::TRealtimeMeshBuilderLocal<uint32, FPackedNormal, FVector2f, 3>(OutStreams);
    Builder.EnableTangents();
    Builder.EnableTexCoords();
    Builder.EnableColors();
    Builder.EnablePolyGroups();

    const int32 VertexCount = MeshData.Points.Num();
    const int32 TriCount = MeshData.Triangles.Num() / 3;
    Builder.ReserveNumVertices(VertexCount);
    Builder.ReserveNumTriangles(TriCount);
    const bool bHasNormals = MeshData.HasNormals();
    const bool bHasUVs = MeshData.HasUVs();
    const bool bHasVertexColors = MeshData.HasVertexColors();

    TArray<FVector3f> ComputedNormals;
    if (!bHasNormals)
    {
        ComputedNormals.Init(FVector3f::ZeroVector, VertexCount);

        const int32* TrianglesPtr = MeshData.Triangles.GetData();
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            int32 baseIdx = Face * 3;
            int32 i0 = TrianglesPtr[baseIdx];
            int32 i1 = TrianglesPtr[baseIdx + 1];
            int32 i2 = TrianglesPtr[baseIdx + 2];

            if (i0 < 0 || i1 < 0 || i2 < 0 || i0 >= VertexCount || i1 >= VertexCount || i2 >= VertexCount)
            {
                continue;
            }

            const FVector3f V0(MeshData.Points[i0]);
            const FVector3f V1(MeshData.Points[i1]);
            const FVector3f V2(MeshData.Points[i2]);
            const FVector3f FaceNormal = FVector3f::CrossProduct(V1 - V0, V2 - V0);

            if (FaceNormal.SquaredLength() > 1.e-12f)
            {
                ComputedNormals[i0] += FaceNormal;
                ComputedNormals[i1] += FaceNormal;
                ComputedNormals[i2] += FaceNormal;
            }
        }

        for (FVector3f& N : ComputedNormals)
        {
            N = N.GetSafeNormal();
            if (N.SquaredLength() < 1.e-12f)
            {
                N = FVector3f(0.0f, 0.0f, 1.0f);
            }
        }
    }

    JUSYNCSetVertexPositions(Builder, OutStreams, MeshData.Points);

    const TArray<FVector3f>& Prev = *PrevPositions;
    for (int32 i = 0; i < VertexCount; ++i)
    {
        FVector3f N = bHasNormals && MeshData.Normals.IsValidIndex(i)
            ? MeshData.Normals[i]
            : ComputedNormals[i];
        if (N.SquaredLength() < 1.e-12f)
        {
            N = FVector3f(0.0f, 0.0f, 1.0f);
        }
        Builder.SetNormal(i, N);

        Builder.SetTexCoord(i, 0, bHasUVs && MeshData.UVs.IsValidIndex(i)
            ? FVector2f(MeshData.UVs[i])
            : FVector2f::ZeroVector);

        const FVector3f PrevPos = Prev.IsValidIndex(i) ? Prev[i] : MeshData.Points[i];
        const FVector3f Delta = PrevPos - MeshData.Points[i];
        Builder.SetTexCoord(i, 1, FVector2f(Delta.X, Delta.Y));
        Builder.SetTexCoord(i, 2, FVector2f(Delta.Z, 0.f));
    }

    JUSYNCSetVertexColors(OutStreams, MeshData.VertexColors, bHasVertexColors, VertexCount);

    JUSYNCSetTriangleIndices(Builder, OutStreams, MeshData.Triangles, VertexCount);

    return true;
}

FString FJUSYNCMeshTopologySignature::ToString() const
{
    return FString::Printf(TEXT("verts=%d indices=%d hash=%08x attrs=%u"),
        VertexCount, IndexCount, IndexHash, AttributeMask);
}

FJUSYNCMeshTopologySignature JUSYNCComputeMeshTopologySignature(const FJUSYNCCompactMeshData& MeshData)
{
    FJUSYNCMeshTopologySignature Signature;
    Signature.VertexCount = MeshData.Points.Num();
    Signature.IndexCount = MeshData.Triangles.Num();

    if (Signature.IndexCount > 0)
    {
        // Hash indices, not vertices: moved points keep the signature.
        Signature.IndexHash = FCrc::MemCrc32(MeshData.Triangles.GetData(),
                                             static_cast<uint32>(Signature.IndexCount) * sizeof(int32));
    }

    Signature.AttributeMask =
        (MeshData.HasNormals() ? 1u : 0u) |
        (MeshData.HasUVs() ? 2u : 0u) |
        (MeshData.HasVertexColors() ? 4u : 0u);

    return Signature;
}

bool JUSYNCUpdateRealtimeMeshStreamsInPlace(
    RealtimeMesh::FRealtimeMeshStreamSet& Streams,
    const FJUSYNCCompactMeshData& MeshData,
    const TArray<FVector3f>* PrevPositions,
    TSet<FRealtimeMeshStreamKey>& OutChangedStreams)
{
    OutChangedStreams.Reset();

    const int32 VertexCount = MeshData.Points.Num();
    if (VertexCount <= 0)
    {
        return false;
    }

    // Validate before writing so a mismatch leaves the streams untouched.
    auto* PositionStream = Streams.Find(RealtimeMesh::FRealtimeMeshStreams::Position);
    if (!PositionStream)
    {
        return false;
    }

    auto Positions = PositionStream->GetArrayView<FVector3f>();
    if (Positions.Num() != VertexCount)
    {
        return false;
    }

    auto* ColorStream = Streams.Find(RealtimeMesh::FRealtimeMeshStreams::Color);
    if (ColorStream && ColorStream->GetArrayView<FColor>().Num() != VertexCount)
    {
        return false;
    }

    auto* TexCoordStream = Streams.Find(RealtimeMesh::FRealtimeMeshStreams::TexCoords);
    if (TexCoordStream)
    {
        if (TexCoordStream->GetStride() != sizeof(FVector2f) * 3
            || TexCoordStream->Num() != VertexCount)
        {
            return false;
        }
    }

    // --- positions ---------------------------------------------------------
    if (VertexCount > 0)
    {
        FMemory::Memcpy(Positions.GetData(), MeshData.Points.GetData(),
                        static_cast<SIZE_T>(VertexCount) * sizeof(FVector3f));
    }
    OutChangedStreams.Add(RealtimeMesh::FRealtimeMeshStreams::Position);

    // --- normals (packed into element 1 of the tangent stream) -------------
    if (Streams.Find(RealtimeMesh::FRealtimeMeshStreams::Tangents))
    {
        const bool bHasNormals = MeshData.HasNormals();

        TArray<FVector3f> ComputedNormals;
        if (!bHasNormals)
        {
            // Normals must follow the moved positions, as in the full build.
            ComputedNormals.Init(FVector3f::ZeroVector, VertexCount);
            const int32 TriCount = MeshData.Triangles.Num() / 3;
            const int32* TrianglesPtr = MeshData.Triangles.GetData();
            for (int32 Face = 0; Face < TriCount; ++Face)
            {
                const int32 BaseIdx = Face * 3;
                const int32 i0 = TrianglesPtr[BaseIdx];
                const int32 i1 = TrianglesPtr[BaseIdx + 1];
                const int32 i2 = TrianglesPtr[BaseIdx + 2];
                if (i0 < 0 || i1 < 0 || i2 < 0 ||
                    i0 >= VertexCount || i1 >= VertexCount || i2 >= VertexCount)
                {
                    continue;
                }

                const FVector3f V0 = MeshData.Points[i0];
                const FVector3f V1 = MeshData.Points[i1];
                const FVector3f V2 = MeshData.Points[i2];
                const FVector3f FaceNormal = FVector3f::CrossProduct(V1 - V0, V2 - V0);
                if (FaceNormal.SquaredLength() > 1.e-12f)
                {
                    ComputedNormals[i0] += FaceNormal;
                    ComputedNormals[i1] += FaceNormal;
                    ComputedNormals[i2] += FaceNormal;
                }
            }

            for (FVector3f& N : ComputedNormals)
            {
                N = N.GetSafeNormal();
                if (N.SquaredLength() < 1.e-12f)
                {
                    N = FVector3f(0.0f, 0.0f, 1.0f);
                }
            }
        }

        auto Builder = RealtimeMesh::TRealtimeMeshBuilderLocal<uint32, FPackedNormal, FVector2f, 3>(Streams);
        Builder.EnableTangents();
        for (int32 i = 0; i < VertexCount; ++i)
        {
            FVector3f N = bHasNormals && MeshData.Normals.IsValidIndex(i)
                ? MeshData.Normals[i]
                : ComputedNormals[i];
            if (N.SquaredLength() < 1.e-12f)
            {
                N = FVector3f(0.0f, 0.0f, 1.0f);
            }
            Builder.SetNormal(i, N);
        }
        OutChangedStreams.Add(RealtimeMesh::FRealtimeMeshStreams::Tangents);
    }

    // --- UVs + morph deltas (three channels, same as the full build) ------
    if (TexCoordStream)
    {
        FVector2f* Raw = reinterpret_cast<FVector2f*>(TexCoordStream->GetData());
        const bool bHasUVs = MeshData.HasUVs();
        const bool bHasPrev = PrevPositions && PrevPositions->Num() > 0;

        for (int32 i = 0; i < VertexCount; ++i)
        {
            Raw[i * 3] = bHasUVs ? MeshData.UVs[i] : FVector2f::ZeroVector;

            if (bHasPrev)
            {
                const FVector3f Prev = PrevPositions->IsValidIndex(i)
                    ? (*PrevPositions)[i]
                    : MeshData.Points[i];
                const FVector3f Delta = Prev - MeshData.Points[i];
                Raw[i * 3 + 1] = FVector2f(Delta.X, Delta.Y);
                Raw[i * 3 + 2] = FVector2f(Delta.Z, 0.f);
            }
            else
            {
                Raw[i * 3 + 1] = FVector2f::ZeroVector;
                Raw[i * 3 + 2] = FVector2f::ZeroVector;
            }
        }
        OutChangedStreams.Add(RealtimeMesh::FRealtimeMeshStreams::TexCoords);
    }

    // --- colours -----------------------------------------------------------
    if (ColorStream)
    {
        auto Colours = ColorStream->GetArrayView<FColor>();
        if (MeshData.HasVertexColors())
        {
            FMemory::Memcpy(Colours.GetData(), MeshData.VertexColors.GetData(),
                            static_cast<SIZE_T>(VertexCount) * sizeof(FColor));
        }
        else
        {
            FMemory::Memset(Colours.GetData(), 0xFF, static_cast<SIZE_T>(VertexCount) * sizeof(FColor));
        }
        OutChangedStreams.Add(RealtimeMesh::FRealtimeMeshStreams::Color);
    }

    return true;
}
