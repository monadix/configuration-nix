{ config, lib, inputs, pkgs, ... }:
{
  imports = [
    inputs.disko.nixosModules.default
    ./disko.nix
  ];

  networking.hostName = "ugly-rod";
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

  boot = {
    tmp.cleanOnBoot = true;
    initrd.availableKernelModules = [ "xhci_pci" "nvme" "usb_storage" "usbhid" "sd_mod" ];
    kernelModules = [ "kvm-intel" ];

    loader = {
      grub = {
        enable = true;
        device = "nodev";
        efiSupport = true;
        efiInstallAsRemovable = true;
        useOSProber = false;
        configurationLimit = 20;
      };
      efi = {
        canTouchEfiVariables = false;
        efiSysMountPoint = "/boot";
      };
    };
  };

  hardware = {
    enableRedistributableFirmware = true;
    cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
    graphics = {
      enable = true;
      enable32Bit = true;
      extraPackages = [ pkgs.intel-media-driver ];
    };
    bluetooth.enable = true;
  };

  services.fprintd.enable = true;

  powerManagement.resumeCommands = ''
    ${pkgs.systemd}/bin/systemctl --no-block try-restart fprintd.service
  '';

  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="backlight", \
      RUN+="${pkgs.coreutils}/bin/chgrp video /sys/class/backlight/%k/brightness", \
      RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/backlight/%k/brightness"
  '';

  services.blueman.enable = true;
  services.tlp.enable = true;
  services.upower.enable = true;
  services.fwupd.enable = true;
}
