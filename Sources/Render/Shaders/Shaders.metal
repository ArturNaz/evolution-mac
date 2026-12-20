// Compiled at runtime (device.makeLibrary(source:)) so the package builds the
// same way from Xcode and from `swift build`.
#include <metal_stdlib>
using namespace metal;

// Must match `Shape` in Scene.swift (80 bytes).
struct Shape {
    float2 p0;          // ellipse: centre        | capsule: start
    float2 p1;          // ellipse: (unused)      | capsule: end
    float2 size;        // ellipse: radii (rx,ry) | capsule: radius at start, at end
    float angle;        // ellipse rotation
    uint kind;          // 0 = ellipse, 1 = capsule
    float4 fill;        // straight alpha
    float4 stroke;      // straight alpha
    float strokeWidth;  // world units, inside the shape
};

// Must match `Uniforms` in Renderer.swift.
struct Uniforms {
    float2 center;  // camera centre (world)
    float2 scale;   // world → clip
    float2 world;   // world size
    float pixel;    // world units per screen pixel (anti-aliasing width)
    float pad;
};

struct ShapeOut {
    float4 position [[position]];
    float2 world;
    uint instance [[flat]];
};

// One quad per shape, sized to its bounding box; the fragment shader carves the shape out (SDF).
vertex ShapeOut shapeVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            const device Shape *shapes [[buffer(0)]],
                            constant Uniforms &u [[buffer(1)]]) {
    Shape s = shapes[iid];
    float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    float pad = s.strokeWidth * 0 + u.pixel * 1.5;
    float2 p;
    if (s.kind == 0) {
        float c = cos(s.angle), sn = sin(s.angle);
        float2 local = corner * (s.size + pad);
        p = s.p0 + float2(local.x * c - local.y * sn, local.x * sn + local.y * c);
    } else {
        float2 d = s.p1 - s.p0;
        float len = length(d);
        float2 axis = len > 1e-5 ? d / len : float2(1, 0);
        float2 normal = float2(-axis.y, axis.x);
        float r = max(s.size.x, s.size.y) + pad;
        float2 mid = (s.p0 + s.p1) * 0.5;
        p = mid + axis * corner.x * (len * 0.5 + r) + normal * corner.y * r;
    }
    ShapeOut out;
    out.position = float4((p - u.center) * u.scale, 0, 1);
    out.world = p;
    out.instance = iid;
    return out;
}

// Rounded cone between two circles (radii r1 at the origin, r2 at (0, h)), Inigo Quilez.
static float unevenCapsule(float2 p, float r1, float r2, float h) {
    p.x = abs(p.x);
    float b = clamp((r1 - r2) / h, -0.999, 0.999);
    float a = sqrt(1.0 - b * b);
    float k = dot(p, float2(-b, a));
    if (k < 0.0) return length(p) - r1;
    if (k > a * h) return length(p - float2(0.0, h)) - r2;
    return dot(p, float2(a, b)) - r1;
}

fragment float4 shapeFragment(ShapeOut in [[stage_in]],
                              const device Shape *shapes [[buffer(0)]],
                              constant Uniforms &u [[buffer(1)]]) {
    Shape s = shapes[in.instance];
    float d;
    if (s.kind == 0) {
        float c = cos(s.angle), sn = sin(s.angle);
        float2 q = in.world - s.p0;
        q = float2(q.x * c + q.y * sn, -q.x * sn + q.y * c);
        float2 r = max(s.size, float2(1e-4));
        // Scaled-circle approximation: exact for circles, close enough for our mild ovals
        d = (length(q / r) - 1.0) * min(r.x, r.y);
    } else {
        float2 ab = s.p1 - s.p0;
        float h = length(ab);
        if (h < 1e-4) {
            d = length(in.world - s.p0) - max(s.size.x, s.size.y);
        } else {
            float2 axis = ab / h;
            float2 q = in.world - s.p0;
            // local: x across the segment, y along it
            d = unevenCapsule(float2(q.x * axis.y - q.y * axis.x, dot(q, axis)), s.size.x, s.size.y, h);
        }
    }
    float aa = u.pixel;
    float coverage = saturate(0.5 - d / aa);
    if (coverage <= 0.0) discard_fragment();
    float inStroke = s.strokeWidth > 0.0 ? saturate(0.5 + (d + s.strokeWidth) / aa) : 0.0;
    float4 c = mix(s.fill, s.stroke, inStroke);
    return float4(c.rgb * c.a, c.a) * coverage; // premultiplied
}

// Biome floor: one textured quad over the whole world (one texel per map cell, linear filtering
// → soft natural borders).
struct FloorOut {
    float4 position [[position]];
    float2 uv;
};

vertex FloorOut floorVertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(1)]]) {
    float2 uv = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    float2 p = uv * u.world;
    FloorOut out;
    out.position = float4((p - u.center) * u.scale, 0, 1);
    out.uv = uv;
    return out;
}

fragment float4 floorFragment(FloorOut in [[stage_in]], texture2d<float> map [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return map.sample(s, in.uv);
}
