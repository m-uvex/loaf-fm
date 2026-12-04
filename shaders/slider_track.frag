#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 activeColor;
    vec4 trackColor;
    vec2 itemSize;
    float value;
    float trackHeight;
};

float pillSdf(vec2 p, float x0, float x1, float halfH) {
    float cx = clamp(p.x, x0, x1);
    return length(vec2(p.x - cx, p.y)) - halfH;
}

void main() {
    vec2 px = qt_TexCoord0 * itemSize;
    vec2 p = vec2(px.x, px.y - itemSize.y * 0.5);
    float halfH = trackHeight * 0.5;
    float split = clamp(value, 0.0, 1.0) * itemSize.x;

    float dTrack = pillSdf(p, halfH, max(halfH, itemSize.x - halfH), halfH);
    float trackAlpha = 1.0 - smoothstep(-0.75, 0.75, dTrack);

    float activeAlpha = 0.0;
    if (split > halfH) {
        float dActive = pillSdf(p, halfH, max(halfH, split - halfH), halfH);
        activeAlpha = 1.0 - smoothstep(-0.75, 0.75, dActive);
    }

    vec4 col = mix(trackColor * trackAlpha, activeColor, activeAlpha);
    fragColor = col * qt_Opacity;
}
