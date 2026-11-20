namespace Draw3D {
    enum RendererChoice {
        Auto,
        Native,
        Vector
    }

    [Setting name="Renderer" description="auto, native, or vector"]
    RendererChoice Renderer = RendererChoice::Auto;

    enum WorldChoice {
        Auto,
        Off
    }

    // R77/T17: world scenes are drawn only in native mode with the scene depth in band; off skips them.
    [Setting name="World layer" description="auto, or off (world scenes are skipped)"]
    WorldChoice WorldLayer = WorldChoice::Auto;

    [Setting name="Reduce motion"]
    bool ReduceMotion = false;

    [Setting name="Default TTL (seconds)"]
    float DefaultTtlSec = 600;

    [Setting name="Show status window"]
    bool ShowStatusWindow = false;

    [Setting name="Trust unverified build offsets (unsafe)"]
    bool TrustUnverifiedBuildOffsets = false;
}
