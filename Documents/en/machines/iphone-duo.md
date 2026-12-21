# iPhone Duo displays

Set the display mode of an iPhone Duo (`iPhone19,4`). Stop the machine before changing its configuration.

```sh
vphone-cli vm config duo --display fold
vphone-cli vm config duo --display outer
vphone-cli vm config duo --display inner
```

The choice takes effect on the next launch. Run `vm info duo` to check the saved choice. Other iPhone models reject `--display`.

| Choice | Display | Required guest patches |
| --- | --- | --- |
| `fold` | Fold between the cover and inner displays | Enable the fold display patch. |
| `outer` | Static cover display, 1398×2034 at 460 ppi | Disable the fold display patch. |
| `inner` | Static inner display, 2007×2853 at 460 ppi | Disable the fold display patch and enable the optional inner cutout patch on iOS 27.1. |

The default is `fold`. In that mode, the VM starts on the cover panel and the guest switches displays through `display.posture`.

`vm config --display` changes the saved display configuration. Run `vphone-cli fw patches duo` to check the guest patches, keep existing overrides when changing the selection, and follow the [guest patch update procedure](../../../Research/Firmware/post_creation_patch_changes.md) while the VM is off. The optional patch `system-springboard-exp-inner_cutout` is disabled in `standard` and SystemHook skips it while the fold display library is installed.

See the [Duo verification record](../../../Research/Integration/duo_m5_20261030/README.md) for the configurations and builds tested.

## Backend selection

When `config.plist` identifies an iPhone Duo (`guestProductType` is `iPhone19,4`) and omits `backend`, the VM uses `hypervisor`. A saved `backend` takes precedence over the default, so machines saved with `pv3` stay on `pv3`. Changing `--display` preserves this setting.

Use `vm launch` to override the backend for one normal or DFU boot. Use `vm config` on a stopped VM to save it. New machines created with `vm create` use Hypervisor from DFU through first boot by default; pass `--backend pv3` to create a PV=3 machine instead.

```sh
vphone-cli vm launch duo --backend pv3          # Use PV=3 once
vphone-cli vm config duo --backend hypervisor   # Save Hypervisor
vphone-cli vm config duo --backend pv3          # Save PV=3
```
