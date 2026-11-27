import Foundation
import simd

/// Converts a star's surface temperature to a color, by integrating Planck's law
/// against the CIE 1931 color-matching functions (Wyman, Sloan & Shirley 2013 fit).
enum Blackbody {
    /// Linear sRGB color for a black body at `kelvin`, scaled so the largest channel is 1.
    static func linearSRGB(kelvin: Double) -> SIMD3<Float> {
        var xyz = SIMD3<Double>(repeating: 0)
        var lambda = 380.0
        while lambda <= 780.0 {
            let radiance = planck(nanometers: lambda, kelvin: kelvin)
            xyz += radiance * colorMatching(nanometers: lambda)
            lambda += 5
        }
        let rgb = SIMD3<Double>(
             3.2406 * xyz.x - 1.5372 * xyz.y - 0.4986 * xyz.z,
            -0.9689 * xyz.x + 1.8758 * xyz.y + 0.0415 * xyz.z,
             0.0557 * xyz.x - 0.2040 * xyz.y + 1.0570 * xyz.z
        )
        let clamped = simd_max(rgb, .zero)
        let peak = max(clamped.max(), 1e-12)
        return SIMD3<Float>(clamped / peak)
    }

    private static func planck(nanometers: Double, kelvin: Double) -> Double {
        let meters = nanometers * 1e-9
        let c2 = 1.438_777e-2 // second radiation constant, m·K
        return 1.0 / (pow(meters, 5) * (exp(c2 / (meters * kelvin)) - 1.0))
    }

    private static func colorMatching(nanometers x: Double) -> SIMD3<Double> {
        func lobe(_ mu: Double, _ sigmaLow: Double, _ sigmaHigh: Double) -> Double {
            let sigma = x < mu ? sigmaLow : sigmaHigh
            let t = (x - mu) / sigma
            return exp(-0.5 * t * t)
        }
        let xBar = 1.056 * lobe(599.8, 37.9, 31.0) + 0.362 * lobe(442.0, 16.0, 26.7) - 0.065 * lobe(501.1, 20.4, 26.2)
        let yBar = 0.821 * lobe(568.8, 46.9, 40.5) + 0.286 * lobe(530.9, 16.3, 31.1)
        let zBar = 1.217 * lobe(437.0, 11.8, 36.0) + 0.681 * lobe(459.0, 26.0, 13.8)
        return SIMD3(xBar, yBar, zBar)
    }
}
