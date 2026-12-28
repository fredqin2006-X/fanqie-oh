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

// Billows are wider than the ink pools. Two drifting layers overlap, with
// their strongest bulge near the initial touch height.
void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float x = mix(1.0 - uv.x, uv.x, uForward);
  float y = (uv.y - uOriginY) * clamp(uSize.y / uSize.x, 0.6, 2.5);
  float edge = min(uProgress, 1.0 - uProgress);
  float width = min(1.0, 4.0 * edge);
  float bow = 0.115 * (1.0 - inversesqrt(1.0 + 6.0 * y * y));
  float travel = x + uProgress - 1.0 - width * bow;
  if (abs(travel) >= 0.36 * width) {
    fragColor = travel <= 0.0 ? texture(uOutgoing, uv) : texture(uIncoming, uv);
  } else {
    float d = travel / max(width, 0.001);
    float t = uProgress;
    vec2 p = vec2(d * 5.0, y * 5.4);
    float roll = noise(p + vec2(1.7 * t, 2.2 * t));
    float veil = noise(p * 2.15 + vec2(roll * 1.45, roll - 1.6 * t));
    float wisp = noise(p * 4.6 + vec2(veil, roll + t));
    float field = 0.53 * roll + 0.31 * veil + 0.16 * wisp;
    float farCloud = noise(vec2(d * 3.4 - t, y * 3.8 - 1.1 * t) + field);
    float front = d + (field - 0.5) * 0.31;
    float back = d + (farCloud - 0.5) * 0.21 - 0.050;
    float reveal = smoothstep(-0.04, 0.04, front);
    vec4 page = mix(texture(uOutgoing, uv), texture(uIncoming, uv), reveal);

    float mist = 1.0 - smoothstep(0.012, 0.18, abs(back));
    float bank = 1.0 - smoothstep(0.010, 0.162, abs(front + 0.018));
    // Sample toward the light to give rolling pockets shaded undersides.
    float above = noise(p + vec2(1.7 * t - 0.18, 2.2 * t - 0.28));
    float relief = smoothstep(-0.28, 0.34, field - above);
    float light = 1.0 - smoothstep(0.0, 0.105, abs(front + 0.047));
    float lift = smoothstep(0.0, 0.22, edge);
    float day = smoothstep(0.12, 0.7, dot(uPaperColor, vec3(0.299, 0.587, 0.114)));
    vec3 shade = mix(vec3(0.13, 0.18, 0.25), vec3(0.40, 0.51, 0.65), day);
    vec3 sun = mix(vec3(0.67, 0.76, 0.86), vec3(1.0), day);
    page.rgb = mix(page.rgb, uPaperColor, lift * max(bank, mist) * 0.83);
    page.rgb = mix(page.rgb, shade, lift * mist * (0.36 + 0.45 * farCloud));
    vec3 billow = mix(shade, sun, light * 0.31 + 0.50 * relief + 0.18 * wisp);
    page.rgb = mix(page.rgb, billow, lift * bank * (0.62 + 0.26 * veil));
    fragColor = page;
  }
}
