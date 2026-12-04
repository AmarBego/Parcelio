package io.github.amarbego.parcelio.ui.shipments

import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

internal object SharedTracking {
    private val urls = Regex("""https?://[^\s<>"']+""", RegexOption.IGNORE_CASE)
    private val token = Regex("""[a-zA-Z0-9][a-zA-Z0-9._-]{2,98}[a-zA-Z0-9]""")
    private val groupedDigits = Regex("""\b\d{2,6}(?: +\d{2,6}){2,8}\b""")
    private val labelled = Regex(
        """\btracking\s*(?:number|no\.?|id|code|#)?\s*[:#=–-]?\s*(${groupedDigits.pattern}|${token.pattern})\b""",
        RegexOption.IGNORE_CASE,
    )
    private val parameters = setOf("tracking", "trackingnumber", "trackingid", "trackingnumbers",
        "tracknum", "trknbr", "tlabels", "piececode", "parcelnumber", "waybill", "nums")

    fun candidates(shared: CharSequence): ArrayList<String> {
        val text = shared.take(16_384).toString().trim()
        val explicit = linkedSetOf<String>()
        val possible = linkedSetOf<String>()
        fun add(to: MutableSet<String>, value: String, minDigits: Int) {
            val clean = value.trim().trimEnd('.', ',', ';', ')')
            if (to.size < 6 && clean.length in 4..100 && clean.count(Char::isDigit) >= minDigits &&
                (token.matches(clean) || groupedDigits.matches(clean))) to.add(clean.uppercase())
        }
        add(explicit, text, 2)
        for (match in urls.findAll(text)) {
            val url = match.value.trimEnd('.', ',', ';', ')').toHttpUrlOrNull() ?: continue
            for (key in url.queryParameterNames) {
                if (key.lowercase().replace("-", "").replace("_", "") in parameters) {
                    url.queryParameterValues(key).filterNotNull().forEach { value ->
                        value.split(',').forEach { add(explicit, it, 2) }
                    }
                }
            }
            url.pathSegments.takeLast(2).forEach { add(possible, it, 6) }
        }
        val prose = urls.replace(text, " ")
        groupedDigits.findAll(prose).forEach { add(explicit, it.value, 8) }
        labelled.findAll(prose).forEach { add(explicit, it.groupValues[1], 2) }
        if (explicit.isNotEmpty()) return ArrayList(explicit)
        token.findAll(prose).filter { it.value.length >= 8 }.forEach { add(possible, it.value, 6) }
        return ArrayList(possible)
    }
}
