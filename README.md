# SmartThings Gree Air Conditioner Driver

A Samsung SmartThings Edge driver for Gree air conditioners using the ME31-00/C7 WiFi dongle module.

## Multi-Split Status Polling

**Version 1.3.14 supports local status polling for each indoor unit**, including
changes made from a wall panel, remote, or Gree app. Each SmartThings device needs
the correct **Sub-Unit MAC (Multi-split)** preference.

The driver queries the WiFi module using its IP and MAC for routing, with the
indoor unit's MAC in the encrypted status payload's `mac` field. The `sub` field
is used for commands, not status queries. Earlier versions queried the gateway's
status and incorrectly treated its empty readings as a hardware limitation.

- Status updates follow each device's configured polling interval (30 seconds by
  default, adjustable to 10–300 seconds in **Status Polling Interval**).
- **Refresh** requests current status immediately without changing AC settings.
- Polling resumes after driver restarts and uses changes to the polling interval.
- Turning ON changes power only; it preserves temperature, mode, fan and light settings.
- Failed queries retain the last known state rather than reporting OFF.

Validated on an ME31-00/C7 module with two indoor units: independent ON/OFF
readings matched both units, a wall-panel change was detected, and an OFF command
was confirmed with a separate status query. Other firmware versions may differ.

See [release notes](CHANGELOG.md) for the v1.3.14 changes and validation details.

## X-FAN / Coil Drying

Version 1.3.15 adds a separate **X-FAN / Coil Drying** ON/OFF switch in the
device's detail view. The main switch continues to control AC power.

- **ON** enables fan drying after shutdown following cooling or dehumidifying.
- **OFF** disables that setting. Commands change only `Blo`, preserving AC power,
  operating mode, target temperature and fan speed.
- The switch shows whether drying is **enabled**, not whether a drying cycle is
  currently running. AC power may show OFF while the drying fan finishes.
- Polling and Refresh read the setting from the unit. Empty or invalid readings
  do not produce a fabricated OFF event, and commands are skipped when the unit
  does not report a valid X-FAN setting. An existing displayed value may remain
  until the next valid reading.

Behavior depends on the model and operating mode; X-FAN is intended for Cool and
Dry modes. This is fan drying, not a full self-cleaning cycle. Control and status
reporting were tested on an ME31-00/C7 module; physical drying after shutdown
still needs observation. No measured room-temperature capability is added:
the tested module returned an empty `TemSen`, and `SetTem` is the target only.

## Features
- **Local control** without cloud dependencies
- **Auto-discovery** of Gree AC units on local network  
- **Auto-configuration** - IP, MAC, and encryption key detected automatically
- **Multi-split support** - Control multiple AC units independently
- **Version 1.3.15**: Separate X-FAN switch, per-unit status polling, power, target temperature, mode and fan control

## Supported Devices
- Gree / Sealy International / Breamar air conditioners with ME31-00/C7 WiFi module
- Single and multi-split systems
- Tested with various Gree models

## Installation

### Via SmartThings App (Recommended)
1. Enroll in driver channel: [Subscribe to Channel](https://bestow-regional.api.smartthings.com/invite/df22a774-b90d-4b36-b57f-a78348a3695c)
2. In SmartThings app: **Devices** → **+** → **Scan nearby**
3. Driver will auto-discover Gree AC units
4. For multi-split systems, configure sub-unit MAC (see below)

### Manual Installation (Developers)
1. Clone repository
2. Package driver: `smartthings edge:drivers:package .`
3. Install via SmartThings CLI

## Multi-Split Configuration

For **multi-split systems** (multiple indoor units), each sub-unit requires manual configuration:

### Finding Sub-Unit MAC Addresses

**Method 1: From Gree+ App**
1. Open Gree+ app
2. Go to device details for each indoor unit
3. Find MAC address in device info (format: `a1b2c3d4000000`)

<img src="img/gree_plus_app.jpeg" alt="Gree+ App - Finding Sub-Unit MAC" width="50%">

*The sub-unit MAC address is shown in the device information screen*

**Method 2: From Router DHCP**
1. Access your router's admin page
2. Look for devices named "gree" or similar
3. Note MAC addresses for each indoor unit

**Method 3: From Driver Logs** (requires SmartThings CLI)
1. Run: `smartthings edge:drivers:logcat <driver-id> --hub-address <hub-ip>`
2. Trigger a refresh on the device
3. Look for MAC addresses in response packets

### Setting Sub-Unit MAC
1. In SmartThings app, open device settings
2. Find **"Sub-Unit MAC (Multi-split)"** setting
3. Enter the MAC address for that specific indoor unit (e.g., `a1b2c3d4000000`)
4. Save settings

**Important**: Each sub-unit device needs its own unique sub-unit MAC configured.

## Configuration
Most settings are **auto-configured**:
- ✅ **IP Address**: Detected during discovery
- ✅ **MAC Address**: Detected during discovery  
- ✅ **Encryption Key**: Retrieved automatically via binding

**Manual configuration only needed for**:
- Sub-unit MAC addresses (multi-split systems)
- Adjusting polling interval (optional)
- Temperature display units (optional)

## Version 1 Features
- ✅ Power ON/OFF control
- ✅ Set & Display Thermostat Temperature
- ✅ Display current Mode (Auto, Cool, Dry, Fan, Heat)
- ✅ Multi-split system support with individual unit control

## Planned Features (Future Versions)
- Temperature setpoint control
- Mode selection
- Fan speed control
- Advanced features (Quiet mode, Turbo, Swing control)

## Development
Run the offline regression tests with `lua tests/run.lua` (Lua 5.3 or newer).
Tests stub SmartThings and UDP; they do not communicate with real AC units.

## Protocol Documentation
Based on reverse-engineered Gree WiFi protocol:
- AES-128-ECB encryption
- UDP communication on port 7000
- Multi-split system support
- Protocol references:
  - [Gree HVAC Protocol](https://github.com/tomikaa87/gree-remote)
  - [Gree Protocol Reverse Engineering](https://github.com/bekmansurov/gree-hvac-protocol)
  - [SmartThings LAN Edge Driver Guide](https://developer.smartthings.com/docs/devices/hub-connected/lan/)

## License

This work is licensed under a [Creative Commons Attribution-NonCommercial 4.0 International License](https://creativecommons.org/licenses/by-nc/4.0/).

[![CC BY-NC 4.0](https://licensebuttons.net/l/by-nc/4.0/88x31.png)](https://creativecommons.org/licenses/by-nc/4.0/)

**You are free to:**
- **Share** — copy and redistribute the material in any medium or format
- **Adapt** — remix, transform, and build upon the material

**Under the following terms:**
- **Attribution** — You must give appropriate credit, provide a link to the license, and indicate if changes were made.
- **NonCommercial** — You may not use the material for commercial purposes.

## Contributing
Contributions welcome! Please ensure no sensitive data (keys, IPs, MACs) is included in pull requests.
