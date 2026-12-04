#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 baseColor;
    vec4 highlightColor;
    vec2 itemSize;
    float cornerRadius;
    float phase;
};

float roundedBoxSdf(vec2 p, vec2 halfSize, float r) {
    vec2 q = abs(p) - halfSize + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
    vec2 px = qt_TexCoord0 * itemSize;
    vec2 center = itemSize * 0.5;
    float radius = min(cornerRadius, min(center.x, center.y));
    float d = roundedBoxSdf(px - center, center, radius);
    float mask = 1.0 - smoothstep(-0.75, 0.75, d);

    float sweep = qt_TexCoord0.x * 0.85 + qt_TexCoord0.y * 0.15;
    float band = exp(-pow((sweep - (phase * 1.6 - 0.3)) * 5.0, 2.0));
    vec4 col = mix(baseColor, highlightColor, clamp(band, 0.0, 1.0));
    fragColor = col * mask * qt_Opacity;
}
