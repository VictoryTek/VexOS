# Desktop security: fail2ban on the SSH jail, with repeat offenders banned for a week.
{
  services.fail2ban = {
    enable = true;
    maxretry = 5;
    bantime = "1h";
    jails.recidive.settings = {
      enabled = true;
      filter = "recidive";
      maxretry = 3;
      findtime = 86400;
      bantime = 604800;
    };
  };
}
