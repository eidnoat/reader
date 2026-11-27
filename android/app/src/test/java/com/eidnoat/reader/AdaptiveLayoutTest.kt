package com.eidnoat.reader

import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.classifyWidthDp
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.libraryGridMinCellDp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AdaptiveLayoutTest {
    @Test
    fun widthBreakpointsMatchMaterialAdaptiveGuidelines() {
        assertEquals(DeviceLayoutClass.PhoneCompact, classifyWidthDp(390))
        assertFalse(classifyWidthDp(599).isTabletLike())

        assertEquals(DeviceLayoutClass.TabletMedium, classifyWidthDp(600))
        assertTrue(classifyWidthDp(720).isTabletLike())

        assertEquals(DeviceLayoutClass.TabletExpanded, classifyWidthDp(840))
        assertTrue(classifyWidthDp(1200).isTabletLike())
    }

    @Test
    fun gridColumnSizingScalesForTablet() {
        assertTrue(
            DeviceLayoutClass.TabletExpanded.libraryGridMinCellDp() >=
                DeviceLayoutClass.PhoneCompact.libraryGridMinCellDp(),
        )
    }
}
