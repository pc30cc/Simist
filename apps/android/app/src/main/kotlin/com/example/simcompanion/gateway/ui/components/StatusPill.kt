package com.example.simcompanion.gateway.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.ShellAvailability
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/** The status colours (tokens.json "status.*", at least 5:1 on every card), each with its own symbol. */
enum class PillTone(val color: Color, @DrawableRes val icon: Int) {
    SUCCESS(ShellColors.StatusSuccess, R.drawable.ic_shell_check),
    WARNING(ShellColors.StatusWarning, R.drawable.ic_shell_hourglass),
    DANGER(ShellColors.StatusDanger, R.drawable.ic_shell_error),
    INFO(ShellColors.StatusInfo, R.drawable.ic_shell_info),
    NEUTRAL(ShellColors.TextSecondary, R.drawable.ic_shell_info),
}

/** A pill tone per availability (COPY-RULES section 3): Works, In testing, Not yet. */
fun ShellAvailability.Availability.tone(): PillTone = when (this) {
    ShellAvailability.Availability.AVAILABLE -> PillTone.SUCCESS
    ShellAvailability.Availability.IN_TESTING -> PillTone.INFO
    ShellAvailability.Availability.NOT_YET -> PillTone.WARNING
}

/**
 * A status pill (StatusPill): a symbol and a word, outlined in the tone's colour on the card, so the word has the
 * card's contrast. Never colour alone (spec section 21).
 */
@Composable
fun StatusPill(text: String, tone: PillTone, modifier: Modifier = Modifier) {
    Row(
        modifier
            .border(1.dp, tone.color, RoundedCornerShape(percent = 50))
            .padding(horizontal = ShellSpace.grid * 2 + 2.dp, vertical = ShellSpace.grid),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(ShellSpace.grid),
    ) {
        Icon(painterResource(tone.icon), contentDescription = null, tint = tone.color, modifier = Modifier.size(14.dp))
        Text(text, style = MaterialTheme.typography.labelMedium, color = tone.color)
    }
}
