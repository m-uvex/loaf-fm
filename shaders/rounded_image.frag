#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 itemSize;
    float cornerRadius;
    float dpr;
};

layout(binding = 1) uniform sampler2D source;

float roundedBoxSdf(vec2 p, vec2 halfSize, float r) {
    vec2 q = abs(p) - halfSize + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
    vec2 px = qt_TexCoord0 * itemSize;
    vec2 center = itemSize * 0.5;
    float radius = min(cornerRadius, min(center.x, center.y));
    float d = roundedBoxSdf(px - center, center, radius);
    float aa = 0.75 / max(dpr, 1.0);
    float mask = 1.0 - smoothstep(-aa, aa, d);
    vec4 src = texture(source, qt_TexCoord0);
    fragColor = src * mask * qt_Opacity;
}
