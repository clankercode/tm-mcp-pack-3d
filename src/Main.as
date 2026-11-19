namespace Draw3D {
    void Log(const string &in msg) {
        print(msg);
    }
}

void Main() {
    Draw3D::Log("Draw3D " + Meta::ExecutingPlugin().Version + " ready (renderer: vector)");
#if DEV
    Tests::RunAll();
#endif
}

void OnDisabled() { /* No resources to release yet. */ }
void OnDestroyed() { /* No resources to release yet. */ }
