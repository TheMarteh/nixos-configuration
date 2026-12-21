{ lib, ... }:

{
  # Virtual Machine Manager
  programs.virt-manager.enable = true;
  virtualisation.libvirtd.enable = true;
  virtualisation.spiceUSBRedirection.enable = true;

  # De libvirtd-module zet cloud-hypervisor altijd in het PATH van virtchd
  # (libvirt's cloud-hypervisor-driver), ook als je alleen QEMU gebruikt.
  # cloud-hypervisor 53.1 is als onveilig gemarkeerd (GHSA-v7p5-939x-236r)
  # en blokkeert dan de hele build. VM's draaien hier via QEMU, dus weg ermee.
  systemd.services.virtchd.path = lib.mkForce [ ];
}
