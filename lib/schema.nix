# JSON Schema for vexos.json, generated from the option declarations in
# core/options.nix so the options are the single definition of the file
# (docs/adr/0003-host-state-in-one-json-file.md).
{ lib, schemaVersion }:
let
  inherit (lib) types;

  options =
    (lib.evalModules {
      modules = [ ../core/options.nix ];
    }).options.vexos;

  typeSchema =
    type:
    let
      name = type.name;
      bounds = builtins.match "integer between (-?[0-9]+) and (-?[0-9]+).*" type.description;
    in
    if name == "enum" then
      { enum = type.functor.payload.values; }
    else if name == "bool" then
      { type = "boolean"; }
    else if name == "str" || name == "nonEmptyStr" || name == "singleLineStr" then
      { type = "string"; } // lib.optionalAttrs (name != "str") { minLength = 1; }
    else if lib.hasPrefix "strMatching" name then
      {
        type = "string";
        # Nix matches the whole string; JSON Schema patterns match anywhere.
        pattern = "^(?:${type.functor.payload.pattern})$";
      }
    else if name == "locale" then
      {
        type = "string";
        enum = type.values;
      }
    else if name == "userName" then
      {
        type = "string";
        pattern = "^(?:${type.functor.payload.pattern})$";
        not.enum = type.reserved;
      }
    else if name == "secretFile" || name == "localPath" then
      {
        type = "string";
        pattern = "^(?:${type.functor.payload.pattern})$";
        not.pattern = "^(?:${type.forbidden})$";
      }
    else if name == "intBetween" then
      {
        type = "integer";
        # ints.between keeps its bounds only in the description text.
        minimum = lib.toInt (builtins.head bounds);
        maximum = lib.toInt (builtins.elemAt bounds 1);
      }
    else if name == "unsignedInt" then
      {
        type = "integer";
        minimum = 0;
      }
    else if name == "int" || lib.hasPrefix "int" name || lib.hasPrefix "unsignedInt" name then
      { type = "integer"; }
    else if name == "listOf" then
      {
        type = "array";
        items = typeSchema type.nestedTypes.elemType;
      }
    else if name == "nullOr" then
      {
        anyOf = [
          { type = "null"; }
          (typeSchema type.nestedTypes.elemType)
        ];
      }
    else if name == "submodule" then
      objectSchema (removeAttrs (type.getSubOptions [ ]) [ "_module" ])
    else
      throw "lib/schema.nix: no JSON Schema mapping for option type `${name}`";

  # Options without a default must be in the file, and so must any group
  # holding one.
  isRequired = o: if lib.isOption o then !(o ? default) else required o != [ ];
  required = opts: lib.attrNames (lib.filterAttrs (_: isRequired) opts);

  objectSchema = opts: {
    type = "object";
    additionalProperties = false;
    properties = lib.mapAttrs (
      _: o:
      if lib.isOption o then
        typeSchema o.type // lib.optionalAttrs (o ? description) { description = o.description; }
      else
        objectSchema o
    ) opts;
    required = required opts;
  };

  body = objectSchema options;

  # `then` applies when the file sets `path` to one of `values`.
  whenSet = path: values: consequence: {
    "if" = lib.foldr (key: inner: {
      required = [ key ];
      properties.${key} = inner;
    }) { enum = values; } path;
    "then" = consequence;
  };

  # One entry of storage.remote, by protocol (core/storage-remote.nix).
  shareRules = [
    (whenSet [ "type" ] [ "cifs" ] {
      required = [ "credentialsFile" ];
      properties.credentialsFile.type = "string";
      properties.export.pattern = "^[^/]*$";
    })
    (whenSet [ "type" ] [ "nfs" ] { properties.export.pattern = "^/"; })
  ];
in
body
// {
  "$schema" = "https://json-schema.org/draft/2020-12/schema";
  title = "VexOS host state (vexos.json)";
  properties = body.properties // {
    version = {
      const = schemaVersion;
      description = "Format version of this file. vexctl migrates older versions.";
    };
    "$schema" = {
      type = "string";
    };
  };
  required = [ "version" ] ++ body.required;
  # Mirrors the assertions of core/ and profiles/. What a schema cannot
  # express, comparing list entries, is in vexctl/src/state.rs.
  allOf = [
    (whenSet [ "role" ] [ "desktop" "htpc" ] { properties.display.const = true; })
    (whenSet [ "gaming" "enable" ] [ true ] { properties.display.const = true; })
    (whenSet [ "print3d" "enable" ] [ true ] {
      properties.display.const = true;
      properties.flatpak.properties.enable.const = true;
    })
    (whenSet [ "services" "adguard" "enable" ] [ true ] {
      properties.services.properties.pihole.properties.enable.const = false;
    })
    (whenSet [ "platform" ] [ "qemu" ] {
      properties.hardware.properties.asus.properties.enable.const = false;
    })
    { properties.storage.properties.remote.items.allOf = shareRules; }
    (whenSet [ "boot" "firmware" ] [ "bios" ] {
      properties.boot = {
        required = [ "device" ];
        properties.device.type = "string";
      };
    })
    (whenSet [ "boot" "loader" ] [ "grub" ] {
      properties.boot = {
        required = [ "firmware" ];
        properties.firmware.const = "bios";
      };
    })
  ];
}
