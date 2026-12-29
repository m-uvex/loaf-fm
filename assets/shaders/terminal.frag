#version 440
// QMLTermWidget always paints an opaque background, so it is keyed out here to
// let the translucent panel show through. Rebuild after editing:
// qsb --qt6 -o terminal.frag.qsb terminal.frag
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec4 keyColor;
};
layout(binding = 1) uniform sampler2D source;

void main()
{
    vec4 pixel = texture(source, qt_TexCoord0);
    float alpha = smoothstep(0.004, 0.06, distance(pixel.rgb, keyColor.rgb));
    fragColor = vec4(max(pixel.rgb - keyColor.rgb * (1.0 - alpha), 0.0), alpha) * qt_Opacity;
}
