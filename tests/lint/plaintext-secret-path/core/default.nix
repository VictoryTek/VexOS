# Must be rejected: a secret file given as a literal path, singular or plural.
{
  services.example.passwordFile = "/var/lib/example/a/very/long/path/that/nixfmt/wraps/onto/the/next/line/password";
  services.other.environmentFiles = [ "/var/lib/other/env" ];
}
