package com.arsslensoft.klavidor.autofill

import java.net.IDN
import java.text.Normalizer

/** Why a site is not to be trusted with a fill without a second look. */
enum class WarningKind {
    /** One part of the address mixes alphabets (Latin with Cyrillic or Greek): the way a homograph hides in a name. */
    MIXED_SCRIPT,

    /** One part of the address is another alphabet's letters that all look like Latin ones. */
    CONFUSABLE_SCRIPT,

    /** The address looks like a site of the vault's, but isn't it: the detail is that site. */
    LOOKALIKE,

    /** An address part that starts with `xn--` but isn't punycode a browser would show as letters: a name made to hide. */
    UNDECODABLE,

    /** The site's domain is on the list of breaches that took passwords. */
    BREACHED,

    /** The browser didn't say whether the page came over https. */
    UNVERIFIED_SCHEME,

    /** The page came over plain http: what is filled in crosses the network in the clear. */
    INSECURE,
}

data class HostWarning(val kind: WarningKind, val detail: String? = null)

/**
 * The checks on a site at fill time (the phishing guard): its address decoded from punycode and
 * read for mixed or confusable alphabets, compared with the sites the vault holds logins for,
 * and looked up in the breach list. A warning never stops a fill: the person reads it, and may
 * fill all the same. Free of Android classes, so the JVM tests hold it.
 */
object PhishingGuard {
    /**
     * The warnings for [host], given the [known] domains of the vault's logins and the [breached] sites. A
     * domain starting with `=` is that host alone: a subdomain of it, which anyone may open, is checked.
     */
    fun assess(host: String, known: Collection<String>, breached: BreachedSites): List<HostWarning> {
        val h = host.lowercase().trimEnd('.')
        if (h.isEmpty()) return emptyList()
        val warnings = mutableListOf<HostWarning>()
        val unicode = unicodeHost(h)
        // A host a login of the vault is for is the site itself, whatever its letters
        val entries = known.map { it.lowercase().trimEnd('.') }
        val domains = entries.map { it.removePrefix("=") }.filter { it.isNotEmpty() }.distinct()
        val isKnown = entries.any { Matching.hostMatches(h, it) }
        if (!isKnown) {
            val labels = unicode.split('.')
            if (labels.any(::mixesScripts)) warnings += HostWarning(WarningKind.MIXED_SCRIPT)
            else if (labels.any(::onlyConfusables)) warnings += HostWarning(WarningKind.CONFUSABLE_SCRIPT)
            if (undecodable(h)) warnings += HostWarning(WarningKind.UNDECODABLE)
            lookalikeOf(unicode, domains)?.let { warnings += HostWarning(WarningKind.LOOKALIKE, it) }
        }
        if (breached.contains(h)) warnings += HostWarning(WarningKind.BREACHED)
        return warnings
    }

    /** [host] with its punycode labels (`xn--`) decoded; the host itself when it can't be. */
    fun unicodeHost(host: String): String = try {
        if (host.contains("xn--")) IDN.toUnicode(host, IDN.ALLOW_UNASSIGNED).lowercase() else host
    } catch (_: Exception) {
        host
    }

    /** Whether a label of [host] starts with `xn--` and can't be read as punycode, which a real internationalized name always can. */
    fun undecodable(host: String): Boolean = host.split('.').any { label ->
        label.startsWith("xn--") && try {
            IDN.toUnicode(label, IDN.ALLOW_UNASSIGNED) == label
        } catch (_: Exception) {
            true
        }
    }

    private val japanese = setOf(Character.UnicodeScript.HAN, Character.UnicodeScript.HIRAGANA, Character.UnicodeScript.KATAKANA)
    private val korean = setOf(Character.UnicodeScript.HAN, Character.UnicodeScript.HANGUL)
    private val chinese = setOf(Character.UnicodeScript.HAN, Character.UnicodeScript.BOPOMOFO)

    private fun scriptsOf(label: String): Set<Character.UnicodeScript> = label.codePoints().toArray()
        .filter { Character.isLetter(it) }
        .map { Character.UnicodeScript.of(it) }
        .filter { it != Character.UnicodeScript.COMMON && it != Character.UnicodeScript.INHERITED }
        .toSet()

    /** Whether a label mixes alphabets, other than the ones a language writes together (Han with kana, hangul or bopomofo). */
    fun mixesScripts(label: String): Boolean {
        val scripts = scriptsOf(label)
        if (scripts.size < 2) return false
        return !(japanese.containsAll(scripts) || korean.containsAll(scripts) || chinese.containsAll(scripts))
    }

    /** Whether a label is one non-Latin alphabet's letters, every one of which looks like a Latin letter (`аррӏе`). */
    fun onlyConfusables(label: String): Boolean {
        val scripts = scriptsOf(label)
        if (scripts.size != 1 || Character.UnicodeScript.LATIN in scripts) return false
        val letters = label.filter { it.isLetter() }
        return letters.isNotEmpty() && letters.all { it in confusables }
    }

    // Letters of other alphabets that look like a Latin letter, after the one they look like
    private val confusables: Map<Char, Char> = buildMap {
        fun add(latin: Char, vararg look: Char) = look.forEach { put(it, latin) }
        add('a', 'а', 'α', 'ɑ')
        add('b', 'в', 'Ƅ')
        add('c', 'с', 'ϲ', 'ƈ')
        add('d', 'ԁ', 'ɗ')
        add('e', 'е', 'ҽ', 'ε', 'є')
        add('g', 'ɡ', 'ց')
        add('h', 'һ', 'н', 'հ')
        add('i', 'і', 'ι', 'ı')
        add('j', 'ј', 'ϳ')
        add('k', 'к', 'κ')
        add('l', 'ӏ', 'ⅼ', 'ǀ', 'ℓ')
        add('m', 'м')
        add('n', 'ո', 'η', 'ռ')
        add('o', 'о', 'ο', 'օ', '೦')
        add('p', 'р', 'ρ')
        add('q', 'զ', 'ԛ')
        add('s', 'ѕ', 'ς')
        add('t', 'т', 'τ')
        add('u', 'υ', 'ս')
        add('v', 'ν', 'ѵ')
        add('w', 'ԝ', 'ѡ')
        add('x', 'х', 'χ')
        add('y', 'у', 'ү', 'γ')
    }

    /**
     * What a name looks like once the look-alikes are one: other alphabets' letters become the
     * Latin letter they resemble, accents go, `0` is `o`, `1`, `i` and `|` are `l`, `rn` is `m`,
     * `vv` is `w`, and hyphens go.
     */
    fun skeleton(name: String): String {
        val decomposed = Normalizer.normalize(name.lowercase(), Normalizer.Form.NFKD).replace(Regex("\\p{Mn}+"), "")
        val mapped = StringBuilder()
        for (c in decomposed) {
            val base = confusables[c] ?: c
            when (base) {
                '0' -> mapped.append('o')
                '1', 'i', '|' -> mapped.append('l')
                '-' -> Unit
                else -> mapped.append(base)
            }
        }
        return mapped.toString().replace("rn", "m").replace("vv", "w")
    }

    /** The domain of [domains] that [host] imitates without being it or under it, or null. */
    fun lookalikeOf(host: String, domains: List<String>): String? {
        val labels = host.split('.')
        for (domain in domains) {
            val count = domain.split('.').size
            if (labels.size < count) continue
            val tail = labels.takeLast(count).joinToString(".")
            if (tail == domain) continue
            val a = skeleton(tail)
            val b = skeleton(domain)
            if (a == b) return domain
            // One letter off in a name of six letters or more: gooogle, githhub
            val (nameA, restA) = split(tail)
            val (nameB, restB) = split(domain)
            if (restA == restB && nameB.length >= 6 && nameA.length >= 6 && withinOne(nameA, nameB)) return domain
            // The same name under another suffix: paypal.net for paypal.com
            if (restA != restB && nameA == nameB && nameB.length >= 4) return domain
        }
        for (domain in domains) {
            val name = split(domain).first
            if (name.length < 4) continue
            // The whole domain in front of another one: paypal.com.verify.example
            val own = domain.split('.')
            if (labels.size > own.size && (0..labels.size - own.size - 1).any { labels.subList(it, it + own.size) == own }) return domain
            // The name joined to other words: paypal-login.com, my-paypal.net (never the site's own subdomains, which assess() passes)
            if (labels.dropLast(1).any { label -> label != name && label.split('-').contains(name) }) return domain
        }
        return null
    }

    private fun split(domain: String): Pair<String, String> {
        val dot = domain.indexOf('.')
        return if (dot < 0) domain to "" else domain.substring(0, dot) to domain.substring(dot)
    }

    /** Whether [a] and [b] differ by one inserted, removed or changed letter, or two letters swapped. */
    private fun withinOne(a: String, b: String): Boolean {
        if (a == b) return false
        if (kotlin.math.abs(a.length - b.length) > 1) return false
        if (a.length == b.length) {
            val diff = a.indices.filter { a[it] != b[it] }
            return diff.size == 1 || (diff.size == 2 && diff[1] == diff[0] + 1 && a[diff[0]] == b[diff[1]] && a[diff[1]] == b[diff[0]])
        }
        val (longer, shorter) = if (a.length > b.length) a to b else b to a
        val i = shorter.indices.firstOrNull { shorter[it] != longer[it] } ?: shorter.length
        return longer.removeRange(i, i + 1) == shorter
    }
}
