import MirrolitCore
import Testing
@testable import MirrolitData

struct TranslatorEndpointsTests {
    @Test("the Azure region defaults to global")
    func defaultGlobal() {
        #expect(TranslatorEndpoints(store: InMemoryKeyValueStore()).getSecondary(.azure) == "global")
    }

    @Test("the region is trimmed and lower-cased, and kept across instances")
    func trimmedAndLowercased() {
        let store = InMemoryKeyValueStore()
        TranslatorEndpoints(store: store).setSecondary(.azure, " WestEurope ")
        #expect(TranslatorEndpoints(store: store).getSecondary(.azure) == "westeurope")
        #expect(store.storedKeys == ["azure_region"])
    }

    @Test("a blank or nil region removes it")
    func blankRemoves() {
        let store = InMemoryKeyValueStore()
        let endpoints = TranslatorEndpoints(store: store)
        endpoints.setSecondary(.azure, "westeurope")
        endpoints.setSecondary(.azure, "  \n")
        #expect(store.storedKeys.isEmpty)
        #expect(endpoints.getSecondary(.azure) == "global")
        endpoints.setSecondary(.azure, "x")
        endpoints.setSecondary(.azure, nil)
        #expect(store.storedKeys.isEmpty)
    }

    @Test("other providers have no secondary value and store nothing")
    func otherProviders() {
        let store = InMemoryKeyValueStore()
        let endpoints = TranslatorEndpoints(store: store)
        for p in [TranslationProvider.bergamot, .quickTranslate, .googleCloud, .deepl] {
            endpoints.setSecondary(p, "eu")
            #expect(endpoints.getSecondary(p) == "")
        }
        #expect(store.storedKeys.isEmpty)
    }

    @Test("a stored blank region reads as global")
    func storedBlankReadsAsGlobal() {
        let store = InMemoryKeyValueStore()
        store.set("  ", forKey: "azure_region")
        #expect(TranslatorEndpoints(store: store).getSecondary(.azure) == "global")
        store.set("", forKey: "azure_region")
        #expect(TranslatorEndpoints(store: store).getSecondary(.azure) == "global")
    }
}
