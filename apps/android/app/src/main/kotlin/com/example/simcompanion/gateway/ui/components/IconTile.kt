package com.example.simcompanion.gateway.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * A 32 dp tile with a white glyph (D17-UI-PLAN.md section 5; every tile colour gives the glyph at least 3:1,
 * ShellColorsTest). Decorative: the row next to it carries the words.
 */
@Composable
fun IconTile(@DrawableRes icon: Int, color: Color, modifier: Modifier = Modifier) {
    Box(
        modifier.size(ShellSpace.iconTile).clip(RoundedCornerShape(ShellSpace.iconTileRadius)).background(color),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(icon), contentDescription = null, tint = ShellColors.TileGlyph, modifier = Modifier.size(20.dp))
    }
}

/**
 * A row of a card or of Settings (ShellRow): tile, title, optional value, and a chevron that points forward in either
 * direction (the glyph is auto-mirrored). The whole row is one button of at least 56 dp when [onClick] is set.
 */
@Composable
fun ShellRow(
    @DrawableRes icon: Int,
    tile: Color,
    title: String,
    modifier: Modifier = Modifier,
    value: String? = null,
    onClick: (() -> Unit)? = null,
) {
    Row(
        modifier
            .fillMaxWidth()
            .heightIn(min = ShellSpace.rowMin)
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .padding(vertical = ShellSpace.grid * 2),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(ShellSpace.cardGap),
    ) {
        IconTile(icon, tile)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = ShellColors.TextPrimary)
            if (value != null) Text(value, style = MaterialTheme.typography.bodyMedium, color = ShellColors.TextSecondary)
        }
        if (onClick != null) {
            Icon(
                painterResource(R.drawable.ic_shell_chevron),
                contentDescription = null,
                tint = ShellColors.TextTertiary,
                modifier = Modifier.padding(start = ShellSpace.grid).size(20.dp),
            )
        }
    }
}
