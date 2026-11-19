namespace Draw3D {
    string PaletteHex(const string &in name) {
        if (name == "accent") return "#FFB020";
        if (name == "info") return "#3CC8FF";
        if (name == "good") return "#36D399";
        if (name == "bad") return "#FF5470";
        if (name == "focus") return "#E879F9";
        if (name == "neutral") return "#F2F4F8";
        return "";
    }

    int HexDigit(uint8 c) {
        if (c >= 0x30 && c <= 0x39) return int(c) - 0x30; // 0–9
        if (c >= 0x41 && c <= 0x46) return int(c) - 0x41 + 10; // A–F
        if (c >= 0x61 && c <= 0x66) return int(c) - 0x61 + 10; // a–f
        return -1;
    }

    vec4 ParseColor(const string &in s, bool &out ok) {
        ok = false;
        string hex = PaletteHex(s);
        if (hex.Length == 0) hex = s;
        uint length = uint(hex.Length);
        if ((length != 7 && length != 9) || hex[0] != 0x23) return vec4(); // '#'

        uint rgba = 0;
        for (uint i = 1; i < length; i++) {
            int digit = HexDigit(hex[i]);
            if (digit < 0) return vec4();
            rgba = (rgba << 4) | uint(digit);
        }
        if (length == 7) rgba = (rgba << 8) | 0xFF;
        ok = true;
        return vec4(rgba >> 24, (rgba >> 16) & 0xFF, (rgba >> 8) & 0xFF, rgba & 0xFF) / 255.0f;
    }

    float SrgbChannelToLinear(float c) {
        return c <= 0.04045f ? c / 12.92f : Math::Pow((c + 0.055f) / 1.055f, 2.4f);
    }

    vec4 SrgbToLinear(vec4 color) {
        return vec4(SrgbChannelToLinear(color.x), SrgbChannelToLinear(color.y), SrgbChannelToLinear(color.z), color.w);
    }

    string ColorName(const string &in s) {
        return s == "bad" || s == "focus" || s == "neutral" ? s : "";
    }
}
