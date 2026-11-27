package com.eidnoat.reader.ui.adaptive

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.window.core.layout.WindowWidthSizeClass
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker

enum class DeviceLayoutClass {
    PhoneCompact,
    TabletMedium,
    TabletExpanded,
}

fun classifyWidthDp(widthDp: Int): DeviceLayoutClass = when {
    widthDp >= 840 -> DeviceLayoutClass.TabletExpanded
    widthDp >= 600 -> DeviceLayoutClass.TabletMedium
    else -> DeviceLayoutClass.PhoneCompact
}

fun DeviceLayoutClass.isTabletLike(): Boolean = this != DeviceLayoutClass.PhoneCompact

fun DeviceLayoutClass.libraryGridMinCellDp(): Int = when (this) {
    DeviceLayoutClass.PhoneCompact -> 112
    DeviceLayoutClass.TabletMedium -> 132
    DeviceLayoutClass.TabletExpanded -> 144
}

fun Context.findActivity(): Activity? {
    var current: Context? = this
    while (current is ContextWrapper) {
        if (current is Activity) return current
        current = current.baseContext
    }
    return null
}

@Composable
fun rememberDeviceLayoutClass(): DeviceLayoutClass {
    val adaptiveInfo = currentWindowAdaptiveInfo()
    return when (adaptiveInfo.windowSizeClass.windowWidthSizeClass) {
        WindowWidthSizeClass.EXPANDED -> DeviceLayoutClass.TabletExpanded
        WindowWidthSizeClass.MEDIUM -> DeviceLayoutClass.TabletMedium
        else -> DeviceLayoutClass.PhoneCompact
    }
}

@Composable
fun rememberFoldableHingeGapDp(): Int {
    val context = LocalContext.current
    val density = LocalDensity.current
    var hingeGapDp by remember { mutableIntStateOf(0) }

    LaunchedEffect(context) {
        val activity = context.findActivity() ?: return@LaunchedEffect
        WindowInfoTracker.getOrCreate(activity)
            .windowLayoutInfo(activity)
            .collect { layoutInfo ->
                val fold = layoutInfo.displayFeatures
                    .filterIsInstance<FoldingFeature>()
                    .firstOrNull {
                        it.isSeparating && it.orientation == FoldingFeature.Orientation.VERTICAL
                    }
                val widthPx = fold?.bounds?.width() ?: 0
                hingeGapDp = with(density) { widthPx.toDp().value.toInt() }.coerceAtLeast(0)
            }
    }

    return hingeGapDp
}
