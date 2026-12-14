# configuration-nix

NixOS system configurations and the matching Home Manager user environments.

`modules/system/` contains system configuration applied to every host;
`modules/home/` contains user-environment configuration applied to every host.
`hosts/<name>/` holds the machine-specific differences, split into an optional
`system/` and an optional `home/` directory. The directory name is the join key:
a host with both halves is exported as both `nixosConfigurations.<name>` and
`homeConfigurations.<name>`, and the NixOS host embeds the Home Manager module
of the same name.

The same flake evaluates the Home Manager half standalone:

```
nix run home-manager -- switch --flake .#<name>
```

Standalone use needs Nix with flakes enabled, an `x86_64-linux` Linux
environment, and the `monadix` account at `/home/monadix`. It also needs access
to the SOPS age key at `~/.config/sops/age/keys.txt`, a systemd user session,
FUSE support for the Zed wrapper, and an X11 graphical environment for the
desktop configuration.

SOPS secrets live in `secrets/system.yaml` and `secrets/home.yaml`; `.sops.yaml`
holds the shared recipient list.
