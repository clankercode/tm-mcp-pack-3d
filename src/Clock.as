namespace Draw3D {
    // Update(dt) milliseconds to seconds. Divides by 1000.0: Openplanet parses the literal 0.001 one
    // ulp high, so `dt × 0.001` would turn 250 ms into 0.25000000000000006 s.
    double MsToSec(float dtMs) {
        return double(dtMs) / 1000.0;
    }

    // One clock per scene (spec 04 § Playback). Task 5 adds the evaluators.
    class Clock {
        string state = "playing";
        double timeSec = 0;
        float rate = 1;

        // deltaSec is the frame time already converted from milliseconds.
        void Advance(double deltaSec) {
            if (state == "playing" && deltaSec > 0) timeSec += deltaSec * double(rate);
        }
    }
}
