import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../l10n/app_localizations.dart';
import 'models.dart';

/// The language chosen in Settings, as its code; '' follows the device. Set by AppSettings.
final appLanguage = ValueNotifier<String>('');

/// The language the app speaks: the one chosen, else the first of the device's that the app has (as
/// Flutter picks the screens'), else English. The device's country goes with its own language
/// (TMDB's titles for that country).
Locale get appLocale => localeFor(appLanguage.value, PlatformDispatcher.instance.locales);

/// [appLocale] with [chosen] in Settings ('' for none) on a device whose languages are [preferred].
@visibleForTesting
Locale localeFor(String chosen, List<Locale> preferred) {
  for (final device in preferred) {
    final speaks = chosen.isEmpty
        ? AppLocalizations.supportedLocales.any((l) => l.languageCode == device.languageCode)
        : chosen == device.languageCode;
    if (speaks) return device;
  }
  return Locale(chosen.isEmpty ? 'en' : chosen);
}

/// Keeps what speaks without a screen in the app's language: the name of what came without one.
void followAppLanguage() {
  void follow() => untitledName = lookupAppLocalizations(appLocale).untitled;
  follow();
  appLanguage.addListener(follow);
}

/// TMDB's language for [locale]: titles differ between countries ("es-MX", "es-ES"). The app's
/// languages only; any other gets English.
String tmdbLanguage(Locale locale) {
  final language = AppLocalizations.supportedLocales.any((l) => l.languageCode == locale.languageCode)
      ? locale.languageCode
      : 'en';
  final country = locale.countryCode ?? '';
  return RegExp(r'^[A-Z]{2}$').hasMatch(country) && language == locale.languageCode ? '$language-$country' : language;
}
