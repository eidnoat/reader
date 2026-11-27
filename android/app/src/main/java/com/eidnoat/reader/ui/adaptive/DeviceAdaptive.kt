package com.eidnoat.reader.ui.adaptive

import androidx.compose.material3.adaptive.currentWindowAdaptiveInfo
import androidx.compose.runtime.Composable
import androidx.window.core.layout.WindowWidthSizeClass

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

@Composable
fun rememberDeviceLayoutClass(): DeviceLayoutClass {
    val adaptiveInfo = currentWindowAdaptiveInfo()
    return when (adaptiveInfo.windowSizeClass.windowWidthSizeClass) {
        WindowWidthSizeClass.EXPANDED -> DeviceLayoutClass.TabletExpanded
        WindowWidthSizeClass.MEDIUM -> DeviceLayoutClass.TabletMedium
        else -> DeviceLayoutClass.PhoneCompact
    }
}
