namespace Draw3D {
    const uint kCalloutWrapChars = 32;

    // Splits a UTF-8 string into code points, keeping each one's bytes together.
    array<string> WrapCodePoints(const string &in s) {
        array<string> cps;
        uint n = uint(s.Length);
        uint i = 0;
        while (i < n) {
            uint8 c = s[i];
            uint len = c < 0x80 ? 1 : (c & 0xE0) == 0xC0 ? 2 : (c & 0xF0) == 0xE0 ? 3 : (c & 0xF8) == 0xF0 ? 4 : 1;
            if (i + len > n) len = n - i;
            cps.InsertLast(s.SubStr(int(i), int(len)));
            i += len;
        }
        return cps;
    }

    string WrapJoin(const array<string> &in cps, uint from, uint to) {
        string r;
        for (uint i = from; i < to; i++) r += cps[i];
        return r;
    }

    array<string> WrapText(const string &in text) {
        return WrapTextAt(text, kCalloutWrapChars);
    }

    // Preserve the variable-width helper for existing consumers; callouts use the exact limit above.
    float CalloutWrapWidthPx(float sizePx) {
        return float(kCalloutWrapChars) * 0.55f * sizePx;
    }

    array<string> WrapText(const string &in text, float maxWidthPx, float sizePx) {
        float charPx = 0.55f * sizePx;
        uint maxChars = 1;
        if (charPx > 0 && maxWidthPx >= charPx) maxChars = uint(Math::Floor(maxWidthPx / charPx + 1e-4f));
        return WrapTextAt(text, maxChars);
    }

    // Greedy wrap: breaks at spaces, honours "\n", and hard-breaks words longer than a line.
    array<string> WrapTextAt(const string &in text, uint maxChars) {

        array<string> lines;
        auto paragraphs = text.Split("\n");
        for (uint p = 0; p < paragraphs.Length; p++) {
            auto words = paragraphs[p].Split(" ");
            array<string> line;
            bool any = false;
            for (uint w = 0; w < words.Length; w++) {
                auto cps = WrapCodePoints(words[w]);
                if (cps.IsEmpty()) continue;
                uint lineLen = line.Length;
                if (lineLen > 0 && lineLen + 1 + cps.Length <= maxChars) {
                    line.InsertLast(" ");
                    for (uint i = 0; i < cps.Length; i++) line.InsertLast(cps[i]);
                    continue;
                }
                if (lineLen > 0) {
                    lines.InsertLast(WrapJoin(line, 0, line.Length));
                    line.RemoveRange(0, line.Length);
                    any = true;
                }
                uint start = 0;
                while (cps.Length - start > maxChars) {
                    lines.InsertLast(WrapJoin(cps, start, start + maxChars));
                    any = true;
                    start += maxChars;
                }
                for (uint i = start; i < cps.Length; i++) line.InsertLast(cps[i]);
            }
            if (line.Length > 0 || !any) lines.InsertLast(WrapJoin(line, 0, line.Length));
        }
        return lines;
    }
}
