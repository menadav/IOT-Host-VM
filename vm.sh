#!/usr/bin/env bash
#
# Creates and manages a persistent Ubuntu Server virtual machine.
#
#   bash vm.sh            create it (first time only), start it and connect by SSH
#   bash vm.sh stop       shut it down; everything inside is kept
#   bash vm.sh status     show its state
#   bash vm.sh destroy    delete it and everything inside (asks first)
#   bash vm.sh key        copy your SSH key into it, to use git over SSH from inside
#   bash vm.sh forget     forget a VM whose files are on another computer (asks first)
#
# Needs VirtualBox, already installed, on an Intel/AMD Linux or macOS computer.
# It never uses sudo on this computer.
# Settings can be overridden the first time, e.g.:
#   VM_RAM=5120 VM_DIR=/path/with/space bash vm.sh

set -euo pipefail

VM_NAME="${VM_NAME:-iot}"
VM_CPUS="${VM_CPUS:-4}"
VM_RAM="${VM_RAM:-}"            # MB, half of this computer by default (8192 at most)
VM_DISK="${VM_DISK:-61440}"     # MB, grows on demand
SSH_PORT="${SSH_PORT:-2222}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"  # only used by the key command
# VM_DIR holds the disk, the SSH key and the downloaded image: see choose_vm_dir.

readonly GUEST_USER="iot"
readonly IMAGE_URL="https://cloud-images.ubuntu.com/noble/current"
readonly IMAGE="noble-server-cloudimg-amd64.vmdk"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly MIN_FREE_GB=20
creating=false

log() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

vm_exists() { VBoxManage showvminfo "$VM_NAME" >/dev/null 2>&1; }
vm_state()  { VBoxManage showvminfo "$VM_NAME" --machinereadable | sed -n 's/^VMState="\(.*\)"$/\1/p'; }
guest()     { ssh -F "$SSH_CONFIG" "$VM_NAME" "$@"; }

check_requirements() {
    command -v VBoxManage >/dev/null || die "VirtualBox is not installed on this computer"
    [ "$(uname -m)" = "x86_64" ] || die "this script needs an Intel/AMD computer (found $(uname -m))"
}

# goinfre belongs to one computer, but the VirtualBox VM list follows your home.
# On another computer the VM is listed as "<inaccessible>": say so, do not make a new one.
lost_vm_uuid() {
    local uuid
    for uuid in $(VBoxManage list vms 2>/dev/null | sed -n 's/^"<inaccessible>" {\(.*\)}$/\1/p'); do
        if VBoxManage showvminfo "$uuid" 2>/dev/null | grep -q "^Config file:.*/$VM_NAME/$VM_NAME\.vbox$"; then
            echo "$uuid"
            return
        fi
    done
}

check_vm_is_here() {
    [ -z "$(lost_vm_uuid)" ] ||
        die "the files of '$VM_NAME' are not on this computer. Go back to the one where you created it,
       or forget it and start a new one with: bash vm.sh forget"
}

# An existing VM knows its own folder. For a new one, the home folder
# may be too small, so prefer goinfre (local disk), then sgoinfre (network disk).
choose_vm_dir() {
    local config base
    check_vm_is_here
    config="$(VBoxManage showvminfo "$VM_NAME" --machinereadable 2>/dev/null | sed -n 's/^CfgFile="\(.*\)"$/\1/p' || true)"
    if [ -n "$config" ]; then
        VM_DIR="$(dirname "$(dirname "$config")")"
    elif [ -z "${VM_DIR:-}" ]; then
        VM_DIR="$HOME/iot-vm"
        for base in /goinfre /sgoinfre; do
            if [ -d "$base" ] && mkdir -p "$base/$USER" 2>/dev/null && [ -w "$base/$USER" ]; then
                VM_DIR="$base/$USER/iot-vm"
                break
            fi
        done
    fi
    SSH_CONFIG="$VM_DIR/ssh_config"
}

choose_ram() {
    local total available
    if [ -r /proc/meminfo ]; then
        total="$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)"
        available="$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)"
    else
        total="$(($(sysctl -n hw.memsize) / 1048576))"
        available="$total"
    fi
    if [ -z "$VM_RAM" ]; then
        VM_RAM=$((total / 2))
        [ "$VM_RAM" -le 8192 ] || VM_RAM=8192
    fi
    if [ "$available" -lt "$VM_RAM" ]; then
        log "Warning: only $available MB of RAM are free now and the VM can use $VM_RAM. Close the browser and other programs."
    fi
}

check_free_space() {
    local free_gb
    free_gb="$(df -Pk "$VM_DIR" | awk 'NR == 2 {print int($4 / 1048576)}')"
    [ "$free_gb" -ge "$MIN_FREE_GB" ] ||
        die "only $free_gb GB free in $VM_DIR, $MIN_FREE_GB needed. Choose another place: VM_DIR=/path bash vm.sh"
}

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

download_image() {
    [ -f "$VM_DIR/$IMAGE" ] && return
    log "Downloading Ubuntu Server 24.04 (about 550 MB)"
    curl -fL --progress-bar -o "$VM_DIR/$IMAGE.part" "$IMAGE_URL/$IMAGE"
    local expected
    expected="$(curl -fsSL "$IMAGE_URL/SHA256SUMS" | awk -v f="*$IMAGE" '$2 == f {print $1}')"
    [ "$(sha256 "$VM_DIR/$IMAGE.part")" = "$expected" ] || die "the image checksum does not match, run the script again"
    mv "$VM_DIR/$IMAGE.part" "$VM_DIR/$IMAGE"
}

# cloud-init reads this small CD on first boot: it creates the user and allows our SSH key.
create_seed() {
    local seed="$VM_DIR/seed"
    mkdir -p "$seed"
    [ -f "$VM_DIR/id_ed25519" ] || ssh-keygen -q -t ed25519 -N '' -C "$VM_NAME" -f "$VM_DIR/id_ed25519"

    printf 'instance-id: %s\nlocal-hostname: %s\n' "$VM_NAME" "$VM_NAME" > "$seed/meta-data"
    cat > "$seed/user-data" <<EOF
#cloud-config
users:
  - name: $GUEST_USER
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - $(cat "$VM_DIR/id_ed25519.pub")
EOF

    rm -f "$VM_DIR/seed.iso"
    if command -v hdiutil >/dev/null; then
        hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$VM_DIR/seed.iso" "$seed"
    elif command -v python3 >/dev/null; then
        python3 "$SCRIPT_DIR/make_seed_iso.py" "$VM_DIR/seed.iso" "$seed/meta-data" "$seed/user-data"
    else
        die "python3 is needed to build the first-boot CD"
    fi
}

write_ssh_config() {
    cat > "$SSH_CONFIG" <<EOF
Host $VM_NAME
    HostName 127.0.0.1
    Port $SSH_PORT
    User $GUEST_USER
    IdentityFile "$VM_DIR/id_ed25519"
    IdentitiesOnly yes
    UserKnownHostsFile "$VM_DIR/known_hosts"
    StrictHostKeyChecking accept-new
    LogLevel ERROR
EOF
    rm -f "$VM_DIR/known_hosts"
}

# Never leave a half-built VM behind: the next run would take it for a finished one.
undo_failed_creation() {
    if $creating; then
        VBoxManage unregistervm "$VM_NAME" --delete >/dev/null 2>&1 || true
    fi
}

create_vm() {
    local disk="$VM_DIR/$VM_NAME/disk.vdi"
    mkdir -p "$VM_DIR"
    chmod 700 "$VM_DIR"  # goinfre is shared with other users
    log "Everything will be saved in $VM_DIR"
    check_free_space
    choose_ram
    download_image
    create_seed
    write_ssh_config

    log "Creating VM '$VM_NAME' ($VM_CPUS CPUs, $VM_RAM MB RAM, $VM_DISK MB disk)"
    creating=true
    trap undo_failed_creation EXIT
    VBoxManage createvm --name "$VM_NAME" --ostype Ubuntu_64 --basefolder "$VM_DIR" --register >/dev/null
    # --nested-hw-virt lets Vagrant run VMs inside this one.
    VBoxManage modifyvm "$VM_NAME" \
        --cpus "$VM_CPUS" --memory "$VM_RAM" --vram 16 --graphicscontroller vmsvga \
        --ioapic on --nested-hw-virt on --audio-driver none \
        --nic1 nat --natpf1 "ssh,tcp,127.0.0.1,$SSH_PORT,,22" \
        --uart1 0x3F8 4 --uartmode1 file "$VM_DIR/$VM_NAME/console.log"
    VBoxManage clonemedium disk "$VM_DIR/$IMAGE" "$disk" --format VDI
    VBoxManage modifymedium disk "$disk" --resize "$VM_DISK"
    VBoxManage storagectl "$VM_NAME" --name SATA --add sata --portcount 2
    VBoxManage storageattach "$VM_NAME" --storagectl SATA --port 0 --device 0 --type hdd --medium "$disk"
    VBoxManage storageattach "$VM_NAME" --storagectl SATA --port 1 --device 0 --type dvddrive --medium "$VM_DIR/seed.iso"
    # Forget the downloaded image, so that only the file stays in cache.
    VBoxManage closemedium disk "$VM_DIR/$IMAGE" >/dev/null 2>&1 || true
    creating=false
}

wait_for_ssh() {
    log "Waiting for SSH"
    local deadline=$((SECONDS + 300))
    until guest -o ConnectTimeout=5 -o BatchMode=yes true </dev/null &>/dev/null; do
        [ "$SECONDS" -lt "$deadline" ] || die "no SSH after 5 minutes, see $VM_DIR/$VM_NAME/console.log"
        sleep 2
    done
}

start_vm() {
    [ "$(vm_state)" = "running" ] && return
    log "Starting VM '$VM_NAME'"
    VBoxManage startvm "$VM_NAME" --type headless
}

cmd_up() {
    vm_exists || create_vm
    [ -f "$SSH_CONFIG" ] || die "VM '$VM_NAME' exists but was not created by this script (no $SSH_CONFIG)"
    start_vm
    wait_for_ssh
    # Safe to repeat: provision.sh does nothing once it has finished.
    guest 'bash -s' < "$SCRIPT_DIR/provision.sh"
    log "Connected to '$VM_NAME'. Type 'exit' to leave; the VM keeps running."
    exec ssh -F "$SSH_CONFIG" "$VM_NAME"
}

# Your personal key is only copied when you ask for it, and never over another one.
cmd_key() {
    local name
    name="$(basename "$SSH_KEY")"
    vm_exists || die "VM '$VM_NAME' does not exist"
    [ "$(vm_state)" = "running" ] || die "VM '$VM_NAME' is not running, start it with: bash vm.sh"
    [ -f "$SSH_KEY" ] && [ -f "$SSH_KEY.pub" ] ||
        die "no key in $SSH_KEY. Choose another one: SSH_KEY=/path/to/key bash vm.sh key"
    if guest "test -e '.ssh/$name'" </dev/null; then
        die "the VM already has a key in ~/.ssh/$name, it was not changed"
    fi
    scp -q -p -F "$SSH_CONFIG" "$SSH_KEY" "$SSH_KEY.pub" "$VM_NAME:.ssh/"
    guest "chmod 600 '.ssh/$name'" </dev/null
    log "Key copied to ~/.ssh/$name in '$VM_NAME'. Anyone who can enter the VM can use it."
}

cmd_stop() {
    vm_exists || die "VM '$VM_NAME' does not exist"
    [ "$(vm_state)" = "running" ] || { log "Already stopped"; return; }
    log "Shutting down '$VM_NAME'"
    VBoxManage controlvm "$VM_NAME" acpipowerbutton
    local deadline=$((SECONDS + 120))
    while [ "$(vm_state)" = "running" ]; do
        [ "$SECONDS" -lt "$deadline" ] || die "still running after 2 minutes"
        sleep 2
    done
    log "Stopped. Your work is kept: run bash vm.sh to come back."
}

cmd_status() {
    if vm_exists; then echo "$VM_NAME: $(vm_state)"; else echo "$VM_NAME: not created"; fi
}

cmd_destroy() {
    vm_exists || die "VM '$VM_NAME' does not exist"
    local answer
    read -r -p "Delete '$VM_NAME' and EVERYTHING inside it? Type its name to confirm: " answer
    [ "$answer" = "$VM_NAME" ] || die "cancelled"
    [ "$(vm_state)" = "running" ] && VBoxManage controlvm "$VM_NAME" poweroff
    sleep 2
    VBoxManage unregistervm "$VM_NAME" --delete
    log "Deleted. The downloaded image stays in $VM_DIR to make the next creation faster."
}

# Only removes the VM from the VirtualBox list: its files are on another computer.
cmd_forget() {
    local uuid answer
    uuid="$(lost_vm_uuid)"
    if [ -z "$uuid" ]; then
        vm_exists && die "the files of '$VM_NAME' are on this computer. To delete it use: bash vm.sh destroy"
        die "there is no VM '$VM_NAME' to forget"
    fi
    read -r -p "Forget '$VM_NAME'? Its files on the other computer are not deleted. Type its name to confirm: " answer
    [ "$answer" = "$VM_NAME" ] || die "cancelled"
    VBoxManage unregistervm "$uuid"
    log "Forgotten. Run bash vm.sh to create a new one here."
}

check_requirements
# A forgotten VM has no files here, so there is no folder to choose.
[ "${1:-up}" = "forget" ] || choose_vm_dir
case "${1:-up}" in
    up)      cmd_up ;;
    stop)    cmd_stop ;;
    status)  cmd_status ;;
    destroy) cmd_destroy ;;
    key)     cmd_key ;;
    forget)  cmd_forget ;;
    *)       die "unknown command '$1' (use: up, stop, status, destroy, key, forget)" ;;
esac
