# Test instrumentation gives root an empty password for debugging at priority
# 150. Remove that file so the guest uses the role's own password setting.
{ lib, ... }:
{
  users.users.root.hashedPasswordFile = lib.mkOverride 100 null;
}
