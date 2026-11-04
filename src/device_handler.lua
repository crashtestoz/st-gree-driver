-- SmartThings Gree AC Device Handler
-- Version 1.3.15 - Independent X-FAN / Coil Drying switch
-- Gateway routing with individual indoor-unit status queries

local capabilities = require "st.capabilities"
local log = require "log"
local gree_protocol = require "gree_protocol"

local device_handler = {}

-- Device state storage
local device_states = {}

-- Mode mapping: Gree -> SmartThings
local MODE_MAP = {
  [0] = "auto",
  [1] = "cool",
  [2] = "dryair",
  [3] = "fanonly",
  [4] = "heat"
}

-- Reverse mode map: SmartThings -> Gree
local REVERSE_MODE_MAP = {
  auto = 0,
  cool = 1,
  dryair = 2,
  fanonly = 3,
  heat = 4
}

-- Fan mode mapping: Gree WdSpd -> SmartThings airConditionerFanMode
-- Gree: 0=auto, 1=low, 2=med-low, 3=medium, 4=med-high, 5=high
-- SmartThings: auto, low, medium, high
local FAN_MODE_MAP = {
  [0] = "auto",
  [1] = "low",
  [2] = "low",
  [3] = "medium",
  [4] = "high",
  [5] = "high"
}

-- Reverse fan mode map: SmartThings -> Gree
local REVERSE_FAN_MODE_MAP = {
  auto = 0,
  low = 1,
  medium = 3,
  high = 5
}

local function normalize_cipher_type(cipher_type)
  if not cipher_type or cipher_type == "" then
    return gree_protocol.CIPHER_AUTO
  end

  local normalized = tostring(cipher_type):lower()
  if normalized == gree_protocol.CIPHER_GCM then
    return gree_protocol.CIPHER_GCM
  end
  if normalized == gree_protocol.CIPHER_ECB then
    return gree_protocol.CIPHER_ECB
  end
  return gree_protocol.CIPHER_AUTO
end

local function resolve_cipher_type(device)
  local stored_cipher = device:get_field("cipher_type") or device:get_field("discovered_cipher_type")
  if stored_cipher and stored_cipher ~= "" then
    return normalize_cipher_type(stored_cipher)
  end

  local preference = device.preferences.cipherType
  if preference and preference ~= "" then
    return normalize_cipher_type(preference)
  end

  return gree_protocol.CIPHER_AUTO
end

local function store_cipher_type(device, cipher_type)
  local normalized = normalize_cipher_type(cipher_type)
  if normalized == gree_protocol.CIPHER_AUTO then
    return
  end

  device:set_field("cipher_type", normalized, {persist = true})
end

-- Helper: Get device preferences
local function get_device_config(device)
  -- Priority: 1) Discovered data (auto-configured), 2) User preferences (manual override)
  local function get_value(discovered_name, pref_name)
    -- First check discovered value from auto-configuration
    if discovered_name then
      local discovered_val = device:get_field(discovered_name)
      if discovered_val and discovered_val ~= "" then
        log.debug("Using discovered value for " .. pref_name .. ": " .. tostring(discovered_val))
        return discovered_val
      else
        log.debug("No discovered field '" .. discovered_name .. "' found")
      end
    end
    
    -- Then check user preference (manual override)
    local pref_val = device.preferences[pref_name]
    if pref_val and pref_val ~= "" and pref_val ~= nil then
      log.debug("Using preference value for " .. pref_name .. ": " .. tostring(pref_val))
      return pref_val
    end
    
    log.debug("No value found for " .. pref_name)
    return nil
  end
  
  -- Get sub_mac from preferences (manual configuration required for multi-split)
  local sub_mac = get_value(nil, "subUnitMac")
  
  if not sub_mac or sub_mac == "" then
    local is_sub_unit = device:get_field("is_sub_unit")
    if is_sub_unit then
      log.warn("Multi-split sub-unit missing sub_mac configuration - configure in device settings")
    end
  end
  
  -- Get encryption key - priority: 1) From bind (stored field), 2) User preference, 3) Generic key
  local key = device:get_field("encryption_key") -- From successful bind
  local has_key = false
  if key and key ~= "" then
    log.debug("Using encryption key from bind: " .. key)
    has_key = true
  else
    key = get_value(nil, "encryptionKey") -- From user preference
    if key and key ~= "" then
      has_key = true
    else
      log.debug("No encryption key configured, using generic key")
      key = gree_protocol.GENERIC_KEY
    end
  end
  
  return {
    ip = get_value("discovered_ip", "deviceIp"),
    mac = get_value("discovered_mac", "deviceMac"),
    key = key,
    has_key = has_key,
    sub_mac = sub_mac,
    cipher_type = resolve_cipher_type(device)
  }
end

-- Helper: Store device state
local function store_device_state(device, state_data)
  device:set_field("device_state", state_data, {persist = true})
  device_states[device.id] = state_data
end

-- Helper: Get device state
local function get_device_state(device)
  return device:get_field("device_state") or device_states[device.id] or {}
end

-- Helper: Emit all UI states from a state table
-- This updates fan speed, display light, mode, and temperature from command responses
local function emit_xfan_state(device, value)
  if value ~= 0 and value ~= 1 then return end
  local component = device.profile and device.profile.components.xfan
  -- Profile updates may not have reached an existing device yet.
  if component then
    device:emit_component_event(component, capabilities.switch.switch(value == 1 and "on" or "off"))
  end
end

local function emit_all_states(device, state)
  if not state then return end

  emit_xfan_state(device, state.Blo)
  
  -- Power state
  if state.Pow ~= nil then
    if state.Pow == 1 then
      device:emit_event(capabilities.switch.switch.on())
    else
      device:emit_event(capabilities.switch.switch.off())
    end
  end
  
  -- Mode
  if state.Mod ~= nil then
    local mode = MODE_MAP[state.Mod] or "auto"
    device:emit_event(capabilities.thermostatMode.thermostatMode(mode))
    device:emit_event(capabilities.thermostatMode.supportedThermostatModes({"auto", "cool", "dryair", "fanonly", "heat"}))
  end
  
  -- Set temperature
  if state.SetTem ~= nil and state.SetTem > 0 then
    local unit = (state.TemUn == 1) and "F" or "C"
    device:emit_event(capabilities.thermostatCoolingSetpoint.coolingSetpoint({
      value = state.SetTem,
      unit = unit
    }))
  end
  
  -- Fan mode (using airConditionerFanMode for auto/low/medium/high labels)
  if state.WdSpd ~= nil then
    local fan_mode = FAN_MODE_MAP[state.WdSpd] or "auto"
    pcall(function()
      device:emit_event(capabilities.airConditionerFanMode.fanMode(fan_mode))
      device:emit_event(capabilities.airConditionerFanMode.supportedAcFanModes({"auto", "low", "medium", "high"}))
    end)
    log.info("Fan mode updated: Gree WdSpd=" .. state.WdSpd .. " -> ST fanMode=" .. fan_mode)
  end
end

-- Initialize device on addition
function device_handler.device_added(driver, device)
  log.info("Device added: " .. device.label)
  log.debug("Device network ID: " .. tostring(device.device_network_id))
  log.debug("Device UUID: " .. device.id)
  
  -- Check if this device was just discovered and has cached info
  discovered_devices_cache = discovered_devices_cache or {}
  
  -- Debug: Log cache contents
  local cache_size = 0
  for key, _ in pairs(discovered_devices_cache) do
    cache_size = cache_size + 1
    log.debug("  Cache key: " .. tostring(key))
  end
  log.debug("Discovery cache has " .. cache_size .. " entries")
  
  -- Try to find cached info - look in cache by device_network_id or label pattern
  local cached_info = nil
  
  if device.device_network_id then
    cached_info = discovered_devices_cache[device.device_network_id]
  end
  
  -- Fallback: Search cache for MAC matching device label (e.g., "Gree AC Unit 1 (2dc9)")
  if not cached_info then
    local mac_suffix = device.label:match("%((%w+)%)")
    if mac_suffix then
      log.debug("Searching cache for MAC ending in: " .. mac_suffix)
      for key, info in pairs(discovered_devices_cache) do
        if info.mac and info.mac:sub(-#mac_suffix) == mac_suffix then
          log.debug("Found matching MAC in cache: " .. info.mac)
          cached_info = info
          break
        end
      end
    end
  end
  
  if cached_info then
    log.info("Auto-configuring from discovery: IP=" .. cached_info.ip .. ", MAC=" .. cached_info.mac)
    
    -- Save discovered info to device fields (these will be used by get_device_config)
    device:set_field("discovered_ip", cached_info.ip, {persist = true})
    device:set_field("discovered_mac", cached_info.mac, {persist = true})
    if cached_info.cipher_type then
      device:set_field("discovered_cipher_type", cached_info.cipher_type, {persist = true})
      store_cipher_type(device, cached_info.cipher_type)
    end
    log.info("Stored discovered IP and MAC to device fields")
    
    if cached_info.sub_index then
      log.info("Sub-unit " .. cached_info.sub_index .. " of " .. cached_info.subCnt)
      device:set_field("discovered_sub_index", cached_info.sub_index, {persist = true})
      device:set_field("is_sub_unit", true, {persist = true})
      
      -- Store sub_mac if available from discovery
      if cached_info.sub_mac then
        log.info("Auto-detected sub-unit MAC: " .. cached_info.sub_mac)
        device:set_field("discovered_sub_mac", cached_info.sub_mac, {persist = true})
      end
    end
    
    -- Note: Don't clear cache here - multiple devices may share the same discovery info
    -- Cache will be cleared when discovery runs again
  else
    log.warn("No cached discovery info found for device - will need manual configuration")
  end
  
  device_handler.device_init(driver, device)
end

-- Initialize device on driver start
function device_handler.device_init(driver, device)
  log.info("Initializing device: " .. device.label)
  
  -- Try to update device profile to latest version (enables new capabilities)
  local ok, err = pcall(function()
    device:try_update_metadata({profile = "gree-ac"})
  end)
  if ok then
    log.info("Device profile update requested")
  else
    log.debug("Profile update not needed or not supported: " .. tostring(err))
  end
  
  local config = get_device_config(device)
  
  -- Check if configuration is missing (common after driver switch)
  if not config.ip or not config.mac then
    log.warn("Device configuration missing after driver switch!")
    log.warn("Please configure manually in device settings:")
    log.warn("  - Device IP Address")
    log.warn("  - Device MAC Address")
    log.warn("  - Sub-Unit MAC (for multi-split systems)")
    log.warn("Or delete device and rediscover to auto-configure")
    return
  end
  
  -- If we have config, try to bind (or verify existing binding)
  if config.ip and config.mac and not config.has_key then
    log.info("Attempting to bind with device...")
    local key, err, cipher_type = gree_protocol.bind_device(config.ip, config.mac, config.cipher_type)
    if key then
      log.info("Bind successful, saving encryption key")
      device:set_field("encryption_key", key, {persist = true})
      store_cipher_type(device, cipher_type or config.cipher_type)
    else
      log.warn("Bind failed: " .. tostring(err))
    end
  end
  
  -- Emit supported modes to ensure UI shows only valid options
  device:emit_event(capabilities.thermostatMode.supportedThermostatModes({"auto", "cool", "dryair", "fanonly", "heat"}))
  log.info("Emitted supportedThermostatModes: auto, cool, dryair, fanonly, heat")
  
  -- Restore only known state; an unknown unit must not be shown as OFF.
  emit_all_states(device, get_device_state(device))

  -- Recreate the timer on restart and replace it when preferences change.
  local previous_timer = device:get_field("polling_timer")
  if previous_timer then
    device.thread:cancel_timer(previous_timer)
  end
  local timer = device.thread:call_on_schedule(
    device.preferences.pollingInterval or 30,
    function()
      device_handler.poll_device(driver, device)
    end,
    "polling_schedule"
  )
  device:set_field("polling_timer", timer)
  device_handler.poll_device(driver, device)
end

-- Remove device
function device_handler.device_removed(driver, device)
  log.info("Device removed: " .. device.label)
  local timer = device:get_field("polling_timer")
  if timer then
    device.thread:cancel_timer(timer)
    device:set_field("polling_timer", nil)
  end
  device_states[device.id] = nil
end

-- Attempt to bind device (or rebind if failing)
local function attempt_bind(device, config)
  if not config.ip or not config.mac then
    log.error("Cannot bind: missing IP or MAC")
    return false
  end
  
  log.info("Attempting to bind with device at " .. config.ip)
  local preferred_cipher = config.cipher_type or gree_protocol.CIPHER_AUTO
  local attempted = {}
  local key, err, bound_cipher

  local function try_bind(cipher_type)
    if attempted[cipher_type] then
      return false
    end

    attempted[cipher_type] = true
    log.info("Trying bind with cipher: " .. tostring(cipher_type))
    key, err, bound_cipher = gree_protocol.bind_device(config.ip, config.mac, cipher_type)
    return key ~= nil
  end

  if preferred_cipher == gree_protocol.CIPHER_AUTO then
    try_bind(gree_protocol.CIPHER_ECB)
    if not key then
      try_bind(gree_protocol.CIPHER_GCM)
    end
  else
    try_bind(preferred_cipher)
    if not key then
      if preferred_cipher == gree_protocol.CIPHER_ECB then
        try_bind(gree_protocol.CIPHER_GCM)
      else
        try_bind(gree_protocol.CIPHER_ECB)
      end
    end
  end
  
  if key then
    log.info("✓ Bind successful! Encryption key: " .. key)
    device:set_field("encryption_key", key, {persist = true})
    store_cipher_type(device, bound_cipher or preferred_cipher)
    log.info("Encryption key stored and will be used for all commands")
    return true
  else
    log.error("✗ Bind failed: " .. tostring(err))
    return false
  end
end

local function ensure_device_key(device, config)
  if config.has_key then
    return config
  end

  log.info("No encryption key found, attempting bind...")
  if attempt_bind(device, config) then
    return get_device_config(device)
  end

  log.error("Cannot continue without encryption key")
  return nil
end

-- Poll device status
function device_handler.poll_device(driver, device)
  local config = get_device_config(device)
  
  if not config.ip or not config.mac then
    log.warn("Device missing IP or MAC, cannot poll")
    return
  end
  
  -- If no encryption key, attempt to bind first
  if not config.has_key then
    config = ensure_device_key(device, config)
    if not config then
      return
    end
  end
  
  log.debug("Polling device status...")
  
  if device:get_field("is_sub_unit") and not config.sub_mac then
    log.warn("Cannot poll sub-unit until Sub-Unit MAC is configured")
    return
  end

  local params_to_query = {"Pow", "Mod", "SetTem", "WdSpd", "Lig", "TemUn", "TemSen", "Blo"}
  local status, err = gree_protocol.query_status(
    config.ip, config.mac, config.key, params_to_query, config.sub_mac, config.cipher_type
  )

  if not status then
    log.error("Failed to query status: " .. tostring(err))
    return
  end
  
  -- Reject malformed power readings instead of treating them as OFF.
  if status.Pow ~= 0 and status.Pow ~= 1 then
    log.warn("Status response did not contain a valid power state")
    return
  end

  local state = get_device_state(device)
  for name, value in pairs(status) do
    if name ~= "Blo" and type(value) == "number" then
      state[name] = value
    end
  end
  -- Missing/unsupported Blo must never be interpreted as OFF.
  state.Blo = (status.Blo == 0 or status.Blo == 1) and status.Blo or nil
  store_device_state(device, state)
  emit_all_states(device, state)

  log.debug("Status update complete")
end

-- Set thermostat mode command
function device_handler.set_thermostat_mode(driver, device, command)
  log.info("Setting thermostat mode: " .. device.label .. " to " .. command.args.mode)
  
  local config = get_device_config(device)
  
  if not config.ip or not config.mac or not config.key then
    log.error("Device not configured")
    return
  end

  config = ensure_device_key(device, config)
  if not config then
    return
  end
  
  -- Convert SmartThings mode to Gree mode value
  local gree_mode = REVERSE_MODE_MAP[command.args.mode]
  
  if not gree_mode then
    log.error("Invalid mode: " .. tostring(command.args.mode))
    return
  end
  
  -- Build command
  local params = {
    Mod = gree_mode
  }
  
  -- Send command
  local result, err = gree_protocol.send_command(config.ip, config.mac, params, config.key, config.sub_mac, config.cipher_type)
  
  if result then
    log.info("Mode set to: " .. command.args.mode .. " (Gree value: " .. gree_mode .. ")")
    
    -- Update stored state and emit ALL UI states
    if result.val and result.opt then
      local state_update = get_device_state(device) or {}
      for i, opt_name in ipairs(result.opt) do
        state_update[opt_name] = result.val[i]
      end
      store_device_state(device, state_update)
      emit_all_states(device, state_update)
      log.info("Updated all UI states from command response")
    else
      device:emit_event(capabilities.thermostatMode.thermostatMode(command.args.mode))
      device:emit_event(capabilities.thermostatMode.supportedThermostatModes({"auto", "cool", "dryair", "fanonly", "heat"}))
    end
  else
    log.error("Failed to set mode: " .. tostring(err))
  end
end

-- The secondary switch controls the drying setting, never AC power or mode.
function device_handler.set_xfan(driver, device, value)
  local config = get_device_config(device)
  if not config.ip or not config.mac or
      (device:get_field("is_sub_unit") and not config.sub_mac) then
    log.warn("Cannot set X-FAN until the device is configured")
    return
  end
  config = ensure_device_key(device, config)
  if not config then return end

  -- Check support using a read; do not try to write an unavailable option.
  local current, query_err = gree_protocol.query_status(
    config.ip, config.mac, config.key, {"Blo"}, config.sub_mac, config.cipher_type
  )
  if not current or (current.Blo ~= 0 and current.Blo ~= 1) then
    log.warn("X-FAN state unavailable; command skipped: " .. tostring(query_err))
    return
  end

  local result, err = gree_protocol.send_command(
    config.ip, config.mac, {Blo = value}, config.key, config.sub_mac, config.cipher_type
  )
  if not result then
    log.warn("X-FAN command was not acknowledged: " .. tostring(err))
    return
  end

  -- Accept only the acknowledged Blo value, never other response options.
  local values = result.val or result.p
  if result.opt and values then
    for i, name in ipairs(result.opt) do
      if name == "Blo" and (values[i] == 0 or values[i] == 1) then
        local state = get_device_state(device)
        state.Blo = values[i]
        store_device_state(device, state)
        emit_xfan_state(device, state.Blo)
        return
      end
    end
  end
  log.warn("No valid X-FAN value in acknowledgement; waiting for status polling")
end

-- Switch ON command
function device_handler.switch_on(driver, device, command)
  if command and command.component == "xfan" then
    return device_handler.set_xfan(driver, device, 1)
  end
  if command and command.component and command.component ~= "main" then return end
  log.info("Turning device ON: " .. device.label)
  
  local config = get_device_config(device)
  
  if not config.ip or not config.mac or not config.key then
    log.error("Device not configured")
    return
  end

  config = ensure_device_key(device, config)
  if not config then
    return
  end
  
  local result, err = gree_protocol.send_command(config.ip, config.mac, {Pow = 1}, config.key, config.sub_mac, config.cipher_type)
  if not result then
    log.error("Failed to turn ON: " .. tostring(err))
    return
  end

  -- A command acknowledgement updates power without writing other settings.
  local state = get_device_state(device)
  state.Pow = 1
  if result.val and result.opt then
    for i, name in ipairs(result.opt) do
      state[name] = result.val[i]
    end
  end
  store_device_state(device, state)
  emit_all_states(device, state)
end

-- Switch OFF command
function device_handler.switch_off(driver, device, command)
  if command and command.component == "xfan" then
    return device_handler.set_xfan(driver, device, 0)
  end
  if command and command.component and command.component ~= "main" then return end
  log.info("Turning device OFF: " .. device.label)
  
  local config = get_device_config(device)
  
  if not config.ip or not config.mac or not config.key then
    log.error("Device not configured")
    return
  end

  config = ensure_device_key(device, config)
  if not config then
    return
  end
  
  -- Build command - only send Pow parameter
  -- Some AC models reject commands with multiple parameters during power changes
  local params = {
    Pow = 0
  }
  
  -- Send command
  local result, err = gree_protocol.send_command(config.ip, config.mac, params, config.key, config.sub_mac, config.cipher_type)
  
  if result then
    log.info("Device turned OFF")
    
    -- Update stored state from command response
    if result.val and result.opt then
      local state_update = get_device_state(device) or {}
      for i, opt_name in ipairs(result.opt) do
        state_update[opt_name] = result.val[i]
      end
      store_device_state(device, state_update)
      
      -- Emit ALL UI states from command response
      emit_all_states(device, state_update)
      log.info("Updated all UI states from command response")
    else
      -- Fallback: just emit power off
      device:emit_event(capabilities.switch.switch.off())
    end
  else
    log.error("Failed to turn OFF: " .. tostring(err))
  end
end

-- Refresh command (manual status update)
function device_handler.refresh(driver, device, command)
  log.info("Refreshing device status: " .. device.label)
  
  device_handler.poll_device(driver, device)
end

-- Set cooling setpoint (temperature)
function device_handler.set_cooling_setpoint(driver, device, command)
  local target_temp = command.args.setpoint
  log.info("Received setpoint command - Raw value: " .. tostring(target_temp) .. " (type: " .. type(target_temp) .. ")")
  log.debug("Full command args: " .. require("st.json").encode(command.args))
  
  -- SmartThings sends temperature as integer Celsius, but let's ensure it's correct
  -- Convert to integer (SmartThings may send as float)
  target_temp = math.floor(target_temp + 0.5)  -- Round to nearest integer
  
  log.info("Setting cooling setpoint to " .. target_temp .. "°C for: " .. device.label)
  
  local config = get_device_config(device)
  
  if not config.ip or not config.mac or not config.key then
    log.error("Device not configured")
    return
  end

  config = ensure_device_key(device, config)
  if not config then
    return
  end
  
  -- Check if AC is powered on
  local current_switch = device:get_latest_state("main", capabilities.switch.ID, capabilities.switch.switch.NAME)
  if current_switch ~= "on" then
    log.warn("Cannot set temperature while AC is OFF - turn AC on first")
    return
  end
  
  -- Validate temperature range (16-30°C for Gree)
  if target_temp < 16 or target_temp > 30 then
    log.error("Temperature out of range (16-30°C): " .. target_temp)
    return
  end
  
  log.info("Sending SetTem command with value: " .. target_temp)
  
  -- Build command - only send SetTem parameter
  local params = {
    SetTem = target_temp
  }
  
  -- Send command
  local result, err = gree_protocol.send_command(config.ip, config.mac, params, config.key, config.sub_mac, config.cipher_type)
  
  if result then
    log.info("Cooling setpoint set to " .. target_temp .. "°C")
    
    -- Update stored state and emit ALL UI states
    if result.val and result.opt then
      local state_update = get_device_state(device) or {}
      for i, opt_name in ipairs(result.opt) do
        state_update[opt_name] = result.val[i]
      end
      store_device_state(device, state_update)
      emit_all_states(device, state_update)
      log.info("Updated all UI states from command response")
    else
      device:emit_event(capabilities.thermostatCoolingSetpoint.coolingSetpoint({value = target_temp, unit = "C"}))
    end
  else
    log.error("Failed to set temperature: " .. tostring(err))
  end
end

-- Set fan mode command (airConditionerFanMode: auto/low/medium/high)
function device_handler.set_fan_mode(driver, device, command)
  local fan_mode = command.args.fanMode
  log.info("Setting fan mode to " .. tostring(fan_mode) .. " for: " .. device.label)
  
  local config = get_device_config(device)
  
  if not config.ip or not config.mac or not config.key then
    log.error("Device not configured")
    return
  end

  config = ensure_device_key(device, config)
  if not config then
    return
  end
  
  -- Convert SmartThings fan mode to Gree WdSpd value
  local gree_speed = REVERSE_FAN_MODE_MAP[fan_mode]
  if not gree_speed then
    log.error("Invalid fan mode: " .. tostring(fan_mode))
    return
  end
  
  log.info("Sending WdSpd command with value: " .. gree_speed)
  
  -- Build command
  local params = {
    WdSpd = gree_speed
  }
  
  -- Send command
  local result, err = gree_protocol.send_command(config.ip, config.mac, params, config.key, config.sub_mac, config.cipher_type)
  
  if result then
    log.info("Fan mode set to " .. fan_mode .. " (Gree WdSpd: " .. gree_speed .. ")")
    
    -- Update stored state and emit ALL UI states
    if result.val and result.opt then
      local state_update = get_device_state(device) or {}
      for i, opt_name in ipairs(result.opt) do
        state_update[opt_name] = result.val[i]
      end
      store_device_state(device, state_update)
      emit_all_states(device, state_update)
      log.info("Updated all UI states from command response")
    else
      device:emit_event(capabilities.airConditionerFanMode.fanMode(fan_mode))
    end
  else
    log.error("Failed to set fan mode: " .. tostring(err))
  end
end

-- Discovery handler
function device_handler.discovery_handler(driver, opts, cont)
  log.info("Starting device discovery...")
  
  -- Clear any stale cached discovery info from previous scans
  discovered_devices_cache = {}
  
  -- Discover Gree devices on the network
  local devices = gree_protocol.discover_devices()
  
  if not devices or #devices == 0 then
    log.warn("No Gree devices found during discovery")
    return
  end
  
  log.info("Found " .. #devices .. " Gree device(s)")
  for i, dev in ipairs(devices) do
    log.info("  Device " .. i .. ": MAC=" .. dev.mac .. ", IP=" .. dev.ip .. ", subCnt=" .. tostring(dev.subCnt or 0))
  end
  
  -- Create metadata for each discovered device
  for _, device_info in ipairs(devices) do
    -- Store discovered info - will be set as device fields in device_added handler
    -- We'll use device_network_id to encode the discovered info temporarily
    local metadata = {
      type = "LAN",
      device_network_id = device_info.mac,
      label = "Gree AC (" .. device_info.mac:sub(-4) .. ")",
      profile = "gree-ac",
      manufacturer = "Gree",
      model = device_info.name or "Air Conditioner",
      vendor_provided_label = device_info.name or "Gree Air Conditioner"
    }
    
    -- Store discovered info globally so device_added can access it
    discovered_devices_cache = discovered_devices_cache or {}
    discovered_devices_cache[device_info.mac] = device_info
    
    -- If this is a multi-split system, create separate devices for each sub-unit
    if device_info.subCnt and device_info.subCnt > 0 then
      log.info("Multi-split system detected with " .. device_info.subCnt .. " sub-units")
      log.info("Main unit MAC: " .. device_info.mac .. " at " .. device_info.ip)
      
      -- Note: Auto-detection of sub-unit MACs requires the encryption key
      -- For now, sub_mac will need to be configured via preferences or stored from previous configuration
      -- The generic key should work for already-bound devices, but we still need the specific sub_mac values
      log.info("Sub-unit MACs must be configured in device settings")
      log.info("Check device settings or use Gree+ app to identify sub-unit addresses")
      
      for i = 1, device_info.subCnt do
        local sub_network_id = device_info.mac .. "_sub" .. i
        
        -- Check if device with this network_id or matching label already exists
        local device_exists = false
        local expected_label = "Gree AC Unit " .. i .. " (" .. device_info.mac:sub(-4) .. ")"
        
        for _, existing_device in pairs(driver:get_devices()) do
          if (existing_device.device_network_id == sub_network_id) or
             (existing_device.label == expected_label) or
             (existing_device.label and existing_device.label:match(device_info.mac:sub(-4))) then
            log.info("Device already exists: " .. existing_device.label .. ", skipping creation")
            device_exists = true
            break
          end
        end
        
        if not device_exists then
          local sub_metadata = {
            type = "LAN",
            device_network_id = sub_network_id,
            label = expected_label,
            profile = "gree-ac",
            manufacturer = "Gree",
            model = device_info.name or "Air Conditioner (Sub-unit)",
            vendor_provided_label = "Gree Air Conditioner Sub-unit " .. i
          }
          
          -- Store sub-unit info for device_added
          discovered_devices_cache[sub_network_id] = {
            ip = device_info.ip,
            mac = device_info.mac,
            name = device_info.name,
            sub_index = i,
            subCnt = device_info.subCnt,
            sub_mac = nil  -- Must be configured manually in device settings
          }
          
          driver:try_create_device(sub_metadata)
          log.info("Created sub-unit device " .. i .. ": " .. sub_metadata.label)
        end
      end
    else
      -- Single unit system - create normal device
      driver:try_create_device(metadata)
      log.info("Created device: " .. metadata.label .. " at " .. device_info.ip)
    end
  end
end

return device_handler
