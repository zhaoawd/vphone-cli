#include <metal_stdlib>
using namespace metal;
struct ScreenPoint {
    float4 position [[position]];
};
vertex ScreenPoint vphone_clip(const device float4 *vertices [[buffer(0)]], uint id [[vertex_id]]) {
    ScreenPoint result;
    result.position = vertices[id];
    return result;
}
fragment float4 vphone_amber() {
    return float4(1.0f, 0.5f, 0.125f, 1.0f);
}
fragment float4 vphone_cyan() {
    return float4(0.125f, 0.75f, 1.0f, 1.0f);
}
struct ColorVertex {
    float4 position [[position]];
    float4 color [[center_no_perspective]];
};
vertex ColorVertex vphone_color(const device float4 *vertices [[buffer(0)]],
                                const device float4 *colors [[buffer(1)]], uint id [[vertex_id]]) {
    return {vertices[id], colors[id]};
}
fragment float4 vphone_fill(ColorVertex in [[stage_in]]) {
    return in.color;
}
fragment float4 vphone_read(ScreenPoint in [[stage_in]], texture2d<float, access::read> layer [[texture(0)]]) {
    return layer.read(uint2(in.position.xy));
}
struct TexCoord {
    float4 position [[position]];
    float2 uv [[center_no_perspective]];
};
vertex TexCoord vphone_uv(const device float4 *vertices [[buffer(0)]],
                          const device float2 *uv [[buffer(1)]], uint id [[vertex_id]]) {
    return {vertices[id], uv[id]};
}
fragment float4 vphone_tex(TexCoord in [[stage_in]], texture2d<float> layer [[texture(0)]], sampler s [[sampler(0)]]) {
    return layer.sample(s, in.uv);
}

fragment float4 vphone_fade(TexCoord in [[stage_in]], texture2d<float> layer [[texture(0)]], sampler s [[sampler(0)]]) {
    return layer.sample(s, in.uv) * 0.5f;
}
fragment float4 vphone_tint(TexCoord in [[stage_in]], texture2d<float> layer [[texture(0)]], sampler s [[sampler(0)]]) {
    return layer.sample(s, in.uv) * float4(0.25f, 0.5f, 0.75f, 1.0f);
}
fragment float4 vphone_mix(TexCoord in [[stage_in]], texture2d<float> layer [[texture(0)]], sampler s [[sampler(0)]]) {
    return layer.sample(s, in.uv) * 0.5f + float4(0.125f, 0.25f, 0.0f, 0.5f);
}
fragment float4 vphone_wash(ColorVertex in [[stage_in]]) {
    return in.color * 0.375f;
}
fragment float4 vphone_pre(ColorVertex in [[stage_in]]) {
    return float4(in.color.rgb * in.color.a, in.color.a);
}
fragment float4 vphone_reverse(TexCoord in [[stage_in]], texture2d<float> layer [[texture(0)]], sampler s [[sampler(0)]]) {
    return layer.sample(s, in.uv).bgra;
}
fragment float4 vphone_cap(ColorVertex in [[stage_in]]) {
    return saturate(in.color * 2.0f) * 0.5f;
}
