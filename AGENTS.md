# Repository context

- Read the README and relevant files before editing. Preserve its role as a
  concise repository description and keep changes within the requested scope.
- `flake.nix` discovers hosts from `hosts/` and constructs `nixosConfigurations`
  and `homeConfigurations`. `modules/system/` and `modules/home/` are imported for
  every host; `hosts/<name>/system/` and `hosts/<name>/home/` hold
  machine-specific modules. Never `import-tree` a directory containing both
  halves.
- A host exported as a NixOS configuration embeds the Home Manager module of the
  same name, so both halves of a machine share one directory.
- On NixOS hosts, switch with `run0 nixos-rebuild switch --flake .#<host>` so
  the host's NixOS configuration updates its embedded Home Manager module too.
  Reserve standalone `home-manager switch --flake .#<host>` for non-NixOS hosts
  or explicit requests.
- `hosts/ugly-rod/` and `hosts/MDR024/` include Disko configuration.
  `modules/system/secrets.nix` and `modules/home/sops.nix` integrate SOPS secrets
  from `secrets/system.yaml` and `secrets/home.yaml`.
- Validate affected hosts with `nix eval` on their
  `config.system.build.toplevel.drvPath`, disk changes on
  `config.system.build.diskoScript.drvPath`, and user-environment changes on
  `homeConfigurations.<name>.activationPackage.drvPath`. Existing CI checks are
  in `.github/workflows/evaluate-hosts.yml`.
