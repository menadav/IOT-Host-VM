#!/usr/bin/env bash
#
# Runs INSIDE the host VM (vm.sh sends it by SSH). Installs git, make,
# VirtualBox and Vagrant.

set -euo pipefail

readonly DONE_FILE="/var/lib/iot-provisioned"
readonly KEYRING="/usr/share/keyrings/hashicorp-archive-keyring.gpg"

[ -f "$DONE_FILE" ] && exit 0

echo "==> Installing git, make, VirtualBox and Vagrant (first time only)"
cloud-init status --wait >/dev/null || true

# The VM is disposable: do not wait for the disk after every single file.
# Without this, installing takes far longer on a mechanical disk.
echo force-unsafe-io | sudo tee /etc/dpkg/dpkg.cfg.d/iot-fast-install >/dev/null

export DEBIAN_FRONTEND=noninteractive
apt_get() { sudo -E apt-get -qq -o DPkg::Lock::Timeout=300 "$@" </dev/null; }

curl -fsSL https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor --yes -o "$KEYRING"
echo "deb [arch=amd64 signed-by=$KEYRING] https://apt.releases.hashicorp.com $(lsb_release -cs) main" |
    sudo tee /etc/apt/sources.list.d/hashicorp.list >/dev/null

apt_get update
# VirtualBox compiles its kernel module, so the headers must match the running kernel.
apt_get install -y "linux-headers-$(uname -r)" linux-headers-virtual
# No recommended packages: they bring the VirtualBox windows, useless without a desktop.
apt_get install -y --no-install-recommends git make virtualbox vagrant

vagrant --version
echo "VirtualBox $(VBoxManage --version | tail -n 1)"

if ! grep -qE 'vmx|svm' /proc/cpuinfo; then
    echo "WARNING: no nested virtualization here, Vagrant VMs will not start." >&2
fi
# VirtualBox 7.0 hides some CPU instructions (FMA, F16C), so x86-64-v3 systems do not boot inside.
if ! /lib64/ld-linux-x86-64.so.2 --help | grep 'x86-64-v3 (supported' >/dev/null; then
    echo "NOTE: this VM is not x86-64-v3: Rocky Linux 10 will not boot, choose another Vagrant box." >&2
fi

sudo touch "$DONE_FILE"
