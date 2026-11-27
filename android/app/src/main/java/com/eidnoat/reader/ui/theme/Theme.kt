package com.eidnoat.reader.ui.theme

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext

val BrandOrange = Color(0xFFFF7F00)
val BrandOrangeLight = Color(0xFFFFA100)
val BrandOrangeDeep = Color(0xFFFF5D00)

private val ReaderLightColorScheme = lightColorScheme(
    primary = BrandOrange,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFFFE0C2),
    onPrimaryContainer = Color(0xFF331500),
    secondary = Color(0xFF755845),
    onSecondary = Color.White,
    background = Color(0xFFFFFBF8),
    onBackground = Color(0xFF201A16),
    surface = Color(0xFFFFFBF8),
    onSurface = Color(0xFF201A16),
    surfaceVariant = Color(0xFFF3E4D7),
    onSurfaceVariant = Color(0xFF52443B),
)

private val ReaderDarkColorScheme = darkColorScheme(
    primary = Color(0xFFFFB77C),
    onPrimary = Color(0xFF4F2500),
    primaryContainer = Color(0xFF703700),
    onPrimaryContainer = Color(0xFFFFDCC0),
    secondary = Color(0xFFE4BFA7),
    onSecondary = Color(0xFF422B1B),
    background = Color(0xFF17120E),
    onBackground = Color(0xFFECE0D9),
    surface = Color(0xFF17120E),
    onSurface = Color(0xFFECE0D9),
    surfaceVariant = Color(0xFF52443B),
    onSurfaceVariant = Color(0xFFD6C3B6),
)

@Composable
fun ReaderTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    dynamicColor: Boolean = false,
    content: @Composable () -> Unit,
) {
    val colorScheme = when {
        dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
            val context = LocalContext.current
            if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        }
        darkTheme -> ReaderDarkColorScheme
        else -> ReaderLightColorScheme
    }

    MaterialTheme(
        colorScheme = colorScheme,
        content = content,
    )
}
