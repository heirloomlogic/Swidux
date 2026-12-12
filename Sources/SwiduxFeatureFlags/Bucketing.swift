//
//  Bucketing.swift
//  SwiduxFeatureFlags
//

import Foundation

/// Pure functions for stable feature-flag bucketing.
///
/// A bucket is the 64-bit FNV-1a hash of length-prefixed UTF-8 bytes
/// (`UInt64(id.utf8.count).littleEndian`, `id.utf8`,
/// `UInt64(flagKey.utf8.count).littleEndian`, `flagKey.utf8`), passed through
/// MurmurHash3's 64-bit `fmix64` finalizer and taken modulo 10,000. Rollout and
/// weight percentages cover 100 buckets per point, so a 1% rollout is buckets
/// `0..<100`. The same input always produces the same bucket, and length
/// prefixing guarantees `id` and `flagKey` boundaries can never collide for any
/// UTF-8 strings (including keys or IDs containing `":"` or NUL bytes).
///
/// The finalizer keeps one ID's buckets for different flags independent, so
/// two flags' small cohorts overlap at the rate chance predicts. Without it,
/// the low bits of an FNV-1a hash depend only on the low bits of the input
/// bytes, and one flag's bucket partly determines another's.
///
/// This is not GrowthBook's bucketing (different input layout, finalizer,
/// and string encoding), so buckets don't carry over from GrowthBook.
public enum Bucketing {
    private static let bucketCount = 10_000
    /// Buckets per percentage point of a rollout or variant weight.
    private static let bucketsPerPercent = bucketCount / 100

    /// Returns a bucket in `[0, 10_000)` for the given identity and flag key.
    public static func bucket(id: String, flagKey: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3

        func absorb(_ string: String) {
            let utf8 = string.utf8
            withUnsafeBytes(of: UInt64(utf8.count).littleEndian) { lengthBytes in
                for byte in lengthBytes {
                    hash ^= UInt64(byte)
                    hash = hash &* prime
                }
            }
            for byte in utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
        }

        absorb(id)
        absorb(flagKey)
        return Int(fmix64(hash) % UInt64(bucketCount))
    }

    /// Whether `bucket` falls inside a `rollout` percentage (0–100).
    ///
    /// A rollout below 0 behaves as 0 and one above 100 as 100. A negative
    /// `bucket` never falls inside any rollout.
    public static func isInRollout(bucket: Int, rollout: Int) -> Bool {
        guard bucket >= 0 else { return false }
        return bucket < min(max(rollout, 0), 100) * bucketsPerPercent
    }

    /// Maps a bucket onto a weighted variant index, or `nil` if `bucket` is
    /// outside `0..<10_000`, `weights` is empty, or all weights are zero or negative.
    ///
    /// `weights` are percentages. Walks cumulative weights and returns the
    /// first index whose cumulative weight covers `bucket`. Falls back to the
    /// last positive-weight index if positive weights sum to less than 100.
    public static func variantIndex(bucket: Int, weights: [Int]) -> Int? {
        variantIndex(bucket: bucket, variantWeights: weights)
    }

    /// Zero-allocation sequence variant of ``variantIndex(bucket:weights:)``.
    static func variantIndex(bucket: Int, variantWeights weights: some Sequence<Int>) -> Int? {
        guard (0..<bucketCount).contains(bucket) else { return nil }
        var cumulative = 0
        var count = 0
        var lastPositiveIndex: Int?
        for weight in weights {
            let clamped = max(weight, 0)
            if clamped > 0 {
                lastPositiveIndex = count
            }
            let (nextCumulative, addOverflow) = cumulative.addingReportingOverflow(clamped)
            if addOverflow {
                return lastPositiveIndex
            }
            let (threshold, mulOverflow) = nextCumulative.multipliedReportingOverflow(by: bucketsPerPercent)
            if mulOverflow || bucket < threshold {
                return count
            }
            cumulative = nextCumulative
            count += 1
        }
        return lastPositiveIndex
    }

    /// MurmurHash3's 64-bit finalizer: mixes every input bit across the output.
    private static func fmix64(_ value: UInt64) -> UInt64 {
        var hash = value
        hash ^= hash >> 33
        hash = hash &* 0xff51_afd7_ed55_8ccd
        hash ^= hash >> 33
        hash = hash &* 0xc4ce_b9fe_1a85_ec53
        hash ^= hash >> 33
        return hash
    }
}
