namespace Draw3D {
    enum RendererChoice {
        Auto,
        Native,
        Vector
    }

    [Setting name="Renderer" description="auto, native, or vector"]
    RendererChoice Renderer = RendererChoice::Auto;

    [Setting name="Reduce motion"]
    bool ReduceMotion = false;

    [Setting name="Default TTL (seconds)"]
    float DefaultTtlSec = 600;

    [Setting name="Show status window"]
    bool ShowStatusWindow = false;

    [Setting name="Trust unverified build offsets (unsafe)"]
    bool TrustUnverifiedBuildOffsets = false;
}
