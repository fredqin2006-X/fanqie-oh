#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform float uForward;
uniform float uOriginY;
uniform vec3 uPaperColor;
uniform sampler2D uOutgoing;
uniform sampler2D uIncoming;
out vec4 fragColor;

float hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
             mix(hash(i + vec2(0, 1)), hash(i + vec2(1)), f.x), f.y);
}
// A coarse stain, a second pool of pigment and the dry paper fibres all
// move with the drag. Nothing depends on wall time, so pulling back retraces it.
void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float x = mix(1.0 - uv.x, uv.x, uForward);
  float travel = x + uProgress - 1.0;
  float lift = smoothstep(0.0, 0.24, min(uProgress, 1.0 - uProgress));
  float width = min(1.0, 5.0 * min(uProgress, 1.0 - uProgress));
  if (abs(travel) >= 0.32 * width) {
    fragColor = travel <= 0.0 ? texture(uOutgoing, uv) : texture(uIncoming, uv);
  } else {
    float d = travel / max(width, 0.001);
    float y = (uv.y - uOriginY) * clamp(uSize.y / uSize.x, 0.6, 2.5);
    vec2 p = vec2(x + 0.16 * uProgress, y) * 7.0;
    float pool = noise(p + 3.7);
    float bloom = noise(p * 2.17 + pool * 2.2);
    float grain = noise(p * 5.8 + bloom * 2.9);
    float fibre = noise(p * 19.0 + pool);
    float wash = pool * 0.48 + bloom * 0.31 + grain * 0.15 + fibre * 0.06;
    float front = d + (wash - 0.5) * 0.32;
    float reveal = smoothstep(-0.02, 0.025, front);
    vec4 page = mix(texture(uOutgoing, uv), texture(uIncoming, uv), reveal);

    // Irregular feathered edges and thin, concentrated pigment at the wet line.
    float fringe = abs(front) + 0.038 * (grain - 0.5);
    float halo = 1.0 - smoothstep(0.046, 0.145, fringe);
    float body = 1.0 - smoothstep(0.040, 0.063, fringe);
    float rim = 1.0 - smoothstep(0.0, 0.009, abs(fringe - 0.052));
    float core = 1.0 - smoothstep(0.0, 0.036, abs(front));
    float density = halo * (0.13 + 0.26 * bloom)
                  + body * (0.27 + 0.26 * grain) + rim * 0.23 + core * 0.17;
    float day = smoothstep(0.12, 0.7, dot(uPaperColor, vec3(0.299, 0.587, 0.114)));
    vec3 pigment = mix(vec3(0.37, 0.46, 0.51), vec3(0.08, 0.14, 0.17), day);
    page.rgb = mix(page.rgb, uPaperColor, lift * (0.54 * halo + 0.32 * body));
    page.rgb = mix(page.rgb, pigment, lift * min(0.94, density));
    fragColor = page;
  }
}
