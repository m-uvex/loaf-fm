#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4  qt_Matrix;
    float qt_Opacity;
    float progress;
    float phase;
    float widthPx;
    float heightPx;
    float strokeWidth;
    float waveAmplitude;
    float waveLength;
    vec4  activeColor;
    vec4  trackColor;
    float dpr;
};

float sdSegment(vec2 p, vec2 a, vec2 b) {
    vec2  pa = p - a;
    vec2  ba = b - a;
    float h  = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
    return length(pa - ba * h);
}

void main() {
    vec2  px      = vec2(qt_TexCoord0.x * widthPx, qt_TexCoord0.y * heightPx);
    float halfH   = heightPx * 0.5;
    float halfStr = strokeWidth * 0.5;
    float aa      = 0.75 / max(dpr, 1.0);

    float splitX = clamp(progress, 0.0, 1.0) * widthPx;
    float gap    = strokeWidth * 1.5;

    // Active wavy stroke on [halfStr, splitX]
    float activeAlpha = 0.0;
    if (splitX > halfStr) {
        float xClamped = clamp(px.x, halfStr, splitX);
        float k        = 6.2831853 / max(waveLength, 1.0);
        float waveY    = halfH + sin(xClamped * k + phase) * waveAmplitude;
        float dydx     = cos(xClamped * k + phase) * waveAmplitude * k;
        float dist     = abs(px.y - waveY) / sqrt(1.0 + dydx * dydx);
        if (px.x < halfStr || px.x > splitX) {
            dist = length(vec2(px.x - xClamped, px.y - waveY));
        }
        activeAlpha = 1.0 - smoothstep(halfStr - aa, halfStr + aa, dist);
    }

    // Flat remaining track on [trackStart, widthPx - halfStr]
    float trackStart = splitX > halfStr ? min(splitX + gap, widthPx - halfStr) : halfStr;
    float trackAlpha = 0.0;
    if (trackStart < widthPx - halfStr) {
        float dTrack = sdSegment(px, vec2(trackStart, halfH), vec2(widthPx - halfStr, halfH));
        trackAlpha   = 1.0 - smoothstep(halfStr - aa, halfStr + aa, dTrack);
    }

    vec4 activePremul = vec4(activeColor.rgb * activeColor.a, activeColor.a) * activeAlpha;
    vec4 trackPremul  = vec4(trackColor.rgb * trackColor.a, trackColor.a) * trackAlpha;
    vec4 combined     = activePremul + trackPremul * (1.0 - activePremul.a);
    fragColor         = combined * qt_Opacity;
}
