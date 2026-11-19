#if DEV
namespace Tests {
    array<string> CalloutWrap(const string &in text, float sizePx = 22) {
        return Draw3D::WrapText(text, Draw3D::CalloutWrapWidthPx(sizePx), sizePx);
    }

    void ExpectLines(const array<string> &in lines, const string &in joined, const string &in what) {
        string got = Text::Join(lines, "|");
        if (got != joined) throw(what + ": expected '" + joined + "', got '" + got + "'");
    }

    [Test]
    void WrapText_GreedyAtSpaces(Tests::Context@ ctx) {
        string w8 = "abcdefg ";
        // Four 7-letter words plus three spaces make a 31-character line; the fifth word wraps.
        ExpectLines(CalloutWrap(w8 + w8 + w8 + w8 + "z"), "abcdefg abcdefg abcdefg abcdefg|z", "greedy");
        ExpectLines(CalloutWrap(Text::Repeat("x", 32)), Text::Repeat("x", 32), "exactly 32");
        ExpectLines(CalloutWrap(Text::Repeat("x", 33)), Text::Repeat("x", 32) + "|x", "33-character word");
        ExpectLines(CalloutWrap("a " + Text::Repeat("x", 40)), "a|" + Text::Repeat("x", 32) + "|xxxxxxxx", "long word after a short one");
        ExpectLines(CalloutWrap("a\nb"), "a|b", "explicit newline");
        ExpectLines(CalloutWrap("a\n\nb"), "a||b", "blank line");
        // 32 code points of two-byte UTF-8 fit on one line.
        ExpectLines(CalloutWrap(Text::Repeat("é", 32) + " z"), Text::Repeat("é", 32) + "|z", "code points");
        // A narrower box holds fewer characters: 10 px at 0.55 × 10 px per character is one character.
        ExpectLines(Draw3D::WrapText("ab cd", 10, 10), "a|b|c|d", "custom width");
        ExpectLines(Draw3D::WrapText("ab cd", 11, 10), "ab|cd", "two characters");
    }

    [Test]
    void WrapText_FourLineLimit(Tests::Context@ ctx) {
        string line = Text::Repeat("y", 32);
        string four = line + " " + line + " " + line + " " + line;
        if (CalloutWrap(four).Length != 4 || CalloutWrap("a\nb\nc\nd").Length != 4) throw("Expected exactly 4 lines");
        if (CalloutWrap(four + " z").Length != 5 || CalloutWrap("a\nb\nc\nd\ne").Length != 5) throw("Expected 5 lines");
        if (CalloutWrap(Text::Repeat("q", 128)).Length != 4 || CalloutWrap(Text::Repeat("q", 129)).Length != 5)
            throw("Expected a 128-character word to fill exactly 4 lines");

        auto ok = Jq("{'id':'c','kind':'callout','anchor':{'point':[0,0,0]}}");
        ok["text"] = "a\nb\nc\nd";
        auto v = Draw3D::V(ok);
        if (Draw3D::NormalizeObject(ok, v, "objects[3]") is null) throw("Expected 4 lines to be accepted");
        auto bad = Jq("{'id':'c','kind':'callout','anchor':{'point':[0,0,0]}}");
        bad["text"] = four + " z";
        @v = Draw3D::V(bad);
        if (Draw3D::NormalizeObject(bad, v, "objects[3]") !is null) throw("Expected 5 lines to be rejected");
        ExpectValidationError(v, "bad_value", "objects[3].text");
        bad["text"] = Text::Repeat("x", 257);
        @v = Draw3D::V(bad);
        Draw3D::NormalizeObject(bad, v, "o");
        ExpectValidationError(v, "bad_value", "o.text");
        bad["text"] = "";
        @v = Draw3D::V(bad);
        Draw3D::NormalizeObject(bad, v, "o");
        ExpectValidationError(v, "bad_value", "o.text");
    }
}
#endif
