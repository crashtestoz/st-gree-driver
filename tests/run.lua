-- Offline regression tests. Run from the repository root: lua tests/run.lua
package.path = "./src/?.lua;" .. package.path

local function equal(actual, expected, message)
  assert(actual == expected, (message or "unexpected value") .. ": " .. tostring(actual) .. " ~= " .. tostring(expected))
end

package.loaded.log = setmetatable({}, {__index = function() return function() end end})

-- Token codec and passthrough encryption keep these tests focused on routing
-- and handler behavior; no network sockets or device credentials are used.
local objects = {}
local json = {
  encode = function(value)
    objects[#objects + 1] = value
    return tostring(#objects)
  end,
  decode = function(value) return objects[tonumber(value)] end
}
package.loaded["st.json"] = json
package.loaded.crypto = {
  GENERIC_KEY = "test-generic-key",
  CIPHER_AUTO = "auto", CIPHER_ECB = "ecb", CIPHER_GCM = "gcm",
  normalize_cipher_type = function(value) return value end,
  detect_cipher_type = function() return "ecb" end,
  encrypt_message = function(payload) return {pack = payload} end,
  decrypt_message = function(payload) return payload end
}

local sent, response, timeout = {}, nil, false
local gateway, bedroom_mac, living_mac = "gateway", "bedroom", "living"
local powers = {[bedroom_mac] = 1, [living_mac] = 0, [gateway] = 1}
package.loaded.cosock = {}
package.loaded["cosock.socket"] = {
  udp = function()
    local request
    return {
      setsockname = function() return true end,
      setoption = function() return true end,
      settimeout = function() end,
      getsockname = function() return "127.0.0.1", 12345 end,
      close = function() end,
      sendto = function(_, data, ip, port)
        local outer = json.decode(data)
        request = json.decode(outer.pack)
        sent[#sent + 1] = {outer = outer, payload = request, ip = ip, port = port}
        return #data
      end,
      receivefrom = function()
        if timeout then return nil, "timeout" end
        local reply = response
        if not reply then
          if request.t == "status" then
            local values = {Pow = powers[request.mac], Mod = 1, SetTem = 25, WdSpd = 0, Lig = 0, TemUn = 0, TemSen = ""}
            local dat = {}
            for i, name in ipairs(request.cols) do dat[i] = values[name] end
            reply = {t = "dat", r = 200, mac = request.mac, cols = request.cols, dat = dat}
          else
            reply = {t = "res", r = 200, opt = request.opt, val = request.p}
          end
        end
        return json.encode({pack = json.encode(reply)}), "192.0.2.1", 7000
      end
    }
  end
}

local protocol = require "gree_protocol"
local function query(sub)
  return protocol.query_status("192.0.2.1", gateway, "test-key", {"Pow"}, sub, "ecb")
end
equal(query(bedroom_mac).Pow, 1)
equal(query(living_mac).Pow, 0)
equal(sent[#sent].outer.tcid, gateway, "outer packet must target gateway")
equal(sent[#sent].payload.mac, living_mac, "inner status must target indoor unit")
equal(sent[#sent].payload.sub, nil, "status must not use command sub field")
equal(sent[#sent].payload.t, "status")
equal(query(nil).Pow, 1, "single-unit polling")
equal(query("").Pow, 1, "empty indoor MAC uses main unit")

response = {t = "dat", r = 200, mac = bedroom_mac, cols = {"Pow"}, dat = {1}}
equal(query(living_mac), nil, "do not apply another unit's response")
response = {t = "dat", r = 500, mac = living_mac, cols = {"Pow"}, dat = {0}}
equal(query(living_mac), nil, "reject failed status")
response = {t = "dat", r = 200, mac = living_mac}
equal(query(living_mac), nil, "reject incomplete status")
response = nil
timeout = true
equal(query(living_mac), nil, "status timeout")
equal(protocol.send_command("192.0.2.1", gateway, {Pow = 0}, "test-key", living_mac, "ecb"), nil, "timeout is not an acknowledgement")
timeout = false
protocol.refresh_status("192.0.2.1", gateway, "test-key", living_mac, "ecb")
equal(sent[#sent].payload.t, "status", "compatibility refresh must be read-only")

local function attribute(capability, name)
  return setmetatable({NAME = name}, {
    __call = function(_, value) return {capability = capability, name = name, value = value} end,
    __index = function(_, value) return function() return {capability = capability, name = name, value = value} end end
  })
end
local capabilities = {}
for cap, names in pairs({
  switch = {"switch"},
  thermostatMode = {"thermostatMode", "supportedThermostatModes"},
  thermostatCoolingSetpoint = {"coolingSetpoint"},
  airConditionerFanMode = {"fanMode", "supportedAcFanModes"},
  refresh = {}
}) do
  capabilities[cap] = {ID = cap, commands = {}}
  for _, name in ipairs(names) do capabilities[cap][name] = attribute(cap, name) end
end
for cap, commands in pairs({switch = {"on", "off"}, thermostatMode = {"setThermostatMode"}, thermostatCoolingSetpoint = {"setCoolingSetpoint"}, airConditionerFanMode = {"setFanMode"}, refresh = {"refresh"}}) do
  for _, name in ipairs(commands) do capabilities[cap].commands[name] = {NAME = name} end
end
package.loaded["st.capabilities"] = capabilities
local handler = require "device_handler"
local function device(id, sub, is_sub)
  local d = {
    id = id, label = id, fields = {encryption_key = "test-key", is_sub_unit = is_sub}, events = {}, timers = {},
    preferences = {deviceIp = "192.0.2.1", deviceMac = gateway, subUnitMac = sub, cipherType = "ecb"}
  }
  function d:get_field(name) return self.fields[name] end
  function d:set_field(name, value) self.fields[name] = value end
  function d:emit_event(event) self.events[#self.events + 1] = event end
  function d:try_update_metadata() end
  d.thread = {
    call_on_schedule = function(_, interval, callback)
      local timer = {interval = interval, callback = callback}
      d.timers[#d.timers + 1] = timer
      return timer
    end,
    cancel_timer = function(_, timer) timer.cancelled = true end
  }
  return d
end
local bedroom = device("Bedroom", bedroom_mac, true)
local living = device("Living", living_mac, true)
handler.poll_device({}, bedroom)
handler.poll_device({}, living)
equal(bedroom.fields.device_state.Pow, 1)
equal(living.fields.device_state.Pow, 0)
powers[living_mac] = 1 -- Simulate a wall-panel change.
local before = #sent
handler.refresh({}, living)
equal(living.fields.device_state.Pow, 1, "Refresh must read wall-panel changes")
equal(#sent, before + 1)
equal(sent[#sent].payload.t, "status", "Refresh must not issue control commands")
equal(bedroom.fields.device_state.Pow, 1, "unit state is isolated")

timeout = true
before = #living.events
handler.refresh({}, living)
equal(#living.events, before, "failed query must not emit OFF")
equal(living.fields.device_state.Pow, 1)
timeout = false
response = {t = "dat", r = 200, mac = living_mac, cols = {"Pow"}, dat = {26}}
handler.refresh({}, living)
equal(living.fields.device_state.Pow, 1, "malformed power must not become OFF")
response = nil
local unconfigured = device("Missing indoor MAC", nil, true)
before = #sent
handler.poll_device({}, unconfigured)
equal(#sent, before, "missing indoor MAC must not query gateway shell")

living.fields.device_state.SetTem = 23
living.fields.device_state.Mod = 4
before = #sent
handler.switch_on({}, living, {})
equal(#sent, before + 1, "ON must send only one command")
equal(sent[#sent].payload.t, "cmd")
equal(sent[#sent].payload.sub, living_mac)
equal(#sent[#sent].payload.opt, 1, "ON must change power only")
equal(sent[#sent].payload.opt[1], "Pow")
equal(living.fields.device_state.SetTem, 23, "ON preserves temperature")
equal(living.fields.device_state.Mod, 4, "ON preserves mode")
handler.switch_off({}, living, {})
equal(living.fields.device_state.Pow, 0)
timeout = true
before = #living.events
handler.switch_on({}, living, {})
equal(living.fields.device_state.Pow, 0, "unacknowledged ON must not change known power")
equal(#living.events, before, "unacknowledged ON must not emit success")
timeout = false

handler.device_init({}, living)
equal(living.timers[1].interval, 30)
living.preferences.pollingInterval = 60
handler.device_init({}, living)
equal(living.timers[1].cancelled, true, "preference change replaces timer")
equal(living.timers[2].interval, 60)
powers[living_mac] = 0
living.timers[2].callback()
equal(living.fields.device_state.Pow, 0, "scheduled poll reads physical changes")
handler.device_removed({}, living)
equal(living.timers[2].cancelled, true, "remove cancels timer")

-- Exercise the actual lifecycle registration used on driver restarts.
local config
package.loaded["st.driver"] = function(_, value)
  config = value
  return {run = function() end}
end
dofile("src/init.lua")
local restarted = device("Restarted", bedroom_mac, true)
config.lifecycle_handlers.init({}, restarted)
equal(#restarted.timers, 1, "startup must recreate polling timer")
equal(restarted.fields.device_state.Pow, 1, "startup reads actual power")
timeout = true
local unknown = device("Unknown", living_mac, true)
config.lifecycle_handlers.init({}, unknown)
for _, event in ipairs(unknown.events) do
  assert(event.capability ~= "switch", "unknown startup state must not emit a fabricated power value")
end
print("All offline protocol, handler and lifecycle regression tests passed")
