/// Compiled at run time so SwiftPM and Xcode behave the same. `Uniforms` mirrors `VideoUniforms`.
enum VideoShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 rect;      // NDC x0, y0 (top), x1, y1 (bottom)
        float4 uvRect;    // u0, v0, u1, v1
        float4 uvClamp;
        float4 size;      // source width, height, scale x, scale y
        float4 red, green, blue, offset, luma;
        float4 adjust;    // brightness, contrast, saturation, gain
        int4 mode;        // layout, filter, adjust enabled
    };

    struct Vertex {
        float4 position [[position]];
        float2 uv;
    };

    vertex Vertex videoVertex(uint id [[vertex_id]], constant Uniforms& u [[buffer(0)]]) {
        float2 corner = float2(id & 1, id >> 1);
        Vertex out;
        out.position = float4(mix(u.rect.xy, u.rect.zw, corner), 0, 1);
        out.uv = mix(u.uvRect.xy, u.uvRect.zw, corner);
        return out;
    }

    fragment float4 videoFragment(Vertex in [[stage_in]], constant Uniforms& u [[buffer(0)]],
                                  texture2d<float> plane0 [[texture(0)]], texture2d<float> plane1 [[texture(1)]]) {
        constexpr sampler nearestSampler(filter::nearest, address::clamp_to_edge);
        constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
        float2 uv = in.uv;
        if (u.mode.y == 1) {
            // Sharp bilinear: flat inside each source pixel, a one output pixel blend between them.
            float2 p = uv * u.size.xy;
            float2 scale = max(u.size.zw, float2(1.0));
            float2 region = 0.5 - 0.5 / scale;
            float2 d = fract(p) - 0.5;
            uv = (floor(p) + (d - clamp(d, -region, region)) * scale + 0.5) / u.size.xy;
        }
        uv = clamp(uv, u.uvClamp.xy, u.uvClamp.zw);
        float4 s = u.mode.y == 0 ? plane0.sample(nearestSampler, uv) : plane0.sample(linearSampler, uv);

        float3 rgb;
        if (u.mode.x == 2) {
            rgb = (s.rgb - u.offset.x) * u.red.x;
        } else {
            float3 yuv = u.mode.x == 0 ? float3(s.r, plane1.sample(linearSampler, uv).rg)
                                       : float3(s.g, s.b, s.r);  // bgrg422 samples as Cr, Y, Cb
            yuv -= u.offset.xyz;
            rgb = float3(dot(u.red.xyz, yuv), dot(u.green.xyz, yuv), dot(u.blue.xyz, yuv));
        }
        rgb = saturate(rgb);
        if (u.mode.z != 0) {
            rgb = (rgb - 0.5) * (1.0 + u.adjust.y) + 0.5 + u.adjust.x;
            rgb = saturate(mix(float3(dot(rgb, u.luma.xyz)), rgb, 1.0 + u.adjust.z));
        }
        return float4(rgb * u.adjust.w, 1);
    }
    """
}
