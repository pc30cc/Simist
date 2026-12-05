package com.example.simcompanion.gateway.telephony.common

/**
 * A content-provider selection: SQL with `?` placeholders, and the values as selection arguments only (never in the
 * SQL text).
 */
data class ProviderSelection(val sql: String?, val args: List<String>) {
    /** The arguments as the resolver takes them; null when there are none. */
    fun argsOrNull(): Array<String>? = args.takeIf { it.isNotEmpty() }?.toTypedArray()

    companion object {
        /**
         * Rows after an id and inside a date window: `<id> > ?` when [afterId] is set, `<id> <= ?` when [atMostId] is
         * set, and `<date> >= ?` when [minDateMs] > 0 (0 or less: no window, the selection is the same as before windows
         * existed). The window is part of the query, so a LIMIT counts only rows inside it (MESSAGES.md §5.3: the
         * gateway applies the window before paging).
         */
        fun afterIdInWindow(
            afterId: Long?, minDateMs: Long, idColumn: String = "_id", dateColumn: String = "date", atMostId: Long? = null,
        ): ProviderSelection {
            val sql = ArrayList<String>(3)
            val args = ArrayList<String>(3)
            if (afterId != null) { sql += "$idColumn > ?"; args += afterId.toString() }
            if (atMostId != null) { sql += "$idColumn <= ?"; args += atMostId.toString() }
            if (minDateMs > 0) { sql += "$dateColumn >= ?"; args += minDateMs.toString() }
            return ProviderSelection(sql.joinToString(" AND ").ifEmpty { null }, args)
        }
    }
}
