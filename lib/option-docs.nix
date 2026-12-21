# Markdown reference of every `vexos.*` option, generated from the
# declarations in core/options.nix (docs/adr/0010-decision-records-and-present-tense-docs.md).
{ lib }:
let
  options =
    (lib.evalModules {
      modules = [ ../core/options.nix ];
    }).options.vexos;

  cell = s: lib.replaceStrings [ "|" "\n" ] [ "\\|" " " ] s;

  flatten =
    path: opts:
    lib.concatLists (
      lib.mapAttrsToList (
        name: o:
        if lib.isOption o then
          [
            {
              path = path ++ [ name ];
              inherit o;
            }
          ]
        else
          flatten (path ++ [ name ]) o
      ) opts
    );

  row =
    { path, o }:
    let
      default =
        if o ? default then
          "`${cell (lib.generators.toPretty { multiline = false; } o.default)}`"
        else
          "required";
    in
    "| `vexos.${lib.concatStringsSep "." path}` | `${cell o.type.description}` | ${default} | ${cell (o.description or "")} |";
in
lib.concatStringsSep "\n" (
  [
    "# Options"
    ""
    "Generated from `core/options.nix` by `scripts/ci/check-option-docs.sh --write`; do not edit by hand."
    "Each option is a key of `vexos.json`. A default is the one in `core/`; a role may set its own."
    ""
    "| Option | Type | Default | Description |"
    "| --- | --- | --- | --- |"
  ]
  ++ map row (flatten [ ] options)
  ++ [ "" ]
)
