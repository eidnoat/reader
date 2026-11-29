package com.eidnoat.reader.core

import android.app.Activity
import android.app.LocaleManager
import android.content.Context
import android.content.ContextWrapper
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import java.util.Locale

enum class AppLanguage(val tag: String) {
    SYSTEM("system"),
    ZH("zh"),
    EN("en"),
    ;

    companion object {
        fun fromTag(raw: String?): AppLanguage = when (raw?.lowercase(Locale.ROOT)) {
            "zh", "zh-cn", "zh-hans" -> ZH
            "en", "en-us" -> EN
            else -> SYSTEM
        }
    }
}

object AppLocaleManager {
    private const val PREFS = "reader_app_prefs"
    private const val KEY_LANG = "app_language"

    fun getLanguage(ctx: Context): AppLanguage {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val lm = ctx.getSystemService(LocaleManager::class.java)
            val locales = lm?.applicationLocales
            if (locales != null && !locales.isEmpty) {
                return AppLanguage.fromTag(locales[0]?.language)
            }
            val saved = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_LANG, null)
            if (saved == null || saved == AppLanguage.SYSTEM.tag) {
                return AppLanguage.SYSTEM
            }
        }
        val saved = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_LANG, AppLanguage.SYSTEM.tag)
        return AppLanguage.fromTag(saved)
    }

    fun setLanguage(ctx: Context, language: AppLanguage) {
        val app = ctx.applicationContext
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LANG, language.tag)
            .apply()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val lm = app.getSystemService(LocaleManager::class.java)
            if (lm != null) {
                lm.applicationLocales = when (language) {
                    AppLanguage.SYSTEM -> LocaleList.getEmptyLocaleList()
                    AppLanguage.ZH -> LocaleList.forLanguageTags("zh-Hans")
                    AppLanguage.EN -> LocaleList.forLanguageTags("en")
                }
                return
            }
        }

        findActivity(ctx)?.recreate()
    }

    fun wrapContext(base: Context): Context {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            return base
        }
        val lang = AppLanguage.fromTag(
            base.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_LANG, AppLanguage.SYSTEM.tag),
        )
        if (lang == AppLanguage.SYSTEM) {
            return base
        }
        val locale = when (lang) {
            AppLanguage.ZH -> Locale.SIMPLIFIED_CHINESE
            AppLanguage.EN -> Locale.ENGLISH
            AppLanguage.SYSTEM -> return base
        }
        Locale.setDefault(locale)
        val cfg = Configuration(base.resources.configuration)
        cfg.setLocale(locale)
        cfg.setLayoutDirection(locale)
        return base.createConfigurationContext(cfg)
    }

    private fun findActivity(ctx: Context): Activity? {
        var cur: Context? = ctx
        while (cur is ContextWrapper) {
            if (cur is Activity) return cur
            cur = cur.baseContext
        }
        return null
    }
}
