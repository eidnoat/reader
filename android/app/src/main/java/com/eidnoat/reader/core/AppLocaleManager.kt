package com.eidnoat.reader.core

import android.app.LocaleManager
import android.content.Context
import android.content.ContextWrapper
import android.content.res.AssetManager
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import android.os.LocaleList
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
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

private class LocalizedActivityContext(
    activity: Context,
    private val localized: Context,
) : ContextWrapper(activity) {
    override fun getResources(): Resources = localized.resources
    override fun getAssets(): AssetManager = localized.assets
}

object AppLocaleManager {
    private const val PREFS = "reader_app_prefs"
    private const val KEY_LANG = "app_language"

    private val _languageFlow = MutableStateFlow(AppLanguage.SYSTEM)
    val languageFlow: StateFlow<AppLanguage> = _languageFlow.asStateFlow()

    fun init(ctx: Context) {
        val lang = getLanguage(ctx)
        _languageFlow.value = lang
        updateDefaultLocale(lang)
    }

    fun syncFromSystem(ctx: Context) {
        val lang = getLanguage(ctx)
        if (_languageFlow.value != lang) {
            _languageFlow.value = lang
        }
        updateDefaultLocale(lang)
    }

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

        updateDefaultLocale(language)
        _languageFlow.value = language

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val lm = app.getSystemService(LocaleManager::class.java)
            if (lm != null) {
                lm.applicationLocales = when (language) {
                    AppLanguage.SYSTEM -> LocaleList.getEmptyLocaleList()
                    AppLanguage.ZH -> LocaleList.forLanguageTags("zh-Hans")
                    AppLanguage.EN -> LocaleList.forLanguageTags("en")
                }
            }
        }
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
        val cfg = buildLocalizedConfiguration(base.resources.configuration, lang)
        updateDefaultLocale(lang)
        return base.createConfigurationContext(cfg)
    }

    fun wrapActivityContext(
        activity: Context,
        baseConfig: Configuration,
        language: AppLanguage,
    ): Context {
        val cfg = buildLocalizedConfiguration(baseConfig, language)
        val localized = activity.createConfigurationContext(cfg)
        return LocalizedActivityContext(activity, localized)
    }

    fun localizedContext(ctx: Context): Context {
        val lang = _languageFlow.value
        val cfg = buildLocalizedConfiguration(ctx.resources.configuration, lang)
        return ctx.createConfigurationContext(cfg)
    }

    private fun buildLocalizedConfiguration(
        baseConfig: Configuration,
        language: AppLanguage,
    ): Configuration {
        val cfg = Configuration(baseConfig)
        when (language) {
            AppLanguage.SYSTEM -> {
                val sysLocales = Resources.getSystem().configuration.locales
                cfg.setLocales(sysLocales)
                val primary = if (!sysLocales.isEmpty) sysLocales[0] else Locale.getDefault()
                cfg.setLayoutDirection(primary)
            }
            AppLanguage.ZH -> {
                val locale = Locale.SIMPLIFIED_CHINESE
                cfg.setLocales(LocaleList(locale))
                cfg.setLayoutDirection(locale)
            }
            AppLanguage.EN -> {
                val locale = Locale.ENGLISH
                cfg.setLocales(LocaleList(locale))
                cfg.setLayoutDirection(locale)
            }
        }
        return cfg
    }

    private fun updateDefaultLocale(language: AppLanguage) {
        val target = when (language) {
            AppLanguage.SYSTEM -> {
                val sysLocales = Resources.getSystem().configuration.locales
                if (!sysLocales.isEmpty) sysLocales[0] else Locale.getDefault()
            }
            AppLanguage.ZH -> Locale.SIMPLIFIED_CHINESE
            AppLanguage.EN -> Locale.ENGLISH
        }
        if (target != null && Locale.getDefault() != target) {
            Locale.setDefault(target)
        }
    }
}
