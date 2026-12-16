#include "CoreMinimal.h"
#include "Misc/AutomationTest.h"

#include "JUSYNCStreamBuilder.h"
#include "JUSYNCTypes.h"
#include "RealtimeMeshSimple.h"

#if WITH_DEV_AUTOMATION_TESTS

namespace
{
    bool StreamSetsEqual(const RealtimeMesh::FRealtimeMeshStreamSet& A,
                         const RealtimeMesh::FRealtimeMeshStreamSet& B,
                         FString& OutDiff)
    {
        const TSet<FRealtimeMeshStreamKey> KeysA = A.GetStreamKeys();
        const TSet<FRealtimeMeshStreamKey> KeysB = B.GetStreamKeys();
        if (KeysA.Num() != KeysB.Num())
        {
            OutDiff = FString::Printf(TEXT("stream count %d vs %d"), KeysA.Num(), KeysB.Num());
            return false;
        }

        for (const FRealtimeMeshStreamKey& Key : KeysA)
        {
            const RealtimeMesh::FRealtimeMeshStream* SA = A.Find(Key);
            const RealtimeMesh::FRealtimeMeshStream* SB = B.Find(Key);
            if (!SA || !SB)
            {
                OutDiff = FString::Printf(TEXT("missing stream %s"), *Key.ToString());
                return false;
            }
            if (SA->Num() != SB->Num())
            {
                OutDiff = FString::Printf(TEXT("%s num %d vs %d"), *Key.ToString(), SA->Num(), SB->Num());
                return false;
            }
            if (!(SA->GetLayout() == SB->GetLayout()))
            {
                OutDiff = FString::Printf(TEXT("%s layout mismatch"), *Key.ToString());
                return false;
            }
            const uint32 SizeA = SA->GetResourceDataSize();
            const uint32 SizeB = SB->GetResourceDataSize();
            if (SizeA != SizeB)
            {
                OutDiff = FString::Printf(TEXT("%s size %u vs %u"), *Key.ToString(), SizeA, SizeB);
                return false;
            }
            if (SizeA > 0 && FMemory::Memcmp(SA->GetData(), SB->GetData(), SizeA) != 0)
            {
                OutDiff = FString::Printf(TEXT("%s bytes differ"), *Key.ToString());
                return false;
            }
        }

        return true;
    }

    FJUSYNCCompactMeshData MakeCompactMesh()
    {
        FJUSYNCCompactMeshData Mesh;
        Mesh.ElementName = TEXT("TestMesh");
        Mesh.Points =
        {
            FVector3f(0.f, 0.f, 0.f),
            FVector3f(100.f, 0.f, 0.f),
            FVector3f(100.f, 100.f, 0.f),
            FVector3f(0.f, 100.f, 0.f),
            FVector3f(25.f, 50.f, 10.f)
        };
        Mesh.Normals =
        {
            FVector3f(0.f, 0.f, 1.f),
            FVector3f(0.f, 0.f, 1.f),
            FVector3f(0.f, 0.f, 1.f),
            FVector3f(0.f, 0.f, 1.f),
            FVector3f(0.f, 0.f, 0.f) // forces the zero-normal fallback
        };
        Mesh.UVs =
        {
            FVector2f(0.f, 0.f),
            FVector2f(1.f, 0.f),
            FVector2f(1.f, 1.f),
            FVector2f(0.f, 1.f),
            FVector2f(0.25f, 0.5f)
        };
        Mesh.VertexColors =
        {
            FColor::Red,
            FColor::Green,
            FColor::Blue,
            FColor::White,
            FColor(10, 20, 30, 40)
        };
        Mesh.Triangles =
        {
            0, 1, 2,
            0, 2, 3,
            0, 0, 4,   // valid degenerate
            0, 1, 99   // out of range, must be skipped
        };
        return Mesh;
    }

    FJUSYNCMeshData MakeFullMesh()
    {
        const FJUSYNCCompactMeshData Compact = MakeCompactMesh();
        FJUSYNCMeshData Mesh;
        Mesh.ElementName = Compact.ElementName;
        Mesh.TypeName = TEXT("Mesh");
        for (const FVector3f& P : Compact.Points)
        {
            Mesh.Vertices.Add(FVector(P));
        }
        for (const FVector3f& N : Compact.Normals)
        {
            Mesh.Normals.Add(FVector(N));
        }
        for (const FVector2f& UV : Compact.UVs)
        {
            Mesh.UVs.Add(FVector2D(UV));
        }
        Mesh.VertexColors = Compact.VertexColors;
        Mesh.Triangles = Compact.Triangles;
        return Mesh;
    }

    // Reference implementation: the previous per-vertex builder path.
    void BuildReferenceCompact(const FJUSYNCCompactMeshData& MeshData,
                               RealtimeMesh::FRealtimeMeshStreamSet& OutStreams,
                               const TArray<FVector3f>* PrevPositions)
    {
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
        const bool bHasPrev = PrevPositions && PrevPositions->Num() > 0;

        TArray<FVector3f> ComputedNormals;
        if (!bHasNormals)
        {
            ComputedNormals.Init(FVector3f::ZeroVector, VertexCount);
            const int32* TrianglesPtr = MeshData.Triangles.GetData();
            for (int32 Face = 0; Face < TriCount; ++Face)
            {
                const int32 BaseIdx = Face * 3;
                const int32 i0 = TrianglesPtr[BaseIdx];
                const int32 i1 = TrianglesPtr[BaseIdx + 1];
                const int32 i2 = TrianglesPtr[BaseIdx + 2];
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

        for (int32 i = 0; i < VertexCount; ++i)
        {
            Builder.AddVertex(MeshData.Points[i]);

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

            if (bHasPrev)
            {
                const FVector3f PrevPos = PrevPositions->IsValidIndex(i) ? (*PrevPositions)[i] : MeshData.Points[i];
                const FVector3f Delta = PrevPos - MeshData.Points[i];
                Builder.SetTexCoord(i, 1, FVector2f(Delta.X, Delta.Y));
                Builder.SetTexCoord(i, 2, FVector2f(Delta.Z, 0.f));
            }
            else
            {
                Builder.SetTexCoord(i, 1, FVector2f::ZeroVector);
                Builder.SetTexCoord(i, 2, FVector2f::ZeroVector);
            }

            Builder.SetColor(i, bHasVertexColors && MeshData.VertexColors.IsValidIndex(i)
                ? MeshData.VertexColors[i]
                : FColor::White);
        }

        const int32* TrianglesPtr = MeshData.Triangles.GetData();
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            const int32 BaseIdx = Face * 3;
            const int32 i0 = TrianglesPtr[BaseIdx];
            const int32 i1 = TrianglesPtr[BaseIdx + 1];
            const int32 i2 = TrianglesPtr[BaseIdx + 2];
            if (i0 >= 0 && i1 >= 0 && i2 >= 0 &&
                i0 < VertexCount && i1 < VertexCount && i2 < VertexCount)
            {
                Builder.AddTriangle(i0, i1, i2);
            }
        }
    }

    void BuildReferenceFull(const FJUSYNCMeshData& MeshData,
                            RealtimeMesh::FRealtimeMeshStreamSet& OutStreams)
    {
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

        for (int32 i = 0; i < VertexCount; ++i)
        {
            Builder.AddVertex(FVector3f(MeshData.Vertices[i]));

            FVector3f N = bHasNormals && MeshData.Normals.IsValidIndex(i)
                ? FVector3f(MeshData.Normals[i])
                : FVector3f(0.0f, 0.0f, 1.0f);
            if (N.SquaredLength() < 1.e-12f)
            {
                N = FVector3f(0.0f, 0.0f, 1.0f);
            }
            Builder.SetNormal(i, N);

            Builder.SetTexCoord(i, 0, bHasUVs && MeshData.UVs.IsValidIndex(i)
                ? FVector2DHalf(FVector2f(MeshData.UVs[i]))
                : FVector2DHalf(FVector2f::ZeroVector));

            Builder.SetColor(i, bHasVertexColors && MeshData.VertexColors.IsValidIndex(i)
                ? MeshData.VertexColors[i]
                : FColor::White);
        }

        const int32* TrianglesPtr = MeshData.Triangles.GetData();
        for (int32 Face = 0; Face < TriCount; ++Face)
        {
            const int32 BaseIdx = Face * 3;
            const int32 i0 = TrianglesPtr[BaseIdx];
            const int32 i1 = TrianglesPtr[BaseIdx + 1];
            const int32 i2 = TrianglesPtr[BaseIdx + 2];
            if (i0 >= 0 && i1 >= 0 && i2 >= 0 &&
                i0 < VertexCount && i1 < VertexCount && i2 < VertexCount)
            {
                Builder.AddTriangle(i0, i1, i2);
            }
        }
    }
}

IMPLEMENT_SIMPLE_AUTOMATION_TEST(FJUSYNCStreamBuilderBulkMatchesPerVertexTest,
                                 "JUSYNC.StreamBuilder.BulkMatchesPerVertex",
                                 EAutomationTestFlags::EditorContext | EAutomationTestFlags::EngineFilter)

bool FJUSYNCStreamBuilderBulkMatchesPerVertexTest::RunTest(const FString& Parameters)
{
    {
        const FJUSYNCCompactMeshData Mesh = MakeCompactMesh();

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        BuildReferenceCompact(Mesh, Reference, nullptr);

        RealtimeMesh::FRealtimeMeshStreamSet Bulk;
        TestTrue(TEXT("compact build succeeds"), JUSYNCBuildRealtimeMeshStreams(Mesh, Bulk));

        FString Diff;
        const bool bEqual = StreamSetsEqual(Reference, Bulk, Diff);
        TestTrue(*FString::Printf(TEXT("compact streams identical (%s)"), *Diff), bEqual);
    }

    {
        const FJUSYNCCompactMeshData Mesh = MakeCompactMesh();

        TArray<FVector3f> PrevPositions;
        for (const FVector3f& P : Mesh.Points)
        {
            PrevPositions.Add(P + FVector3f(1.f, 2.f, 3.f));
        }

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        BuildReferenceCompact(Mesh, Reference, &PrevPositions);

        RealtimeMesh::FRealtimeMeshStreamSet Bulk;
        TestTrue(TEXT("morph build succeeds"),
                 JUSYNCBuildRealtimeMeshStreams(Mesh, Bulk, &PrevPositions));

        FString Diff;
        const bool bEqual = StreamSetsEqual(Reference, Bulk, Diff);
        TestTrue(*FString::Printf(TEXT("morph streams identical (%s)"), *Diff), bEqual);
    }

    {
        const FJUSYNCMeshData Mesh = MakeFullMesh();

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        BuildReferenceFull(Mesh, Reference);

        RealtimeMesh::FRealtimeMeshStreamSet Bulk;
        TestTrue(TEXT("full build succeeds"), JUSYNCBuildRealtimeMeshStreams(Mesh, Bulk));

        FString Diff;
        const bool bEqual = StreamSetsEqual(Reference, Bulk, Diff);
        TestTrue(*FString::Printf(TEXT("full streams identical (%s)"), *Diff), bEqual);
    }

    // Bulk colour/UV writes must match the per-vertex fallbacks too.
    {
        FJUSYNCCompactMeshData Mesh = MakeCompactMesh();
        Mesh.UVs.Empty();
        Mesh.VertexColors.Empty();

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        BuildReferenceCompact(Mesh, Reference, nullptr);

        RealtimeMesh::FRealtimeMeshStreamSet Bulk;
        TestTrue(TEXT("no-uv build succeeds"), JUSYNCBuildRealtimeMeshStreams(Mesh, Bulk));

        FString Diff;
        const bool bEqual = StreamSetsEqual(Reference, Bulk, Diff);
        TestTrue(*FString::Printf(TEXT("no-uv streams identical (%s)"), *Diff), bEqual);
    }

    {
        FJUSYNCCompactMeshData Mesh = MakeCompactMesh();
        Mesh.UVs.SetNum(2);
        Mesh.VertexColors.SetNum(1);

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        BuildReferenceCompact(Mesh, Reference, nullptr);

        RealtimeMesh::FRealtimeMeshStreamSet Bulk;
        TestTrue(TEXT("short-attribute build succeeds"), JUSYNCBuildRealtimeMeshStreams(Mesh, Bulk));

        FString Diff;
        const bool bEqual = StreamSetsEqual(Reference, Bulk, Diff);
        TestTrue(*FString::Printf(TEXT("short-attribute streams identical (%s)"), *Diff), bEqual);
    }

    return true;
}

IMPLEMENT_SIMPLE_AUTOMATION_TEST(FJUSYNCTopologySignatureTest,
                                 "JUSYNC.Topology.SignatureTracksTopologyOnly",
                                 EAutomationTestFlags::EditorContext | EAutomationTestFlags::EngineFilter)

bool FJUSYNCTopologySignatureTest::RunTest(const FString& Parameters)
{
    const FJUSYNCCompactMeshData Base = MakeCompactMesh();
    const FJUSYNCMeshTopologySignature BaseSig = JUSYNCComputeMeshTopologySignature(Base);
    TestTrue(TEXT("base signature is valid"), BaseSig.IsValid());
    TestEqual(TEXT("vertex count"), BaseSig.VertexCount, Base.Points.Num());
    TestEqual(TEXT("index count"), BaseSig.IndexCount, Base.Triangles.Num());

    // Moving points, recolouring and re-normalling must NOT look like a
    // topology change: the index buffer and the stream layout are unchanged.
    {
        FJUSYNCCompactMeshData Moved = Base;
        for (FVector3f& P : Moved.Points)
        {
            P += FVector3f(7.f, -3.f, 2.5f);
        }
        for (FVector3f& N : Moved.Normals)
        {
            N = -N;
        }
        for (FColor& C : Moved.VertexColors)
        {
            C = FColor(C.R / 2, C.G, 255 - C.B, C.A);
        }
        Moved.UVs[0] = FVector2f(0.5f, 0.25f);

        const FJUSYNCMeshTopologySignature Sig = JUSYNCComputeMeshTopologySignature(Moved);
        TestTrue(TEXT("moved points keep the signature"), Sig == BaseSig);
    }

    // Re-winding a triangle changes the index buffer and must be detected.
    {
        FJUSYNCCompactMeshData Rewound = Base;
        Swap(Rewound.Triangles[1], Rewound.Triangles[2]);

        const FJUSYNCMeshTopologySignature Sig = JUSYNCComputeMeshTopologySignature(Rewound);
        TestFalse(TEXT("rewound index buffer changes the signature"), Sig == BaseSig);
    }

    // Extra triangles change the index buffer and must be detected.
    {
        FJUSYNCCompactMeshData More = Base;
        More.Triangles.Add(1);
        More.Triangles.Add(2);
        More.Triangles.Add(3);

        const FJUSYNCMeshTopologySignature Sig = JUSYNCComputeMeshTopologySignature(More);
        TestFalse(TEXT("added triangles change the signature"), Sig == BaseSig);
    }

    // A different vertex count is a topology change even with the same indices.
    {
        FJUSYNCCompactMeshData Fewer = Base;
        Fewer.Points.RemoveAt(Fewer.Points.Num() - 1);
        Fewer.Normals.RemoveAt(Fewer.Normals.Num() - 1);

        const FJUSYNCMeshTopologySignature Sig = JUSYNCComputeMeshTopologySignature(Fewer);
        TestFalse(TEXT("vertex count change is detected"), Sig == BaseSig);
    }

    // Losing an attribute changes the stream layout, so it must rebuild.
    {
        FJUSYNCCompactMeshData NoColors = Base;
        NoColors.VertexColors.Empty();

        const FJUSYNCMeshTopologySignature Sig = JUSYNCComputeMeshTopologySignature(NoColors);
        TestFalse(TEXT("dropping vertex colours changes the signature"), Sig == BaseSig);
    }

    return true;
}

IMPLEMENT_SIMPLE_AUTOMATION_TEST(FJUSYNCInPlaceStreamUpdateTest,
                                 "JUSYNC.Topology.InPlaceUpdateMatchesFullBuild",
                                 EAutomationTestFlags::EditorContext | EAutomationTestFlags::EngineFilter)

bool FJUSYNCInPlaceStreamUpdateTest::RunTest(const FString& Parameters)
{
    const FJUSYNCCompactMeshData First = MakeCompactMesh();

    // Same topology, every position moved: this is the plasma-wakefield case.
    FJUSYNCCompactMeshData Moved = First;
    for (int32 i = 0; i < Moved.Points.Num(); ++i)
    {
        Moved.Points[i] += FVector3f(10.f * (i + 1), -2.f, 0.5f * i);
    }

    // The two frames must agree on topology, otherwise the fast path is not
    // allowed to run at all.
    TestTrue(TEXT("moved frame keeps topology"),
             JUSYNCComputeMeshTopologySignature(First) == JUSYNCComputeMeshTopologySignature(Moved));

    {
        RealtimeMesh::FRealtimeMeshStreamSet Streams;
        TestTrue(TEXT("initial build succeeds"), JUSYNCBuildRealtimeMeshStreams(First, Streams));

        TSet<FRealtimeMeshStreamKey> Changed;
        TestTrue(TEXT("in-place update succeeds"),
                 JUSYNCUpdateRealtimeMeshStreamsInPlace(Streams, Moved, nullptr, Changed));
        TestTrue(TEXT("positions are reported as changed"),
                 Changed.Contains(RealtimeMesh::FRealtimeMeshStreams::Position));
        TestFalse(TEXT("the index buffer is not re-uploaded"),
                  Changed.Contains(RealtimeMesh::FRealtimeMeshStreams::Triangles));

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        TestTrue(TEXT("reference build succeeds"), JUSYNCBuildRealtimeMeshStreams(Moved, Reference));

        FString Diff;
        TestTrue(*FString::Printf(TEXT("in-place streams identical (%s)"), *Diff),
                 StreamSetsEqual(Reference, Streams, Diff));
    }

    // Same check on the morph path, where the delta rides in texcoord channels
    // 1 and 2.
    {
        RealtimeMesh::FRealtimeMeshStreamSet Streams;
        TestTrue(TEXT("initial morph build succeeds"), JUSYNCBuildRealtimeMeshStreams(First, Streams));

        TArray<FVector3f> PrevPositions;
        PrevPositions.Reserve(First.Points.Num());
        for (const FVector3f& P : First.Points)
        {
            PrevPositions.Add(P + FVector3f(-1.f, 4.f, 2.f));
        }

        TSet<FRealtimeMeshStreamKey> Changed;
        TestTrue(TEXT("in-place morph update succeeds"),
                 JUSYNCUpdateRealtimeMeshStreamsInPlace(Streams, Moved, &PrevPositions, Changed));
        TestTrue(TEXT("morph deltas are reported as changed"),
                 Changed.Contains(RealtimeMesh::FRealtimeMeshStreams::TexCoords));

        RealtimeMesh::FRealtimeMeshStreamSet Reference;
        TestTrue(TEXT("reference morph build succeeds"),
                 JUSYNCBuildRealtimeMeshStreams(Moved, Reference, &PrevPositions));

        FString Diff;
        TestTrue(*FString::Printf(TEXT("in-place morph streams identical (%s)"), *Diff),
                 StreamSetsEqual(Reference, Streams, Diff));
    }

    // A vertex-count mismatch must be refused so the caller falls back to a
    // full rebuild instead of writing out of bounds.
    {
        RealtimeMesh::FRealtimeMeshStreamSet Streams;
        TestTrue(TEXT("initial build succeeds"), JUSYNCBuildRealtimeMeshStreams(First, Streams));

        FJUSYNCCompactMeshData Truncated = Moved;
        Truncated.Points.SetNum(2);

        TSet<FRealtimeMeshStreamKey> Changed;
        TestFalse(TEXT("vertex-count mismatch is refused"),
                  JUSYNCUpdateRealtimeMeshStreamsInPlace(Streams, Truncated, nullptr, Changed));
    }

    return true;
}

#endif // WITH_DEV_AUTOMATION_TESTS
