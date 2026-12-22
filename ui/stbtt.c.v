module ui

// stb_truetype 1.28 is compiled in a single translation unit; only this file includes it.
#define STB_TRUETYPE_IMPLEMENTATION
#include "@VMODROOT/third_party/stb/stb_truetype.h"

// Opaque handle; carried in atlas.v as a byte array, its size is verified by atlas_test.v.
@[typedef]
pub struct C.stbtt_fontinfo {}

fn C.stbtt_InitFont(info &C.stbtt_fontinfo, data &u8, offset int) int
fn C.stbtt_ScaleForPixelHeight(info &C.stbtt_fontinfo, pixels f32) f32
fn C.stbtt_GetFontVMetrics(info &C.stbtt_fontinfo, ascent &int, descent &int, line_gap &int)
fn C.stbtt_FindGlyphIndex(info &C.stbtt_fontinfo, codepoint int) int
fn C.stbtt_GetGlyphHMetrics(info &C.stbtt_fontinfo, glyph int, advance &int, lsb &int)
fn C.stbtt_GetGlyphBitmapBox(info &C.stbtt_fontinfo, glyph int, sx f32, sy f32, x0 &int, y0 &int, x1 &int, y1 &int)
fn C.stbtt_MakeGlyphBitmap(info &C.stbtt_fontinfo, output &u8, out_w int, out_h int, out_stride int, sx f32, sy f32, glyph int)
