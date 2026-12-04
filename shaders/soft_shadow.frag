#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 shadowColor;
    vec2 itemSize;
    float cornerRadius;
    float blurRadius;
    float spread;
};

float roundedBoxSdf(vec2 p, vec2 halfSize, float r) {
    vec2 q = abs(p) - halfSize + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
    vec2 px = qt_TexCoord0 * itemSize;
    vec2 center = itemSize * 0.5;
    vec2 halfSize = max(center - vec2(blurRadius) + vec2(spread), vec2(1.0));
    float radius = min(cornerRadius, min(halfSize.x, halfSize.y));
    float d = roundedBoxSdf(px - center, halfSize, radius);
    float alpha = 1.0 - smoothstep(-blurRadius * 0.25, blurRadius, d);
    fragColor = vec4(shadowColor.rgb * (shadowColor.a * alpha), shadowColor.a * alpha) * qt_Opacity;
}
