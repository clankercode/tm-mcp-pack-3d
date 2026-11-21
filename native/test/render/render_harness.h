#pragma once
// Offscreen render tests for the Draw3D pass (spec 08 § Native render). The
// host links the image sources with DRAW3D_TEST_SEAMS, binds a real WARP device
// and hidden swapchain under Wine, and draws into offscreen "backbuffers"
// through draw3d::test_draw_to. One scenario also drives the shipped DLL
// through the swapchain's real buffer 0.
#include <d3d11.h>
#include <vector>
#include "harness.h"
#include "test_seams.h"

namespace rt {
extern ID3D11Device *dev;
extern ID3D11DeviceContext *ctx;
extern IDXGISwapChain *swap;
extern uint64_t token;
extern const char *outDir;

constexpr unsigned kSize = 128;
constexpr float kNear = 0.5f, kFar = 100.f;

#define CHECKF(ok, ...) ::rt::checkf(bool(ok), __LINE__, __VA_ARGS__)
#define REQUIRE_VOID(expr) do { if (!(expr)) { CHECK(false && (#expr)); return; } } while (0)
__attribute__((format(printf, 3, 4))) void checkf(bool ok, int line, const char *fmt, ...);

// An offscreen colour target and its staging twin. Codes are the stored
// integer per channel (UNORM) or the half bits (FLOAT); value() decodes.
struct Target {
    ID3D11Texture2D *tex = nullptr, *staging = nullptr;
    ID3D11RenderTargetView *rtv = nullptr;
    unsigned w = 0, h = 0;
    DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
    std::vector<uint32_t> codes;  // 4 per texel, after read()

    Target() = default;
    Target(const Target &) = delete;
    Target &operator=(const Target &) = delete;
    ~Target() { destroy(); }
    bool create(unsigned width, unsigned height, DXGI_FORMAT fmt);
    void destroy();
    void clear(float r, float g, float b, float a);  // raw view values (an SRGB view encodes)
    bool read();
    bool is_float() const { return format == DXGI_FORMAT_R16G16B16A16_FLOAT; }
    // 0 for a texel that was never read back, so a failed read fails checks
    // instead of crashing the suite.
    uint32_t code(unsigned x, unsigned y, int ch) const {
        const size_t i = (size_t(y) * w + x) * 4 + ch;
        return x < w && y < h && i < codes.size() ? codes[i] : 0;
    }
    uint32_t max_code(int ch) const;           // 0 for float
    float value(unsigned x, unsigned y, int ch) const;  // UNORM: code / max; FLOAT: the half
    bool covered(unsigned x, unsigned y, const Target &before) const;  // any RGB code differs
};
// Copies `t` (or any texture of the same desc) into a CPU target for compare.
bool read_texture(ID3D11Texture2D *tex, Target &out);

// Expectation helpers. UNORM: |code - round(v × max)| ≤ tol LSB. FLOAT: the
// half nearest v within tol half-ULPs (tol 1 → one fp16 step of v).
void expect_channel(const Target &t, unsigned x, unsigned y, int ch, float v, int tol, int line, const char *what);
#define EXPECT_RGB(t, x, y, r, g, b, tol, what) do { \
    ::rt::expect_channel(t, x, y, 0, r, tol, __LINE__, what); \
    ::rt::expect_channel(t, x, y, 1, g, tol, __LINE__, what); \
    ::rt::expect_channel(t, x, y, 2, b, tol, __LINE__, what); } while (0)
void expect_same(const Target &t, const Target &before, unsigned x, unsigned y, int tol, int line, const char *what);
// Prints (with DRAW3D_TOL_REPORT=1) and resets the scenario's worst deviation.
void tolerance_report(const char *scenario);
inline void run(const char *name, void (*fn)()) {
    test::run(name, fn);
    tolerance_report(name);
}
#define EXPECT_SAME(t, before, x, y, tol, what) ::rt::expect_same(t, before, x, y, tol, __LINE__, what)

float srgb_encode(float linear);
float srgb_decode(float encoded);
uint8_t unorm8(float v);
float half_value(uint16_t h);

// The test camera: at the origin looking down +z, x right, y up, 90° square
// frustum. The wire matrix is clip = (x, -y, ·, z); the shader's y flip makes
// world +y up on screen. Light (spec 02 § Colour), in this camera's frame:
// toward (-1, 1, -1)/√3.
struct V3 { float x, y, z; };
V3 world_at(float px, float py, float z, unsigned w = kSize, unsigned h = kSize);  // pixel centre → world
float shade(V3 n);  // 0.55 + 0.45 max(0, n̂·l)

// Spec-layout packet, written in one block by bytes().
struct Packet {
    D3PacketHeader h{};
    std::vector<D3SolidVertex> solid;
    std::vector<D3TranslucentVertex> trans;
    std::vector<D3TranslucentRange> ranges;
    std::vector<D3StrokeSeg> strokes;
    std::vector<D3DashStyle> dashes;

    explicit Packet(unsigned w = kSize, unsigned hgt = kSize);
    std::vector<unsigned char> bytes(uint64_t seq) const;
    // Solid triangle; `n` zero means unlit. Winding contract: the numeric
    // cross product (b-a)×(c-a) points out of the front face.
    void solid_tri(V3 a, V3 b, V3 c, const uint8_t rgb[3], V3 n, uint8_t layer = 0);
    void solid_quad(V3 a, V3 b, V3 c, V3 d, const uint8_t rgb[3], V3 n);  // triangles (a,b,c) and (a,c,d)
    // Screen-aligned rect from pixel x0..x1, y0..y1 at depth z, facing the camera.
    void solid_rect(float x0, float y0, float x1, float y1, float z, const uint8_t rgb[3], bool lit = false);
    // One translucent range covering the given triangles (premultiplied rgba).
    void trans_rect(float x0, float y0, float x1, float y1, float z, const uint8_t rgba[4], uint32_t flags);
    void trans_tri(V3 a, V3 b, V3 c, const uint8_t rgba[4]);  // appends to the open range
    void close_range(uint32_t flags);
    D3StrokeSeg &seg(V3 p0, float s0, V3 p1, float s1, float halfWidthPx, const uint8_t rgba[4], uint8_t flags,
                     uint16_t caps = 0, uint16_t dash = D3_DASH_NONE);
    V3 at(float px, float py, float z) const { return world_at(px, py, z, vw, vh); }
    unsigned vw, vh;
private:
    uint32_t rangeStart_ = 0;
};
// Rotation-free cube: six faces wound per the contract above; `rgb[f]` per
// face in the order -z, +z, -x, +x, -y, +y.
void cube(Packet &p, V3 centre, float half, const uint8_t (*rgb)[3]);
// Every record of the packet moves to the world layer (spec 03 § Layer): the
// solid layer byte, every translucent range and every stroke segment.
void all_world(Packet &p);
uint64_t next_seq();
int32_t submit(const Packet &p);       // D3_SubmitFrame with the current token
int32_t draw(Target &t);               // draw3d::test_draw_to
int32_t rebind();                      // D3_Bind on the test device; updates `token`
D3Stats stats();

// T17 world layer: a synthetic scene depth (R32G8X24_TYPELESS, DSV|SRV, 1x or 4x
// samples), initialised per texel per sample with a reversed-Z d. `at` returns
// the d for texel (x, y), sample s; 0 is the cleared sky.
struct SceneDepth {
    ID3D11Texture2D *tex = nullptr;
    // MSAA content (sampleCount > 1): geometry-drawn, see fill_geometry.
    ID3D11DepthStencilView *dsv = nullptr;
    ID3D11Texture2D *msColour = nullptr;
    ID3D11RenderTargetView *msRtv = nullptr;
    DXGI_FORMAT texFormat = DXGI_FORMAT_R32_TYPELESS;  // the check SRV's typed view family
    unsigned w = 0, h = 0, samples = 1;
    ~SceneDepth() { destroy(); }
    SceneDepth() = default;
    SceneDepth(const SceneDepth &) = delete;
    SceneDepth &operator=(const SceneDepth &) = delete;
    using DepthAt = float (*)(unsigned x, unsigned y, unsigned sample, void *user);
    bool create(unsigned width, unsigned height, unsigned sampleCount, DepthAt at, void *user,
                unsigned format = 0);  // DXGI_FORMAT override; 0 = R32_TYPELESS
    // False when the rasterizer refused or could not create MSAA depth (WARP
    // does not always); the MS scenarios skip on it.
    bool contentOk = false;
    // MSAA content: cleared to sky (0), a full-screen triangle at `zFull`, then
    // (when `tiny`) a diagonal half-plane triangle at `zTiny` whose edge splits
    // texels along the diagonal into near/far samples.
    bool fill_geometry(float zFull, bool tiny, float zTiny);
    // The first four samples' depth at the centre texel (0-255); false when the
    // check draw could not run.
    bool sample_check(unsigned char &s0, unsigned char &s1, unsigned char &s2, unsigned char &s3);
    void destroy();
    int32_t set() const;               // D3_SetSceneDepth with the current token
};
// The wire d for a surface at view depth z, in the test camera's finite reversed-Z.
float scene_d(float z);
bool write_png(const char *name, const Target &t);  // into outDir; UNORM codes or sRGB-encoded float

void run_draw_tests();
void run_fresh_image_tests();  // before the first bind
void run_frame_tests();
void run_state_tests();
void run_debug_tests();  // T18 (spec 09): only with DRAW3D_DEBUG_TEXTURES; empty otherwise
void run_dll_tests(const char *dllPath);
}  // namespace rt
