These RPMs were removed from rpm-repo so this command can install every
file that remains there:

  sudo dnf localinstall -y rpm-repo/*.rpm

They cannot be in that same transaction on RHEL 10.0.

- nodejs-22 needs nodejs-libs, which is not in the bundle, and it
  conflicts with nodejs-24.
- glibc is 2.39-128 and glibc-devel requires glibc 2.39-121.
- container-selinux 2.248 and nfs-utils require selinux-policy >= 42.
  The host policy is 40.x. Upgrading policy without the rest of the
  10.2 policy set is what made the earlier dnf transaction fail.
- device-mapper 1.02.210 does not match the installed device-mapper-event
  and lvm2, which are not in this bundle.
- libnfsidmap causes the installed sssd-common 2.10.2 to require
  sssd-nfs-idmap 2.10.2. The bundle only has sssd-nfs-idmap 2.12, and
  that build conflicts with sssd-common 2.10.
- The other files are a partial el10_2 OS dump (glibc, systemd, openssl,
  rpm, python, openssh, and the rest). Installing them without the
  matching subpackages removes or breaks the installed OS.

nfs-utils and libnfsidmap stay in this directory so `dnf localinstall
rpm-repo/*.rpm` does not roll back. Install those two with rpm --nodeps
after that command. The manual does this. install-rpms.sh reads this
directory and does the same.

These related packages are in rpm-repo and install with the dnf command:
rpcbind, gssproxy, libevent, libev, libverto, libverto-libev, libtirpc,
keyutils, keyutils-libs, quota, quota-nls, json-c, cracklib,
cracklib-dicts, libpwquality, and the libini_config stack.

Do not install device-mapper, cryptsetup, selinux-policy, or
sssd-nfs-idmap from this directory over the RHEL 10.0 copies.
