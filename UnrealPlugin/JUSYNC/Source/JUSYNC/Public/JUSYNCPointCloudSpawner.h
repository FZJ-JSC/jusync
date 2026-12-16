#pragma once

#include "CoreMinimal.h"
#include "Tickable.h"
#include "JUSYNCTypes.h"
#include "HAL/PlatformProcess.h"
#include "HAL/PlatformTime.h"
#include <atomic>
#include <memory>

#if WITH_ANARI_USD_MIDDLEWARE
#include "LidarPointCloud.h"
#include "LidarPointCloudComponent.h"
#endif

DECLARE_MULTICAST_DELEGATE_TwoParams(FOnPointCloudSpawned, const FString&, AActor*);

struct FPointCloudReadyEntry
{
#if WITH_ANARI_USD_MIDDLEWARE
    TArray64<FLidarPointCloudPoint> Points;
#endif
    FString ElementName;
    FString Key;
    int32 Rank;
    float PointSize;
    bool bSpawned;
    bool bNeedsRecolor;
    bool bPlaybackMorph;
    FJUSYNCPointCloudRef SourcePayload;

    FString SourceFile;
    uint64 SourceHashLo = 0;
    uint64 SourceHashHi = 0;

    bool bCloudApplied = false;

    TArray<FVector> Positions;
    TArray<float> Widths;

    FPointCloudReadyEntry()
        : Rank(0), PointSize(1.0f), bSpawned(false), bNeedsRecolor(false), bPlaybackMorph(false)
    {}
};

class JUSYNC_API FJUSYNCPointCloudSpawner : public FTickableGameObject
{
public:
    FJUSYNCPointCloudSpawner(TWeakObjectPtr<UObject> InOwner);
    virtual ~FJUSYNCPointCloudSpawner();

    bool EnqueuePointCloud(const FJUSYNCPointCloudData& PCData, int32 InRank = 0);
    bool EnqueuePointCloud(FJUSYNCPointCloudData&& PCData, int32 InRank = 0, bool bAllowNoGradient = false);

    bool EnqueuePointCloud(FJUSYNCPointCloudRef&& PCRef, int32 InRank = 0);
    bool EnqueuePointCloudForPlayback(FJUSYNCPointCloudRef&& PCRef, int32 InRank = 0);

    bool IsElementFiltered(const FString& ElementName) const;

    bool HasAppliedFileHash(const FString& Filename, uint64 HashLo, uint64 HashHi) const;

    void SetPlaybackMode(bool bEnabled) { bPlaybackMode = bEnabled; }
    bool IsPlaybackMode() const { return bPlaybackMode; }
    void EnterPlaybackMode();
    void PreparePointCloudForPlayback(const FString& Key);
    void SeedCloudDisplayPos(const FString& Key, AActor* InActor = nullptr);

    virtual void Tick(float DeltaTime) override;
    virtual ETickableTickType GetTickableTickType() const override { return ETickableTickType::Conditional; }
    virtual bool IsTickable() const override { return Owner.IsValid() && !bShuttingDown.load(); }
    virtual TStatId GetStatId() const override { RETURN_QUICK_DECLARE_CYCLE_STAT(FJUSYNCPointCloudSpawner, STATGROUP_Tickables); }

    void SetMaxPoolSize(int32 InMax) { MaxPoolSize = InMax; }
    void SetBudgetMs(float InBudget) { BudgetMs = InBudget; }

    void SetWarmCloudBudgetBytes(int64 InBytes);

    static int32 WarmCloudCountForBudget(int64 BudgetBytes, int64 AvgCloudBytes);
    void SetSpawnLocation(const FVector& In);
    void SetSpawnScale(float In) { SpawnScale = In; }
    const FVector& GetSpawnLocation() const { return SpawnLocation; }
    float GetSpawnScale() const { return SpawnScale; }

    void ReapplyTransformToAllActors();

    /** Union of the local-space bounds of every live point cloud, valid only if at least one has points. */
    FBox GetActiveCloudLocalBounds() const;

    void SetPointSize(float InSize) { PointSize = InSize; }
    void SetPointSizeBias(float InBias) { PointSizeBias = InBias; }
    void SetGapFillingStrength(float InStrength) { GapFillingStrength = InStrength; }
    void SetPerfLogging(bool InEnabled) { bPerfLogging = InEnabled; }
    void SetNormalCalculation(bool bEnabled, int32 InMaxPoints, int32 InQuality, float InNoiseTolerance, float InCooldownSeconds)
    {
        bCalculateNormals = bEnabled;
        MaxPointsForNormals = FMath::Max(0, InMaxPoints);
        NormalsQuality = FMath::Clamp(InQuality, 1, 100);
        NormalsNoiseTolerance = FMath::Max(0.0f, InNoiseTolerance);
        NormalsCooldownSeconds = FMath::Max(0.0f, InCooldownSeconds);
    }
#if WITH_ANARI_USD_MIDDLEWARE
    void SetPointShape(ELidarPointCloudSpriteShape InShape) { PointShape = InShape; }
    void SetPointOrientation(ELidarPointCloudSpriteOrientation InOrientation) { PointOrientation = InOrientation; }
    void SetPointScaling(ELidarPointCloudScalingMethod InScaling) { PointScaling = InScaling; }
    void ApplyVisualSettingsToComponent(ULidarPointCloudComponent* Comp) { ApplyVisualSettings(Comp); }

    void ApplyPointShapeToActiveActors(ELidarPointCloudSpriteShape InShape);

    void ApplySizingToActiveActors();
    void RequestNormalCalculation(ULidarPointCloud* Cloud, AActor* Actor, int32 PointCount) { MaybeCalculateNormals(Cloud, Actor, PointCount); }

    void ApplyNormalCalculationToActiveActors();
#endif

    void ClearAllActors();
    void WaitForCompletion(float TimeoutSeconds = 5.0f);

    void ClearPlaybackCloudReuse();

    void SetPointCloudsHidden(bool bHidden) { bPointCloudsHidden = bHidden; ApplyPointCloudsHiddenToActors(); }
    bool ArePointCloudsHidden() const { return bPointCloudsHidden; }

    void SetPointHueFilter(bool bEnabled, float HueDeg, float ToleranceDeg);

    void SetSpawnReveal(float Seconds, float StartScale);

    void SetGradientColorsEnabled(bool bEnabled);
    bool AreGradientColorsEnabled() const { return bGradientColorsEnabled; }

    void DestroyTrackedActor(AActor* Actor);

    void DestroyAllActors();

    void SetGradientLUT(const TArray<FColor>& InLUT);
    TArray<FColor> GetGradientLUT() const { FScopeLock Lock(&GradientMutex); return GradientLUT; }
    uint64 GetLUTVersion() const { FScopeLock Lock(&GradientMutex); return LUTVersion; }

    void RecolorGradientPendingActors();

    int32 GetGradientPendingCount() const { return GradientPendingData.Num(); }

    int32 GetReadyQueueCount() const { return ReadyQueue.Num(); }
    int32 GetActiveActorCount() const { return ActiveActors.Num(); }

    AActor* FindActorByElementKey(const FString& ElementKey) const;
    FString GetElementKeyForActor(AActor* Actor) const;

    void DrainReadyQueue();
    void DrainReadyQueueLocked();

    int32 GetInFlightBuildCount() const { return InFlightBuilds.Num(); }

    FOnPointCloudSpawned OnPointCloudSpawned;

private:
    TWeakObjectPtr<UObject> Owner;
    TArray<FPointCloudReadyEntry> ReadyQueue;
    FCriticalSection QueueMutex;
    mutable FCriticalSection GradientMutex;
    TArray<AActor*> AvailablePool;
    TSet<AActor*> ActiveActors;
    int32 MaxPoolSize;
    FVector SpawnLocation;
    float SpawnScale;
    float BudgetMs;
    float PointSize = 1.0f;
    float PointSizeBias = 0.035f;
    float GapFillingStrength = 0.0f;
    float ComputeSilhouetteScale(AActor* Actor) const;
    mutable float SilhouetteReferencePointSize = -1.0f;
    bool bPerfLogging = false;
    bool bPlaybackMode = false;
    bool bPointCloudsHidden = false;
    bool bPointHueFilter = false;
    bool bGradientColorsEnabled = true;
    float PointHue = 0.0f;
    float PointHueTolerance = 30.0f;
    void ApplyPointCloudsHiddenToActors();

    float SpawnRevealSeconds = 0.0f;
    float SpawnRevealStartScale = 0.15f;
    struct FSpawnRevealState
    {
        double StartSeconds = 0.0;
        bool bDone = false;
    };
    TMap<TWeakObjectPtr<AActor>, FSpawnRevealState> SpawnRevealStates;
    float EvaluateSpawnReveal(AActor* Actor, double NowSeconds);
    static bool HasRenderableCloud(AActor* Actor);

#if WITH_ANARI_USD_MIDDLEWARE
    void ApplyPointHueFilterToCloud(ULidarPointCloud* Cloud);
    void InvalidateColorOriginals(ULidarPointCloud* Cloud);
    void PrunePointColorOriginals();
    TMap<TWeakObjectPtr<UObject>, TArray<FColor>> PointColorOriginals;

    void ApplyGradientColorsToCloud(ULidarPointCloud* Cloud);
    void PruneGradientColorOriginals();
    TMap<TWeakObjectPtr<UObject>, TArray<FColor>> GradientColorOriginals;
#endif
#if WITH_ANARI_USD_MIDDLEWARE
    ELidarPointCloudSpriteShape PointShape = ELidarPointCloudSpriteShape::Circle;
    ELidarPointCloudSpriteOrientation PointOrientation = ELidarPointCloudSpriteOrientation::PreferFacingCamera;
    ELidarPointCloudScalingMethod PointScaling = ELidarPointCloudScalingMethod::PerNodeAdaptive;
    bool bCalculateNormals = false;
    int32 MaxPointsForNormals = 1000000;
    int32 NormalsQuality = 10;
    float NormalsNoiseTolerance = 0.05f;
    float NormalsCooldownSeconds = 2.0f;
    TMap<AActor*, double> LastNormalCalcTime;
    void MaybeCalculateNormals(ULidarPointCloud* Cloud, AActor* Actor, int32 PointCount);
    int32 LastFixedSizeState = -999999;
    float LastFixedScreenSize = -999999.0f;
    float LastCloudEmissiveFloor = -999999.0f;
#endif
    std::atomic<bool> bShuttingDown{false};
    std::atomic<int32> InFlightTasks{0};
    std::shared_ptr<std::atomic<int32>> AsyncBuildsOutstanding = std::make_shared<std::atomic<int32>>(0);
    std::shared_ptr<std::atomic<bool>> AsyncBuildsAlive = std::make_shared<std::atomic<bool>>(true);

    bool BeginTask();
    void EndTask();

    TArray<FColor> GradientLUT;
    uint64 LUTVersion = 0;
    TSet<AActor*> GradientPendingActors;
    struct FRecolorData { TArray<FVector> Positions; TArray<float> Widths; };
    TMap<AActor*, FRecolorData> GradientPendingData;

    TMap<FString, AActor*> ElementToActor;
    TMap<AActor*, FString> ActorToElement;

    TMap<FString, TPair<uint64, uint64>> AppliedFileHashes;

#if WITH_ANARI_USD_MIDDLEWARE
    struct FInFlightCloudBuild
    {

        TArray64<FLidarPointCloudPoint>* Points = nullptr;
        TUniquePtr<TStrongObjectPtr<UObject>> CloudRef;
        TWeakObjectPtr<AActor> Actor;
        FPointCloudReadyEntry PendingReplacement;
        FJUSYNCPointCloudRef SourcePayload;
        double BuildStarted = 0.0;
        bool bEverSwapped = false;
        bool bHasPending = false;
        bool bBuilding = false;
        uint64 Generation = 0;

        double EarliestApply = 0.0;
        bool bDeferred = false;
        bool bChainStep = false;
        bool bChainFinal = false;
        bool bChainAborted = false;
        TArray<FVector3f> RampPos;

        ~FInFlightCloudBuild() { delete Points; Points = nullptr; }
    };
    TMap<FString, TSharedRef<FInFlightCloudBuild>> InFlightBuilds;
    uint64 NextCloudBuildGeneration = 0;

    struct FCloudRampChain
    {
        FPointCloudReadyEntry Entry;  // the real sample, held for the final step
        TArray<FVector3f> PrevPos;
        AActor* Actor = nullptr;
        double T0 = 0.0;
        double Duration = 0.0;
        int32 Step = 0;
        int32 TotalSteps = 2;  // interpolated steps + 1 final
        bool bFinalKicked = false;
    };
    TMap<FString, FCloudRampChain> RampChains;

    TMap<FString, TArray<FVector3f>> CloudDisplayPos;
    TMap<FString, TArray<uint64>> CloudDisplayIds;
    TMap<FString, TArray<uint64>> CloudSlotIds;
    TMap<FString, double> CloudLastArrival;

    struct FCloudSmoothMorph
    {
        TArray<FVector3f> Start;
        TArray<FVector3f> End;
        TArray<FColor> NewColors;
        TWeakObjectPtr<AActor> Actor;
        double T0 = 0.0;
        double Duration = 0.0;
    };
    TMap<FString, FCloudSmoothMorph> SmoothMorphs;

    TMap<FString, TArray<int32>> CloudWalkInputIdx;

    bool StartCloudSmoothMorph(const FString& Key, FPointCloudReadyEntry& Entry, AActor* Actor,
                               double T0, double Duration);
    void AdvanceCloudSmoothMorphs(double NowSeconds);

    void StartAsyncCloudBuild(const FString& Key, FPointCloudReadyEntry&& Entry, AActor* Actor,
                              double EarliestApply = 0.0, bool bChainStep = false, bool bChainFinal = false);
    void OnAsyncCloudBuildFinished(const FString& Key, uint64 Generation, bool bSuccess);

    bool ShouldStartCloudRamp(const FString& Key, double NowSeconds) const;
    void KickRampStep(const FString& Key, FCloudRampChain& Chain);
    void AbortDeferredSwap(const FString& Key);
    void DiscardInFlightCloud(const FString& Key);
    void TickCloudRamps(double NowSeconds);

    struct FPlaybackCloudReuse
    {
        double LastUsedSeconds = 0.0;
        FString Key;
        FJUSYNCPointCloudRef Payload;
        TStrongObjectPtr<UObject> Cloud;
    };
    TArray<FPlaybackCloudReuse> PlaybackCloudReuse;
    static constexpr int32 MaxPlaybackCloudReuse = 24;  // legacy pool size
    int64 WarmCloudBudgetBytes = 0;  // 0 = legacy fixed-size pool
    int64 WarmCloudAvgBytes = 0;  // EMA of stored payload sizes
    static constexpr int32 MinWarmClouds = 8;
    static constexpr int32 MaxWarmCloudsHardCap = 128;
    int32 FindEvictableReuseIndex();
    static int64 EstimatePayloadBytes(const FJUSYNCPointCloudRef& Payload);

    int32 FindPlaybackReuseIndex(const FJUSYNCPointCloudRef& Payload) const;
    bool TryDisplayCachedPlaybackCloud(const FJUSYNCPointCloudRef& Payload, const FString& Key);
    void StorePlaybackCloud(const FString& Key, FJUSYNCPointCloudRef&& Payload, UObject* Cloud);
    bool IsPlaybackCachedCloud(const UObject* Cloud) const;
#endif

    struct FPendingNoColorCloud
    {
        FJUSYNCPointCloudData Data;
        int32 Rank = 0;
        double QueuedTime = 0.0;
    };
    TArray<FPendingNoColorCloud> PendingNoColorClouds;

    void UntrackActorElement(AActor* Actor);

    void ApplyTransformToActor(AActor* Actor);

    AActor* AllocateActor();
    void ReleaseActor(AActor*);
    void FlushExpiredNoColorClouds();
#if WITH_ANARI_USD_MIDDLEWARE
    ULidarPointCloud* GetOrCreateCloudForComponent(ULidarPointCloudComponent* Comp);
    void ApplyVisualSettings(ULidarPointCloudComponent* Comp);
    void ApplyVisualSettingsToActor(AActor* Actor);
    void EnsureCloudEmissiveFloor();
#endif
};
