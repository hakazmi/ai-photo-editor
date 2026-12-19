#include <CoreImage/CoreImage.h>
using namespace metal;

// Beautify Retouch (see RetouchPipeline.swift). Values are Core Image's linear working space.

namespace lumo {
    constant float3 lumaWeights = float3(0.2126, 0.7152, 0.0722);
}

// Guided filter (self-guided on the fine-blurred image G): a = var / (var + ε), per channel.
extern "C" float4 lumoGuidedA(coreimage::sample_t meanG, coreimage::sample_t meanGG, float epsilon) {
    float3 variance = max(meanGG.rgb - meanG.rgb * meanG.rgb, 0.0);
    return float4(variance / (variance + epsilon), 1.0);
}

extern "C" float4 lumoGuidedB(coreimage::sample_t meanG, coreimage::sample_t a) {
    return float4(meanG.rgb * (1.0 - a.rgb), 1.0);
}

// The Retouch composite for one face.
//   I        original pixel                       G      fine blur of I (texture = I − G)
//   meanA/B  box-blurred guided coefficients      mask   r = skin, g = eye-bag crescents, b = eye interiors
//   bagLow   low-frequency I                      bagRef bagLow moved up from the cheek below
//   eyeLow   blur for the eyes' local contrast    eyeFine blur for sharpening
//   strength = (smooth, eye bags, eye bright, texture kept at 100)
//   skinA = (mean r, mean g, 1/σr, 1/σg) chromaticity;  skinB = (mean log Y, 1/σ log Y, gate inner, gate outer)
//   eye = (brightness, local contrast, sharpen, eye-bag lift)
extern "C" float4 lumoRetouch(coreimage::sample_t I, coreimage::sample_t G, coreimage::sample_t meanA,
                              coreimage::sample_t meanB, coreimage::sample_t mask, coreimage::sample_t bagLow,
                              coreimage::sample_t bagRef, coreimage::sample_t eyeLow, coreimage::sample_t eyeFine,
                              float4 strength, float4 skinA, float4 skinB, float4 eye) {
    float3 c = I.rgb;
    float3 out = c;

    // Smooth: frequency separation. low = guided-filtered G (blotches flattened, edges kept); texture = c − G,
    // kept at `strength.w` on flat skin and fully where the guided filter sees an edge (a ≈ 1: hairs, lashes).
    if (strength.x > 0.0 && mask.r > 0.0) {
        float3 low = meanA.rgb * G.rgb + meanB.rgb;
        float edge = saturate(dot(meanA.rgb, float3(1.0 / 3.0)));
        float keep = strength.w + (1.0 - strength.w) * edge;
        float3 smooth = low + keep * (c - G.rgb);
        // Skin-colour gate on G (less noisy than one pixel): chromaticity + log luminance vs the cheeks.
        float3 g = max(G.rgb, 0.0);
        float sum = max(g.r + g.g + g.b, 1e-4);
        float y = max(dot(g, lumo::lumaWeights), 1e-4);
        float dr = (g.r / sum - skinA.x) * skinA.z;
        float dg = (g.g / sum - skinA.y) * skinA.w;
        float dl = (log(y) - skinB.x) * skinB.y;
        float gate = 1.0 - smoothstep(skinB.z, skinB.w, sqrt(dr * dr + dg * dg + dl * dl));
        out = mix(out, smooth, saturate(mask.r * gate * strength.x));
    }

    // Eye bags: move the crescent's low frequencies toward the cheek below (lift only; colour cast too), so the
    // texture (c − bagLow) stays.
    if (strength.y > 0.0 && mask.g > 0.0) {
        float3 diff = bagRef.rgb - bagLow.rgb;
        float dy = dot(diff, lumo::lumaWeights);
        if (dy < 0.0) { diff -= dy; }          // the cheek is darker: fix the colour cast only, never darken
        out += diff * (mask.g * strength.y * eye.w);
    }

    // Eye bright: brightness that fades toward white (no glow), local contrast and a light sharpen.
    if (strength.z > 0.0 && mask.b > 0.0) {
        float y = saturate(dot(out, lumo::lumaWeights));
        float3 change = out * (eye.x * (1.0 - y)) + (out - eyeLow.rgb) * eye.y + (c - eyeFine.rgb) * eye.z;
        out = clamp(out + change * (mask.b * strength.z), 0.0, max(max(c.r, max(c.g, c.b)), 1.0));
    }
    return float4(out, I.a);
}

// Packs the cached Retouch mask: r = skin × (1 − kept-out areas), g = eye-bag crescents, b = open eyes.
extern "C" float4 lumoPackMask(coreimage::sample_t skin, coreimage::sample_t minus, coreimage::sample_t bags,
                               coreimage::sample_t eyes) {
    return float4(saturate(skin.r * (1.0 - minus.r)), saturate(bags.r), saturate(eyes.r), 1.0);
}
