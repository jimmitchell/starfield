/// Metal shader source, compiled at runtime with `MTLDevice.makeLibrary(source:)`.
///
/// Keeping the shaders as source means the project builds without Xcode's
/// optional Metal Toolchain download. Struct layouts here must match
/// `StarVertex`, `StarUniforms` and `OverlayUniforms` in Swift.
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Star {
        float4 posLum;      // xyz position in box, w luminosity
        float4 colorPhase;  // rgb linear color, w phase
    };

    struct Uniforms {
        float4x4 viewRot;       // world -> camera rotation now
        float4x4 viewRotPrev;   // world -> camera rotation at shutter open
        float4 camPos;          // xyz camera position in box, w box size
        float4 camDelta;        // xyz camera displacement over shutter, w time (s)
        float4 viewport;        // x,y drawable size (px), z focal length (px), w px per point
        float4 params;          // x style (0 cinematic, 1 classic), y exposure, z fade start, w streak gain
        float4 region;          // rgb tint, w brightness
        float4 effects;         // x warp 0...1, y density 0...1
    };

    struct StarOut {
        float4 position [[position]];
        float2 local;           // points, along/across the streak
        float halfLen;          // points
        float sigma;            // points (classic: half size of the square)
        float haloRadius;       // points
        float3 coreColor;
        float3 haloColor;
        float style;
    };

    constant float kNear = 0.05;

    static float3 wrapRelative(float3 p, float3 cam, float box) {
        float3 r = p - cam;
        return r - box * floor(r / box + 0.5);
    }

    // Camera space (looking down -z) to pixels from the drawable center, y up.
    static bool projectToPixels(float3 v, constant Uniforms& u, thread float2& px) {
        if (v.z > -kNear) { return false; }
        px = v.xy * (u.viewport.z / -v.z);
        return true;
    }

    vertex StarOut starVertex(uint vid [[vertex_id]],
                              uint iid [[instance_id]],
                              constant Star* stars [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]]) {
        StarOut o;
        o.position = float4(4.0, 4.0, 0.0, 1.0);   // off screen = culled
        o.local = float2(0.0);
        o.halfLen = 0.0;
        o.sigma = 1.0;
        o.haloRadius = 1.0;
        o.coreColor = float3(0.0);
        o.haloColor = float3(0.0);
        o.style = u.params.x;

        Star s = stars[iid];
        float phase = s.colorPhase.w;
        // Sparse regions draw only part of the field.
        if (fract(phase * 97.31 + 0.137) > u.effects.y) { return o; }

        float box = u.camPos.w;
        float halfBox = box * 0.5;
        float3 rel = wrapRelative(s.posLum.xyz, u.camPos.xyz, box);
        float dist = length(rel);

        // Fade stars in from the distance so the repeating box never pops.
        float fade = 1.0 - smoothstep(halfBox * u.params.z, halfBox * 0.97, dist);
        if (fade <= 0.0) { return o; }

        float3 v = (u.viewRot * float4(rel, 0.0)).xyz;
        float2 p1;
        if (!projectToPixels(v, u, p1)) { return o; }

        float ps = u.viewport.w;
        float warp = u.effects.x;
        bool classic = u.params.x > 0.5;
        float2 p0 = p1;
        float3 vPrev = (u.viewRotPrev * float4(rel + u.camDelta.xyz, 0.0)).xyz;
        float2 projectedPrev;
        // Stars almost beside the camera project to huge distances; skip their streaks.
        bool hasPrev = vPrev.z < -1.0 && projectToPixels(vPrev, u, projectedPrev);
        if (hasPrev) {
            float2 back = projectedPrev - p1;
            float maxLen = u.viewport.y * 0.6;
            float backLen = length(back);
            if (backLen > maxLen) { projectedPrev = p1 + back * (maxLen / backLen); }
        }
        float ext;

        if (classic) {
            // White squares that grow as they approach, snapped to the pixel grid.
            // In warp they stretch into hard-edged lines.
            float nearness = 1.0 - dist / halfBox;
            float size = dist < 45.0 ? 3.0 : (dist < 160.0 ? 2.0 : 1.0);
            float brightness = fade * clamp(0.25 + nearness * 1.1, 0.0, 1.0);
            float halfSize = size * 0.5;
            float2 snapped = floor(p1 / ps) * ps + (fmod(size, 2.0) > 0.5 ? 0.5 * ps : 0.0);
            p1 = snapped;
            p0 = snapped;
            if (warp > 0.02 && hasPrev) {
                p0 = p1 + (projectedPrev - p1) * warp * 0.5;
            }
            o.sigma = halfSize;
            o.coreColor = float3(brightness);
            ext = halfSize + 1.0;
        } else {
            if (hasPrev) {
                p0 = p1 + (projectedPrev - p1) * u.params.w;
            }

            float t = u.camDelta.w;
            float twinkleRate = 0.7 + fract(phase * 7.13) * 2.3;
            float twinkle = 1.0 + 0.22 * sin(t * twinkleRate + phase * 6.2831853)
                                * sin(t * twinkleRate * 0.37 + phase * 17.0);

            float energy = u.params.y * u.region.w * s.posLum.w / max(dist * dist, 1.0);
            energy = min(energy, 60.0) * fade * twinkle;

            // Keep faint stars about one device pixel wide on any display.
            float sigmaMin = max(0.3, 0.6 / ps);
            float sigma = clamp(sigmaMin + 0.45 * sqrt(energy), sigmaMin, 3.2);
            float lenPts = length(p1 - p0) / ps;
            // Spread a streak's light along its length so motion doesn't add energy.
            // In hyperspace streaks keep more of their light so the tunnel reads.
            float spread = (sigma * 2.5) / (sigma * 2.5 + lenPts);
            spread = mix(spread, sqrt(spread), warp);
            float peak = energy / (sigma * sigma * 1.6) * spread * (1.0 + warp * 1.5);
            // Soft shoulder so brilliant stars keep a rounded hot core instead of clipping flat.
            peak = 1.6 * (1.0 - exp(-peak / 1.6));
            if (peak < 0.0025) { return o; }

            float3 color = clamp(s.colorPhase.rgb * u.region.rgb, 0.0, 1.0);
            // Blue shift in hyperspace.
            color = mix(color, float3(0.62, 0.78, 1.0), warp * 0.6);
            float haloAmount = 0.3 * smoothstep(0.5, 14.0, energy);
            float haloRadius = sigma * 2.0 + 2.0;

            o.sigma = sigma;
            o.haloRadius = haloRadius;
            o.coreColor = mix(color, float3(1.0), 0.45) * peak;
            o.haloColor = color * haloAmount * spread;
            ext = max(sigma * 3.2, haloAmount > 0.001 ? haloRadius * 5.0 : 0.0) + 0.5;
        }

        // Build a quad around the segment p0 -> p1 (a point when they coincide).
        float2 d = p1 - p0;
        float lenPx = length(d);
        float2 dir = lenPx > 1e-3 ? d / lenPx : float2(1.0, 0.0);
        float2 perp = float2(-dir.y, dir.x);
        float extPx = ext * ps;
        float cx = (vid & 1) ? 1.0 : -1.0;
        float cy = (vid & 2) ? 1.0 : -1.0;
        float alongPx = cx * (lenPx * 0.5 + extPx);
        float acrossPx = cy * extPx;
        float2 pos = (p0 + p1) * 0.5 + dir * alongPx + perp * acrossPx;

        o.position = float4(pos / (u.viewport.xy * 0.5), 0.0, 1.0);
        o.local = float2(alongPx, acrossPx) / ps;
        o.halfLen = lenPx * 0.5 / ps;
        return o;
    }

    fragment float4 starFragment(StarOut in [[stage_in]]) {
        float along = max(abs(in.local.x) - in.halfLen, 0.0);
        if (in.style > 0.5) {
            if (max(along, abs(in.local.y)) > in.sigma) { discard_fragment(); }
            return float4(in.coreColor, 1.0);
        }
        float r2 = along * along + in.local.y * in.local.y;
        float core = exp(-r2 / (2.0 * in.sigma * in.sigma));
        float halo = exp(-sqrt(r2) / in.haloRadius);
        // Streaks are brightest at the star's current position (+x) and fade toward the tail.
        float taper = in.halfLen > 0.01
            ? mix(0.15, 1.35, smoothstep(-in.halfLen, in.halfLen, in.local.x))
            : 1.0;
        return float4((in.coreColor * core + in.haloColor * halo) * taper, 1.0);
    }

    // Full-screen light: the glow gathering ahead during a warp, and the arrival flash.
    struct OverlayUniforms {
        float4 flash;       // rgb, premultiplied by intensity
        float4 glow;        // rgb, premultiplied by intensity
        float4 glowCenter;  // xy pixels (top-left origin), z radius (px), w 1 if the glow is in view
    };

    struct OverlayOut {
        float4 position [[position]];
    };

    vertex OverlayOut overlayVertex(uint vid [[vertex_id]]) {
        float2 corner = float2((vid << 1) & 2, vid & 2);
        OverlayOut o;
        o.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    fragment float4 overlayFragment(OverlayOut in [[stage_in]],
                                    constant OverlayUniforms& u [[buffer(0)]]) {
        float2 d = in.position.xy - u.glowCenter.xy;
        float r = length(d) / u.glowCenter.z;
        float3 glow = u.glow.rgb * u.glowCenter.w * (exp(-r * r * 2.5) * 0.5 + exp(-r * 6.0) * 1.2);
        // The arrival flash bursts from the point ahead and falls off toward the edges.
        float3 flash = u.flash.rgb * (exp(-r * r) + exp(-r * 2.5) * 0.4);
        return float4(glow + flash, 1.0);
    }
    """
}
