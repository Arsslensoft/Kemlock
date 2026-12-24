package com.arsslensoft.klavidor.autofill

import android.os.Build
import android.os.Bundle
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi

/** Carries the fields of a card or identity form to the unlock screen inside an intent, and reads them back. */
@RequiresApi(Build.VERSION_CODES.O)
object FormFieldBundle {
    fun pack(fields: List<FormField<AutofillId>>): Bundle = Bundle().apply {
        putParcelableArrayList("ids", ArrayList(fields.map { it.id }))
        putStringArray("kinds", fields.map { it.kind.name }.toTypedArray())
        putIntArray("lengths", fields.map { it.maxLength }.toIntArray())
        putStringArray("hints", fields.map { it.hint.orEmpty() }.toTypedArray())
        putBooleanArray("lists", fields.map { it.isList }.toBooleanArray())
        putIntArray("years", fields.map { it.yearDigits ?: -1 }.toIntArray())
        putBooleanArray("explicit", fields.map { it.explicit }.toBooleanArray())
        putStringArray("types", fields.map { it.htmlType.orEmpty() }.toTypedArray())
        fields.forEachIndexed { i, field -> if (field.options.isNotEmpty()) putStringArrayList("options$i", ArrayList(field.options)) }
    }

    fun unpack(bundle: Bundle?): List<FormField<AutofillId>> {
        bundle ?: return emptyList()
        @Suppress("DEPRECATION")
        val ids = bundle.getParcelableArrayList<AutofillId>("ids").orEmpty()
        val kinds = bundle.getStringArray("kinds") ?: return emptyList()
        val lengths = bundle.getIntArray("lengths")
        val hints = bundle.getStringArray("hints")
        val lists = bundle.getBooleanArray("lists")
        val years = bundle.getIntArray("years")
        val explicit = bundle.getBooleanArray("explicit")
        val types = bundle.getStringArray("types")
        return ids.mapIndexedNotNull { i, id ->
            val kind = kinds.getOrNull(i)?.let { name -> FormKind.entries.firstOrNull { it.name == name } } ?: return@mapIndexedNotNull null
            FormField(
                id = id,
                kind = kind,
                maxLength = lengths?.getOrNull(i) ?: -1,
                hint = hints?.getOrNull(i)?.ifEmpty { null },
                options = bundle.getStringArrayList("options$i").orEmpty(),
                isList = lists?.getOrNull(i) ?: false,
                yearDigits = years?.getOrNull(i)?.takeIf { it > 0 },
                explicit = explicit?.getOrNull(i) ?: false,
                htmlType = types?.getOrNull(i)?.ifEmpty { null },
            )
        }
    }
}
