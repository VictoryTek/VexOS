# Locale and time zone, both set at install (docs/adr/0007-no-personal-data-and-sops-secrets.md).
{ config, ... }:
{
  i18n.defaultLocale = config.vexos.locale;
  time.timeZone = config.vexos.timeZone;
}
