#if DEV
// Adapted from tm-mcp-pack-visual/src/TestKit.as. Openplanet's own [Test]
// runner supplies a context; the DEV driver passes null. Test bodies must
// ignore the context and throw on assertion failures.
namespace Tests {
    funcdef void TestFn(Tests::Context@ ctx);

    class TestEntry {
        string name;
        TestFn@ fn;
        TestEntry(const string &in name, TestFn@ fn) {
            this.name = name;
            @this.fn = fn;
        }
    }

    TestEntry@[] g_registry;

    void Reg(const string &in name, TestFn@ fn) {
        g_registry.InsertLast(TestEntry(name, fn));
    }

    void RegisterAll() {
        if (g_registry.Length > 0) return;
        Reg("Err_HasCodeAndPath", Err_HasCodeAndPath);
        Reg("ParseColor_Named", ParseColor_Named);
        Reg("ParseColor_HexAlpha", ParseColor_HexAlpha);
        Reg("ParseColor_RejectsBad", ParseColor_RejectsBad);
        Reg("SrgbToLinear_Endpoints", SrgbToLinear_Endpoints);
        Reg("ParseColor_Palette", ParseColor_Palette);
        Reg("ColorName_OnlyPairedDefaults", ColorName_OnlyPairedDefaults);
        Reg("Num_OutOfRangeRecordsPath", Num_OutOfRangeRecordsPath);
        Reg("Num_DistinguishesMissingFromWrongType", Num_DistinguishesMissingFromWrongType);
        Reg("Num_BoundsAtFloatPrecision", Num_BoundsAtFloatPrecision);
        Reg("Bool_DoesNotCoerce", Bool_DoesNotCoerce);
        Reg("Enum_RequiresAllowedString", Enum_RequiresAllowedString);
        Reg("Id_RejectsLeadingDot", Id_RejectsLeadingDot);
        Reg("Id_EnforcesLengthAndAlphabet", Id_EnforcesLengthAndAlphabet);
        Reg("NoUnknownKeys_NamesTheKey", NoUnknownKeys_NamesTheKey);
        Reg("Vec3_RejectsNonFinite", Vec3_RejectsNonFinite);
        Reg("Vec3_RejectsNonFiniteNumber", Vec3_RejectsNonFiniteNumber);
        Reg("Vec3_RejectsOverCoordinateLimit", Vec3_RejectsOverCoordinateLimit);
        Reg("Vec3_RequiresThreeComponents", Vec3_RequiresThreeComponents);
        Reg("Vec3_OnlyRequiresPresentWhenRequested", Vec3_OnlyRequiresPresentWhenRequested);
        Reg("V_KeepsFirstErrorAndDefaultsLaterReads", V_KeepsFirstErrorAndDefaultsLaterReads);
        Reg("V_RejectsNonObjectRoot", V_RejectsNonObjectRoot);
        Reg("Sample_Reversal", Sample_Reversal);
        Reg("Sample_OpenEnds", Sample_OpenEnds);
        Reg("Sample_JoinUsesUnitDirections", Sample_JoinUsesUnitDirections);
        Reg("Sample_PreservesSmallDistanceAtLargeS", Sample_PreservesSmallDistanceAtLargeS);
        Reg("Sample_ZeroLengthAndNull", Sample_ZeroLengthAndNull);
        Reg("Closed_RepeatEqualsNoRepeat", Closed_RepeatEqualsNoRepeat);
        Reg("Dedup_1mm", Dedup_1mm);
        Reg("Catmull_PassesThroughPoints", Catmull_PassesThroughPoints);
        Reg("Catmull_ChordError2cm", Catmull_ChordError2cm);
        Reg("Catmull_SpanSubdivisionCap", Catmull_SpanSubdivisionCap);
        Reg("Degenerate_AllSamePoint", Degenerate_AllSamePoint);
        Reg("Limit_16384", Limit_16384);
        Reg("Limit_16384_ExactBoundary", Limit_16384_ExactBoundary);
        Reg("BuildPath_InputLimit2048", BuildPath_InputLimit2048);
        Reg("Clamp_And_Wrap", Clamp_And_Wrap);
        Reg("Sample_TinyNegativeClosed", Sample_TinyNegativeClosed);
        Reg("SpacedS_GridAndSeam", SpacedS_GridAndSeam);
        Reg("SpacedS_FloatNoisySeam", SpacedS_FloatNoisySeam);
        Reg("SpacedS_4096", SpacedS_4096);
        Reg("Box_ExactlyOneForm", Box_ExactlyOneForm);
        Reg("ZeroSize_IsDegenerate", ZeroSize_IsDegenerate);
        Reg("Path_ChevronOnTubeRejected", Path_ChevronOnTubeRejected);
        Reg("Sphere_ExactlyOneOfCenterFollowAnchor", Sphere_ExactlyOneOfCenterFollowAnchor);
        Reg("Bad_PathDefaultsToStaticDash", Bad_PathDefaultsToStaticDash);
        Reg("Focus_WidthIs1_5x", Focus_WidthIs1_5x);
        Reg("Neutral_RingWidthIs0_6x", Neutral_RingWidthIs0_6x);
        Reg("Patch_BadToGood_ClearsDerivedDash", Patch_BadToGood_ClearsDerivedDash);
        Reg("Put_CanonicalKeepsDash", Put_CanonicalKeepsDash);
        Reg("Callout_SizeRange", Callout_SizeRange);
        Reg("Visibility_Removed", Visibility_Removed);
        Reg("Canonical_RoundTripsThroughPut", Canonical_RoundTripsThroughPut);
        Reg("Create_DuplicateName_SceneExists", Create_DuplicateName_SceneExists);
        Reg("Create_ReplaceTrue", Create_ReplaceTrue);
        Reg("Namespaces_AreIsolated", Namespaces_AreIsolated);
        Reg("ApplyScene_IsAtomic", ApplyScene_IsAtomic);
        Reg("ApplyScene_RemoveWithRetargetSucceeds", ApplyScene_RemoveWithRetargetSucceeds);
        Reg("ApplyScene_RemoveDependencyRejected", ApplyScene_RemoveDependencyRejected);
        Reg("References_CycleRejected", References_CycleRejected);
        Reg("References_ChainOver4Rejected", References_ChainOver4Rejected);
        Reg("ExpectRevision_Conflict", ExpectRevision_Conflict);
        Reg("IntegerFields_RejectFractions", IntegerFields_RejectFractions);
        Reg("CloseMissing_SucceedsWithWarning", CloseMissing_SucceedsWithWarning);
        Reg("Ttl_Expires", Ttl_Expires);
        Reg("Ttl_SetNowExpires_CopyKeepsClock", Ttl_SetNowExpires_CopyKeepsClock);
        Reg("Ttl0_McpWarns", Ttl0_McpWarns);
        Reg("Epoch_ClearsMapScope_KeepsSession", Epoch_ClearsMapScope_KeepsSession);
        Reg("DropOwner_RemovesOnlyThatOwner", DropOwner_RemovesOnlyThatOwner);
        Reg("CreatedSeq_Monotonic", CreatedSeq_Monotonic);
        Reg("Clock_AdvanceAndSeek", Clock_AdvanceAndSeek);
        Reg("Advance_MsToSeconds", Advance_MsToSeconds);
        Reg("Paused_DoesNotAdvance", Paused_DoesNotAdvance);
        Reg("Seek_T_UsesHorizon", Seek_T_UsesHorizon);
        Reg("Seek_T_ZeroHorizonRejected", Seek_T_ZeroHorizonRejected);
        Reg("Seek_DoesNotChangeState", Seek_DoesNotChangeState);
        Reg("Follow_StartTHalf_OnceArrivesAt", Follow_StartTHalf_OnceArrivesAt);
        Reg("Follow_LoopStartT1_HoldsEndDuringDelay", Follow_LoopStartT1_HoldsEndDuringDelay);
        Reg("Follow_Pingpong_ReflectsAndReverses", Follow_Pingpong_ReflectsAndReverses);
        Reg("Follow_InOut_InverseRoundTrip", Follow_InOut_InverseRoundTrip);
        Reg("Reduced_QuarterSteps", Reduced_QuarterSteps);
        Reg("Reduced_RevealAllOrNothing", Reduced_RevealAllOrNothing);
        Reg("Secondary_StopsDashNotFollow", Secondary_StopsDashNotFollow);
        Reg("Horizon_IsMaxDelayPlusD", Horizon_IsMaxDelayPlusD);
        Reg("Follow_InOut_LoopAndPingpongPerTraversal", Follow_InOut_LoopAndPingpongPerTraversal);
        Reg("Follow_Loop_LargeTime", Follow_Loop_LargeTime);
        Reg("Reduced_SeekEnd_SpeedFollowWithDelay", Reduced_SeekEnd_SpeedFollowWithDelay);
        Reg("Loop_SeekEnd_ShowsEnd", Loop_SeekEnd_ShowsEnd);
        Reg("Pulse_PastFirstPeriod", Pulse_PastFirstPeriod);
        Reg("Create_WarnsOnLikelyMistakes", Create_WarnsOnLikelyMistakes);
        Reg("Patch_DottedPathsKindAndNull", Patch_DottedPathsKindAndNull);
        Reg("Limits_ExactBoundaries", Limits_ExactBoundaries);
        Reg("Limits_TotalBudgets", Limits_TotalBudgets);
        Reg("RequestTooLarge", RequestTooLarge);
        Reg("RequestLimit_ExactBoundary", RequestLimit_ExactBoundary);
        Reg("WrapText_GreedyAtSpaces", WrapText_GreedyAtSpaces);
        Reg("WrapText_FourLineLimit", WrapText_FourLineLimit);
        Reg("EditorToTestToEditor_Keeps", EditorToTestToEditor_Keeps);
        Reg("MenuSameMapReopen_Clears", MenuSameMapReopen_Clears);
        Reg("SameUidReloadNoMenu_Clears", SameUidReloadNoMenu_Clears);
        Reg("ReplacementUnsaved_Clears", ReplacementUnsaved_Clears);
        Reg("SameEditorNewChallenge_Clears", SameEditorNewChallenge_Clears);
        Reg("TestDriveKeepsLastEditorIdentity", TestDriveKeepsLastEditorIdentity);
        Reg("NodAddress_MatchesObjectAndKeepsRefCount", NodAddress_MatchesObjectAndKeepsRefCount);
        Reg("ObserveIdentity_MatchesLiveState", ObserveIdentity_MatchesLiveState);
        Reg("Update_TicksStore", Update_TicksStore);
        Reg("FirstSave_Keeps", FirstSave_Keeps);
        Reg("ReopenSameMapSameEditor_Clears", ReopenSameMapSameEditor_Clears);
        Reg("NativeAndCameraAgree", NativeAndCameraAgree);
        Reg("WSignsOpposite", WSignsOpposite);
        Reg("WZeroInvalid", WZeroInvalid);
        Reg("CamDir_ProjectsToViewportCentre", CamDir_ProjectsToViewportCentre);
        Reg("Snapshot_NoCameraIsSafe", Snapshot_NoCameraIsSafe);
        Reg("Anchor_ChainResolvesInOrder", Anchor_ChainResolvesInOrder);
        Reg("CarAnchor_NoCar_AnchorUnavailable", CarAnchor_NoCar_AnchorUnavailable);
        Reg("FadeOnClose_KeepsLastStateForFade", FadeOnClose_KeepsLastStateForFade);
        Reg("TooSmall_BelowOnePx", TooSmall_BelowOnePx);
        Reg("Callout_BeyondMaxDistance", Callout_BeyondMaxDistance);
        Reg("Classify_BehindOffscreenPartialHidden", Classify_BehindOffscreenPartialHidden);
        Reg("ReadCamera_LiveIsSafe", ReadCamera_LiveIsSafe);
        Reg("Ghost_PublishedSnapshotUnchanged", Ghost_PublishedSnapshotUnchanged);
        Reg("Motion_ExplicitNormalIgnoresSetting", Motion_ExplicitNormalIgnoresSetting);
        Reg("Classify_NearPlaneSidesAndFar", Classify_NearPlaneSidesAndFar);
        Reg("Classify_AspectRadii", Classify_AspectRadii);
        Reg("Classify_ProjectFailureIsNotDrawn", Classify_ProjectFailureIsNotDrawn);
        Reg("Retention_PathRecreateBounded", Retention_PathRecreateBounded);
        Reg("Ghosts_CappedByObjectBudget", Ghosts_CappedByObjectBudget);
        Reg("Ghost_FullStoreCloseFades", Ghost_FullStoreCloseFades);
        Reg("Classify_MinRadiusBeforeSides", Classify_MinRadiusBeforeSides);
        Reg("Cache_IdIndexStableAcrossBuilds", Cache_IdIndexStableAcrossBuilds);
        Reg("Cache_HiddenSceneDropsRemovedPaths", Cache_HiddenSceneDropsRemovedPaths);
        Reg("Wrap_Boundaries", Wrap_Boundaries);
        Reg("PinnedCorner_FixedByPoint", PinnedCorner_FixedByPoint);
        Reg("Auto_TriesNEFirst", Auto_TriesNEFirst);
        Reg("DisplayTable", DisplayTable);
        Reg("SegmentCrossingNear_Clipped", SegmentCrossingNear_Clipped);
        Reg("PolygonBehind_Empty", PolygonBehind_Empty);
        Reg("SphereCenterBehind_Culled", SphereCenterBehind_Culled);
        Reg("EmptyPacket_HeaderOnly", EmptyPacket_HeaderOnly);
        Reg("Layout_MatchesSpec", Layout_MatchesSpec);
        Reg("Packet_GoldenBytes", Packet_GoldenBytes);
        Reg("TessCount_MatchesEncodedObjects", TessCount_MatchesEncodedObjects);
        Reg("Budget_WholeObjectsOnly", Budget_WholeObjectsOnly);
        Reg("Box_OutsideCullsBack_InsideCullsFront", Box_OutsideCullsBack_InsideCullsFront);
        Reg("Sphere_TranslucentBakesLighting", Sphere_TranslucentBakesLighting);
        Reg("TubeDash_CutsPieces", TubeDash_CutsPieces);
        Reg("DashPhase_VectorMatchesProducer", DashPhase_VectorMatchesProducer);
        Reg("Chevron_OverlayFlag_SkipShort", Chevron_OverlayFlag_SkipShort);
        Reg("Chevron_NewLayerPerPath", Chevron_NewLayerPerPath);
        Reg("Bad_ColorDefaultsDashed", Bad_ColorDefaultsDashed);
        Reg("SortBackToFront_TiesByCreatedSeq", SortBackToFront_TiesByCreatedSeq);
        Reg("Colour_ConvertedToLinear", Colour_ConvertedToLinear);
        Reg("Packet_RangeMismatchWritesNothing", Packet_RangeMismatchWritesNothing);
        Reg("Packet_NegativeMismatchWritesNothing", Packet_NegativeMismatchWritesNothing);
        Reg("DevMem_FreesOnlyNewestLive", DevMem_FreesOnlyNewestLive);
        Reg("DevMem_FailureAndForeignPointers", DevMem_FailureAndForeignPointers);
        Reg("DevMem_TwoWritersReleasedOldestFirst", DevMem_TwoWritersReleasedOldestFirst);
        Reg("Light_UpperLeftThroughWireMatrix", Light_UpperLeftThroughWireMatrix);
        Reg("Ring_NormalNormalized", Ring_NormalNormalized);
        Reg("Chevron_HairpinIntervalKeepsMark", Chevron_HairpinIntervalKeepsMark);
        Reg("Sphere_InsideCullsFront", Sphere_InsideCullsFront);
        Reg("Chevron_HairpinKeepsMark", Chevron_HairpinKeepsMark);
        Reg("Arrow_TrimCrossesShortSpans", Arrow_TrimCrossesShortSpans);
        Reg("NearClip_LongSpanDoesNotCancel", NearClip_LongSpanDoesNotCancel);
        Reg("Callout_WideTextFitsInset", Callout_WideTextFitsInset);
        Reg("Callout_MalformedEntriesDoNotUnbalanceBatch", Callout_MalformedEntriesDoNotUnbalanceBatch);
        Reg("Arrow_BaseMeetsCoreAtBend", Arrow_BaseMeetsCoreAtBend);
        Reg("Arrow_ReversalSkipsBothHeadAndTrim", Arrow_ReversalSkipsBothHeadAndTrim);
        Reg("NearClip_PreservesTinyDepthAt20Km", NearClip_PreservesTinyDepthAt20Km);
        Reg("Callout_SetupFaultRestoresSave", Callout_SetupFaultRestoresSave);
        Reg("Callout_RevisionKeepsAnimation", Callout_RevisionKeepsAnimation);
        Reg("Callout_AnimationReleasedWithObject", Callout_AnimationReleasedWithObject);
        Reg("Renderer_ReasonsFollowSetting", Renderer_ReasonsFollowSetting);
        Reg("Renderer_RebindQueuesAndCoalesces", Renderer_RebindQueuesAndCoalesces);
        Reg("Renderer_StatusJsonIsDetached", Renderer_StatusJsonIsDetached);
        Reg("Schemas_DescriptionsAndFacts", Schemas_DescriptionsAndFacts);
        Reg("Api_InternalAndSizeCheck", Api_InternalAndSizeCheck);
        Reg("Api_StatusShape", Api_StatusShape);
        Reg("Demo_PlacementScaleAndYaw", Demo_PlacementScaleAndYaw);
        Reg("Demo_YawMatchesBoxRotation", Demo_YawMatchesBoxRotation);
        Reg("Demo_TemplateXIsScreenRight", Demo_TemplateXIsScreenRight);
        Reg("Demo_MetricsScaleAndClamp", Demo_MetricsScaleAndClamp);
        Reg("Demo_ReplaceOnlyOwnAndNoCamera", Demo_ReplaceOnlyOwnAndNoCamera);
        Reg("Inspect_SuggestedViewFitsBothAxes", Inspect_SuggestedViewFitsBothAxes);
        Reg("Inspect_StatesAndCallouts", Inspect_StatesAndCallouts);
        Reg("Project_ScreenAndBehind", Project_ScreenAndBehind);
        Reg("SamplePath_FormsAndSelectors", SamplePath_FormsAndSelectors);
        Reg("Pack_RegistrationFlow", Pack_RegistrationFlow);
        Reg("Stability_30Ticks", Stability_30Ticks);
        Reg("Stability_WaitDialogResets", Stability_WaitDialogResets);
        Reg("Stability_ChangeResets", Stability_ChangeResets);
        Reg("UnknownBuild_NoRead", UnknownBuild_NoRead);
        Reg("Native_GatesInOrder", Native_GatesInOrder);
        Reg("Native_FormatTableAndDllName", Native_FormatTableAndDllName);
        Reg("Native_BadFormatSwitchesToVector", Native_BadFormatSwitchesToVector);
        Reg("Native_RebindRequestRuns", Native_RebindRequestRuns);
        Reg("Native_RunningRequestAlwaysFinishes", Native_RunningRequestAlwaysFinishes);
        Reg("ExportOwner_Rules", ExportOwner_Rules);
        Reg("ExportCall_UsesCachedSelfId", ExportCall_UsesCachedSelfId);
        Reg("OwnerLoss_DropsOnlyThatOwner", OwnerLoss_DropsOnlyThatOwner);
        Reg("Status_FrameTimesAndBudget", Status_FrameTimesAndBudget);
        Reg("Publish_IdleTickRules", Publish_IdleTickRules);
        Reg("Cache_MatchesFreshEncode", Cache_MatchesFreshEncode);
        Reg("Cache_BudgetMatchesBuild", Cache_BudgetMatchesBuild);
        Reg("Cache_GoldenBytes", Cache_GoldenBytes);
        // T17 (R77): the scene layer.
        Reg("Create_LayerRequired", Create_LayerRequired);
        Reg("Create_LayerBadValue", Create_LayerBadValue);
        Reg("SetLayer_BumpsRevision_KeepsClockAndObjects", SetLayer_BumpsRevision_KeepsClockAndObjects);
        Reg("SetLayer_ExpectRevision", SetLayer_ExpectRevision);
        Reg("ApplySet_LayerRejected", ApplySet_LayerRejected);
        Reg("SetLayer_NoSuchScene", SetLayer_NoSuchScene);
        Reg("GetScene_ListScenes_CarryLayer", GetScene_ListScenes_CarryLayer);
        Reg("Schema1_Rejected", Schema1_Rejected);
        Reg("LayerBits_PerRecord", LayerBits_PerRecord);
        Reg("Sort_InterleavesLayers", Sort_InterleavesLayers);
        Reg("Cache_LayerChangeRebuilds", Cache_LayerChangeRebuilds);
        Reg("World_GateFailsSkips", World_GateFailsSkips);
        Reg("World_SkippedInVector", World_SkippedInVector);
        Reg("World_SkippedCalloutsToo", World_SkippedCalloutsToo);
        Reg("World_UnknownBuildUnsupported", World_UnknownBuildUnsupported);
        Reg("ApiVersion_2", ApiVersion_2);
        Reg("WorldGateTable_Separate", WorldGateTable_Separate);
        Reg("SceneDepth_EmptyProfileNoRead", SceneDepth_EmptyProfileNoRead);
        Reg("Status_LayersShape", Status_LayersShape);
        Reg("WriteOutputs_RenderWorld", WriteOutputs_RenderWorld);
        // T18 (spec 09): the DEV texture-debug tool.
        Reg("DebugTex_ValidateActions", DebugTex_ValidateActions);
        Reg("DebugTex_QueueAndResult", DebugTex_QueueAndResult);
        Reg("DebugTex_ListScan", DebugTex_ListScan);
        Reg("DebugTex_ListNoDll", DebugTex_ListNoDll);
        Reg("DebugTex_ShowHoldsInRenderOnly", DebugTex_ShowHoldsInRenderOnly);
        Reg("DebugTex_ShowAutoModeAndBadState", DebugTex_ShowAutoModeAndBadState);
        Reg("DebugTex_StaleAutoOff", DebugTex_StaleAutoOff);
        Reg("DebugTex_AutoOffEvents", DebugTex_AutoOffEvents);
        Reg("DebugTex_SampleLifecycle", DebugTex_SampleLifecycle);
        Reg("DebugTex_DevMemBlockOnce", DebugTex_DevMemBlockOnce);
        Reg("DebugTex_StatusAndWarnings", DebugTex_StatusAndWarnings);
        Reg("DebugTex_StopFailsPending", DebugTex_StopFailsPending);
    }

    Json::Value@ RunAll() {
        RegisterAll();
        const string suite = "tm-mcp-pack-3d";
        auto results = Json::Array();
        int passed = 0;
        int failed = 0;
        print("SELFCHECK BEGIN: " + suite + ", " + g_registry.Length + " registered");
        for (uint i = 0; i < g_registry.Length; i++) {
            auto entry = g_registry[i];
            auto row = Json::Object();
            row["name"] = entry.name;
            try {
                entry.fn(null);
                passed++;
                row["passed"] = true;
                print("SELFCHECK PASS: " + suite + " / " + entry.name);
            } catch {
                string error = getExceptionInfo();
                failed++;
                row["passed"] = false;
                row["error"] = error;
                warn("SELFCHECK FAIL: " + suite + " / " + entry.name + ": " + error);
            }
            results.Add(row);
        }
        print("SELFCHECK SUITE: " + suite + ", " + passed + " passed, " + failed + " failed");
        auto result = Json::Object();
        result["passed"] = passed;
        result["failed"] = failed;
        result["results"] = results;
        return result;
    }
}
#endif
