/// Metal shader source, compiled at runtime with `MTLDevice.makeLibrary(source:)`.
///
/// Keeping the shaders as source means the project builds without Xcode's
/// optional Metal Toolchain download. Struct layouts here must match
/// `StarVertex`, `CatalogVertex`, `StarUniforms`, `OverlayUniforms` and
/// `CloseStarUniforms` in Swift.
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Star {
        float4 posLum;      // xyz position in box, w luminosity
        float4 colorPhase;  // rgb linear color, w phase
    };

    struct CatalogStar {
        float4 positionHigh;  // xyz, w flux
        float4 positionLow;   // xyz
        float4 colorPhase;    // rgb linear color, w phase
    };

    struct Uniforms {
        float4x4 viewRot;       // world -> camera rotation now
        float4x4 viewRotPrev;   // world -> camera rotation at shutter open
        float4 camPos;          // xyz camera position in box, w box size
        float4 camDelta;        // xyz camera displacement over shutter, w time (s)
        float4 viewport;        // x,y drawable size (px), z focal length (px), w px per point
        float4 params;          // x style (0 cinematic, 1 classic), y exposure, z fade start, w streak gain
        float4 region;          // rgb tint, w brightness
        float4 effects;         // x warp 0...1, y density 0...1, z real sky 0...1, w catalog exposure
        float4 camHigh;         // xyz absolute camera position (high part), w hidden catalog star A
        float4 camLow;          // xyz absolute camera position (low part), w hidden catalog star B
        float4 hiddenWeight;    // x how much star A is drawn as a disc instead (0...1), y the same for B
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

    // What the shared shading needs to know about one star.
    struct StarInput {
        float3 rel;             // star relative to camera, world units
        float dist;
        float energy;           // brightness before twinkle and fade
        float3 color;
        float phase;
        float fade;
        float classicSize;      // 1, 2 or 3 points
        float classicBrightness;
    };

    constant float kNear = 0.05;

    static StarOut culled(constant Uniforms& u) {
        StarOut o;
        o.position = float4(4.0, 4.0, 0.0, 1.0);   // off screen
        o.local = float2(0.0);
        o.halfLen = 0.0;
        o.sigma = 1.0;
        o.haloRadius = 1.0;
        o.coreColor = float3(0.0);
        o.haloColor = float3(0.0);
        o.style = u.params.x;
        return o;
    }

    // Camera space (looking down -z) to pixels from the drawable center, y up.
    static bool projectToPixels(float3 v, constant Uniforms& u, float nearLimit, thread float2& px) {
        if (v.z > -nearLimit) { return false; }
        px = v.xy * (u.viewport.z / -v.z);
        return true;
    }

    static StarOut shadeStar(uint vid, StarInput s, constant Uniforms& u) {
        StarOut o = culled(u);
        float3 v = (u.viewRot * float4(s.rel, 0.0)).xyz;
        // Very close stars (in the catalog) need a near limit that scales with distance.
        float nearLimit = min(kNear, s.dist * 0.01);
        float2 p1;
        if (!projectToPixels(v, u, nearLimit, p1)) { return o; }

        float ps = u.viewport.w;
        float warp = u.effects.x;
        bool classic = u.params.x > 0.5;
        float2 p0 = p1;
        float3 vPrev = (u.viewRotPrev * float4(s.rel + u.camDelta.xyz, 0.0)).xyz;
        float2 projectedPrev;
        // Stars almost beside the camera project to huge distances; skip their streaks.
        bool hasPrev = vPrev.z < -max(nearLimit, s.dist * 0.02) && projectToPixels(vPrev, u, nearLimit, projectedPrev);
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
            if (s.classicBrightness < 0.03) { return o; }
            float size = s.classicSize;
            float halfSize = size * 0.5;
            float2 snapped = floor(p1 / ps) * ps + (fmod(size, 2.0) > 0.5 ? 0.5 * ps : 0.0);
            p1 = snapped;
            p0 = snapped;
            if (warp > 0.02 && hasPrev) {
                p0 = p1 + (projectedPrev - p1) * warp * 0.5;
            }
            o.sigma = halfSize;
            o.coreColor = float3(s.classicBrightness);
            ext = halfSize + 1.0;
        } else {
            if (hasPrev) {
                p0 = p1 + (projectedPrev - p1) * u.params.w;
            }

            float t = u.camDelta.w;
            float phase = s.phase;
            float twinkleRate = 0.7 + fract(phase * 7.13) * 2.3;
            float twinkle = 1.0 + 0.22 * sin(t * twinkleRate + phase * 6.2831853)
                                * sin(t * twinkleRate * 0.37 + phase * 17.0);
            float energy = min(s.energy, 60.0) * s.fade * twinkle;

            // Keep faint stars about one device pixel wide on any display.
            float sigmaMin = max(0.3, 0.6 / ps);
            float sigma = clamp(sigmaMin + 0.45 * sqrt(energy), sigmaMin, 3.2);
            float lenPts = length(p1 - p0) / ps;
            // Spread a streak's light along its length so fast motion doesn't add
            // energy. Short streaks (a gentle turn, the ship setting off) keep their
            // full brightness: the eye follows a moving star and expects it to stay
            // as bright, so dimming it reads as a flicker. In hyperspace streaks
            // keep more of their light so the tunnel reads.
            // Longer streaks dim only gently (the cube root of a full spread),
            // so stars don't fade as the ship picks up speed; the taper below
            // keeps a long streak from reading as a solid bar.
            float allowance = max(sigma * 3.0, 4.0);
            float spread = pow((sigma * 2.5) / (sigma * 2.5 + max(lenPts - allowance, 0.0)), 0.33);
            spread = mix(spread, sqrt(spread), warp);
            float peak = energy / (sigma * sigma * 1.6) * spread * (1.0 + warp * 1.5);
            // Soft shoulder so brilliant stars keep a rounded hot core instead of clipping flat.
            peak = 1.6 * (1.0 - exp(-peak / 1.6));
            if (peak < 0.0025) { return o; }

            float3 color = s.color;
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

    // Procedural stars in a box that repeats in every direction.
    vertex StarOut starVertex(uint vid [[vertex_id]],
                              uint iid [[instance_id]],
                              constant Star* stars [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]]) {
        Star star = stars[iid];
        float phase = star.colorPhase.w;
        // Sparse regions draw only part of the field.
        if (fract(phase * 97.31 + 0.137) > u.effects.y) { return culled(u); }

        float box = u.camPos.w;
        float halfBox = box * 0.5;
        float3 rel = star.posLum.xyz - u.camPos.xyz;
        rel -= box * floor(rel / box + 0.5);
        float dist = length(rel);
        // Fade stars in from the distance so the repeating box never pops.
        float fade = 1.0 - smoothstep(halfBox * u.params.z, halfBox * 0.97, dist);
        if (fade <= 0.0) { return culled(u); }

        StarInput s;
        s.rel = rel;
        s.dist = dist;
        s.energy = u.params.y * u.region.w * star.posLum.w / max(dist * dist, 1.0);
        s.color = clamp(star.colorPhase.rgb * u.region.rgb, 0.0, 1.0);
        s.phase = phase;
        s.fade = fade;
        s.classicSize = dist < 45.0 ? 3.0 : (dist < 160.0 ? 2.0 : 1.0);
        s.classicBrightness = fade * clamp(0.25 + (1.0 - dist / halfBox) * 1.1, 0.0, 1.0)
                            * min(u.region.w * 2.0, 1.0);
        return shadeStar(vid, s, u);
    }

    // Real stars from the catalog, at absolute positions.
    vertex StarOut catalogVertex(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 constant CatalogStar* stars [[buffer(0)]],
                                 constant Uniforms& u [[buffer(1)]]) {
        float visibility = u.effects.z;
        if (visibility <= 0.0) { return culled(u); }
        // Stars drawn as discs by the close-star pass fade out here as their
        // discs fade in, so the change from point to disc is seamless.
        float index = float(iid);
        float pointWeight = 1.0;
        if (index == u.camHigh.w) { pointWeight = 1.0 - u.hiddenWeight.x; }
        if (index == u.camLow.w) { pointWeight = 1.0 - u.hiddenWeight.y; }
        if (pointWeight <= 0.001) { return culled(u); }

        CatalogStar star = stars[iid];
        float3 rel = (star.positionHigh.xyz - u.camHigh.xyz) + (star.positionLow.xyz - u.camLow.xyz);
        float dist = length(rel);
        float energy = u.effects.w * visibility * star.positionHigh.w / max(dist * dist, 1e-20);
        if (energy < 0.004) { return culled(u); }
        energy = min(energy, 60.0) * pointWeight;

        StarInput s;
        s.rel = rel;
        s.dist = dist;
        s.energy = energy;
        s.color = star.colorPhase.rgb;
        s.phase = star.colorPhase.w;
        s.fade = 1.0;
        s.classicSize = energy > 8.0 ? 3.0 : (energy > 1.2 ? 2.0 : 1.0);
        s.classicBrightness = clamp(sqrt(energy) * 1.2, 0.0, 1.0);
        return shadeStar(vid, s, u);
    }

    fragment float4 starFragment(StarOut in [[stage_in]]) {
        float along = max(abs(in.local.x) - in.halfLen, 0.0);
        if (in.style > 0.5) {
            if (max(along, abs(in.local.y)) > in.sigma) { discard_fragment(); }
            return float4(in.coreColor, 1.0);
        }
        float r2 = along * along + in.local.y * in.local.y;
        float core = exp(-r2 / (2.0 * in.sigma * in.sigma));
        // The quad extends five halo radii; shift the falloff so it reaches zero
        // there instead of leaving a faint rectangular edge.
        float halo = max(exp(-sqrt(r2) / in.haloRadius) - 0.0067, 0.0);
        // Streaks are brightest at the star's current position (+x) and fade toward
        // the tail. Short streaks get little taper, so a star barely moving stays round.
        float along01 = smoothstep(-in.halfLen - in.sigma, in.halfLen + in.sigma, in.local.x);
        float taper = mix(1.0, mix(0.15, 1.35, along01), clamp(in.halfLen / (in.sigma * 3.0), 0.0, 1.0));
        return float4((in.coreColor * core + in.haloColor * halo) * taper, 1.0);
    }

    // Full-screen passes share this vertex shader (one oversized triangle).
    struct ScreenOut {
        float4 position [[position]];
    };

    vertex ScreenOut screenVertex(uint vid [[vertex_id]]) {
        float2 corner = float2((vid << 1) & 2, vid & 2);
        ScreenOut o;
        o.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    // A star close enough to show a disc: limb-darkened surface, corona and glare.
    // Output alpha is the disc's coverage, so the disc hides the stars behind it.
    struct CloseStarUniforms {
        float4 center;      // xy pixels (top-left origin), z disc radius (px), w glare
        float4 color;       // rgb linear, w corona strength
        float4 viewport;    // x,y drawable size, z minimum corona scale (px), w how much of the disc to draw
    };

    fragment float4 closeStarFragment(ScreenOut in [[stage_in]],
                                      constant CloseStarUniforms& u [[buffer(0)]]) {
        float d = length(in.position.xy - u.center.xy);
        float radius = max(u.center.z, 0.5);
        float r = d / radius;
        float coverage = clamp(radius - d + 0.5, 0.0, 1.0);
        float mu = sqrt(max(1.0 - r * r, 0.0));
        // Limb darkening: the edge of the disc is dimmer and redder than the center.
        float limb = 0.3 + 0.7 * pow(mu, 0.6);
        float3 surface = mix(u.color.rgb * float3(1.0, 0.85, 0.7), mix(u.color.rgb, float3(1.0), 0.45), mu) * limb * 1.05;
        // Corona measured in disc radii, but never thinner than a few pixels so a
        // small disc still glows like the point star it replaces.
        float outside = max(d - radius, 0.0) / max(radius, u.viewport.z);
        float corona = (exp(-outside * 3.0) * 0.55 + exp(-outside * 0.6) * 0.12) * u.color.w;
        // Mostly a glow close around the star; only a faint veil reaches across
        // the view, so the sky doesn't visibly darken when the star is left behind.
        float glare = u.center.w * (exp(-d / (u.viewport.y * 0.08)) * 0.6 + exp(-d / (u.viewport.y * 0.3)) * 0.05);
        float3 light = u.color.rgb * (corona + glare) * (1.0 - coverage);
        // Cross-faded with the point-star version of the same star while small.
        return float4(surface * coverage + light, coverage) * u.viewport.w;
    }

    // Full-screen light: the glow gathering ahead during a warp, and the arrival flash.
    struct OverlayUniforms {
        float4 flash;       // rgb, premultiplied by intensity
        float4 glow;        // rgb, premultiplied by intensity
        float4 glowCenter;  // xy pixels (top-left origin), z radius (px), w 1 if the glow is in view
    };

    fragment float4 overlayFragment(ScreenOut in [[stage_in]],
                                    constant OverlayUniforms& u [[buffer(0)]]) {
        float2 d = in.position.xy - u.glowCenter.xy;
        float r = length(d) / u.glowCenter.z;
        float3 glow = u.glow.rgb * u.glowCenter.w * (exp(-r * r * 2.5) * 0.5 + exp(-r * 6.0) * 1.2);
        // The arrival flash bursts from the point ahead and falls off toward the edges.
        float3 flash = u.flash.rgb * (exp(-r * r) + exp(-r * 2.5) * 0.4);
        return float4(glow + flash, 1.0);
    }

    // MARK: Noise

    // Integer hash (PCG), 0...1.
    static float hash01(uint n) {
        uint state = n * 747796405u + 2891336453u;
        uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
        word = (word >> 22u) ^ word;
        return float(word) * (1.0 / 4294967296.0);
    }

    static float3 latticeGradient(int3 c, uint seed) {
        uint h = uint(c.x) * 73856093u ^ uint(c.y) * 19349663u ^ uint(c.z) * 83492791u ^ seed * 2654435761u;
        float z = hash01(h) * 2.0 - 1.0;
        float a = hash01(h ^ 0x9e3779b9u) * 6.2831853;
        float r = sqrt(max(1.0 - z * z, 0.0));
        return float3(r * cos(a), r * sin(a), z);
    }

    // Gradient noise that repeats every `period` cells, about -1...1.
    static float tilingNoise(float3 p, int period, uint seed) {
        float3 i = floor(p);
        float3 f = p - i;
        float3 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        int3 base = int3(i);
        float corners[8];
        for (int k = 0; k < 8; k++) {
            int3 o = int3(k & 1, (k >> 1) & 1, (k >> 2) & 1);
            int3 c = (base + o) % period;
            c = select(c, c + period, c < 0);
            corners[k] = dot(latticeGradient(c, seed), f - float3(o));
        }
        float x0 = mix(mix(corners[0], corners[1], w.x), mix(corners[2], corners[3], w.x), w.y);
        float x1 = mix(mix(corners[4], corners[5], w.x), mix(corners[6], corners[7], w.x), w.y);
        return mix(x0, x1, w.z) * 1.15;
    }

    // Fills a 3D texture with four independent channels of tiling noise
    // (8 cells across the texture), stored as 0...1.
    kernel void makeNoise(texture3d<float, access::write> out [[texture(0)]],
                          uint3 gid [[thread_position_in_grid]]) {
        uint size = out.get_width();
        if (any(gid >= uint3(size))) { return; }
        float3 p = (float3(gid) + 0.5) / float(size) * 8.0;
        float4 n = float4(tilingNoise(p, 8, 1u), tilingNoise(p, 8, 2u),
                          tilingNoise(p, 8, 3u), tilingNoise(p, 8, 4u));
        out.write(clamp(n * 0.5 + 0.5, 0.0, 1.0), gid);
    }

    // MARK: Nebulae

    struct NebulaUniforms {
        float4x4 cameraToLocal; // camera space -> nebula axes
        float4 origin;          // xyz camera position in nebula units (radius = 1), w time
        float4 viewport;        // x,y target size (px), z focal length (px)
        float4 inner;           // rgb core emission, w brightness
        float4 outer;           // rgb edge emission, w dust
        float4 stretch;         // xyz 1 / ellipsoid semi-axes
        float4 noiseOffset;     // xyz offset into the noise, w noise tiles per nebula radius
    };

    // Ray-marched in a reduced-size texture. Output is premultiplied:
    // rgb emitted light, alpha how much of the light behind is absorbed.
    fragment float4 nebulaFragment(ScreenOut in [[stage_in]],
                                   constant NebulaUniforms& u [[buffer(0)]],
                                   texture3d<float> noise [[texture(0)]]) {
        constexpr sampler s(address::repeat, filter::linear);
        float2 px = in.position.xy - u.viewport.xy * 0.5;
        float3 dirCam = normalize(float3(px.x, -px.y, -u.viewport.z));
        float3 d = normalize((u.cameraToLocal * float4(dirCam, 0.0)).xyz);
        float3 o = u.origin.xyz;

        // Intersect the unit bounding sphere.
        float b = dot(o, d);
        float c = dot(o, o) - 1.0;
        float h = b * b - c;
        if (h <= 0.0) { return float4(0.0); }
        h = sqrt(h);
        float t0 = max(-b - h, 0.0);
        float t1 = -b + h;
        if (t1 <= 0.0) { return float4(0.0); }

        const int steps = 36;
        float dt = (t1 - t0) / float(steps);
        // A fixed per-pixel offset hides the step pattern.
        float jitter = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
        float t = t0 + dt * jitter;

        float3 light = float3(0.0);
        float transmit = 1.0;
        float drift = u.origin.w * 0.003;
        for (int i = 0; i < steps; i++, t += dt) {
            float3 p = o + d * t;
            float r = length(p * u.stretch.xyz);
            // The broad shape needs only the first octave; skip empty space early.
            float3 q = p * u.noiseOffset.w + u.noiseOffset.xyz + drift;
            float4 n = noise.sample(s, q);
            float edge = 1.0 - r + (n.x - 0.5) * 1.3;
            if (edge < -0.12) { continue; }
            n = n * 0.5
              + noise.sample(s, q * 2.03 + 0.31) * 0.25
              + noise.sample(s, q * 4.07 + 0.77) * 0.125
              + noise.sample(s, q * 8.13 + 0.13) * 0.0625;
            n /= 0.9375;
            edge = 1.0 - r + (n.x - 0.5) * 1.3;
            float shape = smoothstep(0.0, 0.3, edge);
            if (shape <= 0.0) { continue; }

            // Ridges in the noise give wisps and filaments rather than blobs.
            // Filaments where the noise crosses its midpoint, plus brighter clumps.
            float ridge = clamp(1.0 - abs(n.y - 0.5) * 7.0, 0.0, 1.0);
            float clump = smoothstep(0.56, 0.75, n.z);
            float gas = shape * (0.02 + ridge * ridge * 1.6 + clump * 0.6);
            float dust = shape * smoothstep(0.52, 0.66, n.w) * u.outer.w;
            // Hot young stars near the core light the gas from within.
            float lit = 0.3 + 2.2 * exp(-r * r * 4.0);
            float3 color = mix(u.inner.rgb, u.outer.rgb, smoothstep(0.2, 0.8, r + (n.z - 0.5) * 1.1));

            // Gas right around the ship would wash out the view; fade it so
            // the structure farther off shows.
            float nearby = smoothstep(0.03, 0.35, t);
            light += transmit * color * gas * lit * nearby * dt;
            transmit *= exp(-(gas * 0.3 + dust * 8.0) * dt);
            if (transmit < 0.02) { break; }
        }
        return float4(light * u.inner.w, 1.0 - transmit);
    }

    // Lays the nebula texture over the stars, with dither against banding.
    fragment float4 nebulaCompositeFragment(ScreenOut in [[stage_in]],
                                            constant float4& viewport [[buffer(0)]],
                                            texture2d<float> nebula [[texture(0)]]) {
        constexpr sampler s(address::clamp_to_edge, filter::linear);
        float4 c = nebula.sample(s, in.position.xy / viewport.xy);
        // Dither by half an 8-bit step in display (sRGB) terms.
        float noise = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715)))) - 0.5;
        float3 encoded = pow(max(c.rgb, 0.0), 1.0 / 2.2) + noise / 255.0;
        c.rgb = pow(max(encoded, 0.0), 2.2);
        return c;
    }

    // MARK: Comets

    struct CometUniforms {
        float4x4 viewRot;   // world -> camera
        float4 head;        // xyz relative to camera, w tail length
        float4 antisun;     // xyz unit, w brightness
        float4 lag;         // xyz unit, w seed (a whole number below 65536)
        float4 viewport;    // x,y size (px), z focal (px), w px per point
        float4 layer;       // x 0 = full-size pass, 1 = reduced-size pass
    };

    struct CometOut {
        float4 position [[position]];
        float2 local;       // in sprite radii
        float3 color;
    };

    constant uint kCometGas = 700;

    static float gaussian(float a, float b) {
        return sqrt(-2.0 * log(max(a, 1e-6))) * cos(6.2831853 * b);
    }

    // Instance 0 is the nucleus, 1 the coma, then the gas tail, then the dust tail.
    vertex CometOut cometVertex(uint vid [[vertex_id]],
                                uint iid [[instance_id]],
                                constant CometUniforms& u [[buffer(1)]]) {
        CometOut o;
        o.position = float4(4.0, 4.0, 0.0, 1.0);
        o.local = float2(0.0);
        o.color = float3(0.0);

        uint seed = uint(u.lag.w);
        uint key = iid * 7u + seed * 131u;
        float r1 = hash01(key), r2 = hash01(key + 1u), r3 = hash01(key + 2u);
        float r4 = hash01(key + 3u), r5 = hash01(key + 4u);
        float3 a = u.antisun.xyz;
        float3 lag = u.lag.xyz;
        float3 side = cross(a, lag);
        float L = u.head.w;

        float3 offset;      // in tail lengths
        float size;         // sprite radius, tail lengths
        float3 color;
        float intensity;
        float minPx = 0.8 * u.viewport.w;
        if (iid == 0) {
            offset = float3(0.0);
            size = 0.0;
            color = float3(1.0, 0.98, 0.9);
            intensity = 1.6;
            minPx = 1.3 * u.viewport.w;
        } else if (iid == 1) {
            offset = a * 0.01;
            size = 0.05;
            color = float3(0.7, 1.0, 0.85);
            intensity = 0.16;
        } else if (iid < 2 + kCometGas) {
            // Gas tail: straight, narrow, in a few fine streamers.
            float t = pow(r1, 1.4);
            float streamer = floor(r2 * 5.0) - 2.0;
            float spread = 0.004 + 0.03 * t;
            offset = a * t + (lag * streamer * 0.012 * t)
                   + (lag * gaussian(r3, r4) + side * gaussian(r4, r5)) * spread * 0.5;
            size = 0.006 + 0.018 * t;
            color = float3(0.25, 0.5, 1.0);
            intensity = 0.1 * pow(1.0 - t, 1.1) * (0.6 + r5 * 0.8);
        } else {
            // Dust tail: shorter, broader, curving away from the comet's path.
            float t = pow(r1, 0.85);
            float along = t * 0.72;
            offset = a * along + lag * (along * along * 0.55)
                   - lag * along * 0.3 * r2 * r2
                   + side * along * 0.035 * gaussian(r3, r4);
            size = 0.01 + 0.035 * t;
            color = float3(1.0, 0.86, 0.66);
            intensity = 0.016 * pow(1.0 - t, 2.0) * (0.4 + r5 * 1.2) * (1.4 - r2);
        }
        intensity *= u.antisun.w;

        float3 rel = u.head.xyz + offset * L;
        float3 v = (u.viewRot * float4(rel, 0.0)).xyz;
        float depth = -v.z;
        if (depth < L * 0.004) { return o; }
        // Fade puffs the ship passes through so they don't fill the screen.
        intensity *= smoothstep(L * 0.01, L * 0.08, depth);

        float focal = u.viewport.z;
        float2 center = v.xy * (focal / depth);
        float radiusPx = size * L * focal / depth;
        if (radiusPx < minPx) {
            // Too small to resolve: keep its total light but draw it a pixel wide.
            intensity *= iid == 0 ? 1.0 : (radiusPx * radiusPx) / (minPx * minPx);
            radiusPx = minPx;
        }
        // Puffs passing right by the ship would be huge, faint and costly; fade them out.
        intensity *= iid <= 1 ? 1.0 : 1.0 - smoothstep(u.viewport.y * 0.03, u.viewport.y * 0.1, radiusPx);
        radiusPx = min(radiusPx, u.viewport.y * 0.6);
        // Big soft puffs go to the reduced-size layer, which is far cheaper to
        // fill; small sharp ones stay at full size. Each blends between the two.
        float soft = iid <= 1 ? 0.0 : smoothstep(5.0 * u.viewport.w, 12.0 * u.viewport.w, radiusPx);
        intensity *= u.layer.x > 0.5 ? soft : 1.0 - soft;
        if (intensity < 0.0004) { return o; }

        float extent = 2.2;
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0) * extent;
        float2 pos = center + corner * radiusPx;
        o.position = float4(pos / (u.viewport.xy * 0.5), 0.0, 1.0);
        o.local = corner;
        o.color = color * intensity;
        return o;
    }

    // MARK: Planets

    struct PlanetUniforms {
        float4x4 cameraToLocal; // camera space -> planet axes (pole along z)
        float4 origin;          // xyz camera position in planet radii, w time
        float4 viewport;        // x,y size (px), z focal (px)
        float4 light;           // xyz unit toward the star (planet axes)
        float4 lightColor;      // rgb, w ring inner radius
        float4 bandA;           // rgb, w ring outer radius
        float4 bandB;           // rgb, w ring opacity (0 = no rings)
        float4 highlight;       // rgb, w seed
        float4 ringColor;       // rgb, w band count
    };

    // Ring density at radius r (planet radii): broad rings of different
    // brightness with fine, soft ringlets, a main gap, and soft edges.
    static float ringDensity(float r, constant PlanetUniforms& u, texture3d<float> noise, sampler s) {
        float inner = u.lightColor.w, outer = u.bandA.w;
        float x = (r - inner) / (outer - inner);
        if (x <= 0.0 || x >= 1.0) { return 0.0; }
        float seed = u.highlight.w;
        // Sample the noise along a slanted line so its lattice doesn't show as even grooves.
        float3 line = float3(x, x * 0.37 + seed, x * 0.61 + seed * 0.5);
        float broad = noise.sample(s, line * 0.8).x;
        float mid = noise.sample(s, line * 2.3 + 0.4).y;
        float fine = noise.sample(s, line * 7.7 + 0.8).z;
        float d = 0.3 + 1.0 * smoothstep(0.38, 0.62, broad);
        d *= 0.75 + 0.5 * (mid - 0.5) + 0.25 * (fine - 0.5);
        d *= smoothstep(0.0, 0.08, x) * smoothstep(1.0, 0.88, x);
        float gap = exp(-pow((x - 0.66) / 0.022, 2.0));
        return clamp(d * (1.0 - 0.92 * gap), 0.0, 1.0);
    }

    fragment float4 planetFragment(ScreenOut in [[stage_in]],
                                   constant PlanetUniforms& u [[buffer(0)]],
                                   texture3d<float> noise [[texture(0)]]) {
        constexpr sampler s(address::repeat, filter::linear);
        float2 px = in.position.xy - u.viewport.xy * 0.5;
        float3 dirCam = normalize(float3(px.x, -px.y, -u.viewport.z));
        float3 d = normalize((u.cameraToLocal * float4(dirCam, 0.0)).xyz);
        float3 o = u.origin.xyz;
        float3 L = u.light.xyz;
        float3 sun = u.lightColor.rgb;

        // The planet: a unit sphere, antialiased by how close the ray passes.
        float b = dot(o, d);
        float closest = sqrt(max(dot(o, o) - b * b, 0.0));
        float coverage = b < 0.0 ? clamp((1.0 - closest) / max(fwidth(closest), 1e-6) + 0.5, 0.0, 1.0) : 0.0;
        float h2 = b * b - (dot(o, o) - 1.0);
        float tPlanet = h2 > 0.0 ? -b - sqrt(h2) : -b;
        float4 planet = float4(0.0);
        if (coverage > 0.0) {
            float3 n = normalize(o + d * max(tPlanet, 0.0));
            // Cloud bands, warped by turbulence, drifting slowly in longitude.
            float lon = atan2(n.y, n.x) + u.origin.w * 0.01;
            float rxy = sqrt(max(1.0 - n.z * n.z, 0.0));
            float3 q = float3(cos(lon) * rxy, sin(lon) * rxy, n.z) * 1.4 + u.highlight.w;
            // Turbulence stretched along longitude, so it shears the bands into
            // wisps rather than blobs.
            float3 qs = float3(q.x, q.y, q.z * 4.0);
            float4 t = noise.sample(s, qs * 1.2) * 0.6 + noise.sample(s, qs * 3.1 + 0.3) * 0.3
                     + noise.sample(s, qs * 7.3 + 0.7) * 0.1;
            float lat = n.z + (t.x - 0.5) * 0.06;
            // Band strength and color vary from band to band.
            float bandIndex = floor(lat * u.ringColor.w + 0.5);
            float bandVar = noise.sample(s, float3(bandIndex * 0.37 + u.highlight.w, 0.5, 0.5)).y;
            float band = 0.5 + 0.5 * sin(lat * u.ringColor.w * 3.14159);
            float3 color = mix(u.bandB.rgb, u.bandA.rgb, smoothstep(0.25, 0.75, band));
            color = mix(color, u.highlight.rgb, smoothstep(0.55, 0.8, bandVar) * smoothstep(0.6, 1.0, band) * 0.8);
            color *= 0.88 + 0.24 * (t.w - 0.5) * 2.0 * 0.5 + 0.12 * (bandVar - 0.5);

            float ndl = dot(n, L);
            float lit = max(ndl, 0.0) * 0.92 + smoothstep(-0.12, 0.12, ndl) * 0.08;
            float mu = max(dot(n, -d), 0.0);
            lit *= 0.6 + 0.4 * pow(mu, 0.35);
            // The rings' shadow on the clouds.
            if (u.bandB.w > 0.0 && abs(L.z) > 1e-4) {
                float tr = -n.z / L.z;
                if (tr > 0.0) {
                    float3 hit = n + L * tr;
                    lit *= 1.0 - ringDensity(length(hit.xy), u, noise, s) * u.bandB.w * 0.85;
                }
            }
            float rim = pow(1.0 - mu, 4.0) * smoothstep(-0.25, 0.35, ndl);
            float3 shade = color * sun * lit * 1.05 + mix(color, float3(0.6, 0.8, 1.0), 0.5) * sun * rim * 0.35
                         + color * 0.006;
            planet = float4(shade * coverage, coverage);
        }

        // The rings, in the planet's equatorial plane.
        float4 ring = float4(0.0);
        float tRing = -1.0;
        if (u.bandB.w > 0.0 && abs(d.z) > 1e-6) {
            float t = -o.z / d.z;
            if (t > 0.0) {
                float3 p = o + d * t;
                float density = ringDensity(length(p.xy), u, noise, s) * u.bandB.w;
                if (density > 0.001) {
                    tRing = t;
                    // Lit face toward the star; the far face glows faintly through.
                    bool litFace = (o.z > 0.0) == (L.z > 0.0);
                    float light = (litFace ? 1.0 : 0.45) * (0.25 + 0.75 * sqrt(abs(L.z)));
                    // The planet's shadow across the rings, with a soft edge.
                    float bb = dot(p, L);
                    if (bb < 0.0) {
                        float miss = sqrt(max(dot(p, p) - bb * bb, 0.0));
                        light *= mix(0.05, 1.0, smoothstep(0.96, 1.04, miss));
                    }
                    float3 c = u.ringColor.rgb * sun * light * 0.95;
                    ring = float4(c * density, density);
                }
            }
        }

        // Front to back.
        bool ringInFront = tRing > 0.0 && (coverage <= 0.0 || tRing < tPlanet);
        float4 front = ringInFront ? ring : planet;
        float4 back = ringInFront ? planet : (tRing > 0.0 && coverage < 1.0 ? ring : float4(0.0));
        if (!ringInFront && coverage >= 1.0) { back = float4(0.0); }
        return float4(front.rgb + back.rgb * (1.0 - front.a), front.a + back.a * (1.0 - front.a));
    }

    // MARK: Asteroids

    struct AsteroidUniforms {
        float4x4 viewRot;   // world -> camera
        float4 start;       // xyz field start relative to camera, w length
        float4 axis;        // xyz unit along the field, w radius
        float4 side;        // xyz unit across, w seed
        float4 light;       // xyz unit toward the light (world), w time
        float4 lightColor;  // rgb, w visibility
        float4 viewport;    // x,y size (px), z focal (px), w px per point
    };

    struct AsteroidOut {
        float4 position [[position]];
        float2 local;       // in rock radii
        float3 light;       // toward the light, camera space
        float3 spinAxis;
        float spin;
        float seed;
        float fade;
        float depth;
        float3 tint;
        float stretch;      // how elongated the rock is (1 = round)
    };

    vertex AsteroidOut asteroidVertex(uint vid [[vertex_id]],
                                      uint iid [[instance_id]],
                                      constant AsteroidUniforms& u [[buffer(1)]]) {
        AsteroidOut o;
        o.position = float4(4.0, 4.0, 0.0, 1.0);
        o.local = float2(0.0);
        o.light = float3(0.0, 0.0, 1.0);
        o.spinAxis = float3(0.0, 0.0, 1.0);
        o.spin = 0.0;
        o.seed = 0.0;
        o.fade = 0.0;
        o.depth = 1.0;
        o.tint = float3(1.0);
        o.stretch = 1.0;

        uint key = iid * 9u + uint(u.side.w * 1000.0) * 7919u;
        float h1 = hash01(key), h2 = hash01(key + 1u), h3 = hash01(key + 2u), h4 = hash01(key + 3u);
        float h5 = hash01(key + 4u), h6 = hash01(key + 5u), h7 = hash01(key + 6u), h8 = hash01(key + 7u);
        float3 up = cross(u.axis.xyz, u.side.xyz);
        float along = h1 * u.start.w;
        // Denser toward the middle of the band.
        float across = u.axis.w * pow(h2, 0.7);
        float angle = h3 * 6.2831853;
        float3 rel = u.start.xyz + u.axis.xyz * along + (u.side.xyz * cos(angle) + up * sin(angle)) * across;
        // Mostly small rocks, a few large ones.
        float radius = 0.35 * exp(pow(h4, 2.2) * 3.2);

        float3 v = (u.viewRot * float4(rel, 0.0)).xyz;
        float depth = -v.z;
        if (depth < radius * 1.3) { return o; }
        float fade = (1.0 - smoothstep(650.0, 1100.0, depth)) * u.lightColor.w;
        // Fade in along the ends of the field, too.
        fade *= smoothstep(0.0, 0.08, h1) * smoothstep(1.0, 0.92, h1);
        if (fade <= 0.002) { return o; }

        float focal = u.viewport.z;
        float2 center = v.xy * (focal / depth);
        float radiusPx = radius * focal / depth;
        float minPx = 0.9 * u.viewport.w;
        if (radiusPx < minPx) {
            fade *= (radiusPx * radiusPx) / (minPx * minPx);
            radiusPx = minPx;
        }
        if (fade <= 0.002) { return o; }
        radiusPx = min(radiusPx, u.viewport.y * 1.5);

        float extent = 1.4;
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0) * extent;
        o.position = float4((center + corner * radiusPx) / (u.viewport.xy * 0.5), 0.0, 1.0);
        o.local = corner;
        o.light = normalize((u.viewRot * float4(u.light.xyz, 0.0)).xyz);
        float z = h5 * 2.0 - 1.0, a = h6 * 6.2831853, r = sqrt(max(1.0 - z * z, 0.0));
        o.spinAxis = float3(r * cos(a), r * sin(a), z);
        o.spin = u.light.w * (0.15 + h7 * 0.6) + h8 * 6.28;
        o.seed = h7 * 37.0 + h8 * 11.0;
        o.fade = fade;
        o.depth = clamp(depth / 2000.0, 0.0, 1.0);
        o.tint = mix(float3(0.3, 0.28, 0.26), float3(0.42, 0.38, 0.33), h8) * mix(1.0, 0.7, h5) * u.lightColor.rgb;
        o.stretch = 1.0 + h6 * h6 * 0.9;
        return o;
    }

    struct AsteroidPixel {
        float4 color [[color(0)]];
        float depth [[depth(any)]];
    };

    static float3 rotateAbout(float3 v, float3 axis, float angle) {
        float c = cos(angle), s = sin(angle);
        return v * c + cross(axis, v) * s + axis * dot(axis, v) * (1.0 - c);
    }

    // A lumpy, tumbling rock drawn on a flat sprite: a noisy outline, and
    // normals bent by 3D noise that turns with the rock.
    fragment AsteroidPixel asteroidFragment(AsteroidOut in [[stage_in]],
                                            texture3d<float> noise [[texture(0)]]) {
        constexpr sampler s(address::repeat, filter::linear);
        // Elongated along a direction that turns as the rock tumbles.
        float turn = in.spin * 0.35 + in.seed;
        float2 axisDir = float2(cos(turn), sin(turn));
        float2 local = in.local;
        float along = dot(local, axisDir);
        float2 uv = (local - axisDir * along) + axisDir * (along / in.stretch);
        uv *= mix(1.0, 1.25, (in.stretch - 1.0) / 0.9);
        float rr = length(uv);
        float ang = atan2(uv.y, uv.x);
        float3 ring = float3(cos(ang + in.spin * 0.25), sin(ang + in.spin * 0.25), 0.0);
        float edge = 0.78 + 0.32 * noise.sample(s, ring * 0.3 + in.seed).x
                   + 0.14 * noise.sample(s, ring * 0.9 + in.seed * 1.7).y;
        float coverage = clamp((edge - rr) / max(fwidth(rr), 1e-4) + 0.5, 0.0, 1.0);
        if (coverage <= 0.0) { discard_fragment(); }

        float2 q = uv / edge;
        float3 n = normalize(float3(q, sqrt(max(1.0 - dot(q, q), 0.0))));
        float3 body = rotateAbout(n, in.spinAxis, in.spin);
        float4 bump = noise.sample(s, body * 0.8 + in.seed) - 0.5;
        float4 detail = noise.sample(s, body * 2.4 + in.seed * 2.0) - 0.5;
        float3 bent = normalize(n + bump.xyz * 0.55 + detail.xyz * 0.3);
        float ndl = dot(bent, in.light);
        // Hard light from one side, with a little fill so the dark side isn't void.
        float lit = max(ndl, 0.0) * 1.35 + 0.025;
        float3 albedo = in.tint * (0.8 + bump.w * 0.6 + detail.w * 0.3);

        AsteroidPixel out;
        float a = coverage * in.fade;
        out.color = float4(albedo * lit * a, a);
        out.depth = in.depth;
        return out;
    }

    // MARK: Black holes

    struct LensUniforms {
        float4 hole;        // xyz unit direction to the hole (camera space), w shadow angular radius
        float4 lens;        // x Einstein angle squared, y focal (px), z photon ring strength
        float4 viewport;    // x,y screen size (px), z,w size of the scene texture (with margins)
    };

    // Bends each line of sight around the hole (the point-mass lens equation),
    // samples the scene where that light really came from, and lays the
    // ray-traced disk on top. Inside the shadow nothing comes back.
    fragment float4 lensFragment(ScreenOut in [[stage_in]],
                                 constant LensUniforms& u [[buffer(0)]],
                                 texture2d<float> scene [[texture(0)]],
                                 texture2d<float> disk [[texture(1)]]) {
        constexpr sampler s(address::clamp_to_zero, filter::linear);
        constexpr sampler soft(address::clamp_to_edge, filter::linear);
        float focal = u.lens.y;
        float2 px = in.position.xy - u.viewport.xy * 0.5;
        float3 d = normalize(float3(px.x, -px.y, -focal));
        float3 b = u.hole.xyz;
        float cosT = clamp(dot(d, b), -1.0, 1.0);
        float theta = acos(cosT);
        float3 perp = d - b * cosT;
        float perpLength = length(perp);
        float3 source = d;
        if (perpLength > 1e-7) {
            perp /= perpLength;
            float beta = theta - u.lens.x / max(theta, 1e-5);
            source = b * cos(beta) + perp * sin(beta);
        }

        float3 color = float3(0.0);
        if (source.z < -1e-4) {
            float2 sp = source.xy * (focal / -source.z);
            float2 uv = (float2(sp.x, -sp.y) + u.viewport.zw * 0.5) / u.viewport.zw;
            color = scene.sample(s, uv).rgb;
        }
        float shadowEdge = max(fwidth(theta), 1e-6);
        float shadow = 1.0 - smoothstep(u.hole.w - shadowEdge, u.hole.w + shadowEdge, theta);
        color *= 1.0 - shadow;
        // A thin glow where light skims the photon sphere.
        float ring = exp(-pow((theta - u.hole.w * 1.03) / (u.hole.w * 0.035 + shadowEdge), 2.0));
        color += float3(1.0, 0.78, 0.55) * ring * u.lens.z;

        float4 glow = disk.sample(soft, in.position.xy / u.viewport.xy);
        // The photon ring lies behind the disk's near side.
        color -= float3(1.0, 0.78, 0.55) * ring * u.lens.z * (1.0 - (1.0 - glow.a) * (1.0 - glow.a));
        return float4(max(color, 0.0) * (1.0 - glow.a) + glow.rgb, 1.0);
    }

    struct DiskUniforms {
        float4x4 cameraToHole;  // camera space -> hole axes (disk normal along z)
        float4 origin;          // xyz camera position in Schwarzschild radii, w time
        float4 viewport;        // x,y texture size (px), z focal (px)
        float4 disk;            // x inner radius, y outer radius, z brightness, w seed
    };

    // Traces light back from the camera along curved paths around the hole
    // (Schwarzschild geodesics, integrated in flat space with an extra pull),
    // picking up glow wherever a path crosses the disk. The disk's far side
    // shows above and below the shadow, and the side turning toward the
    // ship is brighter and bluer.
    // One light path back from the camera through pixel position `px`.
    static float4 traceDisk(float2 px, constant DiskUniforms& u, texture3d<float> noise) {
        constexpr sampler s(address::repeat, filter::linear);
        float3 dirCam = normalize(float3(px.x, -px.y, -u.viewport.z));
        float3 v = normalize((u.cameraToHole * float4(dirCam, 0.0)).xyz);
        float3 p = u.origin.xyz;
        float inner = u.disk.x, outer = u.disk.y;

        // Start on a sphere well outside the disk; light out there runs straight.
        float start = outer * 2.5;
        float pv = dot(p, v);
        float c = dot(p, p) - start * start;
        if (c > 0.0) {
            float h = pv * pv - c;
            if (h <= 0.0) { return float4(0.0); }
            // Skip only if the whole sphere is behind; near its surface, rounding
            // can put the near crossing just behind the camera.
            if (-pv + sqrt(h) < 0.0) { return float4(0.0); }
            p += v * max(-pv - sqrt(h), 0.0);
        }
        float h2 = length_squared(cross(p, v));

        float3 light = float3(0.0);
        float transmit = 1.0;
        for (int i = 0; i < 110; i++) {
            float r = length(p);
            if (r < 1.0) { break; }
            float dt = clamp(0.08 * r, 0.02, 2.0);
            float3 next = p + v * dt;
            float3 accel = -1.5 * h2 * p / pow(r, 5.0);
            v = normalize(v + accel * dt);
            if (p.z * next.z < 0.0) {
                float3 q = mix(p, next, p.z / (p.z - next.z));
                float rq = length(q.xy);
                if (rq > inner && rq < outer) {
                    float x = (rq - inner) / (outer - inner);
                    // Hot and white inside, cooling to orange and red outside.
                    float3 hot = mix(float3(1.0, 0.92, 0.8), float3(1.0, 0.55, 0.22), smoothstep(0.0, 0.45, x));
                    hot = mix(hot, float3(0.75, 0.22, 0.08), smoothstep(0.45, 1.0, x));
                    // Streaks that wind with the orbit (inner gas orbits faster).
                    float phi = atan2(q.y, q.x) - u.origin.w * 0.5 * pow(inner / rq, 1.5);
                    float3 nq = float3(cos(phi) * rq * 0.3, sin(phi) * rq * 0.3, rq * 0.35 + u.disk.w);
                    float streak = noise.sample(s, nq).x * 0.6 + noise.sample(s, nq * float3(2.2, 2.2, 1.3) + 0.5).y * 0.4;
                    float density = smoothstep(0.0, 0.04, x) * smoothstep(1.0, 0.55, x) * (0.25 + 1.1 * smoothstep(0.3, 0.7, streak));
                    // Doppler beaming: orbital speed sqrt(rs / 2r) in units of c.
                    float speed = sqrt(0.5 / rq);
                    float3 orbit = normalize(float3(-q.y, q.x, 0.0));
                    float g = sqrt(1.0 - speed * speed) / (1.0 - speed * dot(orbit, -v));
                    g *= sqrt(max(1.0 - 1.0 / rq, 0.0));
                    float beam = pow(g, 3.0);
                    float3 tint = mix(float3(1.0, 0.7, 0.5), float3(0.8, 0.9, 1.15), smoothstep(0.7, 1.3, g));
                    float temperature = pow(inner / rq, 0.75);
                    float3 emit = hot * tint * beam * (0.4 + 1.6 * temperature) * u.disk.z;
                    float opacity = clamp(density * 1.4, 0.0, 0.98);
                    light += transmit * emit * opacity;
                    transmit *= 1.0 - opacity;
                    if (transmit < 0.02) { break; }
                }
            }
            p = next;
            if (dot(p, p) > start * start * 1.1 && dot(p, v) > 0.0) { break; }
        }
        return float4(light, 1.0 - transmit);
    }

    // Four paths per texel: lensing squeezes much of the disk into the thin
    // arches around the shadow, and a single path per texel turns its
    // streaks into speckle there.
    fragment float4 diskFragment(ScreenOut in [[stage_in]],
                                 constant DiskUniforms& u [[buffer(0)]],
                                 texture3d<float> noise [[texture(0)]]) {
        float2 px = in.position.xy - u.viewport.xy * 0.5;
        return (traceDisk(px + float2(-0.25, -0.25), u, noise) + traceDisk(px + float2(0.25, -0.25), u, noise)
              + traceDisk(px + float2(-0.25, 0.25), u, noise) + traceDisk(px + float2(0.25, 0.25), u, noise)) * 0.25;
    }

    fragment float4 cometFragment(CometOut in [[stage_in]]) {
        float r2 = dot(in.local, in.local);
        // Gaussian cut to zero at the sprite's edge (2.2 radii).
        float g = max(exp(-r2 * 0.5) - 0.0889, 0.0) / 0.9111;
        return float4(in.color * g, 1.0);
    }
    """
}
