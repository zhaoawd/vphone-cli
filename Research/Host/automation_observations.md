# Automation request and observation semantics

The VM's host control socket accepts one JSON line per connection. To discover
support, send a caller-generated top-level `request_id` with `capabilities`.

```json
{"t":"capabilities","request_id":"probe-1"}
```

Check the echoed ID and the flags in `automation` (`request_id`, `input_receipt`
and `screenshot_capture`). These flags describe the host. Guest RPC support
depends on the guest's method declarations. A missing field supplies no
evidence about the corresponding operation.

Each example below is a separate request.

```json
{"t":"tap","x":140,"y":320,"request_id":"tap-1","screen":false}
{"t":"screenshot","save":false,"request_id":"frame-1"}
{"t":"rpc","method":"ui.element.attributes","params":{"identifier":"search","observation":true},"request_id":"read-1"}
```

## Correlation and input

Omit the top-level ID to keep the existing host reply shape. A supplied ID
must be a nonblank string up to 128 UTF-8 bytes without control characters.
The host rejects invalid IDs before dispatch. Accepted IDs are echoed on
success and command errors. Framing errors, server shutdown and the interactive
`shell` stream are outside this contract. The ID is local to the host reply.
It leaves guest parameters, including the cancellation ID in
`shell.exec`'s `params.request_id`, untouched. Reusing an ID can execute
an operation twice.

With an ID, `tap`, `swipe`, `key`, `hostkey`, `type` and `rpc` return a
top-level `receipt` alongside the existing `ok`, optional `result`, `error`,
`guest_error` and `image`. The receipt never contains typed text.

| Field | Value | Evidence |
| --- | --- | --- |
| `dispatch` | `rejected` | A local precondition prevented dispatch. |
| | `dispatched` | The host handed input to its input path, or the RPC returned successfully. Events may still be queued. |
| | `failed` | The guest reported a failure. Partial effects remain possible. |
| | `unknown` | Completion is uncertain, for example after a transport timeout. |
| `preview` | `not_requested` | Screen capture was disabled. It defaults off for RPC and on for these input commands. |
| | `not_attempted` | The command did not reach the preview step. |
| | `captured` | A compact JPEG is present in `image`. |
| | `unavailable` | The preview attempt returned no image. The dispatch result stands. |

`type` sets the guest clipboard. The receipt does not verify insertion,
gesture completion, application handling or a display refresh. Check the
resulting state independently before deciding whether to repeat an action.
A lost reply also leaves execution uncertain.

## Screenshot and AX evidence

A successful explicit `screenshot` with an ID adds `result.capture` next to
`result.screen`. Its UUID `capture_id` identifies this acquisition. Two requests
may read the same pixels even when their IDs differ.

- `source` is `hv_framebuffer`, `display.capture_active` or `guest_screenshot_jpeg`.
  `orientation_degrees` records the display orientation. `display_id` and
  `point_scale` appear when available in the screen descriptor.
- `source_verified` covers display identity checks only. Standard displays
  use matching source metadata before and after acquisition. Duo native
  captures additionally match the reported source to the active panel.
  Duo JPEG fallback can describe the current panel while the JPEG's
  source remains unverified. No check here establishes content freshness.
- `lossless` covers a saved PNG from a framebuffer or native panel capture.
  A JPEG re-encoded as PNG and a preview-only request both report false.
  `fallback_reason` identifies a crop, rotation, unavailable or mismatched
  framebuffer, or unavailable or unsupported native capture. A detected
  panel change still fails the request.
- A native reply may supply `source_attempts` and a valid `guest_render`
  interval. The host never estimates guest time from the host clock.

Intervals use `started_at_ms` and `finished_at_ms` on the named uptime clock.
The receipt brackets command handling including the optional preview.
The capture interval includes geometry checks and fallback, ending before
file output and preview encoding. Both use `host_system_uptime`.
`guest_render` and [element observations](../vphoned_http_api/accessibility.md#optional-element-observation)
use `guest_system_uptime`. Compare intervals only on the same clock within
one boot. Screenshot and AX observations are separate reads. An explicit
empty AX string alone cannot establish that an editor is empty.

## Offline checks

Run from the repository root.

```sh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-compatibility-tests.zsh
zsh VPhoneExecutable/VPhoneVirtualization/Tests/run-automation-screenshot-tests.zsh
zsh VPhoneDaemon/Tests/run-element-tests.sh
zsh VPhoneDaemon/Tests/run-element-tap-tests.sh
zsh VPhoneDaemon/Tests/run-methods-tests.sh
```

The compatibility script checks 12 shared RPC declarations in the current
tree and accepts additional source roots or method catalog TSV files as
read-only arguments. It checks field types and requiredness, including the
optional observation pair. The other tests exercise host dispatch and guest
AX behavior with fixtures or verify the catalog against the source. Device
validation of keyboard focus, editor contents, placeholder and selection
remains pending.
