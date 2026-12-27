# Closet server: ThinkPad X1 Carbon Gen 8, lid closed, Wi-Fi only, SSH only, bare metal.
# The battery is dead, so every power cut is a hard power-off, and nobody is around to
# press a key. Nothing here may leave the machine waiting for a person.
# These blocks ran on this hardware under NixOS 26.11 on 2026-12-27.
{ lib, pkgs, ... }:

{
  ## Remote access ------------------------------------------------------------

  # Key-only SSH; opens TCP 22 in the firewall.
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  users.users.rdahlke.openssh.authorizedKeys.keys = [
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQCgwp4UlGDw2To2opfrlrlqidPL/9sAQJVbpN9cXdQEcV8rxxnnTMRKM0t97U/7SEibXUqxHqXPq5rqjj+VvVQCkBxw/7Our1AEucd1oJmdLRpyfZQU6A8/lZAwP+ncm8OTrkpXCNeH+GAxi/Y724vlWPuGuPa6/WM/n1jqsIFnHPXakpuewvwGxalUA2/rK2enwXuKfEeNp/mzqGCE9gEmiw84XbgQPPLLQVAxE2YNaZQ19/xz9oCsv+56HZ2Wv/MnMvOdeaZ20Fcts6LGiSbFadYaYUT7KQeDb1xGFq943JRYyFEC7aEWTL99eaiY7Pui5MfH6hBQZ3adq0BJ5N81Wz88vAMVZGFB0GSJnjCoDRiKIMRuC/aBXzn5ocmoF13QcBOMr9Jk71ccxf0axQZBbKliajjGbwepr3gFwtaA/uZ8KsYwmuosQNFxjSgDyRm3yD4fUVHUuXWN0PL9C9vzXbacA5QGEWxwMKOu9TzY5AKMm6eWMahTVW3wh8Wy/bzle5Yav8j+wPPzy0/5XFgwKFq5tr03TrVPA88w81jzh6OfyyQOpHi4MI4gWwUC66PaW313BfSk4oC9LTkoySgL3IQLN4dCsZJVNa97qQ6/8lkoBzV5M+5O+jNKiyjtuG+qqrTZsowZS0VX4bHemfey5LhM70hbinTwguhxxqcE+w=="
  ];

  # User services start at boot, without a login.
  users.users.rdahlke.linger = true;

  # Makes `ssh rdahlke@<hostname>.local` work on the LAN.
  services.avahi = {
    enable = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
  };

  # Keep the radio from napping, and no modem support.
  networking.networkmanager.wifi.powersave = false;
  networking.modemmanager.enable = false;

  # Wi-Fi is the only link: if it is gone, restart it rather than wait for someone.
  systemd.services.wifi-recover = {
    description = "Restart NetworkManager when there is no network route";
    path = [ pkgs.iproute2 pkgs.gnugrep ];
    serviceConfig.Type = "oneshot";
    script = ''
      ip route show default | grep -q . && exit 0
      sleep 60
      ip route show default | grep -q . && exit 0
      echo "No default route for a minute; restarting NetworkManager."
      systemctl restart NetworkManager.service
    '';
  };
  systemd.timers.wifi-recover = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "10min";
      OnUnitInactiveSec = "5min";
    };
  };

  ## Staying up ---------------------------------------------------------------

  # Lid closed is the normal state, and the power button sits on the outside edge.
  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
    HandlePowerKey = "ignore";
  };

  # Never sleep, whatever asks for it.
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
  };

  # Reboot by itself after a hang (hardware watchdog) or a kernel crash.
  systemd.settings.Manager.RuntimeWatchdogSec = "60s";
  boot.kernel.sysctl = {
    "kernel.panic" = 10;
    "kernel.panic_on_oops" = 1;
  };

  # Compressed swap in RAM, and stop runaway user processes before SSH stalls.
  zramSwap.enable = true;
  systemd.oomd.enableUserSlices = true;

  ## Unattended boot ----------------------------------------------------------

  boot.kernelParams = [
    # Repair a dirty filesystem after a power cut instead of stopping to ask.
    "fsck.repair=yes"
    # Switch the panel off after a minute; it would otherwise stay lit under the lid.
    "consoleblank=60"
  ];

  # Never drop to a console-only shell. /boot is only needed when installing a generation.
  systemd.enableEmergencyMode = false;
  fileSystems."/boot".options = [ "nofail" ];

  # A new generation gets 3 attempts to prove itself (see trial-boot-check);
  # after that the boot loader goes back to the previous one.
  boot.loader.systemd-boot = {
    configurationLimit = 10;
    bootCounting.enable = true;
  };

  # Runs only while a new generation is on trial: if it has not brought up SSH and
  # a network route within 5 minutes, reboot, which uses up one of its attempts.
  systemd.services.trial-boot-check = {
    description = "Reject a new generation that is not reachable";
    requiredBy = [ "boot-complete.target" ];
    before = [ "boot-complete.target" ];
    after = [
      "NetworkManager.service"
      "sshd.service"
    ];
    path = [
      pkgs.iproute2
      pkgs.gnugrep
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for _ in $(seq 60); do
        if systemctl is-active --quiet sshd.service && ip route show default | grep -q .; then
          exit 0
        fi
        sleep 5
      done
      # This variable exists only while the boot loader is counting attempts.
      for counter in /sys/firmware/efi/efivars/LoaderBootCountPath-*; do
        if [ -e "$counter" ]; then
          echo "No SSH or network after 5 minutes on a trial boot; rebooting."
          systemctl reboot --no-block
        fi
      done
      exit 1
    '';
  };

  ## Fan ----------------------------------------------------------------------

  # This laptop's own automatic fan control is broken in the "balanced" profile
  # (fan stays off even at 85 C). It works in "performance", but that never stops
  # the fan and makes the CPU about 19% slower. (Measured 2026-12-27.)
  # So: balanced with thinkfan in charge, off when cool and on early when warm.
  services.thinkfan = {
    enable = true;
    levels = [
      # speed, step down below (C), step up above (C)
      [ 0 0 50 ]
      [ 2 42 56 ]
      [ 4 50 62 ]
      [ 7 56 70 ]
      [ "level full-speed" 64 32767 ]
    ];
  };
  systemd.services.thinkfan = {
    startLimitIntervalSec = 0; # never give up restarting it
    serviceConfig = {
      Restart = lib.mkForce "always";
      RestartSec = lib.mkForce "5s";
      ExecStartPost = "${pkgs.runtimeShell} -c 'echo balanced > /sys/firmware/acpi/platform_profile'";
      # Whenever thinkfan is not running, use the profile whose own fan control works.
      ExecStopPost = "${pkgs.runtimeShell} -c 'echo performance > /sys/firmware/acpi/platform_profile'";
    };
  };

  ## Maintenance --------------------------------------------------------------

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };
}
