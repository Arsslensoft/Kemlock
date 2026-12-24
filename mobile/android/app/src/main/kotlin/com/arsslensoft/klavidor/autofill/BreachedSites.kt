package com.arsslensoft.klavidor.autofill

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The domains of the sites a data breach took passwords from, the list the app's security
 * reports use (`breachListProvider`, entries that took passwords), which the app hands the
 * phone for the warning at fill time. A host is on it when it is one of them or under one.
 * Public data, kept in the clear in `breached.json`.
 */
class BreachedSites(private val domains: Set<String>) {
    val size: Int get() = domains.size

    /** Whether [host] is a breached site's domain, or a host under one. */
    fun contains(host: String): Boolean {
        val labels = host.lowercase().trimEnd('.').split('.')
        if (labels.size < 2 || labels.any { it.isEmpty() }) return false
        // Each suffix of the host, so `login.example.com` finds `example.com`, and `evilexample.com` does not
        return (0 until labels.size - 1).any { labels.subList(it, labels.size).joinToString(".") in domains }
    }

    companion object {
        val NONE = BreachedSites(emptySet())

        fun parse(json: String): BreachedSites = try {
            val root = JSONObject(json)
            if (root.optInt("v", -1) != FORMAT_VERSION) {
                NONE
            } else {
                val list = root.optJSONArray("domains") ?: JSONArray()
                BreachedSites((0 until list.length()).mapNotNull { (list.opt(it) as? String)?.lowercase()?.trim()?.takeIf(String::isNotEmpty) }.toSet())
            }
        } catch (_: org.json.JSONException) {
            NONE
        }

        fun read(file: File): BreachedSites = if (file.exists()) parse(file.readText()) else NONE

        fun toJson(domains: List<String>): String =
            JSONObject().put("v", FORMAT_VERSION).put("domains", JSONArray(domains.map { it.lowercase().trim() }.filter { it.isNotEmpty() }.distinct().sorted())).toString()
    }
}
