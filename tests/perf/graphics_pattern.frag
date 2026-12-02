#version 450

layout(location = 0) out uvec4 out_color;

layout(push_constant) uniform Push {
    uint frame;
    uint width;
} pc;

void main()
{
    const uvec2 p = uvec2(gl_FragCoord.xy);

    /* Integer-only work makes byte-exact A/B comparison independent of
     * floating-point rounding or driver-specific interpolation. */
    const uint field = (p.x + p.y * pc.width + pc.frame * 17u) & 255u;
    const uint checker = ((p.x >> 3u) + (p.y >> 3u) + pc.frame) & 1u;
    const uint mix = (p.x ^ p.y ^ pc.frame) & 255u;
    out_color = uvec4(field, checker * 255u, mix, 255u);
}
