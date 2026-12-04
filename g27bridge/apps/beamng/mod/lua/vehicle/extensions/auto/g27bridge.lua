-- G27 Bridge for BeamNG.drive
--
-- Sends the steering force of the vehicle you're driving to the G27 bridge
-- over UDP (127.0.0.1:4445). The bridge (python -m g27bridge beamng) turns it
-- into G27 force feedback, so no Logitech driver is needed.
--
-- Preferred mode ("bng"): BeamNG can't see the G27 as a force-feedback device
-- without Logitech's driver, so its own FFB never runs. We register a virtual
-- FFB device with hydros.enableVirtualWheel(), which runs BeamNG's complete
-- FFB pipeline (lua/vehicle/hydros.lua: FFBcalc) and hands us the finished
-- force instead of sending it to a driver. That gets us everything BeamNG's
-- native FFB does to keep a stiff, delayed steering loop stable: the wheel
-- position predicted between frames, smoothing, damping fitted to the car's
-- measured steering stiffness, a soft limit instead of a hard clip, the
-- low-speed reduction, the soft lock at the end of the steering range, and the
-- spike limiter after resets. Sent from the physics step at BeamNG's FFB rate
-- (200 Hz).
--
-- Fallback mode ("raw", if the game lacks enableVirtualWheel): the raw rack
-- lag BeamNG's FFB starts from (how far the steering hydros lag the commanded
-- position), sampled every physics step and averaged per 120 Hz send. None of
-- the stabilisation above is applied.
--
-- Packet (text):
--   "G27B3 <ffb> <steer> <steerVel> <rpm> <maxRpm> <speed> <hydros> <mode>"
--   ffb:  +1.0 = BeamNG's full FFB torque at its default strength (100),
--         positive pushes the wheel towards negative steering (left).
--   mode: 1 = processed by BeamNG's FFB pipeline (low-speed reduction already
--         applied), 0 = raw rack lag.

local M = {}

local HOST, PORT = "127.0.0.1", 4445
local SEND_INTERVAL = 1 / 120   -- raw mode only; bng mode sends at BeamNG's FFB rate
local FFMAX = 10                -- hydros.lua: FFB force that means full torque
local REF_FORCE_COEF = 100      -- BeamNG's default FFB strength
local BNG_SMOOTHING = 150       -- BeamNG's default FFB smoothing for a new binding
local TAG = "g27bridge"

local udp = nil
local rack = nil       -- the steering hydros (entries of hydros.hydros)
local ffbCoef = 1.2    -- hydros.lua's vehicleFFBForceCoef
local engine = nil
local virtual = false  -- BeamNG's FFB pipeline is feeding us (bng mode)
local prevSteer = nil
local sendAcc = 0      -- time owed towards the next send (keeps the remainder)
local sinceSend = 0    -- actual time since the last send, for steerVel
local dispSum, dispCount = 0, 0  -- physics-step samples since the last send
-- Latest telemetry from updateGFX, sent along with each force in bng mode.
local tSteer, tSteerVel, tRpm, tMaxRpm, tSpeed = 0, 0, 0, 0, 0

local function loadSocket()
  for _, name in ipairs({ "libs/luasocket/socket.socket", "socket.socket", "socket" }) do
    local ok, s = pcall(require, name)
    if ok and type(s) == "table" and s.udp then return s end
  end
  return nil
end

local function send(ffb, mode)
  udp:sendto(string.format("G27B3 %.5f %.4f %.3f %.0f %.0f %.2f %d %d",
    ffb, tSteer, tSteerVel, tRpm, tMaxRpm, tSpeed, #rack, mode), HOST, PORT)
end

-- Same as hydros.lua: hydro length ratio -> steering-input units.
local function toInputSpace(h, state)
  return (state - h.center) * (state > h.center and h.invMultOut or h.invMultIn)
end

-- ---------------------------------------------------------------- bng mode --

-- hydros.lua calls this instead of the driver: (obj, FFBID, force, 0, 0, 0),
-- force in -FFMAX..FFMAX, positive pushes towards negative steering.
local function onBeamNGForce(_, id, force)
  if not udp or not rack or id ~= 0 then return end
  send((tonumber(force) or 0) / FFMAX, 1)
end

-- hydros.lua writes this into electrics.values.steering_input every frame.
-- input.updateGFX has already set it from the wheel, so pass it through.
local function steeringAngle()
  return electrics.values.steering_input or 0
end

local function enableVirtual()
  if not (hydros and hydros.enableVirtualWheel and hydros.getFFBID) then return false end
  local ok, err = pcall(function()
    hydros.enableVirtualWheel(true, steeringAngle, onBeamNGForce)
    -- BeamNG's defaults for a wheel binding. Strength stays at 100 here: the
    -- bridge's 'strength' setting is the only gain.
    hydros.setFFBConfig({ smoothing = BNG_SMOOTHING, forceCoef = REF_FORCE_COEF })
    -- Low-speed reduction (binding default lowspeedCoef = true), unless the
    -- vehicle opts out like onFFBConfigChanged honours.
    local lowspeed = true
    if type(input) == "table" and type(input.lowspeedCoefFFB) == "boolean" then
      lowspeed = input.lowspeedCoefFFB
    end
    hydros.wheelFFBForceCoefLowSpeed = lowspeed and hydros.wheelFFBForceCoef / 10
      or hydros.wheelFFBForceCoef
  end)
  if not ok then
    log("W", TAG, "enableVirtualWheel failed (" .. tostring(err) .. "); using raw rack force.")
    return false
  end
  return true
end

-- --------------------------------------------------------------- raw mode --

-- How far the rack lags the commanded steering, averaged over the hydros.
local function rackDisplacement()
  local sum, n = 0, 0
  for i = 1, #rack do
    local h = rack[i]
    if not h.fIsBroken(obj, h.bcid) then
      local actual = toInputSpace(h, h.fgetDisplacement(obj, h.bcid) * h.invFFBHydroRefL)
      sum = sum + toInputSpace(h, h.state) - actual
      n = n + 1
    end
  end
  if n == 0 then return nil end
  return sum / n
end

-- ------------------------------------------------------------------ setup --

local function findRack()
  rack = {}
  local list = (hydros and hydros.hydros) or {}
  for _, h in ipairs(list) do
    -- hydros.init normalises inputSource and fills in bcid, center, invMult*.
    if h.inputSource == "steering_input" and h.bcid and h.invMultOut and h.invMultIn
       and h.invFFBHydroRefL and h.fgetDisplacement and h.fIsBroken then
      table.insert(rack, h)
    end
  end

  local vinput = v and v.data and v.data.input
  ffbCoef = 1.2 * ((vinput and tonumber(vinput.FFBcoef)) or 1)

  local ok, eng = pcall(function() return powertrain.getDevice("mainEngine") end)
  engine = ok and eng or nil

  if #rack > 0 then
    virtual = enableVirtual()
    log("I", TAG, string.format("Found %d steering hydro(s); FFB coef %.2f; mode %s",
      #rack, ffbCoef, virtual and "bng (BeamNG FFB pipeline)" or "raw"))
  else
    log("W", TAG, "No steering hydros found. FFB will fall back to the centering "
      .. "spring. This vehicle may steer with a different system.")
  end
end

local function onExtensionLoaded()
  local socket = loadSocket()
  if not socket then
    log("E", TAG, "LuaSocket not available; G27 bridge disabled.")
    return
  end
  udp = socket.udp()
  udp:settimeout(0)
  enablePhysicsStepHook()
end

local function onExtensionUnloaded()
  if virtual and hydros and hydros.enableVirtualWheel then
    pcall(hydros.enableVirtualWheel, false)
  end
  virtual = false
end

local function onReset()
  rack = nil  -- hydros.init may have rebuilt its list
  prevSteer = nil
  sendAcc = 0
  sinceSend = 0
  dispSum, dispCount = 0, 0
end

local function onPhysicsStep(dtPhys)
  if not rack or virtual then return end
  local d = rackDisplacement()
  if d and d == d then
    dispSum = dispSum + d
    dispCount = dispCount + 1
  end
end

local function updateGFX(dt)
  if not udp then return end
  if playerInfo and playerInfo.firstPlayerSeated == false then return end
  if not rack then findRack() end

  -- Telemetry for the packet (both modes).
  local e = electrics.values
  local steer = e.steering_input or 0
  if prevSteer and dt > 0 then tSteerVel = (steer - prevSteer) / dt end
  prevSteer = steer
  tSteer = steer
  tRpm = e.rpm or 0
  tMaxRpm = (engine and engine.maxRPM) or e.maxrpm or 0
  tSpeed = e.wheelspeed or 0

  if virtual then
    -- Binding changes re-run hydros.onFFBConfigChanged, which can drop our
    -- virtual device. Put it back.
    if hydros.getFFBID() < 0 then virtual = enableVirtual() end
    return  -- onBeamNGForce sends from the physics step
  end

  sendAcc = sendAcc + dt
  sinceSend = sinceSend + dt
  if sendAcc < SEND_INTERVAL then return end
  -- Carry the remainder so the average rate is 120 Hz at any frame rate.
  -- Below 120 fps, send every frame.
  sendAcc = sendAcc - SEND_INTERVAL
  if sendAcc >= SEND_INTERVAL then sendAcc = 0 end
  sinceSend = 0

  -- No physics steps since the last send means the game is paused: send
  -- nothing, so the bridge falls back to its idle spring.
  if #rack > 0 and dispCount == 0 then return end

  local ffb = 0
  if dispCount > 0 then
    ffb = REF_FORCE_COEF * ffbCoef * (dispSum / dispCount) / FFMAX
  end
  dispSum, dispCount = 0, 0
  send(ffb, 0)
end

M.onExtensionLoaded = onExtensionLoaded
M.onExtensionUnloaded = onExtensionUnloaded
M.onReset = onReset
M.onPhysicsStep = onPhysicsStep
M.updateGFX = updateGFX

return M
