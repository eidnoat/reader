package com.eidnoat.reader.ui.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ArrowDropDown
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp

/**
 * Settings rows that mirror the Apple panels while staying Material.
 *
 * The Apple sheets group each section into one rounded card and put a small glyph ahead
 * of every label, so a row reads as "icon, name, current value". Android previously
 * showed a bare label above a full-width control, which scattered one setting across two
 * lines and left nothing to scan by.
 *
 * These keep Material's own widgets (`Switch`, `FilterChip`, `Icon`) and the app's
 * typography; only the arrangement changes.
 */

/** Shared row metrics, so labels line up across carded rows and steppers alike. */
private val RowHorizontalPadding = 12.dp
/** Every row is exactly this tall, whatever controls it holds. */
internal val RowHeight = 52.dp
private val GlyphSlot = 18.dp
private val GlyphGap = 8.dp
private val RowGap = 2.dp

/** A rounded card that groups related rows, matching one section of the Apple panels. */
@Composable
internal fun SettingsCard(
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.045f)),
        verticalArrangement = Arrangement.spacedBy(RowGap),
        content = content,
    )
}


/**
 * One row: glyph, label, and the control on the right.
 *
 * The label column never shrinks, so a wide control cannot squeeze its text.
 */
@Composable
internal fun SettingsRow(
    title: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    inset: Boolean = true,
    titleColor: Color = Color.Unspecified,
    trailing: @Composable RowScope.() -> Unit,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            // A fixed height, not a minimum. Material's FilledIconButton keeps a 48dp
            // touch target even when sized smaller, so a row holding buttons measured
            // taller than a text-only row and the spacing between rows differed.
            .height(RowHeight)
            .padding(
                start = if (inset) RowHorizontalPadding else 0.dp,
                end = if (inset) RowHorizontalPadding else 0.dp,
            ),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(GlyphGap),
    ) {
        if (icon != null) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                modifier = Modifier.size(GlyphSlot),
                tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
            )
        }
        Text(
            text = title,
            style = MaterialTheme.typography.bodyLarge,
            color = if (titleColor == Color.Unspecified) MaterialTheme.colorScheme.onSurface else titleColor,
            modifier = Modifier.weight(1f),
        )
        trailing()
    }
}

/**
 * The current value of a row's menu, with a caret.
 *
 * A bare value reads as static text; the caret is what says the row opens a list.
 * Every selectable value in these panels uses this, so the affordance is the same
 * everywhere.
 */
@Composable
internal fun MenuValueLabel(text: String) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.7f),
        )
        Icon(
            imageVector = Icons.Outlined.ArrowDropDown,
            contentDescription = null,
            modifier = Modifier.size(18.dp),
            tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.55f),
        )
    }
}
