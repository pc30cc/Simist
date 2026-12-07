package com.example.simcompanion.gateway.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.ListItemShapes
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedListItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.ui.theme.ShellSurfaces

/**
 * A list section's name (Material 3 list subheader, as Android's own Settings names its groups): titleSmall in the
 * scheme's primary, lined up with the rows' text. Not a heading for TalkBack: a page has one heading, its title.
 */
@Composable
fun SectionHeader(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.primary,
        modifier = modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp),
    )
}

/**
 * A group of list rows (D37): Material 3's segmented list, as Android's own Settings groups its rows: [count] rows,
 * each drawn by [row] with the shapes of its place in the group (rounded ends), the standard gap between them.
 */
@Composable
fun ShellGroup(
    count: Int,
    modifier: Modifier = Modifier,
    row: @Composable (index: Int, shapes: ListItemShapes) -> Unit,
) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(ListItemDefaults.SegmentedGap)) {
        for (index in 0 until count) row(index, ListItemDefaults.segmentedShapes(index, count))
    }
}

/**
 * One row of a [ShellGroup] (ShellRow): a Material 3 list item with an optional leading symbol (decorative: the words
 * carry the meaning), the [title], an optional [supporting] line and [below] it whatever else the row says (a status, a
 * reason, a button). All of it is the item's main content, so TalkBack and the item read the title first, then the
 * rest in order. With [onClick] the whole row is one button with the standard ripple, at least 48 dp high; a button
 * inside the row stays its own button.
 */
@Composable
fun ShellRow(
    title: String,
    shapes: ListItemShapes,
    modifier: Modifier = Modifier,
    @DrawableRes icon: Int? = null,
    supporting: String? = null,
    onClick: (() -> Unit)? = null,
    below: (@Composable ColumnScope.() -> Unit)? = null,
) {
    val leading: (@Composable () -> Unit)? = icon?.let { { Icon(painterResource(it), contentDescription = null) } }
    val content: @Composable () -> Unit = {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurface)
            if (supporting != null) {
                Text(supporting, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            below?.invoke(this)
        }
    }
    val colors = ListItemDefaults.segmentedColors(containerColor = ShellSurfaces.row(MaterialTheme.colorScheme))
    if (onClick != null) {
        SegmentedListItem(
            onClick = onClick,
            shapes = shapes,
            modifier = modifier.semantics { role = Role.Button },
            leadingContent = leading,
            colors = colors,
            content = content,
        )
    } else {
        SegmentedListItem(shapes = shapes, modifier = modifier, leadingContent = leading, colors = colors, content = content)
    }
}
