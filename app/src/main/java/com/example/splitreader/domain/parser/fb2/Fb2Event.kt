package com.example.splitreader.domain.parser.fb2

/** A namespace-agnostic FB2 XML event. The adapter resolves [href] (any *href attr, '#' stripped),
 *  [id] and [label] (the name attr) so the builder stays free of parser/attribute concerns. */
sealed interface Fb2Event {
    data class Start(val name: String, val href: String? = null, val id: String? = null, val label: String? = null) : Fb2Event
    data class Text(val text: String) : Fb2Event
    data class End(val name: String) : Fb2Event
}
