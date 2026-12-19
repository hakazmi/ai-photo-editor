#include <CoreImage/CoreImage.h>
using namespace metal;

// Local geometric warps for Beautify (see LocalWarp.swift). A warp kernel returns, for each destination pixel, where
// to sample the source (inverse mapping). Up to 16 operations per pass; each one is two float4s:
//   a = (centre.x, centre.y, radius, kind)   in the image's pixel coordinates
//   b = parameters:  kind 0 scale:             b.x = s (f = 1 − s·w; s > 0 enlarges, s < 0 shrinks)
//                    kind 1 push (translate):  b.xy = how far the centre's content moves (pixels)
//                    kind 2 directional scale: b.x = s along the unit axis b.zw only
// Every operation fades out with w(t) = (1 − t²)², t = distance / radius: 1 at the centre, 0 with zero slope at the
// radius, so there is no edge or seam and nothing outside the radius moves. A radius ≤ 0 is an empty slot. Offsets of
// one pass add up (the CPU twin `LocalWarp.sourcePoint` does the same).

namespace lumo {
    inline float falloff(float t) {
        float u = saturate(1.0 - t * t);
        return u * u;
    }

    inline float2 offset(float2 p, float4 a, float4 b) {
        float radius = a.z;
        if (radius <= 0.0) { return float2(0.0); }
        float2 d = p - a.xy;
        float t = length(d) / radius;
        if (t >= 1.0) { return float2(0.0); }
        float w = falloff(t);
        if (a.w < 0.5) { return -d * (b.x * w); }                 // scale about the centre
        if (a.w < 1.5) { return -b.xy * w; }                      // push the content by b.xy
        float2 axis = b.zw;
        return -axis * (dot(d, axis) * b.x * w);                 // scale along one axis
    }
}

extern "C" float2 lumoLocalWarp(float4 a0, float4 b0,
                                float4 a1, float4 b1,
                                float4 a2, float4 b2,
                                float4 a3, float4 b3,
                                float4 a4, float4 b4,
                                float4 a5, float4 b5,
                                float4 a6, float4 b6,
                                float4 a7, float4 b7,
                                float4 a8, float4 b8,
                                float4 a9, float4 b9,
                                float4 a10, float4 b10,
                                float4 a11, float4 b11,
                                float4 a12, float4 b12,
                                float4 a13, float4 b13,
                                float4 a14, float4 b14,
                                float4 a15, float4 b15,
                                coreimage::destination dest) {
    float2 p = dest.coord();
    float2 q = p;
    q += lumo::offset(p, a0, b0);
    q += lumo::offset(p, a1, b1);
    q += lumo::offset(p, a2, b2);
    q += lumo::offset(p, a3, b3);
    q += lumo::offset(p, a4, b4);
    q += lumo::offset(p, a5, b5);
    q += lumo::offset(p, a6, b6);
    q += lumo::offset(p, a7, b7);
    q += lumo::offset(p, a8, b8);
    q += lumo::offset(p, a9, b9);
    q += lumo::offset(p, a10, b10);
    q += lumo::offset(p, a11, b11);
    q += lumo::offset(p, a12, b12);
    q += lumo::offset(p, a13, b13);
    q += lumo::offset(p, a14, b14);
    q += lumo::offset(p, a15, b15);
    return q;
}
