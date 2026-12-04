#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 rippleColor;
    vec2 itemSize;
    vec2 center;
    float radius;
    float cornerRadius;
    float rippleAlpha;
};

float roundedBoxSdf(vec2 p, vec2 halfSize, float r) {
    vec2 q = abs(p) - halfSize + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

void main() {
    vec2 px = qt_TexCoord0 * itemSize;
    vec2 boxCenter = itemSize * 0.5;
    float r = min(cornerRadius, min(boxCenter.x, boxCenter.y));
    float clipMask = 1.0 - smoothstep(-0.75, 0.75, roundedBoxSdf(px - boxCenter, boxCenter, r));
    float dist = length(px - center);
    float circle = 1.0 - smoothstep(max(0.0, radius - 12.0), radius + 1.0, dist);
    float a = clipMask * circle * rippleAlpha * rippleColor.a;
    fragColor = vec4(rippleColor.rgb * a, a) * qt_Opacity;
}
