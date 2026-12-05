#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 activeColor;
    vec4 trackColor;
    vec2 itemSize;
    float progress;
    float thickness;
    float startAngle;
    float dpr;
};

const float kTwoPi = 6.28318530718;

void main() {
    vec2 p = (qt_TexCoord0 - vec2(0.5)) * itemSize;
    float aa = 0.75 / max(dpr, 1.0);
    float radius = min(itemSize.x, itemSize.y) * 0.5 - thickness * 0.5 - 1.0;
    float dist = abs(length(p) - radius) - thickness * 0.5;
    float ringAlpha = 1.0 - smoothstep(-aa, aa, dist);

    float angle = atan(p.y, p.x) + 1.57079632679;
    angle = mod(angle - startAngle + kTwoPi, kTwoPi);
    float sweep = clamp(progress, 0.0, 1.0) * kTwoPi;
    float inArc = step(angle, sweep);

    // Smooth round caps at arc endpoints
    float capRadius = thickness * 0.5;
    vec2 startCap = vec2(sin(startAngle), -cos(startAngle)) * radius;
    vec2 endAnglePos = vec2(sin(startAngle + sweep), -cos(startAngle + sweep)) * radius;
    float capAlpha = max(
        1.0 - smoothstep(-aa, aa, length(p - startCap) - capRadius),
        1.0 - smoothstep(-aa, aa, length(p - endAnglePos) - capRadius)
    );

    float activeAlpha = progress > 0.001 ? max(ringAlpha * inArc, capAlpha) : 0.0;
    vec4 trackPremul = vec4(trackColor.rgb * trackColor.a, trackColor.a) * ringAlpha;
    vec4 activePremul = vec4(activeColor.rgb * activeColor.a, activeColor.a) * activeAlpha;
    vec4 col = activePremul + trackPremul * (1.0 - activePremul.a);
    fragColor = col * qt_Opacity;
}
