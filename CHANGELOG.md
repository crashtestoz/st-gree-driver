# Release notes

## 1.3.15 — 2026-11-04

- Add a separate **X-FAN / Coil Drying** switch using the standard SmartThings
  `switch` capability on the `xfan` component. The main switch controls AC power.
- Read `Blo` during polling and Refresh. Empty or invalid readings never become
  OFF events; existing displayed values may remain until a valid reading arrives.
- X-FAN commands check support and write only `Blo`. Apply only valid acknowledged
  values, including firmware replies that return `p` without `val`.
- Preserve AC power, operating mode, target temperature and fan speed. Ignore
  commands addressed to an unknown switch component rather than changing power.
- Explain that X-FAN indicates an enabled drying setting, not a running cycle or
  full self-cleaning operation. Physical fan drying still requires observation.
- Add regression coverage for component routing, external setting changes,
  unsupported readings, timeouts, acknowledgements and existing-profile migration.
- Validate the actual Lua X-FAN handler against the bedroom unit: a separate
  query confirmed the enabled setting, the original setting was restored, and
  AC power, mode, target, fan speed and the other unit were unchanged.
- Keep measured room temperature unavailable on the tested module: `TemSen`
  remained empty with the units OFF and the bedroom ON; never substitute `SetTem`.

## 1.3.14 — 2026-11-04

### Multi-split status polling

- Read each indoor unit's actual power state over local UDP, including changes
  made at the wall panel. Multiple indoor units behind one WiFi module are supported.
- Route packets using the WiFi module's IP and outer `tcid`, with the indoor
  unit's MAC in the encrypted status payload's `mac` field. Keep `sub` for commands.
  Previously, status requests addressed the gateway and produced empty readings;
  this was incorrectly documented as a hardware limitation.
- Poll each device every 30 seconds by default. **Status Polling Interval** in
  device settings accepts 10–300 seconds; **Refresh** queries immediately.
- Resume polling after driver restarts and replace the timer when settings change.
- Reject failed, incomplete, mismatched-unit or invalid-power status replies and
  retain the last known state instead of reporting OFF. Persist known state and
  avoid fabricating an initial OFF reading.

### Control fixes

- Turning ON sends only `Pow=1`, preserving temperature, mode, fan and light
  settings. Remove the second command that previously overwrote these settings
  while attempting to read them.
- Replace the old command-based refresh helper with a read-only status query.
- Treat missing or invalid command acknowledgements as an unknown outcome rather
  than reporting success. Later polling reconciles the actual state.

### Validation and deployment

- Offline protocol, handler and lifecycle regression tests pass on Lua 5.3 and 5.4.
- Live ME31-00/C7 testing with two indoor units confirmed independent power
  readings, detection of a wall-panel power change, and a targeted OFF command
  verified by a separate status query.
- The updated Lua protocol also read power, mode, setpoint and fan settings from
  both units. Hardware results apply to the tested module and firmware.
- Published v1.3.14 to the existing SmartThings channel and installed it on the
  hub. Hub logs confirmed recurring per-unit polling and manual Refresh.

Version 1.3.13 was an intermediate local build and was not published to the channel.
