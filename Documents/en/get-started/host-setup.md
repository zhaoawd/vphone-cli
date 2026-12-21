# Host Setup

With no saved backend, every model — including [iPhone Duo](../machines/iphone-duo.md) — uses `hypervisor`. Both normal and DFU launches use the selected backend.

`hypervisor` runs `vphone-hv` with SIP enabled and requires no AMFI allowlist. Pass `--backend pv3` when you need the legacy PV=3 backend; see [Legacy Host Setup](legacy-sip-host-setup.md).

Hypervisor requires a physical Apple Silicon Mac running macOS 15.2 or later.

## Recommended: Full SIP with `VPhoneHypervisor` (`vphone-hv`)

`VPhoneHypervisor` ships as `VPhone.bundle/Contents/MacOS/vphone-hv` and can also be built separately. It uses `Hypervisor.framework` and the public `com.apple.security.hypervisor` entitlement. Run `vphone-cli cfw install`, `cfw update-environment` and `cfw update-kernel` as the VM owner with the VM stopped. Launchpad still uses its privileged helper.

### Requirements

- **Full SIP enabled** (`csrutil status` reports `System Integrity Protection status: enabled.`).
- **Xcode Command Line Tools** (`xcode-select --install`) for standalone builds — full Xcode, Python, and Homebrew are not required at runtime.

### Using `vphone-cli` under Full SIP

```sh
vphone-cli host preflight                         # verifies vphone-hv (hypervisor) under Full SIP
vphone-cli vm create myphone --template <id>      # clones and boots from a template under Full SIP
vphone-cli vm launch myphone --backend hypervisor
vphone-cli vm config myphone --backend pv3        # switch one VM to PV=3 advanced research mode
vphone-cli vm config myphone --backend hypervisor # switch back to Full-SIP hypervisor backend
```

### Standalone build and entitlement check

```sh
cd VPhoneHypervisor
make clean && make
codesign -d --entitlements - ./vphone-hv
```

The signed binary carries only:

```xml
com.apple.security.hypervisor = true
```

### Run a guest under Full SIP

Stage firmware files (`.im4p`, `.img4`, or unwrapped `.raw` — auto-detected) plus `OpenSEP.bin` into a directory (e.g. `./fw`), then run:

```sh
# Dual-core CloudOS boot (VirtIO-PCI + Metal ParavirtualizedGraphics + OpenSEP)
./vphone-hv --fw-dir ./fw --smp 2 --png frame.png --wd 16

# Quad-core AP SMP (4 AP vCPUs + OpenSEP = 5 concurrent vCPUs)
./vphone-hv --fw-dir ./fw --smp 4 --png frame.png --wd 14

# Concurrent real Apple SEPOS in TZ0 alongside dual-core XNU
./vphone-hv --fw-dir ./fw --smp 2 --sepos-preboot --png frame.png --wd 16

# Direct PCIe VirtIO-blk APFS root boot (4 GiB DRAM, no RAMDisk)
./vphone-hv --fw-dir ./fw --smp 2 --dram-mb 4096 --boot-disk \
  --disk /path/to/Disk.img --boot-manifest-hash <96-hex-char-uuid> --wd 30
```

See the [`VPhoneHypervisor` manual](../../../VPhoneHypervisor/README.md) and the [Full-SIP verification report](../../../Research/Host/sip_free_hypervisor_vphone600_verification.md) for architecture details and the multi-generation Apple Silicon compatibility matrix.

## Legacy backend: `Virtualization.framework` PV=3 (`vphone-vm`)

The older `VPhone.bundle` (`vphone-vm`) and Launchpad PV=3 backend relies on Apple-private `Virtualization.framework` entitlements, which require booting into macOS Recovery (`csrutil enable --without debug` and `csrutil allow-research-guests enable`) plus `vphone-escalator` allowlisting.

Those instructions are preserved in **[Legacy Host Setup (SIP Relaxation / PV=3)](legacy-sip-host-setup.md)**.

## See also

- [Legacy Host Setup (SIP Relaxation / PV=3)](legacy-sip-host-setup.md)
- [Quick Start](quick-start.md)
- [Create and Run a VM](../machines/create-and-run.md)
- [Troubleshooting](../help/troubleshooting.md)
