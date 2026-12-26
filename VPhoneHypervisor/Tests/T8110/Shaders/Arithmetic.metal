#include <metal_stdlib>
using namespace metal;
kernel void vphone_scale(const device float4 *input [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    float4 p = input[i];
    out[i] = float4(p.b * 0.5f + 0.25f, p.g * 0.25f, p.r * 0.75f, p.a);
}
kernel void vphone_solid(device float4 *out [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    out[i] = float4(0.25f, 0.5f, 0.75f, 1.0f);
}
kernel void vphone_double(const device float *input [[buffer(0)]], device float *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    out[i] = input[i] + input[i];
}
kernel void vphone_sum(const device float4 *input [[buffer(0)]], device float *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    float4 p = input[i];
    out[i] = p.x + p.y * p.z + p.w * 0.875f;
}
kernel void vphone_limit(const device float4 *input [[buffer(0)]], device float *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    float4 p = input[i];
    out[i] = saturate(p.x + p.y * p.z) + p.w * 0.875f;
}
kernel void vphone_clamp(const device float4 *input [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    float4 p = input[i];
    out[i] = float4(saturate(p.x * p.y), saturate(p.z + p.w), p.w, p.x);
}
