import Foundation

/// Magnitude response of the exact biquad chain used by `EQProcessor`.
/// Coefficients come from the same RBJ formulas and Q values as the DSP, are
/// cascaded by summing dB magnitudes, and include preamp only when EQ is enabled
/// (matching `EQProcessor.configure`'s bypass semantics).
public enum EQResponse {
    public static let defaultSampleRate: Double = 48_000
    public static let minPlotFrequency: Double = 20.0
    public static let maxPlotFrequency: Double = 20_000.0

    /// Magnitude in dB of a single normalized biquad section
    /// `H(z) = (b0 + b1 z^-1 + b2 z^-2) / (1 + a1 z^-1 + a2 z^-2)`.
    public static func magnitudeDB(coefficients: [Double], omega: Double) -> Double {
        guard coefficients.count == 5 else { return 0 }
        let b0 = coefficients[0]
        let b1 = coefficients[1]
        let b2 = coefficients[2]
        let a1 = coefficients[3]
        let a2 = coefficients[4]

        let cos1 = cos(omega)
        let sin1 = sin(omega)
        let cos2 = cos(2.0 * omega)
        let sin2 = sin(2.0 * omega)

        let numReal = b0 + b1 * cos1 + b2 * cos2
        let numImag = -(b1 * sin1 + b2 * sin2)
        let denReal = 1.0 + a1 * cos1 + a2 * cos2
        let denImag = -(a1 * sin1 + a2 * sin2)

        let numerator = (numReal * numReal + numImag * numImag).squareRoot()
        let denominator = (denReal * denReal + denImag * denImag).squareRoot()
        guard denominator > 1e-12, numerator > 1e-12 else { return -200.0 }
        return 20.0 * log10(numerator / denominator)
    }

    /// Response in dB at one frequency for the same enabled bands, preamp, and
    /// high-pass stage applied by `EQProcessor`. Bypassed EQ returns 0 dB.
    public static func responseDB(
        freq: Double,
        bandsDB: [Float],
        preampDB: Float,
        highPassHz: Float,
        enabled: Bool,
        sampleRate: Double = defaultSampleRate
    ) -> Double {
        guard enabled else { return 0 }
        let rate = max(8_000, sampleRate)
        let omega = angularFrequency(for: freq, sampleRate: rate)
        let setup = filterSections(
            bandsDB: bandsDB,
            preampDB: preampDB,
            highPassHz: highPassHz,
            sampleRate: rate
        )
        var total = setup.preampDB
        for coefficients in setup.sections {
            total += magnitudeDB(coefficients: coefficients, omega: omega)
        }
        return total
    }

    /// Precomputes active filter coefficients once and evaluates the response at
    /// `steps + 1` log-spaced frequencies between 20 Hz and 20 kHz.
    public static func responseCurveDB(
        bandsDB: [Float],
        preampDB: Float,
        highPassHz: Float,
        enabled: Bool,
        sampleRate: Double = defaultSampleRate,
        steps: Int = 72
    ) -> [Double] {
        let stepCount = max(1, steps)
        guard enabled else {
            return Array(repeating: 0.0, count: stepCount + 1)
        }
        let rate = max(8_000, sampleRate)
        let setup = filterSections(
            bandsDB: bandsDB,
            preampDB: preampDB,
            highPassHz: highPassHz,
            sampleRate: rate
        )
        let ratio = maxPlotFrequency / minPlotFrequency
        return (0...stepCount).map { index in
            let norm = Double(index) / Double(stepCount)
            let freq = minPlotFrequency * pow(ratio, norm)
            let omega = angularFrequency(for: freq, sampleRate: rate)
            var total = setup.preampDB
            for coefficients in setup.sections {
                total += magnitudeDB(coefficients: coefficients, omega: omega)
            }
            return total
        }
    }

    private static func angularFrequency(for freq: Double, sampleRate: Double) -> Double {
        // Clamp to just below Nyquist for low sample rates so evaluation remains
        // well-defined while matching the highest representable frequency.
        let clamped = max(0.0, min(freq, sampleRate * 0.499))
        return 2.0 * Double.pi * clamped / sampleRate
    }

    private static func filterSections(
        bandsDB: [Float],
        preampDB: Float,
        highPassHz: Float,
        sampleRate: Double
    ) -> (preampDB: Double, sections: [[Double]]) {
        let clampedPreamp = Double(max(-12.0, min(12.0, preampDB)))
        var sections: [[Double]] = []
        sections.reserveCapacity(EQProcessor.frequencies.count + 1)

        for (index, center) in EQProcessor.frequencies.enumerated() {
            let raw = index < bandsDB.count ? bandsDB[index] : 0
            let gainDB = Double(max(-12.0, min(12.0, raw)))
            guard abs(gainDB) > 0.0001 else { continue }
            sections.append(
                EQProcessor.peakingCoefficients(
                    sampleRate: sampleRate,
                    freq: center,
                    gainDB: gainDB,
                    q: EQProcessor.peakingQ
                )
            )
        }

        if highPassHz > EQProcessor.highPassCutoffThreshold {
            sections.append(
                EQProcessor.highPassCoefficients(
                    sampleRate: sampleRate,
                    freq: Double(highPassHz),
                    q: EQProcessor.highPassQ
                )
            )
        }

        return (clampedPreamp, sections)
    }
}
