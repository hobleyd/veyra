#include <metal_stdlib>
using namespace metal;

// The slideshow's effects. Each photo is drawn through one effect; while two
// photos crossfade, both are drawn. The result goes to an offscreen texture
// that the next frame can read back (`last`), which is what Echoes smears.

/// Must match VisualizerUniforms in VisualizerRenderer.swift: 21 floats.
struct Uniforms {
    float phase;        // time that runs with the music
    float viewAspect;   // width / height
    float fade;         // 0 = photo A, 1 = photo B
    float aspectA;
    float aspectB;
    float effectA;      // VisualizerEffect.shaderIndex
    float effectB;
    float ageA;         // seconds since the photo appeared
    float ageB;
    float bass;         // the music, each 0...1
    float mid;
    float treble;
    float beat;
    float intensity;    // the listener's setting, 0...1
    float squares;      // Sliding Squares' moves made on photo A; 0 = whole
    float squaresSeed;  // which moves those are
    float swirl;        // the beats Echoes has turned photo A by (see EchoSwirl)
    float swirlBefore;  // the same, a frame ago
    float swirlSeed;    // the order its rings turn in
    float swirlDrift;   // how far all its trails turn in this frame
    float swirlDirection; // 1 or -1: which way the middle goes
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

/// One triangle that covers the screen. uv (0,0) is the top left.
vertex VertexOut visualizerVertex(uint id [[vertex_id]]) {
    float2 uv = float2(float((id << 1) & 2), float(id & 2));
    VertexOut out;
    out.position = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

constexpr sampler photoSampler(address::mirrored_repeat, filter::linear);
constexpr sampler screenSampler(address::clamp_to_edge, filter::linear);

static float luma(float3 c) {
    return dot(c, float3(0.299f, 0.587f, 0.114f));
}

/// Turns the colours round the colour wheel, keeping their brightness.
static float3 hueShift(float3 c, float angle) {
    float3 axis = float3(0.57735f, 0.57735f, 0.57735f);
    float s = sin(angle);
    float k = cos(angle);
    return clamp(c * k + cross(axis, c) * s + axis * dot(axis, c) * (1.0f - k), 0.0f, 1.0f);
}

static float2 rotate(float2 p, float angle) {
    float s = sin(angle);
    float c = cos(angle);
    return float2(p.x * c - p.y * s, p.x * s + p.y * c);
}

/// `p` is centred on the screen, with y from -0.5 to 0.5 and x the same
/// scale. The photo fills the screen, cropped, and mirrors past its edges.
static float3 samplePhoto(texture2d<float> photo, float2 p, float photoAspect, float viewAspect) {
    float scale = max(1.0f, viewAspect / photoAspect);
    float2 uv = float2(p.x / (scale * photoAspect), p.y / scale) + float2(0.5f, 0.5f);
    return photo.sample(photoSampler, uv, level(0.0f)).rgb;
}

static float random(float a, float b, float c) {
    return fract(sin(a * 12.9898f + b * 78.233f + c * 37.719f) * 43758.547f);
}

static float wrap(float x, float n) {
    return x - n * floor(x / n);
}

/// Where the square now at `cell` came from, after `moves` moves. Even moves
/// slide rows and odd ones columns, each by up to two squares, and squares
/// leaving one side come in at the other. Undoes the latest move first.
static float2 squareOrigin(float2 cell, float2 grid, float moves, float seed) {
    for (int i = int(ceil(moves)) - 1; i >= 0; i--) {
        float slid = smoothstep(0.0f, 1.0f, moves - float(i));
        bool rows = (i % 2) == 0;
        float lane = floor(rows ? cell.y : cell.x);
        float by = (floor(random(lane, float(i), seed) * 5.0f) - 2.0f) * slid;
        if (rows) {
            cell.x = wrap(cell.x - by, grid.x);
        } else {
            cell.y = wrap(cell.y - by, grid.y);
        }
    }
    return cell;
}

constant float echoRings = 10.0f;

/// Which of Echoes' rings is at radius `r`, from 0 in the middle. They reach
/// to the corners, whatever the screen's shape.
static float ringAt(float r, float viewAspect) {
    float corner = 0.5f * sqrt(viewAspect * viewAspect + 1.0f);
    return min(floor(r / corner * echoRings), echoRings - 1.0f);
}

/// How far Echoes has turned ring number `ring` after `beats` beats. Each
/// beat turns two or three of the ten rings, in a scattered order, so four
/// give them all a half turn. (Rings next to each other in that order are
/// always an odd number apart, so both ways show at once.)
static float ringAngle(float ring, float beats, float seed) {
    float pass = floor(beats / 4.0f);
    float place = wrap(ring * (seed < 8.0f ? 3.0f : 7.0f) + seed + pass * 4.0f, echoRings);
    float group = floor(place * 4.0f / echoRings);
    // Quickest on the beat itself, then gliding to a stop.
    float left = 1.0f - clamp(beats - pass * 4.0f - group, 0.0f, 1.0f);
    return 3.14159265f * (pass + 1.0f - left * left);
}

/// Colours deepen with the music. Brightness barely moves with the beat, on
/// purpose: no flashing.
static float3 grade(float3 color, constant Uniforms &u) {
    float l = luma(color);
    float3 deeper = mix(float3(l, l, l), color, 1.0f + u.intensity * (0.25f + 0.45f * u.mid));
    return clamp(deeper * (1.0f + 0.06f * u.intensity * u.beat), 0.0f, 1.0f);
}

static float3 drawPhoto(texture2d<float> photo, texture2d<float> last, float2 uv,
                        float aspect, float effect, float age, float squares, float2 swirl, float drift, constant Uniforms &u) {
    float2 screen = float2((uv.x - 0.5f) * u.viewAspect, uv.y - 0.5f);
    float r = length(screen);
    float amount = u.intensity;

    // Every look breathes: a slow push in, plus a kick from the bass.
    float zoom = 1.04f + 0.10f * (1.0f - exp(-age * 0.06f)) + amount * (0.05f * u.bass + 0.06f * u.beat);
    float2 p = screen / zoom;
    int look = int(effect + 0.5f);
    float3 color = float3(0.0f, 0.0f, 0.0f);

    if (look == 0) {
        // Kaleidoscope: mirrored wedges that fill the screen and keep
        // turning. Each is aimed at the middle of the photo, so what's in it
        // repeats all the way round instead of being lost.
        float wedge = 3.14159265f / 6.0f;
        float a = atan2(p.y, p.x) + u.phase * 0.35f;
        float turned = abs(fract(a / (2.0f * wedge)) * 2.0f - 1.0f) * wedge - 0.5f * wedge;
        float2 folded = float2(cos(turned), sin(turned)) * r - float2(0.2f, 0.0f);
        folded = rotate(folded * (1.7f + 0.15f * sin(u.phase * 0.4f) - 0.35f * amount * u.bass - 0.2f * amount * u.beat), 0.6f * sin(u.phase * 0.25f) - 0.8f);
        float3 plain = samplePhoto(photo, p, aspect, u.viewAspect);
        float3 mirrored = samplePhoto(photo, folded, aspect, u.viewAspect);
        // Colour runs outwards in waves.
        mirrored = hueShift(mirrored, amount * (0.9f * sin(r * 9.0f - u.phase * 1.6f) + 0.8f * u.treble));
        color = mix(plain, mirrored, smoothstep(0.0f, 0.3f, amount));
    } else if (look == 1) {
        // Liquid: the photo is painted on water, and the bass makes waves.
        float depth = amount * (0.018f + 0.05f * u.bass + 0.02f * u.beat);
        float2 q = p;
        q += depth * float2(sin(p.y * 9.0f + u.phase * 2.1f), cos(p.x * 8.0f - u.phase * 1.7f));
        q += depth * 0.6f * float2(sin(q.y * 19.0f - u.phase * 2.9f), cos(q.x * 17.0f + u.phase * 2.3f));
        color = samplePhoto(photo, q, aspect, u.viewAspect);
        float sheen = sin((q.x + q.y) * 14.0f + u.phase * 2.0f);
        color = hueShift(color, amount * (0.9f * sheen * (0.35f + u.mid)));
    } else if (look == 2) {
        // Tunnel: fly down a tube lined with the photo.
        float a = atan2(p.y, p.x) / 3.14159265f;
        float depth = 0.32f / (r + 0.04f);
        float twist = amount * 0.35f * sin(u.phase * 0.3f) * depth;
        float2 wall = float2(abs(fract(a * 0.5f + twist * 0.2f + u.phase * 0.03f) * 2.0f - 1.0f) - 0.5f,
                             depth * 0.5f + u.phase * 0.55f);
        float3 plain = samplePhoto(photo, p, aspect, u.viewAspect);
        float3 tube = samplePhoto(photo, wall, aspect, u.viewAspect);
        // Dark at the far end, glowing a little with the bass.
        tube *= smoothstep(0.0f, 0.22f, r) * (0.9f + 0.25f * u.bass);
        tube = hueShift(tube, amount * (depth * 0.5f + u.phase * 0.3f));
        color = mix(plain, tube, smoothstep(0.0f, 0.45f, amount));
    } else if (look == 3) {
        // Echoes: the last frame, turned a little and tinted, shows through
        // this one, so bright things leave trails that swirl round the photo.
        // Only the photo is graded: grading the trail too would add up from
        // frame to frame until the whole screen was one solid colour.
        // Every other ring, and its trails, goes the opposite way.
        float ring = ringAt(r, u.viewAspect);
        float way = wrap(ring, 2.0f) < 0.5f ? 1.0f : -1.0f;
        // Under some of the trails a ring of the photo turns as well.
        float angle = ringAngle(ring, swirl.x, u.swirlSeed);
        float step = angle - ringAngle(ring, swirl.y, u.swirlSeed);
        color = grade(samplePhoto(photo, rotate(p, -way * u.swirlDirection * angle), aspect, u.viewAspect), u);
        // Only just outwards, so the trails are arcs rather than streaks.
        float2 back = rotate(screen, -way * (drift + u.swirlDirection * step * 1.3f)) / (1.0f + amount * 0.004f);
        float2 backUV = float2(back.x / u.viewAspect, back.y) + float2(0.5f, 0.5f);
        float3 trail = hueShift(last.sample(screenSampler, backUV, level(0.0f)).rgb, amount * 0.07f);
        float keep = smoothstep(0.0f, 0.3f, amount) * (0.95f + 0.03f * amount);
        return mix(color, max(color * 0.7f, trail * 0.99f), keep);
    } else if (look == 4) {
        // Prism: red, green and blue come apart, and beats send out a ripple.
        float2 outward = r > 0.0001f ? screen / r : float2(0.0f, 0.0f);
        float ripple = sin(r * 34.0f - u.phase * 7.0f) * amount * (0.004f + 0.022f * u.beat);
        float split = amount * (0.006f + 0.035f * u.treble + 0.03f * u.beat) * (0.3f + r * 1.6f);
        float2 q = p + outward * ripple;
        float2 apart = rotate(outward, 0.6f * sin(u.phase * 0.5f)) * split;
        color = float3(samplePhoto(photo, q + apart, aspect, u.viewAspect).r,
                       samplePhoto(photo, q, aspect, u.viewAspect).g,
                       samplePhoto(photo, q - apart, aspect, u.viewAspect).b);
    } else if (look == 5) {
        // Acid: brightness becomes a drifting rainbow, in bands.
        color = samplePhoto(photo, p, aspect, u.viewAspect);
        float l = luma(color);
        float turn = l * (1.3f + 0.8f * u.mid) + u.phase * 0.22f + 0.15f * r;
        float3 rainbow = float3(0.5f, 0.5f, 0.5f)
            + 0.5f * cos(6.2831853f * (float3(turn, turn, turn) + float3(0.0f, 0.33f, 0.67f)));
        float contour = 0.88f + 0.12f * cos(l * 40.0f - u.phase * 2.0f);
        // Keeps the photo's light and shade, so it stays recognisable.
        rainbow *= (0.25f + 0.95f * l) * contour;
        color = mix(color, rainbow, amount * (0.6f + 0.3f * u.bass));
    } else if (look == 6) {
        // Sliding Squares: the photo cut up and its squares slid about.
        // Six across the screen's short side.
        float2 grid = round(6.0f * float2(max(1.0f, u.viewAspect), max(1.0f, 1.0f / u.viewAspect)));
        float2 cell = squareOrigin(uv * grid, grid, squares, u.squaresSeed);
        float2 from = cell / grid;
        float2 q = float2((from.x - 0.5f) * u.viewAspect, from.y - 0.5f) / zoom;
        color = samplePhoto(photo, q, aspect, u.viewAspect);
        // Apart, the squares take on tints and dark edges; whole, neither.
        float apart = smoothstep(0.0f, 1.0f, squares);
        float tint = random(floor(cell.x), floor(cell.y), u.squaresSeed) - 0.5f;
        color = hueShift(color, amount * apart * tint * (0.6f + 2.0f * u.mid));
        float2 inside = float2(fract(cell.x), fract(cell.y));
        float edge = min(min(inside.x, 1.0f - inside.x), min(inside.y, 1.0f - inside.y));
        float gap = 0.015f + 0.03f * u.bass * amount;
        color *= 1.0f - 0.85f * apart * (1.0f - smoothstep(gap, gap + 0.02f, edge));
    }

    return grade(color, u);
}

fragment float4 visualizerEffects(VertexOut in [[stage_in]],
                                  constant Uniforms &u [[buffer(0)]],
                                  texture2d<float> photoA [[texture(0)]],
                                  texture2d<float> photoB [[texture(1)]],
                                  texture2d<float> last [[texture(2)]]) {
    float fade = smoothstep(0.0f, 1.0f, u.fade);
    float3 color = drawPhoto(photoA, last, in.uv, u.aspectA, u.effectA, u.ageA, u.squares, float2(u.swirl, u.swirlBefore), u.swirlDrift, u);
    if (fade > 0.0f) {
        float3 next = drawPhoto(photoB, last, in.uv, u.aspectB, u.effectB, u.ageB, 0.0f, float2(0.0f, 0.0f), 0.0f, u);
        color = mix(color, next, fade);
    }
    return float4(color, 1.0f);
}

/// The offscreen picture to the screen, with darker corners.
fragment float4 visualizerScreen(VertexOut in [[stage_in]],
                                 texture2d<float> picture [[texture(0)]]) {
    float3 color = picture.sample(screenSampler, in.uv, level(0.0f)).rgb;
    float edge = length(in.uv - float2(0.5f, 0.5f));
    return float4(color * (1.0f - 0.45f * smoothstep(0.35f, 0.75f, edge)), 1.0f);
}
