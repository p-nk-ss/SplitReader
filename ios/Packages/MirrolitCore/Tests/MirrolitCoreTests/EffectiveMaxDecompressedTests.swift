import Testing
@testable import MirrolitCore

/// `MAX_DECOMPRESSED` (300 MB) is a DoS backstop sized for a generous memory limit; a constrained
/// device's is often well under that, so the effective per-book budget scales down with it.
@Suite struct EffectiveMaxDecompressedTests {
    @Test("smallHeap_budgetIsAFractionOfIt") func smallHeapBudgetIsAFractionOfIt() {
        let maxMemory: Int64 = 192 * 1024 * 1024
        #expect(effectiveMaxDecompressed(maxMemory: maxMemory) == maxMemory / 4)
    }

    @Test("largeHeap_budgetCapsAtMaxDecompressed") func largeHeapBudgetCapsAtMaxDecompressed() {
        let maxMemory: Int64 = 4 * 1024 * 1024 * 1024
        #expect(effectiveMaxDecompressed(maxMemory: maxMemory) == MAX_DECOMPRESSED)
    }

    @Test("budgetNeverExceedsMaxDecompressed") func budgetNeverExceedsMaxDecompressed() {
        #expect(effectiveMaxDecompressed(maxMemory: Int64.max / 2) == MAX_DECOMPRESSED)
    }

    @Test("smallHeap_binaryBudgetIsASixteenthOfIt") func smallHeapBinaryBudgetIsASixteenthOfIt() {
        let maxMemory: Int64 = 192 * 1024 * 1024
        #expect(effectiveMaxBinaryBytes(maxMemory: maxMemory) == maxMemory / 16)
    }

    @Test("largeHeap_binaryBudgetCapsAtMaxDecompressed") func largeHeapBinaryBudgetCapsAtMaxDecompressed() {
        let maxMemory: Int64 = 16 * 1024 * 1024 * 1024
        #expect(effectiveMaxBinaryBytes(maxMemory: maxMemory) == MAX_DECOMPRESSED)
    }

    /// Not in the Kotlin test: the constant itself, and the iOS stand-in for Runtime.maxMemory().
    @Test func maxDecompressedIs300MiB() {
        #expect(MAX_DECOMPRESSED == 300 * 1024 * 1024)
    }

    @Test func defaultMemoryLimitIsAnEighthOfPhysicalMemory() {
        #expect(ParserEnvironment.defaultMemoryLimit(physicalMemory: 8 * 1024 * 1024 * 1024) == 1024 * 1024 * 1024)
        #expect(ParserEnvironment.defaultMemoryLimit(physicalMemory: 6 * 1024 * 1024 * 1024) == 768 * 1024 * 1024)
    }
}
