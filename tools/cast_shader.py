#!/usr/bin/env python3
"""Turns App/Visualizer/Visualizer.metal into the WebGL shader the Chromecast
page uses (docs/cast/shader.js), so there's one copy of the effects.

    tools/cast_shader.py            # write it
    tools/cast_shader.py --check    # fail if it's out of date (CI)

It's a translation by search and replace, not a compiler: it covers what
Visualizer.metal uses, and tools/cast_test.sh compiles the result in a browser.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "App/Visualizer/Visualizer.metal"
OUTPUT = ROOT / "docs/cast/shader.js"


def translate(metal):
    uniforms = re.search(r"struct Uniforms \{(.*?)\n\};", metal, re.S).group(1)
    names = re.findall(r"^\s*float (\w+);", uniforms, re.M)
    start = metal.index("static float luma(")
    end = metal.index("fragment float4 visualizerEffects(")
    body = re.sub(r"//.*", "", metal[start:end])
    for pattern, replacement in [
        (r"\bstatic ", ""),
        (r"\bconstant float\b", "const float"),
        # Uniforms and the last frame are globals in GLSL.
        (r",\s*constant Uniforms &u\)", ")"),
        (r", u\)", ")"),
        (r"texture2d<float> (\w+)", r"sampler2D \1"),
        (r"(\w+)\.sample\(\w+, (.+?), level\(0\.0f\)\)", r"textureLod(\1, \2, 0.0)"),
        (r"\batan2\(", "atan("),
        (r"\bfloat([234])\b", r"vec\1"),
        (r"(\d\.\d+)f\b", r"\1"),
        (r"\n\s*\n+", "\n"),
    ]:
        body = re.sub(pattern, replacement, body)
    fragment = f"""#version 300 es
precision highp float;
precision highp int;
struct Uniforms {{ float {", ".join(names)}; }};
uniform Uniforms u;
uniform sampler2D photoA;
uniform sampler2D photoB;
uniform sampler2D lastFrame;
in vec2 uv;
out vec4 result;
{body.strip()}
void main() {{
    float fade = smoothstep(0.0, 1.0, u.fade);
    vec3 color = drawPhoto(photoA, lastFrame, uv, u.aspectA, u.effectA, u.ageA, u.squares,
                           vec2(u.swirl, u.swirlBefore), u.swirlDrift);
    if (fade > 0.0) {{
        vec3 next = drawPhoto(photoB, lastFrame, uv, u.aspectB, u.effectB, u.ageB, 0.0, vec2(0.0), 0.0);
        color = mix(color, next, fade);
    }}
    result = vec4(color, 1.0);
}}
"""
    return (
        "// Made from App/Visualizer/Visualizer.metal by tools/cast_shader.py. Don't edit.\n"
        f"const VEYRA_UNIFORMS = {json.dumps(names)};\n"
        f"const VEYRA_EFFECTS = {json.dumps(fragment)};\n"
    )


text = translate(SOURCE.read_text())
if "--check" in sys.argv:
    if not OUTPUT.exists() or OUTPUT.read_text() != text:
        sys.exit("docs/cast/shader.js is out of date: run tools/cast_shader.py")
else:
    OUTPUT.write_text(text)
