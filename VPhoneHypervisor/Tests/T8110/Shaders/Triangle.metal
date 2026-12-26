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
