#include <metal_stdlib>
using namespace metal;

// Swift GridQuad. Coordinates are integral backing pixels, measured from the top left.
struct Quad {
    float4 rect;
    float4 color;
    float4 source; // atlas origin, corner radius, stroke width. Negative x for solid shapes.
};
struct Vertex {
    float4 position [[position]];
    float2 local;
    float2 size [[flat]];
    float4 color [[flat]];
    float4 source [[flat]];
};
vertex Vertex gridVertex(uint v [[vertex_id]], uint i [[instance_id]],
                         const device Quad *quads [[buffer(0)]], constant float2 &viewport [[buffer(1)]]) {
    Quad q = quads[i];
    float2 local = float2(v & 1, v >> 1) * q.rect.zw;
    float2 clip = ((q.rect.xy + local) / viewport) * float2(2, -2) + float2(-1, 1);
    return {float4(clip, 0, 1), local, q.rect.zw, q.color, q.source};
}
fragment float4 gridFragment(Vertex in [[stage_in]], texture2d<float, access::read> atlas [[texture(0)]]) {
    if (in.source.x >= 0) {
        return atlas.read(uint2(in.source.xy + in.local));
    }
    float radius = in.source.z;
    float stroke = in.source.w;
    float a = in.color.a;
    if (radius > 0 || stroke > 0) {
        float2 delta = abs(in.local - in.size * 0.5) - in.size * 0.5 + radius;
        float d = length(max(delta, 0.0)) + min(max(delta.x, delta.y), 0.0) - radius;
        a *= saturate(0.5 - d);
        if (stroke > 0) a *= saturate(0.5 + d + stroke);
    }
    return float4(in.color.rgb * a, a);
}
