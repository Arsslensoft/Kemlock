package com.arsslensoft.klavidor.autofill

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private data class BarNode(
    override val id: String? = null,
    override val idEntry: String? = null,
    override val webDomain: String? = null,
    override val webScheme: String? = null,
    override val focused: Boolean = false,
    override val value: String? = null,
    override val displayText: String? = null,
    override val children: List<FieldNode<String>> = emptyList(),
    override val ownView: Boolean = true,
    override val isWebContent: Boolean = false,
) : FieldNode<String> {
    override val autofillHints: List<String> = emptyList()
    override val htmlTag: String? = null
    override val htmlAttributes: Map<String, String> = emptyMap()
    override val hint: String? = null
    override val contentDescription: String? = null
    override val inputType: Int = 1
    override val maxLength: Int = -1
    override val visible: Boolean = true
    override val isText: Boolean = true
}

class CompatSiteTest {
    @Test
    fun readsTheHostOfWhatTheBarShows() {
        assertEquals(CompatSite.Address("github.com", null), CompatSite.normalise("github.com"))
        assertEquals(CompatSite.Address("github.com", null), CompatSite.normalise(" GitHub.com/login?x=1#top "))
        assertEquals(CompatSite.Address("accounts.example.co.uk", "https"), CompatSite.normalise("https://accounts.example.co.uk:8443/a/b"))
        assertEquals(CompatSite.Address("example.org", "http"), CompatSite.normalise("http://example.org./"))
        assertEquals(CompatSite.Address("evil.example", "https"), CompatSite.normalise("https://paypal.com@evil.example/login"))
        assertEquals(CompatSite.Address("bücher.example", null), CompatSite.normalise("bücher.example/shop"))
    }

    @Test
    fun readsNothingThatIsNoHost() {
        for (text in listOf(null, "", "   ", "Search or type URL", "localhost", "localhost:3000", "about:blank", "chrome://flags", "file:///sdcard/a.html", "ftp://example.org", "[::1]", "a..b.com", "-a.com", "example.com:abc", "exa mple.com", "a_b.com")) {
            assertNull(text, CompatSite.normalise(text))
        }
    }

    @Test
    fun findsTheBarAnywhereInTheWindowByItsIdOrItsDomain() {
        val byId = BarNode("b", idEntry = "com.android.chrome:id/url_bar", value = "github.com/x")
        val byDomain = BarNode("d", webDomain = "gitlab.com/y", webScheme = "HTTPS")
        val deep = listOf(BarNode(children = listOf(BarNode(children = listOf(byId)))))
        assertEquals("github.com", CompatSite.find(deep)!!.address!!.host)
        val named = CompatSite.find(listOf(BarNode(children = listOf(BarNode(id = "page"), byDomain))))!!
        assertEquals(CompatSite.Address("gitlab.com", "https"), named.address)
        assertEquals(false, named.focused)
        assertNull(CompatSite.find(listOf(BarNode(children = listOf(BarNode(id = "page"))))))
    }

    @Test
    fun aPageCantPassOffAnElementAsTheBar() {
        val bar = BarNode("b", idEntry = "com.android.chrome:id/url_bar", value = "evil.example")
        val spoof = BarNode("s", idEntry = "url_bar", value = "bank.example", ownView = false)
        val page = BarNode(isWebContent = true, children = listOf(BarNode("p", idEntry = "url_bar", value = "bank.example")))
        assertEquals("evil.example", CompatSite.find(listOf(BarNode(children = listOf(spoof, page, bar))))!!.address!!.host)
        assertNull(CompatSite.find(listOf(BarNode(children = listOf(spoof, page)))))
        // Two bars that disagree name no site
        val other = BarNode("o", idEntry = "url_field", value = "bank.example")
        assertNull(CompatSite.find(listOf(BarNode(children = listOf(bar, other))))!!.address)
    }

    @Test
    fun saysWhenTheBarIsBeingTypedIn() {
        val typing = BarNode("b", idEntry = "url_bar", value = "gith", focused = true)
        val bar = CompatSite.find(listOf(BarNode(children = listOf(typing))))!!
        assertTrue(bar.focused)
        assertNull(bar.address)
    }

    @Test
    fun aDomainNodeThatHoldsAFieldOfThePageIsNoBar() {
        assertEquals(false, CompatSite.isBar(BarNode(webDomain = "github.com", children = listOf(BarNode("f")))))
        assertEquals(true, CompatSite.isBar(BarNode(webDomain = "github.com")))
        assertEquals(false, CompatSite.isBar(BarNode(id = "f", idEntry = "search_box")))
    }

    @Test
    fun theAncestorsDomainBeatsTheBars() {
        val bar = CompatSite.Bar(CompatSite.Address("bar.example", null), false)
        assertEquals("page.example" to "https", CompatSite.resolve("page.example", "https", bar))
        assertEquals("bar.example" to null, CompatSite.resolve(null, null, bar))
        assertEquals(null to null, CompatSite.resolve(null, null, null))
        assertEquals(null to null, CompatSite.resolve(null, null, CompatSite.Bar(null, false)))
    }
}
