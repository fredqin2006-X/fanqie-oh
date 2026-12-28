#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uProgress;
uniform float uForward;
uniform float uOriginY;
uniform vec3 uPaperColor;
uniform sampler2D uOutgoing;
uniform sampler2D uIncoming;
out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  float x = mix(1.0 - uv.x, uv.x, uForward);
  float travel = x + uProgress - 1.0;
  float edge = min(uProgress, 1.0 - uProgress);
  float width = min(1.0, 5.0 * edge);
  if (abs(travel) >= 0.19 * width) {
    fragColor = travel <= 0.0 ? texture(uOutgoing, uv) : texture(uIncoming, uv);
  } else {
    // A straight, feathered band. Blank the old strokes before introducing
    // the new ones, so two lines of text never read on top of each other.
    float d = travel / max(0.001, width);
    vec4 page = mix(texture(uOutgoing, uv), texture(uIncoming, uv),
                    smoothstep(-0.025, 0.025, d));
    float feather = 1.0 - smoothstep(0.0, 0.15, abs(d));
    float shade = 1.0 - smoothstep(0.0, 0.118, abs(d + 0.061));
    float sheen = 1.0 - smoothstep(0.0, 0.092, abs(d - 0.013));
    float lift = smoothstep(0.0, 0.19, edge);
    float day = smoothstep(0.12, 0.7, dot(uPaperColor, vec3(0.299, 0.587, 0.114)));
    page.rgb = mix(page.rgb, uPaperColor, feather * lift * 0.90);
    page.rgb *= 1.0 - shade * lift * mix(0.40, 0.23, day);
    page.rgb = mix(page.rgb, vec3(1.0), sheen * lift * mix(0.19, 0.60, day));
    fragColor = page;
  }
}
