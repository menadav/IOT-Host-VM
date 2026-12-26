# IoT Host VM

Creates an Ubuntu Server virtual machine with one command, ready to use and persistent:
everything inside is kept when you shut it down.

## What you get

- Ubuntu Server 24.04, without a desktop
- git, make, VirtualBox and Vagrant installed
- SSH access without a password
- Nested virtualization, so the VM can run other VMs inside

## Requirements

- Linux or macOS on an Intel/AMD computer, with virtualization enabled
- VirtualBox 7.0 or newer
- `make`, `curl`, `ssh` and, on Linux, `python3`
- 20 GB of free disk
- 8 GB of RAM
- Internet connection the first time

`sudo` is not needed on your computer.

## Usage

```bash
git clone git@github.com:menadav/IOT-Host-VM.git
cd IOT-Host-VM
make
```

The first run downloads Ubuntu and installs everything: about 10 minutes on a mechanical
disk. After that, starting the VM takes about 30 seconds.

| Command | What it does |
|---|---|
| `make` or `make up` | Creates the VM the first time, then starts it and connects by SSH |
| `make stop` | Shuts it down and keeps everything inside |
| `make restart` | Shuts it down, starts it again and connects |
| `make status` | Shows its state |
| `make destroy` | Deletes it and everything inside (asks first) |
| `make key` | Copies your SSH key into the VM, to clone and push from inside |
| `make forget` | Forgets a VM whose files are on another computer (asks first) |

Type `exit` to leave the VM. It keeps running until you stop it.
If the last command you ran inside failed, `make` prints `Error` when you leave: it is harmless.

Without `make`, run the script directly: `bash vm.sh`, `bash vm.sh stop`, and so on.

## Using git over SSH inside the VM

The VM does not have your SSH key, so `git clone git@github.com:...` fails inside it with
`Permission denied (publickey)`. With the VM running, copy your key from another terminal
of your computer:

```bash
make key
```

It copies `~/.ssh/id_ed25519`. For another key: `make key SSH_KEY=/path/to/key`.
The key stays in the VM's disk, so only do this in a VM that nobody else uses.

## Changing computers

If you run `make` on a different computer, you may see this:

```
Error: the files of 'iot' are not on this computer.
```

VirtualBox remembers the VM, but its files are on the computer where you created it.

- **To keep your work**, go back to that computer and run `make` there.
- **To start again here** with a new, empty VM:

  ```bash
  make forget
  make
  ```

`forget` does not delete the files on the other computer, and it does not move your work
to the new one: push it to git first.

## Settings

Optional, only for the first run:

```bash
make VM_RAM=4096 VM_CPUS=4 VM_DIR=/path/with/space
```

| Setting | Default |
|---|---|
| `VM_RAM` | Half of the computer's RAM, 8192 MB at most |
| `VM_CPUS` | 4 |
| `VM_DISK` | 61440 MB, it grows on demand |
| `VM_DIR` | `/goinfre/$USER/iot-vm` or `/sgoinfre/$USER/iot-vm` if available, otherwise `~/iot-vm` |

## Files

| File | Job |
|---|---|
| `Makefile` | Short rules that call `vm.sh` |
| `vm.sh` | Creates, starts, stops and deletes the VM |
| `make_seed_iso.py` | Builds the first-boot CD that creates the user and allows the SSH key |
| `provision.sh` | Installs the tools inside the VM |
