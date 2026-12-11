-- Hydrants: open any fire hydrant with the game's wrench, as far as you like, to flood the area; and
-- place new ones.
--
--   hold the wrench at a hydrant, aim at its front and press E: the game's own pipe-repair move (the
--     wrench clamps on). Hold left mouse and move RIGHT to open, LEFT to close, a turn at a time; the
--     flow follows how far it is open (10 % open = 10 % of full flow). Press E again to let go.
--   hold E at a hydrant you placed (empty hands): take it down
--   fire hose and fire hydrant: tools from the shop, loaded into the van in Equipment Selection, carried
--   like the game's tools (see the tools section below)
--
-- Hydrants are found by mesh name ("hydrant" in the static mesh), so map scenery hydrants (instanced
-- meshes), the game's BP_Hydrant actors and placed ones all work.
--
-- The valve is the game's broken-pipe actor (BP_FluxNiagaraActor_Fountain), put at the hydrant's front
-- outlet when the player comes near with the wrench: its interaction prompt (retitled Open / Close), its
-- wrench animation and its water jet. The game turns that pipe's wrench only one way (closing), so while
-- the player works it the script reads the mouse itself: each frame of the repair the game calls the
-- pipe's f_AdjustOutput, and a hook on it turns the wrench, sets the opening and the jet. The water is the
-- game's own FluidFlux source actor (spawned the same safe way as SandboxWater: no simulation reset, no
-- drain-all) where the jet lands, or at the fire hose nozzle.

local SOURCE_CLASS = "/Game/FluidFlux/Simulation/Modifiers/BP_FluxModifierSourceActor.BP_FluxModifierSourceActor_C"
local SOURCE_TEMPLATE = SOURCE_CLASS .. ":FluxModifierSource_GEN_VARIABLE"
local HYDRANT_CLASS = "/Game/DrainSim/LevelEditor/EditorAssets/BP_Hydrant.BP_Hydrant_C"
local FOUNTAIN_CLASS = "/Game/DrainSim/LevelEditor/EditorAssets/BP_FluxNiagaraActor_Fountain.BP_FluxNiagaraActor_Fountain_C"

local WRENCH = 16             -- EALSOverlayState Wrench
local REACH = 250             -- cm from the camera (horizontal) to a hydrant, for E
local FACING = 0.6            -- cos of the max angle between view and hydrant (about 53 degrees)
local NEAR = 450              -- cm: a hydrant gets its valve when the player is this close with the wrench
-- The game's focus check needs a clear line of sight to the pipe's origin, so the valve sits at the
-- front outlet, outside the hydrant's body, and the jet goes away from the player, past the hydrant.
local OUTLET_OUT = 30         -- cm from the hydrant's middle toward the player
local OUTLET_Z = 50           -- cm above the hydrant's base
local JET_REACH = 280         -- cm from the pipe to where its jet lands (measured: 2.8 m from 45 cm up)
-- The source component is 10 m x 10 m x 1 m (relative scale 1000 x 1000 x 100), so the actor scale is
-- a fraction. A hydrant's source has the water truck's hose-end shape (a 50 x 50 x 1 cm patch on the
-- ground: PUMP.shape.out) and, fully open, its intensity, so it lets out as much as the truck empties
-- (asked for 2026-12-11; up to 1.1.1 it was a 1 m patch at 0.34, a thirteenth of that).
local SOURCE_SIZE = 0.05      -- source actor scale, XY
local SOURCE_HEIGHT = 0.01    -- source actor scale, Z
local SOURCE_UP = 25          -- landing points are this far above the ground (the source goes on the ground)
local MAX_FLOW = 12 * 1.5     -- = PUMP.int_out
local VIS_MAX = 0.95          -- jet strength (the pipe's VolumeMultiplier) when fully open
local STROKE = 60             -- degrees the wrench turns in one stroke (the game's ToolMaxRotation)
local FULL_TURN = 240         -- degrees of wrench turning from closed to fully open (four strokes)
local DEG_PER_UNIT = 3.0      -- wrench degrees per unit of the game's mouse delta

local hyd = {}        -- key -> { h =, f = pipe actor, ui = its interactable component, src = source, o = 0..1, land = }
local by_addr = {}    -- pipe actor address -> hyd entry
local session = nil   -- the wrench on a hydrant: { st =, down =, base =, stroke =, raw = }
local in_adjust = false
local placed = {}     -- hydrant actors set up from the fire hydrant tool
local hoses = {}      -- fire hoses attached to hydrants: key -> { hose =, nozzle =, finish =, h = }
local firehose = nil  -- nil, or { state = "laying", ... } while a hose is being laid from the held coil
local targeted_nozzle, spawn_tool, use_up_tool, KINDS, ground_below, trace -- defined further down
local truck_route, truck_button_in_focus, truck_press   -- the water truck, further down
local drive, truck_exit, DV                             -- driving it, further down

local function log(msg) print("[Hydrants] " .. msg .. "\n") end
local function valid(o) return o ~= nil and o:IsValid() end
local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end

local function pc_pawn()
    local pc = FindFirstOf("PlayerController")
    if not valid(pc) then return nil end
    return pc, pc.Pawn
end

local hint_clear_at = nil   -- poll tick at which to clear the hint
local tick = 0              -- poll ticks (30 ms)

-- On-screen text in the game's own hint style. StartHint showed nothing; ShowHintPlayer does.
local function hint(text, seconds)
    local _, pawn = pc_pawn()
    if valid(pawn) then pcall(function() pawn:ShowHintPlayer(FText(text), 0) end) end
    hint_clear_at = tick + math.floor((seconds or 3) / 0.03)
    log(text)
end

local function clear_hint()
    local _, pawn = pc_pawn()
    if valid(pawn) then pcall(function() pawn:ShowHintPlayer(FText(""), 0) end) end
    hint_clear_at = nil
end

-- All hydrant positions in the level: {key=, X=, Y=, Z=}
local function find_hydrants()
    local list = {}
    local function add(x, y, z)
        for _, h in ipairs(list) do
            if math.abs(h.X - x) < 100 and math.abs(h.Y - y) < 100 then return end
        end
        list[#list + 1] = { key = string.format("%d,%d", math.floor(x / 50), math.floor(y / 50)), X = x, Y = y, Z = z }
    end
    for _, c in ipairs(FindAllOf("StaticMeshComponent") or {}) do
        -- components being destroyed (e.g. a removed spray effect) can still be listed: skip any that fail
        local okm, m = pcall(function()
            if not c:IsValid() then return nil end
            -- not the carryable hydrant tool, nor the one in the player's hands; while the game picks a
            -- tool up its mesh briefly has no owner, and then it is hidden
            local o = c:GetOwner()
            if not valid(o) or not c:IsVisible() then return nil end
            local on = o:GetClass():GetFName():ToString()
            if on == "BP_InteractionBase_C" or on == "BP_Character_C" then return nil end
            return c.StaticMesh
        end)
        local okn, is_h = pcall(function() return valid(m) and m:GetFName():ToString():lower():find("hydrant") ~= nil end)
        if okm and okn and is_h then
            local isISM = c:GetClass():GetFName():ToString():find("InstancedStaticMeshComponent") ~= nil
            if isISM then
                local n = c:GetInstanceCount()
                for i = 0, n - 1 do
                    local t = {}
                    c:GetInstanceTransform(i, t, true)
                    local p = t.Translation or (t.OutInstanceTransform and t.OutInstanceTransform.Translation)
                    if p then add(p.X, p.Y, p.Z) end
                end
            else
                local p = c:K2_GetComponentLocation()
                add(p.X, p.Y, p.Z)
            end
        end
    end
    return list
end

-- The hydrant list, scanned again every few seconds (the scan goes over every mesh in the level).
local hydrant_cache = { list = nil, at = -1000 }
local function hydrants()
    if not hydrant_cache.list or tick - hydrant_cache.at > 150 then
        hydrant_cache.list, hydrant_cache.at = find_hydrants(), tick
    end
    return hydrant_cache.list
end
local function forget_hydrants() hydrant_cache.list = nil end

local function camera()
    local pc = pc_pawn()
    if not pc then return nil end
    local cm = pc.PlayerCameraManager
    return cm:GetCameraLocation(), cm:GetCameraRotation()
end

local function targeted_hydrant()
    local loc, rot = camera()
    if not loc then return nil end
    local y = math.rad(rot.Yaw)
    local fx, fy = math.cos(y), math.sin(y)
    local best, bestd = nil, REACH
    for _, h in ipairs(hydrants()) do
        local dx, dy = h.X - loc.X, h.Y - loc.Y
        local d = math.sqrt(dx * dx + dy * dy)
        if d < bestd and d > 1 and (dx * fx + dy * fy) / d > FACING then best, bestd = h, d end
    end
    return best
end

local function spawn_source(loc, volume)
    local cls, tpl = StaticFindObject(SOURCE_CLASS), StaticFindObject(SOURCE_TEMPLATE)
    if not valid(cls) or not valid(tpl) then
        hint("No water simulation in this level")
        return nil
    end
    local cdo = cls:GetCDO()
    local keys = { "Mode", "Duration", "Intensity", "Volume", "Edge", "Shape" }
    local saved = { RestartSimulationOnEdit = cdo.RestartSimulationOnEdit }
    for _, k in ipairs(keys) do saved[k] = tpl[k] end
    cdo.RestartSimulationOnEdit = false
    tpl.Mode, tpl.Duration, tpl.Intensity, tpl.Volume, tpl.Edge, tpl.Shape = 0, -1.0, 0.0, volume or 1.0, 1.0, 1
    local ok, actor = pcall(function()
        return FindFirstOf("World"):SpawnActor(cls, { X = loc.X, Y = loc.Y, Z = -100000 }, { Pitch = 0, Yaw = 0, Roll = 0 })
    end)
    for _, k in ipairs(keys) do tpl[k] = saved[k] end
    cdo.RestartSimulationOnEdit = saved.RestartSimulationOnEdit
    if not ok or not valid(actor) then log("source spawn failed: " .. tostring(actor)); return nil end
    actor:SetActorScale3D({ X = SOURCE_SIZE, Y = SOURCE_SIZE, Z = SOURCE_HEIGHT })
    actor.FluxModifierSource.Intensity = 0
    actor:K2_SetActorLocation(loc, false, {}, true)
    return actor
end

local function load_class(path)
    local c = StaticFindObject(path)
    if not valid(c) then LoadAsset(path); c = StaticFindObject(path) end
    return valid(c) and c or nil
end

-- The hose end's effects (the game's BP_HoseSource: its jet, splash and sounds; they kept playing on a
-- closed hydrant when only the jet was switched off). BP_HoseSource is a copy of the game's leaking pipe:
-- its jet's strength is set the pipe's way (Length, then f_AdjustOutput), which the game's pump does and
-- up to 1.1.1 the mod didn't, so the jet ran at 0. strength: the opening (1 for the truck).
local NOZZLE_FX = { "Water", "NS_WaterImpact", "MS_FountainImpact", "MS_WaterDroplets", "MS_FountainSource" }
local function set_nozzle_water(entry, on, strength)
    if not entry or not valid(entry.nozzle) then return end
    if entry.water_on ~= on then
        entry.water_on = on
        for _, n in ipairs(NOZZLE_FX) do
            pcall(function()
                local c = entry.nozzle[n]
                if not valid(c) then return end
                if on then c:SetVisibility(true, true); c:Activate(true)
                else c:Deactivate(); c:SetVisibility(false, true) end
            end)
        end
    end
    local vis = on and clamp(strength or 1, 0, 1) * VIS_MAX or 0
    if entry.jet_vis == vis then return end
    entry.jet_vis = vis
    local n = entry.nozzle
    pcall(function()
        n.Length = (vis + 0.05) * n.MaxLength
        n:f_AdjustOutput(vis)
    end)
end

-- Where the water goes: the hose's landing point if a fire hose is attached, else where the jet lands.
local function water_point(st)
    local e = hoses[st.h.key]
    if e and e.land then return e.land end
    return st.land
end

-- Show a hydrant's state: the jet (none while a hose takes the water), the source's flow and place.
-- inside = called from the pipe's own f_AdjustOutput: only set Length, from which the game's next call
-- each frame takes the jet strength (Length / MaxLength - 0.05).
local function show(st, inside)
    local f = st.f
    local vis = hoses[st.h.key] and 0 or st.o * VIS_MAX
    if valid(f) then
        f.Length = (vis + 0.05) * f.MaxLength
        if not inside then
            in_adjust = true
            pcall(function() f:f_AdjustOutput(vis) end)
            in_adjust = false
        end
    end
    local e = hoses[st.h.key]
    set_nozzle_water(e, st.o > 0, st.o)
    if st.o > 0 and not valid(st.src) then
        local p = water_point(st)
        if p then st.src = spawn_source({ X = p.X, Y = p.Y, Z = p.Z - SOURCE_UP }) end
    end
    if valid(st.src) then
        local p = water_point(st)
        if p then
            p = { X = p.X, Y = p.Y, Z = p.Z - SOURCE_UP }
            local l = st.src:K2_GetActorLocation()
            if math.abs(l.X - p.X) + math.abs(l.Y - p.Y) + math.abs(l.Z - p.Z) > 5 then
                st.src:K2_SetActorLocation(p, false, {}, true)
            end
        end
        st.src.FluxModifierSource.Intensity = st.o * MAX_FLOW
    end
end

-- Call after a hose is attached or removed.
local function route_water(h)
    if h.truck then truck_route(); return end
    local st = hyd[h.key]
    if st then show(st) else set_nozzle_water(hoses[h.key], false) end
end

-- Where a jet from p going along (dx, dy) comes down: JET_REACH out, or short of a wall in the way.
local function landing(p, dx, dy, ignore)
    local to = { X = p.X + dx * JET_REACH, Y = p.Y + dy * JET_REACH, Z = p.Z }
    local hit = trace(p, to, ignore)
    if hit then to = { X = hit.X - dx * 30, Y = hit.Y - dy * 30, Z = p.Z } end
    local g = ground_below(to.X, to.Y, p.Z + 50, ignore)
    return { X = to.X, Y = to.Y, Z = (g and g.Z or p.Z - OUTLET_Z) + SOURCE_UP }
end

-- The pipe's interactable component (the game's interaction system): its prompt says Open / Close.
local UI_TITLE = "Title_14_C717AC4C4549899952513DA2A7D97F95"
local UI_DESC = "Description_15_6769514C4C151EC573C3168754A0D5E6"
local function title_text(st)
    if st.o <= 0 then return "Open / Close   (closed)" end
    return string.format("Open / Close   %d%% open", math.floor(st.o * 100 + 0.5))
end

-- Show the opening in the prompt's title (the game redraws the prompt on TriggerFocusUpdateOnServer).
local function update_title(st)
    local ui = st.ui
    if not valid(ui) then return end
    pcall(function()
        ui["Widget UI Info"][UI_TITLE] = FText(title_text(st))
        ui:TriggerFocusUpdateOnServer()
    end)
end

local function retitle(f, st)
    local ui
    pcall(function() ui = f.AC_MakeInteractable end)
    if not valid(ui) then
        for _, c in ipairs(FindAllOf("AC_MakeInteractable_C") or {}) do
            if valid(c) and c:GetOwner():GetAddress() == f:GetAddress() then ui = c; break end
        end
    end
    if not valid(ui) then log("pipe has no interactable component"); return end
    st.ui = ui
    local w = ui["Widget UI Info"]
    w[UI_TITLE] = FText(title_text(st))
    w[UI_DESC] = FText("Hold Primary, then move\nright to open, left to close")
end

-- The end of a stroke: the wrench goes back for the next one. The game calls f_AdjustOutput only while
-- the button is held, so the poll sees the release (up to 1.1.1 only the hook looked, never saw it, and
-- the wrench kept the last stroke's turn: each stroke started further round).
local LMB_KEY = { KeyName = FName("LeftMouseButton") }
local function wrench_release(s, pawn)
    s.down = false
    local w = valid(pawn) and pawn.Wrench or nil
    if s.base and valid(w) then w:K2_SetActorRotation(s.base, false) end
end

-- Each frame of the wrench on a hydrant's pipe (and after the script's own calls, which in_adjust skips).
-- The opening goes in whole percents, so the prompt shows exactly what is set (up to 1.1.1 the prompt
-- moved in 5 % steps and a hydrant left at "2 %" could really be 0.4 %, shown as 0 % afterwards).
local function on_adjust(f)
    if in_adjust or not valid(f) then return end
    local st = by_addr[f:GetAddress()]
    if not st then return end
    local pc, pawn = pc_pawn()
    if not valid(pawn) or not pawn.Repairing then return end
    if not session or session.st ~= st then session = { st = st, down = false } end
    local s = session
    local w = pawn.Wrench
    if pc:IsInputKeyDown(LMB_KEY) then
        local x, y = {}, {}
        pc:GetInputMouseDelta(x, y)
        local dx = x.DeltaX or 0
        if not s.down then
            s.down, s.stroke, s.raw = true, 0, st.o
            s.base = valid(w) and w:K2_GetActorRotation() or nil
        end
        local want = clamp(s.stroke + dx * DEG_PER_UNIT, -STROKE, STROKE)
        local raw = clamp(s.raw + (want - s.stroke) / FULL_TURN, 0, 1)
        s.stroke = s.stroke + (raw - s.raw) * FULL_TURN
        s.raw = raw
        local o = math.floor(raw * 100 + 0.5) / 100
        if o ~= st.o then
            st.o = o
            update_title(st)
        end
        -- opening turns the wrench the other way from the game's closing stroke (which adds yaw)
        if s.base and valid(w) then
            w:K2_SetActorRotation({ Pitch = s.base.Pitch, Yaw = s.base.Yaw - s.stroke, Roll = s.base.Roll }, false)
        end
    elseif s.down then
        wrench_release(s, pawn)
    end
    show(st, true)
end

local hooked_fn = nil
local function hook_adjust()
    local fn = StaticFindObject(FOUNTAIN_CLASS .. ":f_AdjustOutput")
    if not valid(fn) or hooked_fn == fn:GetAddress() then return end
    local ok, err = pcall(RegisterHook, FOUNTAIN_CLASS .. ":f_AdjustOutput", function(ctx)
        local ok2, e2 = pcall(on_adjust, ctx:get())
        if not ok2 then log("wrench error: " .. tostring(e2)) end
    end)
    if ok then hooked_fn = fn:GetAddress() else log("hook failed: " .. tostring(err)) end
end

local function destroy_valve(st)
    if valid(st.f) then by_addr[st.f:GetAddress()] = nil; st.f:K2_DestroyActor() end
    st.f = nil
end

-- Put the hydrant's valve (the game's pipe) at its outlet on the player's side. The jet points toward
-- the player: the game walks the player to about 45 cm out along the jet, facing back at the pipe (in
-- front of a wall leak), so this keeps the player in front of the hydrant rather than inside it.
local function place_valve(st, pawn)
    local h = st.h
    local me = pawn:K2_GetActorLocation()
    local dx, dy = me.X - h.X, me.Y - h.Y
    local d = math.max(1, math.sqrt(dx * dx + dy * dy))
    dx, dy = dx / d, dy / d
    local yaw = math.deg(math.atan(dy, dx))
    if valid(st.f) and st.yaw and math.abs(((yaw - st.yaw + 180) % 360) - 180) < 45 then return end
    local cls = load_class(FOUNTAIN_CLASS)
    if not cls then log("pipe class not found"); return end
    hook_adjust()
    destroy_valve(st)
    local at = { X = h.X + dx * OUTLET_OUT, Y = h.Y + dy * OUTLET_OUT, Z = h.Z + OUTLET_Z }
    local ok, f = pcall(function()
        return FindFirstOf("World"):SpawnActor(cls, at, { Pitch = 0, Yaw = yaw, Roll = 0 })
    end)
    if not ok or not valid(f) then log("pipe spawn failed: " .. tostring(f)); return end
    f.UseInteraction = true
    st.f, st.yaw = f, yaw
    by_addr[f:GetAddress()] = st
    pcall(retitle, f, st)
    st.land = landing(at, dx, dy, { pawn, f })
    show(st)
end

-- With the wrench in hand: give the hydrants nearby their valve. A closed one turns its jet away from
-- wherever the player comes from; an open one keeps it.
local function valves_near(pawn)
    local me = pawn:K2_GetActorLocation()
    for _, h in ipairs(hydrants()) do
        if (h.X - me.X) ^ 2 + (h.Y - me.Y) ^ 2 < NEAR * NEAR then
            local st = hyd[h.key]
            if not st then st = { h = h, o = 0 }; hyd[h.key] = st end
            if not valid(st.f) or (st.o == 0 and not (session and session.st == st)) then place_valve(st, pawn) end
        end
    end
end

-- The wrench let go of a hydrant (E again): say how far it is open.
local function end_session()
    local st = session.st
    session = nil
    update_title(st)
    if st.o <= 0 then hint("Hydrant closed", 2)
    else hint(string.format("Hydrant %d%% open", math.floor(st.o * 100 + 0.5)), 2) end
end

-- E: holding E (empty hands) on a hydrant you placed takes it down; the wrench is the game's own E.
local HOLD_TICKS = 20       -- 0.6 s
local pending = nil         -- E pressed at a hydrant or nozzle, waiting to see tap or hold

local function on_interact()
    local _, pawn = pc_pawn()
    if not valid(pawn) or pawn.Repairing then return end
    if drive then truck_exit(); return end
    if firehose and firehose.state == "laying" then return end
    local tb = truck_button_in_focus()
    if tb then truck_press(tb); return end
    if pawn.Holding then return end
    local nk = targeted_nozzle()
    if nk then pending = { nozzle = nk, ticks = 0 }; return end
    local h = targeted_hydrant()
    if h then pending = { h = h, ticks = 0 } end
end

-- Set up a hydrant (the game's level-editor BP_Hydrant) at a point, facing yaw.
local function place_hydrant_at(at, yaw)
    local cls = load_class(HYDRANT_CLASS)
    if not cls then hint("Hydrant asset not found"); return nil end
    local ok, a = pcall(function()
        return FindFirstOf("World"):SpawnActor(cls, { X = at.X, Y = at.Y, Z = at.Z }, { Pitch = 0, Yaw = yaw, Roll = 0 })
    end)
    if not ok or not valid(a) then hint("Couldn't set the hydrant up"); return nil end
    placed[#placed + 1] = a
    forget_hydrants()
    return a
end

local function placed_at(h)
    for i, a in ipairs(placed) do
        if valid(a) then
            local p = a:K2_GetActorLocation()
            if math.abs(p.X - h.X) < 100 and math.abs(p.Y - h.Y) < 100 then return i, a end
        end
    end
    return nil
end

local function destroy_hose(entry)
    if not entry then return end
    if valid(entry.hose) then entry.hose:K2_DestroyActor() end
    if valid(entry.nozzle) then entry.nozzle:K2_DestroyActor() end
end

local function remove_hydrant(h)
    local i, a = placed_at(h)
    if not a then return false end
    local st = hyd[h.key]
    if st then
        destroy_valve(st)
        if valid(st.src) then st.src:K2_DestroyActor() end
        hyd[h.key] = nil
    end
    destroy_hose(hoses[h.key]); hoses[h.key] = nil
    local p = a:K2_GetActorLocation()
    a:K2_DestroyActor()
    table.remove(placed, i)
    forget_hydrants()
    spawn_tool(KINDS.hydrant, { X = p.X, Y = p.Y, Z = p.Z + 30 }, 0)
    hint("Hydrant taken down. Hold E on it to pick it up", 3)
    return true
end

---------------------------------------------------------------------------------------------------
-- Fire hose. A tool like the game's own: bought in the shop (5 buckets' price), lying at the truck at
-- mission start, picked up by holding E and carried as a coil. It uses the game's pump hose pieces:
-- BP_HoseSpline (the hose) and BP_HoseSource (the nozzle with its water jet). While laying it, the hose
-- wears the game's placement material, whose green/red colour the player character sets every frame
-- from where you aim (the same rule the pump hose follows); the nozzle can only go down while it is green.
--   carrying the coil, left-click a hydrant: attach the hose; walk, and the hose follows you
--   left-click: put the nozzle down where you aim (the coil is used up)    right-click: cancel
--   tap E at the hose end (its Pick Up! prompt): carry it; left-click puts it down again
--   hold E at the hose end: roll the hose up; the coil lies there to pick up again
-- The water comes out where the hose end's jet lands; a closed hydrant's hose end is still (no jet,
-- no splash, no sound).
-- The coil is the game's own tool actor (BP_InteractionBase) with the coiled hose mesh and the Carry
-- hold pose, so the game's "hold E to pick up" works on it. The game drops a held tool as a plain
-- BP_InteractionBase without mesh or pose; the script catches that drop (the pawn's DroppedItem) and
-- turns it back into a coil.
---------------------------------------------------------------------------------------------------
local TOOL_CLASS = "/Game/DrainSim/Tools/BP_InteractionBase.BP_InteractionBase_C"
local CARRY = 17             -- EALSOverlayState Carry: held in both hands
local TOOLS_MAP = "Struct Tools Amount"
local F_UNLOCKED = "Unlocked_1_87E51B7946E28AF8D9B1109BAB0398DF"
local F_OWNED = "MaximumAmount_10_85B143684B369B555228FA895A503ED0"
local F_SELECTED = "Amount_4_C51523CE488C8824001776BE135BA552"

-- The mod's tools. key = name in the game's tool map (and shop tile / equipment row), price in buckets.
KINDS = {
    hose = {
        key = "FireHose", name = "Fire Hose", buckets = 5, weight = 5,
        mesh = "/Game/ConstructionSite/Meshes/ConstructionSite/SM_Hose01.SM_Hose01",
        icon = "/Game/Mods/HydrantTools/T_Icon_FireHose.T_Icon_FireHose",
        bar_icon = "/Game/Mods/HydrantTools/T_Tool_FireHose.T_Tool_FireHose",
        desc = "90 m of fire hose. Carry it to a fire hydrant, attach it, lay it out and put the nozzle down where the water should go. Open the hydrant with the wrench.",
        hint = "Fire hose: left-click a fire hydrant to attach it",
    },
    hydrant = {
        key = "FireHydrant", name = "Fire Hydrant", buckets = 5, weight = 12,
        mesh = "/Game/DrainSim/Tools/InflateableBarrier/Meshes/Hydrant/SM_Hydrant_Only.SM_Hydrant_Only",
        icon = "/Game/Mods/HydrantTools/T_Icon_FireHydrant.T_Icon_FireHydrant",
        bar_icon = "/Game/Mods/HydrantTools/T_Tool_FireHydrant.T_Tool_FireHydrant",
        desc = "A fire hydrant to set up anywhere. Carry it where you need water and left-click the ground. Open it with the wrench, or lead its water away with a fire hose.",
        hint = "Fire hydrant: left-click the ground to set it up",
    },
}
local KIND_LIST = { KINDS.hose, KINDS.hydrant }
local KINDS_BY_KEY = {}
for _, k in ipairs(KIND_LIST) do KINDS_BY_KEY[k.key] = k end
for _, k in ipairs(KIND_LIST) do k.mesh_name = k.mesh:match("%.([^.]+)$") end
local HOSE_CLASS = "/Game/DrainSim/Tools/Pump/BP_HoseSpline.BP_HoseSpline_C"
local NOZZLE_CLASS = "/Game/DrainSim/Tools/Pump/BP_HoseSource.BP_HoseSource_C"
local PREVIEW_MAT = "/Game/DrainSim/Tools/Pump/Meshes/M_Placeholder_Inst.M_Placeholder_Inst"
local HOSE_MPC = "/Game/DrainSim/Tools/Pump/Meshes/MPC_WaterHose.MPC_WaterHose"
local HOSE_MAX = 9000        -- cm of hose (3 x the first 30 m, 2026-12-11)
local AIM_REACH = 1000       -- cm from the camera to where a hose being laid can end (the pump hose's way)
local NOZZLE_REACH = 400     -- cm from the camera to where the nozzle can go


local function ksl() return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end

trace = function(a, b, ignore)
    local pc, pawn = pc_pawn()
    local hit = {}
    local ok, did = pcall(function()
        return ksl():LineTraceSingle(pc, a, b, 0, false, ignore or { pawn }, 0, hit, true,
            { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    end)
    if ok and did then
        local h = hit.OutHit or hit
        local hp, hn = h.ImpactPoint, h.ImpactNormal
        if hp then return { X = hp.X, Y = hp.Y, Z = hp.Z }, hn and { X = hn.X, Y = hn.Y, Z = hn.Z } end
    end
    return nil
end

ground_below = function(x, y, z, ignore)
    return trace({ X = x, Y = y, Z = z + 50 }, { X = x, Y = y, Z = z - 500 }, ignore)
end

local function aim_point(range)
    local loc, rot = camera()
    if not loc then return nil end
    local p, y = math.rad(rot.Pitch), math.rad(rot.Yaw)
    local d = { X = math.cos(p) * math.cos(y), Y = math.cos(p) * math.sin(y), Z = math.sin(p) }
    local hit, n = trace(loc, { X = loc.X + d.X * range, Y = loc.Y + d.Y * range, Z = loc.Z + d.Z * range })
    -- a wall or other steep face: the ground just in front of it instead
    if hit and n and n.Z < 0.6 then
        local hl = math.sqrt(d.X * d.X + d.Y * d.Y)
        if hl < 0.01 then return hit end
        local x, yy = hit.X - d.X / hl * 25, hit.Y - d.Y / hl * 25
        return ground_below(x, yy, hit.Z)
    end
    return hit
end

-- The hose preview's colour: green where it can go, red where not. The preview material reads it from the
-- game's MPC_WaterHose, which the pump hose sets the same way. (The mod used to read it back as its own
-- answer; after a pump hose had left it red, the fire hose could never be put down, 2026-12-10.)
local function hose_color(ok)
    local m = StaticFindObject(HOSE_MPC)
    if not valid(m) then return end
    pcall(function()
        StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary"):SetVectorParameterValue(FindFirstOf("World"), m,
            FName("Color"), ok and { R = 0, G = 1, B = 0, A = 1 } or { R = 1, G = 0, B = 0, A = 1 })
    end)
end

local function dist(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function path_length(pts)
    local n = 0
    for i = 2, #pts do n = n + dist(pts[i - 1], pts[i]) end
    return n
end

-- Lay the hose along pts. Each call rebuilds the hose meshes; preview = placement look, no collision
-- (so the player doesn't trip on it and the game doesn't offer to "repair" it).
-- The hose draws at most MaxDistance + 2 one-metre meshes; the game's own is 12, so up to 1.1.1 a fire hose
-- was drawn only its first 14 m, whatever its length (measured 2026-12-11: 14 meshes on a 60 m route,
-- 60 with 100).
local function shape_hose(hose, pts, preview)
    pcall(function() hose.MaxDistance = math.ceil(HOSE_MAX / 100) + 10 end)
    hose:AddSplinePoint(pts)
    local mat = preview and StaticFindObject(PREVIEW_MAT) or nil
    hose.SplineMeshes:ForEach(function(_, e)
        local m = e:get()
        if valid(m) then
            if mat and valid(mat) then m:SetMaterial(0, mat) end
            pcall(function() m:SetCollisionEnabled(0) end)
        end
    end)
end

-- The hose from its start (fh.points: the outlet and the ground next to it) to finish (a ground point),
-- the way the game lays a pump hose: along a navmesh path (round buildings and the level's own cars;
-- not round things added while playing, like the water truck), straight on from where the path stops
-- when the end is off the navmesh (in water, on a car), laid on the ground every metre.
local function hose_points(fh, finish)
    local s1, s2 = fh.points[1], fh.points[2]
    local pts = { s1, s2 }
    local way
    local _, pawn = pc_pawn()
    pcall(function()
        local path = StaticFindObject("/Script/NavigationSystem.Default__NavigationSystemV1")
            :FindPathToLocationSynchronously(pawn, s2, finish, pawn, nil)
        if valid(path) then
            way = {}
            path.PathPoints:ForEach(function(_, e) local q = e:get(); way[#way + 1] = { X = q.X, Y = q.Y, Z = q.Z } end)
        end
    end)
    if not way or #way < 2 then way = { s2, finish } end
    way[1] = s2
    if dist(way[#way], finish) > 30 then way[#way + 1] = finish else way[#way] = finish end
    for i = 2, #way do
        local a, b = way[i - 1], way[i]
        local n = math.max(1, math.ceil(dist(a, b) / 100))
        for k = 1, n do
            local t = k / n
            local x, y, z = a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t, a.Z + (b.Z - a.Z) * t
            if i == #way and k == n then
                pts[#pts + 1] = { X = finish.X, Y = finish.Y, Z = finish.Z + 6 }
            else
                local g = ground_below(x, y, z + 60)
                pts[#pts + 1] = { X = x, Y = y, Z = (g and g.Z or z) + 6 }
            end
        end
    end
    return pts
end

local function attach_hose(h)
    if hoses[h.key] then
        hint((h.truck and "The truck" or "This hydrant") .. " already has a fire hose. Hold E at its nozzle to take it away", 3)
        return
    end
    local cls = load_class(HOSE_CLASS)
    if not cls then hint("Hose asset not found"); return end
    local outlet, first
    if h.outlet then
        -- the truck's outlet, then straight back to the ground
        local o, dx, dy = h.outlet, h.out_dir.X, h.out_dir.Y
        outlet = { X = o.X, Y = o.Y, Z = o.Z }
        local g = ground_below(o.X + dx * 60, o.Y + dy * 60, o.Z + 40)
        first = { X = o.X + dx * 60, Y = o.Y + dy * 60, Z = (g and g.Z or h.Z) + 6 }
    else
        local _, pawn = pc_pawn()
        local me = pawn:K2_GetActorLocation()
        local dx, dy = me.X - h.X, me.Y - h.Y
        local d = math.max(1, math.sqrt(dx * dx + dy * dy))
        dx, dy = dx / d, dy / d
        -- out of the side outlet facing the player, down to the ground
        outlet = { X = h.X + dx * 22, Y = h.Y + dy * 22, Z = h.Z + 45 }
        local g = ground_below(h.X + dx * 60, h.Y + dy * 60, h.Z + 40)
        first = { X = h.X + dx * 60, Y = h.Y + dy * 60, Z = (g and g.Z or h.Z) + 6 }
    end
    local ok, hose = pcall(function() return FindFirstOf("World"):SpawnActor(cls, outlet, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
    if not ok or not valid(hose) then hint("Couldn't attach the hose"); return end
    firehose = { state = "laying", h = h, hose = hose, points = { outlet, first }, last_shape = 0 }
    shape_hose(hose, firehose.points, true)
    hint("Hose attached. Aim where the water should go (up to 90 m of hose), left-click to put the nozzle down (right-click cancels)", 5)
end

-- Where a hose end's water comes up: HOSE_JET out along it, just past its tip. Up to 1.1.1 it was where
-- its jet lands (2.2 m out), but in water or on a slope the jet can't be seen, and the water came up well
-- ahead of a hose end that showed nothing (reported 2026-12-11).
local HOSE_JET = 40

local function nozzle_landing(at, yaw, noz)
    local y = math.rad(yaw)
    local dx, dy = math.cos(y), math.sin(y)
    local from = { X = at.X, Y = at.Y, Z = at.Z + 30 }
    local to = { X = at.X + dx * HOSE_JET, Y = at.Y + dy * HOSE_JET, Z = at.Z + 30 }
    local _, pawn = pc_pawn()
    local ignore = { pawn, noz }   -- the hose end's own collision (its pick-up prompt) is on
    local hit = trace(from, to, ignore)
    if hit then to = { X = hit.X - dx * 30, Y = hit.Y - dy * 30, Z = to.Z } end
    local g = ground_below(to.X, to.Y, at.Z + 60, ignore)
    return { X = to.X, Y = to.Y, Z = (g and g.Z or at.Z) + SOURCE_UP }
end

-- Put the hose end (the game's BP_HoseSource) down at finish, the hose along pts.
local function make_nozzle(fh, finish, pts)
    local cls = load_class(NOZZLE_CLASS)
    if not cls then hint("Nozzle asset not found"); return nil end
    local prev = pts[#pts - 1]
    local yaw = math.deg(math.atan(finish.Y - prev.Y, finish.X - prev.X))
    local ok, noz = pcall(function()
        return FindFirstOf("World"):SpawnActor(cls, { X = finish.X, Y = finish.Y, Z = finish.Z + 6 }, { Pitch = 0, Yaw = yaw, Roll = 0 })
    end)
    if not ok or not valid(noz) then hint("Couldn't place the nozzle"); return nil end
    -- its collision stays on: that gives it the game's "E Pick Up!" prompt (which does nothing by itself
    -- without a pump; the script picks the end up)
    pcall(shape_hose, fh.hose, pts, false)
    pcall(function()
        local mat = fh.hose.Material
        fh.hose.SplineMeshes:ForEach(function(_, e) local m = e:get(); if valid(m) then m:SetMaterial(0, mat) end end)
    end)
    local h = fh.h
    local entry = { hose = fh.hose, nozzle = noz, finish = { X = finish.X, Y = finish.Y, Z = finish.Z }, h = h, points = pts,
        land = nozzle_landing(finish, yaw, noz) }
    hoses[h.key] = entry
    route_water(h)
    return entry
end

local function cancel_laying(msg)
    local fh = firehose
    if not (fh and fh.state == "laying") then return end
    firehose = nil
    if fh.carry then
        -- a picked-up hose end goes back where it was
        local old = fh.old
        if make_nozzle(fh, old.finish, old.points) then hint("Hose end put back", 2) end
        return
    end
    if valid(fh.hose) then fh.hose:K2_DestroyActor() end
    if msg then hint(msg, 3) end
end

local function laying_tick(pawn)
    local fh = firehose
    if not valid(fh.hose) then firehose = nil; return end
    -- a new route whenever the aim point moves: to the aim point if near enough, else to the feet (red)
    if tick - fh.last_shape >= 3 then
        fh.last_shape = tick
        local finish = aim_point(AIM_REACH)
        local aimed = finish ~= nil
        if not finish then
            local me = pawn:K2_GetActorLocation()
            local g = ground_below(me.X, me.Y, me.Z)
            finish = { X = me.X, Y = me.Y, Z = (g and g.Z or me.Z - 90) }
        end
        local key = string.format("%.0f,%.0f,%.0f", finish.X / 10, finish.Y / 10, finish.Z / 10)
        if key ~= fh.shape_key then
            fh.shape_key = key
            local pts = hose_points(fh, finish)
            fh.ok = aimed and path_length(pts) <= HOSE_MAX
            fh.long = aimed and not fh.ok
            fh.finish, fh.pts = finish, pts
            hose_color(fh.ok)
            pcall(shape_hose, fh.hose, pts, true)
            -- a carried hose end of an open hydrant: the water comes out where the end is
            local e = fh.carry and hoses[fh.h.key]
            if e then e.land = { X = finish.X, Y = finish.Y, Z = finish.Z + SOURCE_UP }; route_water(fh.h) end
        end
    end
end

local function place_nozzle()
    local fh = firehose
    local finish, pts = fh.finish, fh.pts
    if not fh.ok or not finish then
        hint(fh.long and "The hose doesn't reach that far (90 m)" or "Aim at the ground where the hose end should go", 2)
        return
    end
    -- the coil out of the hands first: the hose is laid only if it really left them
    local _, pawn = pc_pawn()
    if not fh.carry and valid(pawn) and not use_up_tool(pawn) then hint("The coil didn't leave your hands. Try again", 3); return end
    if not make_nozzle(fh, finish, pts) then
        if not fh.carry and valid(pawn) then   -- the coil is gone from the hands: put it at the feet
            local me = pawn:K2_GetActorLocation()
            spawn_tool(KINDS.hose, { X = me.X, Y = me.Y, Z = me.Z }, 0)
        end
        return
    end
    firehose = nil
    local st = hyd[fh.h.key]
    if fh.carry then hint("Hose end put down", 2)
    elseif fh.h.truck then hint("Fire hose laid from the truck. The valve wheels on the back of the tank pump water in or empty it", 5)
    elseif st and st.o > 0 then hint("Fire hose laid: the water now comes out of the nozzle", 3)
    else hint("Fire hose laid. Open the hydrant with the wrench to start the water", 4) end
end

-- The hose end the player is looking at: the game's interaction focus (its Pick Up! prompt), or else
-- the nearest one in front within reach.
targeted_nozzle = function()
    local ok, focus = pcall(function() return FindFirstOf("AC_PC_Interaction_C").CurrentFocusActor end)
    if ok and valid(focus) then
        local a = focus:GetAddress()
        for key, e in pairs(hoses) do
            if valid(e.nozzle) and e.nozzle:GetAddress() == a then return key end
        end
    end
    local loc, rot = camera()
    if not loc then return nil end
    local y = math.rad(rot.Yaw)
    local fx, fy = math.cos(y), math.sin(y)
    local best, bestd = nil, REACH
    for key, e in pairs(hoses) do
        if valid(e.nozzle) then
            local dx, dy = e.finish.X - loc.X, e.finish.Y - loc.Y
            local d = math.sqrt(dx * dx + dy * dy)
            if d < bestd and d > 1 and (dx * fx + dy * fy) / d > FACING then best, bestd = key, d end
        end
    end
    return best
end

-- Tap E at a hose end: carry it (the hose follows); left-click puts it down again, right-click puts it back.
local function pick_up_end(key)
    local e = hoses[key]
    if not e or firehose then return end
    local pts = { e.points[1], e.points[2] }   -- the start; the rest is routed again to where you aim
    if valid(e.nozzle) then e.nozzle:K2_DestroyActor() end
    e.nozzle = nil
    firehose = { state = "laying", carry = true, h = e.h, hose = e.hose, points = pts, last_shape = 0,
        old = { finish = e.finish, points = e.points } }
    hint("Left-click to put the hose end down (right-click puts it back)", 4)
end

local function remove_hose(key)
    local e = hoses[key]
    if not e then return end
    destroy_hose(e)
    hoses[key] = nil
    route_water(e.h)
    local f = e.finish
    spawn_tool(KINDS.hose, { X = f.X, Y = f.Y, Z = f.Z + 15 }, 0)
    hint("Fire hose rolled up. Hold E on it to pick it up", 3)
end

---------------------------------------------------------------------------------------------------
-- Water truck: a flatbed with a water tank of about 9,000 litres, parked next to the mission vehicle
-- at mission start (once the tools are laid out, clear of them). The tank holds 200 of the game's
-- WaterContent units, 100 loads of the water vacuum (which holds 2.0, in a backpack of about 90 litres).
--   carrying the fire hose coil, left-click the back of the truck: lay the hose from the tank's outlet
--     valve, as from a hydrant (90 m; the nozzle goes down with left-click, tap E at it to carry it, hold E to roll it up)
--   E at the left valve wheel on the back of the tank: pump water in through the hose end, which must
--     lie in water; E again stops it
--   E at the right valve wheel: empty the tank out of the hose end; E again stops it
-- Both prompts say how full the tank is, and the sight glass between the wheels shows the level.
-- Pumping in is a FluidFlux source with negative volume at the hose end (what the water vacuum does,
-- with the game's pump strength 4 instead of the vacuum's 0.9). The tank counts what it takes at the
-- vacuum's rate (0.1 WaterContent a second for 0.9), less where the water is shallow: nothing under
-- 3 cm, full from 10 cm, read by the game's own water readback actor (BP_VacuumMeasure) at the hose
-- end. Emptying is a positive source where the hose end's jet lands, at the same count rate; its strength
-- (2.6) puts back roughly what pumping took (measured 2026-12-08 on the Convenience Store street; the
-- suction takes less real water than it counts where the water is shallow).
-- The tank's count runs on the game clock.
---------------------------------------------------------------------------------------------------
local TRUCK_MESH = "/Game/Commercial_Vehicles_Pack/Meshes/SM_Pickup_2.SM_Pickup_2"
local TANK_MESH = "/Game/ConstructionSite/Meshes/IndustryPropsPack6/SM_WaterTank01.SM_WaterTank01"
local WHEEL_MESH = "/Game/Sewers/Meshes/Pipes/SM_Valve03.SM_Valve03"
local CUBE_MESH = "/Engine/BasicShapes/Cube.Cube"
local GAUGE_CLASS = "/Game/DrainSim/Tools/WaterVacuum/BP_VacuumMeasure.BP_VacuumMeasure_C"
local INTERACT_CLASS = "/Game/NiceInteractionSystem/Blueprints/Components/AC_MakeInteractable.AC_MakeInteractable_C"
local SMA_CLASS = "/Script/Engine.StaticMeshActor"
local MISSION_CARS = { "BP_MissionCar4_C", "BP_MissionCar3_C", "BP_MissionCar2_C", "BP_MissionCar1_C" }
local TANK_CAP = 200          -- WaterContent
local TANK_LITRES = 9000
-- The truck's pump is 1.5 times a red pump. A running red pump (read 2026-12-10): its intake is a
-- 50 x 50 x 10 cm source (actor scale 0.05 x 0.05 x 0.1) at Volume 1, Intensity -40 (SourceForce 4 x 10),
-- 16 cm above the ground; its hose end a 50 x 50 x 1 cm one on the ground at Intensity +12.
-- A stronger intake of the same size takes no more: in 20 cm of water the 50 cm patch already takes all
-- that flows to it (-60 drained the same as -40). So the truck's intake is 1 m across at -15, 1.5 times
-- the pump's area x intensity; measured from the same start, it drained 1.51 times what the pump did.
-- The hose end adds water, which doesn't saturate: the pump's own shape at 1.5 times its intensity.
local PUMP = { int_in = -40 * 0.25 * 1.5, int_out = 12 * 1.5, up = 16,   -- up: intake middle above the ground
    shape = { ["in"] = { X = 0.1, Y = 0.1, Z = 0.1 }, out = { X = 0.05, Y = 0.05, Z = 0.01 } },
    -- WaterContent a second, in and out: the old intake (1 m at -4, 0.444/s) drained 1.25 times the pump
    fill = 0.444 * 1.5 / 1.25 }
local MIN_DEPTH, FULL_DEPTH = 3, 10   -- cm of water at the hose end
local DRY_STOP = 4            -- s without water at the hose end before the pump stops
-- The layout in the truck mesh's own frame: X forward, Y right, Z up, origin on the ground under its
-- middle. SM_Pickup_2 (a flatbed with cab) is 614 x 242 cm, its bed 89 cm up from X -300 to +40
-- (measured with traces). The tank is the construction site's IBC tote scaled to fill the bed: its cage
-- is mesh X -65..63 and its outlet valve sticks out to X -107, which comes to the tailgate.
local TRUCK_HALF = { X = 315, Y = 125 }
local BED_Z = 89
local TANK_AT = { X = -86, Y = 0, Z = BED_Z + 3 }
local TANK_SCALE = { X = 2.0, Y = 1.75, Z = 1.12 }  -- cage 2.6 x 2.2 x 1.65 m
local TANK_BACK = -216        -- X of the cage's back face
local WHEEL_Y, WHEEL_Z, WHEEL_SCALE = 70, BED_Z + 85, 0.6
local WHEEL_DROP = 82         -- SM_Valve03: the wheel's middle is this far down its own Z axis
local OUTLET_AT = { X = -300, Y = 0, Z = BED_Z + 14 }   -- the tote's outlet valve
local GLASS_Z0, GLASS_H = BED_Z + 12, 140   -- sight glass: bottom, full height
local DOOR_AT = { X = 175, Y = -128, Z = 125 }  -- the driver's door (left-hand drive): its E prompt

local truck = nil             -- the water truck of this level
local truck_from = nil        -- tick from which to look for the mission vehicle
local truck_until = 0         -- and until which (a level without one)

local function load_asset(path)
    local o = StaticFindObject(path)
    if not valid(o) then LoadAsset(path); o = StaticFindObject(path) end
    return valid(o) and o or nil
end

-- A point given in the truck's frame, in the world.
local function truck_point(t, l)
    local y = math.rad(t.yaw)
    local c, s = math.cos(y), math.sin(y)
    return { X = t.at.X + l.X * c - l.Y * s, Y = t.at.Y + l.X * s + l.Y * c, Z = t.at.Z + l.Z }
end

-- A static mesh as its own actor (path nil: an empty one, to carry a component).
local function mesh_actor(path, loc, rot, scale, collide)
    local cls = load_asset(SMA_CLASS)
    local m = path and load_asset(path)
    if not cls or (path and not m) then log("truck: missing " .. tostring(path)); return nil end
    local ok, a = pcall(function() return FindFirstOf("World"):SpawnActor(cls, loc, rot) end)
    if not ok or not valid(a) then return nil end
    local c = a.StaticMeshComponent
    if not valid(c) then a:K2_DestroyActor(); return nil end
    c:SetMobility(2)
    if m then c:SetStaticMesh(m) end
    if scale then a:SetActorScale3D(scale) end
    if not collide then c:SetCollisionEnabled(0) end
    return a
end

-- A button: a valve wheel with the game's interaction component, which gives it the game's E prompt.
-- mid = where the wheel's middle goes; it faces the back of the truck. The component's look-at box goes
-- on the component tagged "Center" (an arrow at the wheel's middle; the mesh's pivot is 82 cm off it)
-- and takes the wheel's scale. (Tested 2026-12-08: an actor without a mesh got no focus at all, and a
-- root scaled x12 none either; a mesh root scaled 0.2-0.6 works.)
local function make_button(mid, yaw, title)
    local cls, arrow = load_asset(INTERACT_CLASS), load_asset("/Script/Engine.ArrowComponent")
    if not cls or not arrow then return nil end
    local y = math.rad(yaw)
    local d = WHEEL_DROP * WHEEL_SCALE
    -- rolled 90 degrees on a yaw a quarter turn on, the wheel stands across the truck, its middle d behind
    -- the pivot along the truck (a 90 degree pitch instead turned it the wrong way: gimbal)
    local pivot = { X = mid.X - math.cos(y) * d, Y = mid.Y - math.sin(y) * d, Z = mid.Z }
    local a = mesh_actor(WHEEL_MESH, pivot, { Pitch = 0, Yaw = yaw + 90, Roll = 90 },
        { X = WHEEL_SCALE, Y = WHEEL_SCALE, Z = WHEEL_SCALE }, true)
    if not a then return nil end
    local ok, ui = pcall(function()
        local c = a:AddComponentByClass(arrow, false, { Translation = { X = 0, Y = 0, Z = -WHEEL_DROP },
            Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }, false)
        if not valid(c) then return nil end
        c.ComponentTags[1] = FName("Center")
        return a:AddComponentByClass(cls, false, { Translation = { X = 0, Y = 0, Z = 0 },
            Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }, false)
    end)
    if not ok or not valid(ui) then a:K2_DestroyActor(); return nil end
    pcall(function() ui:SetTitleAndDescriptionOnServer(FText(title), FText("")) end)
    return { a = a, ui = ui, title = title, desc = "" }
end

-- The game's E prompt on an actor whose root is a mesh at scale 1: its look-at box at rel (in the actor's
-- own frame).
local function add_prompt(a, rel, title, desc)
    local cls, arrow = load_asset(INTERACT_CLASS), load_asset("/Script/Engine.ArrowComponent")
    if not cls or not arrow or not valid(a) then return nil end
    local ok, ui = pcall(function()
        local c = a:AddComponentByClass(arrow, false, { Translation = rel,
            Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }, false)
        if not valid(c) then return nil end
        c.ComponentTags[1] = FName("Center")
        return a:AddComponentByClass(cls, false, { Translation = { X = 0, Y = 0, Z = 0 },
            Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }, false)
    end)
    if not ok or not valid(ui) then return nil end
    pcall(function() ui:SetTitleAndDescriptionOnServer(FText(title), FText(desc or "")) end)
    return { a = a, ui = ui, title = title, desc = desc or "" }
end

local function litres(c) return math.floor(c / TANK_CAP * TANK_LITRES / 10 + 0.5) * 10 end

local function truck_prompts()
    local t = truck
    if not t then return end
    local pct = math.floor(t.content / TANK_CAP * 100 + 0.5)
    local desc = string.format("Tank %d%% full (%d of %d litres)", pct, litres(t.content), TANK_LITRES)
    local titles = { ["in"] = t.mode == "in" and "Stop pumping" or "Pump water in",
                     out = t.mode == "out" and "Stop emptying" or "Empty the tank" }
    for mode, b in pairs(t.btn) do
        local title = titles[mode]
        if valid(b.ui) and (b.title ~= title or b.desc ~= desc) then
            b.title, b.desc = title, desc
            pcall(function() b.ui:SetTitleAndDescriptionOnServer(FText(title), FText(desc)) end)
        end
    end
end

-- The sight glass: a blue column as high as the tank is full.
local function truck_glass()
    local t = truck
    if not t or not valid(t.fill) then return end
    local h = GLASS_H * t.content / TANK_CAP
    if t.fill_h and math.abs(h - t.fill_h) < 0.5 then return end
    t.fill_h = h
    if h < 1 then t.fill:SetActorHiddenInGame(true); return end
    t.fill:SetActorHiddenInGame(false)
    t.fill:SetActorScale3D({ X = 0.05, Y = 0.06, Z = h / 100 })
    t.fill:K2_SetActorLocation(truck_point(t, { X = TANK_BACK - 6, Y = 0, Z = GLASS_Z0 + h / 2 }), false, {}, true)
end

-- The cube's own material in the shipped game is WorldGridMaterial, which has no Color parameter:
-- build the instance from the engine's BasicShapeMaterial instead (cooked and loaded in DrainSim).
local BASIC_MAT = "/Engine/BasicShapes/BasicShapeMaterial.BasicShapeMaterial"
local function tint(a, r, g, b)
    local base = load_asset(BASIC_MAT)
    if not valid(base) or not valid(a) or not valid(a.StaticMeshComponent) then return end
    pcall(function()
        local mid = a.StaticMeshComponent:CreateDynamicMaterialInstance(0, base, FName("None"))
        if valid(mid) then mid:SetVectorParameterValue(FName("Color"), { R = r, G = g, B = b, A = 1 }) end
    end)
end

local function build_truck(at, yaw)
    local t = { at = at, yaw = yaw, parts = {}, btn = {}, content = 0 }
    local rot = { Pitch = 0, Yaw = yaw, Roll = 0 }
    local function keep(a) if a then t.parts[#t.parts + 1] = a end; return a end
    t.actor = keep(mesh_actor(TRUCK_MESH, at, rot, nil, true))
    if not t.actor then return nil end
    -- Wheels that roll and steer (2026-12-11): the body's own (its material slot 5) are drawn with an
    -- invisible material and the pack's separate wheel mesh goes on each hub; DV.wheels turns them.
    -- Both assets or neither, so the truck never has no wheels or two sets.
    local wm, inv = load_asset(DV.WHEEL_MESH), load_asset(DV.NO_WHEEL_MAT)
    t.wheels = {}
    if wm and inv then
        pcall(function() t.actor.StaticMeshComponent:SetMaterial(DV.WHEEL_SLOT, inv) end)
        for _, w in ipairs(DV.WHEELS) do
            local a = keep(mesh_actor(DV.WHEEL_MESH, truck_point(t, { X = w.X, Y = w.Y, Z = DV.HUB_Z }),
                { Pitch = 0, Yaw = yaw + (w.Y < 0 and 180 or 0), Roll = 0 }, nil, false))
            if a then t.wheels[#t.wheels + 1] = { a = a, front = w.X > 0, flip = w.Y < 0 } end
        end
    else log("truck: the separate wheels weren't found; it keeps its own") end
    keep(mesh_actor(TANK_MESH, truck_point(t, TANK_AT), rot, TANK_SCALE, true))
    -- sight glass: a pale tube with the blue water column in front of it
    local tube = keep(mesh_actor(CUBE_MESH, truck_point(t, { X = TANK_BACK - 3, Y = 0, Z = GLASS_Z0 + GLASS_H / 2 }), rot,
        { X = 0.04, Y = 0.09, Z = GLASS_H / 100 }, false))
    if tube then tint(tube, 0.8, 0.8, 0.8) end
    t.fill = keep(mesh_actor(CUBE_MESH, truck_point(t, { X = TANK_BACK - 6, Y = 0, Z = GLASS_Z0 }), rot,
        { X = 0.05, Y = 0.06, Z = 0.01 }, false))
    if t.fill then tint(t.fill, 0.01, 0.08, 0.6) end
    -- valve wheels: pump in on the left, empty on the right (seen from behind)
    local y = math.rad(yaw)
    local fx, fy = math.cos(y), math.sin(y)
    for mode, side in pairs({ ["in"] = -1, out = 1 }) do
        local mid = truck_point(t, { X = TANK_BACK - 8, Y = side * WHEEL_Y, Z = WHEEL_Z })
        local b = make_button(mid, yaw, mode == "in" and "Pump water in" or "Empty the tank")
        if b then t.btn[mode] = b; keep(b.a) end
    end
    local o = truck_point(t, OUTLET_AT)
    t.h = { key = "truck", X = o.X, Y = o.Y, Z = at.Z, truck = true, outlet = o, out_dir = { X = -fx, Y = -fy } }
    -- the driver's door: an invisible panel with the E prompt (on the chassis itself the game focused it
    -- wherever the truck was looked at, even from behind; tested 2026-12-08)
    local panel = keep(mesh_actor(CUBE_MESH, truck_point(t, DOOR_AT), rot, { X = 1.1, Y = 0.05, Z = 1.0 }, true))
    if panel then
        panel:SetActorHiddenInGame(true)
        t.door = add_prompt(panel, { X = 0, Y = 0, Z = 0 }, "Drive the truck", "The movement keys drive and steer; E gets out")
    end
    -- everything rides on the chassis, so driving moves only that
    for _, a in ipairs(t.parts) do
        if a ~= t.actor then pcall(function() a:K2_AttachToActor(t.actor, FName("None"), 1, 1, 1, false) end) end
    end
    -- The water's ground is a scene capture from above, and whatever it sees counts as ground: the truck
    -- left a truck-sized dry block with walls of water wherever it had stood when a capture ran
    -- (2026-12-10). Hide every part from it; the ground is captured again in truck_tick.
    local pcls = StaticFindObject("/Script/Engine.PrimitiveComponent")
    for _, a in ipairs(t.parts) do
        if valid(a) and valid(pcls) then
            -- the list's elements are wrappers: get() gives the component
            for _, e in ipairs(a:K2_GetComponentsByClass(pcls) or {}) do
                pcall(function()
                    local c = e:get()
                    if valid(c) then c:SetHiddenInSceneCapture(true); t.hidden = (t.hidden or 0) + 1 end
                end)
            end
        end
    end
    t.recapture = 2   -- seconds until the ground is captured again
    truck = t
    truck_prompts()
    truck_glass()
    return t
end

-- Where the level's loose tools lie (their mesh simulates physics, so not where the actor says).
local function tool_spots()
    local list = {}
    for _, a in ipairs(FindAllOf("BP_InteractionBase_C") or {}) do
        if valid(a) then
            local p
            pcall(function() if valid(a.Item) then p = a.Item:K2_GetComponentLocation() end end)
            p = p or a:K2_GetActorLocation()
            if p.Z > -10000 then list[#list + 1] = p end   -- picked-up tools wait under the map
        end
    end
    return list
end

-- Is the truck's footprint at (at, yaw) flat and free? Boxes swept down over it, 8 x 3 cells, must
-- all come to rest within 40 cm of the ground at its middle: a car, wall, tree, barricade or kerb in the
-- way fails (thin lines missed barricades' slats, 2026-12-08). Loose tools fail it too.
local function spot_ok(at, yaw, tools_at)
    local c, s = math.cos(math.rad(yaw)), math.sin(math.rad(yaw))
    for _, p in ipairs(tools_at) do
        local dx, dy = p.X - at.X, p.Y - at.Y
        if math.abs(dx * c + dy * s) < TRUCK_HALF.X + 40 and math.abs(-dx * s + dy * c) < TRUCK_HALF.Y + 40
            and math.abs(p.Z - at.Z) < 300 then return false end
    end
    local pc, pawn = pc_pawn()
    local NX, NY = 8, 3
    local half = { X = TRUCK_HALF.X / NX, Y = TRUCK_HALF.Y / NY, Z = 5 }
    for j = 0, NY - 1 do
        for i = 0, NX - 1 do
            local lx = -TRUCK_HALF.X + (i + 0.5) * 2 * TRUCK_HALF.X / NX
            local ly = -TRUCK_HALF.Y + (j + 0.5) * 2 * TRUCK_HALF.Y / NY
            local x, y = at.X + lx * c - ly * s, at.Y + lx * s + ly * c
            local hit = {}
            local ok, did = pcall(function()
                return ksl():BoxTraceSingle(pc, { X = x, Y = y, Z = at.Z + 350 }, { X = x, Y = y, Z = at.Z - 100 }, half,
                    { Pitch = 0, Yaw = yaw, Roll = 0 }, 0, false, { pawn }, 0, hit, true,
                    { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
            end)
            if not ok or not did then return false end
            local h = hit.OutHit or hit
            if not h.ImpactPoint or math.abs(h.ImpactPoint.Z - at.Z) > 40 then return false end
        end
    end
    return true
end

local function place_water_truck()
    local car
    for _, cn in ipairs(MISSION_CARS) do
        if not car then for _, c in ipairs(FindAllOf(cn) or {}) do if valid(c) then car = c; break end end end
    end
    if not car then return false end
    local p, r = car:K2_GetActorLocation(), car:K2_GetActorRotation()
    local y = math.rad(r.Yaw)
    local fx, fy, rx, ry = math.cos(y), math.sin(y), -math.sin(y), math.cos(y)
    local tools_at = tool_spots()
    -- spots around the vehicle, nearest first: rings 4 to 13 m out, every 30 degrees (the truck parked
    -- the same way as the vehicle)
    local spots = {}
    for _, d in ipairs({ 400, 600, 800, 1000, 1300 }) do
        for a = 0, 330, 30 do
            local ar = math.rad(a)
            -- an ellipse: the vehicles are long, so further out ahead and behind than to the side
            spots[#spots + 1] = { math.cos(ar) * d * 1.6, math.sin(ar) * d }
        end
    end
    for _, o in ipairs(spots) do
        local x, yy = p.X + fx * o[1] + rx * o[2], p.Y + fy * o[1] + ry * o[2]
        local g = trace({ X = x, Y = yy, Z = p.Z + 300 }, { X = x, Y = yy, Z = p.Z - 300 })
        if g and math.abs(g.Z - p.Z) < 150 and spot_ok(g, r.Yaw, tools_at) then
            if build_truck(g, r.Yaw) then
                log(string.format("water truck parked at %.0f, %.0f next to the %s", g.X, g.Y, car:GetClass():GetFName():ToString()))
                return true
            end
            return false
        end
    end
    log("no room for the water truck next to the mission vehicle")
    return true
end

-- The fire hose coil in hand, aiming at the back of the tank: the truck's outlet.
local function targeted_truck()
    local t = truck
    if not t then return nil end
    local loc, rot = camera()
    if not loc then return nil end
    local o = t.h.outlet
    local dx, dy = o.X - loc.X, o.Y - loc.Y
    local d = math.sqrt(dx * dx + dy * dy)
    local y = math.rad(rot.Yaw)
    if d < REACH + 100 and d > 1 and (dx * math.cos(y) + dy * math.sin(y)) / d > FACING then return t.h end
    return nil
end

-- The valve wheel the game's interaction focus is on: "in", "out" or nil.
truck_button_in_focus = function()
    if not truck then return nil end
    local ok, focus = pcall(function() return FindFirstOf("AC_PC_Interaction_C").CurrentFocusActor end)
    if not ok or not valid(focus) then return nil end
    local a = focus:GetAddress()
    if truck.door and valid(truck.door.a) and truck.door.a:GetAddress() == a then return "drive" end
    for mode, b in pairs(truck.btn) do
        if valid(b.a) and b.a:GetAddress() == a then return mode end
    end
    return nil
end

local function truck_source(p, mode)
    local t = truck
    if valid(t.src) and t.src_mode ~= mode then t.src:K2_DestroyActor(); t.src = nil end
    if not valid(t.src) then
        t.src = spawn_source(p, 1.0)
        t.src_mode = mode
        if valid(t.src) then t.src:SetActorScale3D(PUMP.shape[mode]) end
    end
    if valid(t.src) then
        local l = t.src:K2_GetActorLocation()
        if math.abs(l.X - p.X) + math.abs(l.Y - p.Y) + math.abs(l.Z - p.Z) > 5 then t.src:K2_SetActorLocation(p, false, {}, true) end
    end
    return t.src
end

local function truck_stop(msg)
    local t = truck
    if not t then return end
    t.mode, t.dry = nil, 0
    if valid(t.src) then t.src.FluxModifierSource.Intensity = 0 end
    set_nozzle_water(hoses[t.h.key], false)
    if msg then hint(msg, 3) end
    truck_prompts()
end

-- The hose was laid, put down or taken away: its end's jet follows the mode.
truck_route = function()
    local t = truck
    if not t then return end
    local e = hoses[t.h.key]
    set_nozzle_water(e, t.mode == "out")
    if valid(t.src) and not (e and valid(e.nozzle)) then t.src.FluxModifierSource.Intensity = 0 end
end

truck_press = function(mode)
    local t = truck
    if mode == "drive" then DV.enter(); return end
    if t.mode == mode then truck_stop(mode == "in" and "Pump stopped" or "Stopped emptying the tank"); return end
    local e = hoses[t.h.key]
    if not e then hint("Lay the fire hose from the truck first: carry the hose coil and left-click the back of the truck", 4); return end
    if not valid(e.nozzle) then hint("Put the hose end down first", 2); return end
    if mode == "in" and t.content >= TANK_CAP then hint("The tank is full", 2); return end
    if mode == "out" and t.content <= 0 then hint("The tank is empty", 2); return end
    if t.mode then truck_stop() end
    t.mode, t.dry = mode, 0
    truck_route()
    hint(mode == "in" and "Pumping water into the tank" or "Emptying the tank through the hose", 2)
    truck_prompts()
end

-- Depth of the water at the hose end (cm), from the game's water readback actor moved there.
local function depth_at(p)
    local t = truck
    if not valid(t.gauge) then
        local cls = load_asset(GAUGE_CLASS)
        if not cls then return 0 end
        local ok, g = pcall(function() return FindFirstOf("World"):SpawnActor(cls, p, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
        if not ok or not valid(g) then return 0 end
        t.gauge, t.gauge_at = g, p
        return nil   -- it reads from the next frame on
    end
    if math.abs(t.gauge_at.X - p.X) + math.abs(t.gauge_at.Y - p.Y) > 10 then
        t.gauge:K2_SetActorLocation(p, false, {}, true)
        t.gauge_at = p
        return nil
    end
    local c = t.gauge.BP_FluxDataComponent
    if not valid(c) then return 0 end
    return c.FluxFluidHeight
end

local function game_time()
    local ok, v = pcall(function()
        return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):GetGameTimeInSeconds(FindFirstOf("PlayerController"))
    end)
    return ok and v or nil
end

local function truck_tick()
    local t = truck
    if not t then return end
    local now = game_time()
    local dt = (now and t.last_time) and clamp(now - t.last_time, 0, 2) or 0.3
    t.last_time = now
    if t.recapture then
        t.recapture = t.recapture - dt
        if t.recapture <= 0 then
            t.recapture = nil
            -- the whole ground, so a dry block left by an earlier version (or a saved game) goes too
            local d = FindFirstOf("BP_FluxSimulationDomain_C")
            if valid(d) then pcall(function() d:CaptureGround() end); log(string.format("water ground captured again without the truck (%d parts hidden)", t.hidden or 0)) end
        end
    end
    if not t.mode then return end
    local e = hoses[t.h.key]
    if not e then truck_stop("Stopped: the fire hose came off the truck"); return end
    if not valid(e.nozzle) then   -- the hose end is being carried: wait
        if valid(t.src) then t.src.FluxModifierSource.Intensity = 0 end
        return
    end
    if t.mode == "in" then
        if t.content >= TANK_CAP then t.content = TANK_CAP; truck_stop("The tank is full"); return end
        local f = e.finish
        local d = depth_at({ X = f.X, Y = f.Y, Z = f.Z })
        if d == nil then return end
        local k = clamp((d - MIN_DEPTH) / (FULL_DEPTH - MIN_DEPTH), 0, 1)
        local src = truck_source({ X = f.X, Y = f.Y, Z = f.Z + PUMP.up }, "in")
        if valid(src) then src.FluxModifierSource.Intensity = d >= MIN_DEPTH and PUMP.int_in or 0 end
        if k > 0 then
            t.dry = 0
            t.content = math.min(TANK_CAP, t.content + PUMP.fill * k * dt)
        else
            t.dry = t.dry + dt
            if t.dry >= DRY_STOP then truck_stop("Pump stopped: the hose end isn't in water (it needs about 3 cm)"); return end
        end
    else
        if t.content <= 0 then t.content = 0; truck_stop("The tank is empty"); return end
        local src = truck_source({ X = e.land.X, Y = e.land.Y, Z = e.land.Z - SOURCE_UP }, "out")
        if valid(src) then src.FluxModifierSource.Intensity = PUMP.int_out end
        set_nozzle_water(e, true)
        t.content = math.max(0, t.content - PUMP.fill * dt)
    end
    truck_prompts()
    truck_glass()
end

---------------------------------------------------------------------------------------------------
-- Driving the water truck. E at the driver's door gets in, E again gets out (beside the truck, by the
-- driver's door if there's room). The game's movement keys drive: forward / back are throttle, brake and
-- reverse; left / right steer. The game's exe has no vehicle physics, so this is arcade movement done here
-- every frame (a hook on the player character's ReceiveTick): speed and steering (a bicycle model), the
-- ground felt under the four wheels (height, pitch, roll; steps up to 1 m climbed), and a box swept
-- ahead of the body above its wheels: anything in the way stops the truck. The player rides hidden in the
-- driver's seat, not walking and not colliding; the view is a camera behind the truck that the mouse turns
-- round it; the movement input still arrives with walking off (tested 2026-12-08). Not while the fire hose
-- is laid from the truck or the hands are full.
---------------------------------------------------------------------------------------------------
DV = {   -- driving: settings and state (one local: the main chunk is near Lua's 200-local limit)
    SEAT = { X = 82, Y = -52, Z = 100 },         -- the player's middle in the seat (eyes 175 cm up)
    EXITS = { { X = 100, Y = -215 }, { X = 100, Y = 215 }, { X = -430, Y = 0 }, { X = 430, Y = 0 } },
    MAX_FWD = 1100, MAX_REV = 400,               -- cm/s: about 40 and 14 km/h
    ACCEL = 350, REV_ACCEL = 250, BRAKE = 900, COAST = 350,   -- cm/s per second
    WHEELBASE = 380, MAX_STEER = 32, STEER_RATE = 2.5,        -- cm, degrees of lock, full lock per second
    STEP = 100,                                  -- the highest step a wheel climbs (cm; 40 up to 1.0.1): 80 cm
                                                 -- steps on a cambered or sloping street need the extra
    CLEAR = 30,                                  -- the body's underside above its highest wheel (cm)
    LOOK = 20,                                   -- the bumpers feel the ground this far ahead of the body (cm)
    TILT = 35,                                   -- the steepest pitch or roll it drives at (degrees)
    CAM_DIST = 950, CAM_UP = 220,                -- third-person camera: distance, and the point it looks at
    CAM_PITCH_MIN = -70, CAM_PITCH_MAX = 20,
    AXLE_X = 230, AXLE_Y = 90,                   -- where the ground is felt, from the middle
    -- the wheels: SM_Pickup_2_Wheel (75 cm across, its middle at its origin, the axle along its Y) on the
    -- hubs of SM_Pickup_2's own wheels, fitted by eye in side views (2026-12-11)
    WHEEL_MESH = "/Game/Commercial_Vehicles_Pack/Meshes/Pickup_2_Parts/SM_Pickup_2_Wheel.SM_Pickup_2_Wheel",
    NO_WHEEL_MAT = "/Game/DrainSim/Tools/Power/M_Invisible_NoGlow.M_Invisible_NoGlow",
    WHEEL_SLOT = 5,                              -- SM_Pickup_2's M_Pickup_2_Wheel slot
    WHEELS = { { X = 194, Y = -109 }, { X = 194, Y = 109 }, { X = -175, Y = -109 }, { X = -175, Y = 109 } },
    HUB_Z = 37, WHEEL_R = 37.5,
    TICK_HOOK = "/Game/Char/BP_Character.BP_Character_C:ReceiveTick",
    hooked = false,
    seen = 0,                                    -- poll tick of the last frame the hook drove
}

DV.hook_frames = function()
    local ok = pcall(RegisterHook, DV.TICK_HOOK, function(_, dt)
        if not drive then return end
        if not DV.logged then DV.logged = true; log("drive: the frame hook is driving") end
        DV.seen = tick
        local okd, err = pcall(DV.frame, dt:get())
        if not okd then log("drive: " .. tostring(err)) end
    end)
    DV.hooked = ok
    if not ok then log("drive: no frame hook, driving from the poll loop") end
end

-- Loose things don't stop the truck or lift its wheels: the game's tools (their own collision type, 14),
-- the power outlets on pumps and generators (15) and physics bodies (5). DV.shove pushes tools out of its way (the engine doesn't: moving the truck
-- without the teleport flag didn't push a pump, tested 2026-12-08).
DV.LOOSE = { [5] = true, [14] = true, [15] = true }
DV.solid = function(cast, ignore)
    for _ = 1, 4 do
        local h = cast()
        if not h then return nil end
        local comp
        pcall(function() comp = h.Component:Get() end)
        if not valid(comp) then return h end
        local ok, ot = pcall(function() return comp:GetCollisionObjectType() end)
        if not ok or not DV.LOOSE[ot] then return h end
        local o = comp:GetOwner()
        if not valid(o) then return h end
        ignore[#ignore + 1] = o   -- for the rest of this drive
    end
    return nil
end

DV.line = function(pc, a, b, ignore)
    return DV.solid(function()
        local hit = {}
        local ok, did = pcall(function()
            return ksl():LineTraceSingle(pc, a, b, 0, false, ignore, 0, hit, true,
                { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
        end)
        if ok and did then return hit.OutHit or hit end
        return nil
    end, ignore)
end

-- Loose tools inside the truck's footprint (where it now stands) go out to its nearest side, moving off
-- as if shoved: ahead of the bumper at the truck's speed, or sideways.
DV.shove = function(d, nx, ny, c, s, v)
    if not d.tools or tick - d.tools_at > 10 then
        d.tools, d.tools_at = {}, tick
        for _, a in ipairs(FindAllOf("BP_InteractionBase_C") or {}) do   -- (subclasses too: pumps, wrench...)
            if valid(a) and valid(a.Item) then d.tools[#d.tools + 1] = a.Item end
        end
    end
    local ex, ey = TRUCK_HALF.X + 50, TRUCK_HALF.Y + 45   -- clear of the body (a pump left touching it rode up onto the roof)
    for _, it in ipairs(d.tools) do
        if valid(it) then
            local l = it:K2_GetComponentLocation()
            local dx, dy = l.X - nx, l.Y - ny
            local lx, ly = dx * c + dy * s, -dx * s + dy * c
            if math.abs(lx) < ex and math.abs(ly) < ey and l.Z > d.pos.Z - 50 and l.Z < d.pos.Z + 400 then
                local vx, vy
                if ex - math.abs(lx) < ey - math.abs(ly) then
                    lx = (lx >= 0 and 1 or -1) * ex; vx, vy = v * 1.2, 0
                else
                    ly = (ly >= 0 and 1 or -1) * ey; vx, vy = v * 0.6, (ly >= 0 and 1 or -1) * 250
                end
                pcall(function()
                    it:K2_SetWorldLocation({ X = nx + lx * c - ly * s, Y = ny + lx * s + ly * c, Z = l.Z }, false, {}, true)
                    it:SetPhysicsLinearVelocity({ X = vx * c - vy * s, Y = vx * s + vy * c, Z = 0 }, false, FName("None"))
                end)
            end
        end
    end
end

DV.box_hit = function(pc, a, b, half, yaw, ignore)
    local hit = {}
    local ok, did = pcall(function()
        return ksl():BoxTraceSingle(pc, a, b, half, { Pitch = 0, Yaw = yaw, Roll = 0 }, 0, false, ignore, 0, hit, true,
            { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    end)
    if ok and did then return hit.OutHit or hit end
    return nil
end

DV.sweep = function(pc, a, b, half, yaw, ignore)
    return DV.solid(function() return DV.box_hit(pc, a, b, half, yaw, ignore) end, ignore)
end

DV.frame = function(dt)
    DV.move(dt)
    DV.wheels(dt)
    DV.camera()
end

-- Why the truck stopped, in the log (at most every 2 s): for a report of it getting stuck.
DV.why = function(msg)
    if tick - (DV.why_at or -1000) > 66 then DV.why_at = tick; log("drive: stopped, " .. msg) end
end

DV.name = function(h)
    local n = "?"
    pcall(function() local c = h.Component:Get(); n = c:GetOwner():GetFName():ToString() .. "." .. c:GetFName():ToString() end)
    return n
end

DV.move = function(dt)
    local d, t = drive, truck
    if not d or not t or not valid(t.actor) then return end
    local pc, pawn = pc_pawn()
    if not valid(pc) or not valid(pawn) then return end
    dt = clamp(dt or 0, 0, 0.1)
    if dt <= 0 then return end
    -- the movement input, in the view's frame: forward = throttle, right = steer
    local inp = pawn:GetLastMovementInputVector()
    local cr = pc:GetControlRotation()
    local cy = math.rad(cr.Yaw)
    local thr = clamp(inp.X * math.cos(cy) + inp.Y * math.sin(cy), -1, 1)
    local str = clamp(-inp.X * math.sin(cy) + inp.Y * math.cos(cy), -1, 1)
    local v = d.v
    if thr > 0.1 then
        if v < -5 then v = math.min(0, v + DV.BRAKE * dt) else v = v + DV.ACCEL * thr * dt end
    elseif thr < -0.1 then
        if v > 5 then v = math.max(0, v - DV.BRAKE * dt) else v = v + DV.REV_ACCEL * thr * dt end
    elseif v > 0 then v = math.max(0, v - DV.COAST * dt)
    else v = math.min(0, v + DV.COAST * dt) end
    v = clamp(v, -DV.MAX_REV, DV.MAX_FWD)
    d.steer = d.steer + clamp(str - d.steer, -DV.STEER_RATE * dt, DV.STEER_RATE * dt)
    if math.abs(v) < 1 then d.v = 0; return end
    local lock = DV.MAX_STEER * (1 - 0.5 * math.min(1, math.abs(v) / DV.MAX_FWD))   -- less lock at speed
    local yaw = d.yaw + math.deg(v * math.tan(math.rad(d.steer * lock)) / DV.WHEELBASE * dt)
    local y = math.rad(yaw)
    local c, s = math.cos(y), math.sin(y)
    local nx, ny = d.pos.X + c * v * dt, d.pos.Y + s * v * dt
    -- the ground under the wheels at the new place. w: the ground under each wheel after the last move; a
    -- wheel climbs at most STEP from there (a step on a hill counts from the hill, not from the middle, and
    -- not from where a step the body rode up onto had lifted it: that let it climb a wall in two goes)
    local w = d.wg or { d.pos.Z, d.pos.Z, d.pos.Z, d.pos.Z }
    local hz = math.max(w[1], w[2], w[3], w[4]) + DV.STEP + 10
    local function feel(lx, ly)
        local x, yy = nx + lx * c - ly * s, ny + lx * s + ly * c
        local h = DV.line(pc, { X = x, Y = yy, Z = hz }, { X = x, Y = yy, Z = d.pos.Z - 400 }, d.ignore)
        return h and h.ImpactPoint and h.ImpactPoint.Z
    end
    local wh = { feel(DV.AXLE_X, -DV.AXLE_Y), feel(DV.AXLE_X, DV.AXLE_Y), feel(-DV.AXLE_X, -DV.AXLE_Y), feel(-DV.AXLE_X, DV.AXLE_Y) }
    local blocked = not (wh[1] and wh[2] and wh[3] and wh[4])   -- no ground: the edge of the world
    if blocked then DV.why("no ground under a wheel") end
    if not blocked then
        for i = 1, 4 do
            if wh[i] > w[i] + DV.STEP then blocked = true; DV.why(string.format("a wheel would climb %.0f cm", wh[i] - w[i])) end
        end
    end
    local top, ground = d.pos.Z, wh
    if not blocked then
        -- what's under the body: the highest ground in each quarter of its footprint (reaching LOOK past the
        -- bumpers). A step there no higher than STEP lifts that corner of the truck, so the body rides up onto
        -- it before the wheels get there and stays up over it. (A step only the body box found stopped the
        -- truck: that was "stuck on small bumps".)
        local hx, hy = (TRUCK_HALF.X + DV.LOOK) / 2, (TRUCK_HALF.Y - 10) / 2
        local eff = { wh[1], wh[2], wh[3], wh[4] }
        for k, q in ipairs({ { 1, -1 }, { 1, 1 }, { -1, -1 }, { -1, 1 } }) do   -- the wheels' order
            local lx, ly = q[1] * hx, q[2] * hy
            local x, yy = nx + lx * c - ly * s, ny + lx * s + ly * c
            local h = DV.solid(function()
                return DV.box_hit(pc, { X = x, Y = yy, Z = hz }, { X = x, Y = yy, Z = d.pos.Z - 400 }, { X = hx, Y = hy, Z = 1 }, yaw, d.ignore)
            end, d.ignore)
            if h and (h.Time or 0) > 0 and h.ImpactPoint and h.ImpactPoint.Z <= w[k] + DV.STEP then   -- (Time 0: started inside a wall)
                eff[k] = math.max(eff[k], h.ImpactPoint.Z - DV.CLEAR + 5)   -- 5: clear of its top
            end
        end
        wh = eff
        top = math.max(wh[1], wh[2], wh[3], wh[4])
        local pitch = math.deg(math.atan(((wh[1] + wh[2]) - (wh[3] + wh[4])) / 2, 2 * DV.AXLE_X))
        local roll = math.deg(math.atan(((wh[2] + wh[4]) - (wh[1] + wh[3])) / 2, 2 * DV.AXLE_Y))
        if math.abs(pitch) > DV.TILT or math.abs(roll) > DV.TILT then
            blocked = true; DV.why(string.format("too steep (pitch %.0f, roll %.0f)", pitch, roll))
        end
    end
    if not blocked then
        -- the body, from CLEAR above the highest ground under its wheels and bumpers up to 1.5 m more,
        -- swept there: a ramp or a step no higher than STEP doesn't stop it
        local z = top + DV.CLEAR + 75
        local h = DV.sweep(pc, { X = d.pos.X, Y = d.pos.Y, Z = z }, { X = nx, Y = ny, Z = z },
            { X = TRUCK_HALF.X - 5, Y = TRUCK_HALF.Y - 15, Z = 75 }, yaw, d.ignore)
        if h then
            -- already touching something (Time 0; UE4SS reads bStartPenetrating as always on): moving away
            -- from it is allowed
            local n = h.Normal
            blocked = not ((h.Time or 1) <= 0 and n and (nx - d.pos.X) * n.X + (ny - d.pos.Y) * n.Y > 0)
            if blocked then DV.why("the body hit " .. DV.name(h)) end
        end
    end
    if blocked then
        if math.abs(v) > 250 then hint("Bump! The truck hit something", 1.5) end
        d.v = 0
        return
    end
    local fl, fr, bl, br = wh[1], wh[2], wh[3], wh[4]
    d.wg = ground
    local k = math.min(1, dt * 12)
    d.pos.Z = d.pos.Z + ((fl + fr + bl + br) / 4 - d.pos.Z) * k
    d.pitch = d.pitch + (math.deg(math.atan(((fl + fr) - (bl + br)) / 2, 2 * DV.AXLE_X)) - d.pitch) * k
    d.roll = d.roll + (-math.deg(math.atan(((fr + br) - (fl + bl)) / 2, 2 * DV.AXLE_Y)) - d.roll) * k
    t.actor:K2_SetActorLocationAndRotation({ X = nx, Y = ny, Z = d.pos.Z },
        { Pitch = d.pitch, Yaw = yaw, Roll = d.roll }, false, {}, true)
    DV.shove(d, nx, ny, c, s, v)
    -- the view turns with the truck (the mouse still looks around it)
    pc:SetControlRotation({ Pitch = cr.Pitch, Yaw = cr.Yaw + (yaw - d.yaw), Roll = cr.Roll })
    d.pos.X, d.pos.Y, d.yaw, d.v = nx, ny, yaw, v
    t.at = { X = nx, Y = ny, Z = d.pos.Z }
    t.yaw = yaw
end

-- Roll the wheels by the distance driven and turn the front pair with the steering (the lock DV.move uses).
-- Relative to the chassis: pitch rolls a wheel round its axle, then yaw steers it.
DV.wheels = function(dt)
    local d, t = drive, truck
    if not d or not t or not t.wheels or #t.wheels == 0 then return end
    dt = clamp(dt or 0, 0, 0.1)
    d.spin = ((d.spin or 0) + math.deg(d.v * dt / DV.WHEEL_R)) % 360
    local lock = DV.MAX_STEER * (1 - 0.5 * math.min(1, math.abs(d.v) / DV.MAX_FWD))
    local steer = d.steer * lock
    if d.wheel_pose and math.abs(d.wheel_pose[1] - d.spin) < 0.01 and math.abs(d.wheel_pose[2] - steer) < 0.01 then return end
    d.wheel_pose = { d.spin, steer }
    for _, w in ipairs(t.wheels) do
        if valid(w.a) then
            -- forward, a wheel's top goes forward: a nose-down pitch on the right side; the left side's
            -- wheels face the other way
            w.a:K2_SetActorRelativeRotation({ Pitch = w.flip and d.spin or -d.spin,
                Yaw = (w.flip and 180 or 0) + (w.front and steer or 0), Roll = 0 }, false, {}, true)
        end
    end
end

-- The third-person view: a camera actor behind the truck along the view's direction (the mouse turns it
-- round the truck), pulled in when something is between it and the truck.
DV.camera = function()
    local d, t = drive, truck
    if not d or not t or not valid(t.actor) then return end
    local pc = pc_pawn()
    if not valid(pc) then return end
    if not valid(DV.cam) then
        local cls = StaticFindObject("/Script/Engine.CameraActor")
        if not valid(cls) then return end
        local ok, cam = pcall(function() return FindFirstOf("World"):SpawnActor(cls, t.at, { Pitch = 0, Yaw = 0, Roll = 0 }) end)
        if not ok or not valid(cam) then return end
        pcall(function() cam.CameraComponent.bConstrainAspectRatio = false end)
        DV.cam = cam
    end
    if not DV.viewing then
        DV.viewing = true
        pcall(function() pc:SetViewTargetWithBlend(DV.cam, 0, 0, 0, false) end)
    end
    local cr = pc:GetControlRotation()
    local pitch = cr.Pitch
    if pitch > 180 then pitch = pitch - 360 end
    pitch = clamp(pitch, DV.CAM_PITCH_MIN, DV.CAM_PITCH_MAX)
    local yr, pr = math.rad(cr.Yaw), math.rad(pitch)
    local fx, fy, fz = math.cos(pr) * math.cos(yr), math.cos(pr) * math.sin(yr), math.sin(pr)
    local l = t.actor:K2_GetActorLocation()
    local focus = { X = l.X, Y = l.Y, Z = l.Z + DV.CAM_UP }
    local at = { X = focus.X - fx * DV.CAM_DIST, Y = focus.Y - fy * DV.CAM_DIST, Z = focus.Z - fz * DV.CAM_DIST }
    local h = DV.line(pc, focus, at, d.ignore)
    if h and h.ImpactPoint then
        local p = h.ImpactPoint
        at = { X = focus.X + (p.X - focus.X) * 0.9, Y = focus.Y + (p.Y - focus.Y) * 0.9, Z = focus.Z + (p.Z - focus.Z) * 0.9 }
    end
    DV.cam:K2_SetActorLocationAndRotation(at, { Pitch = pitch, Yaw = cr.Yaw, Roll = 0 }, false, {}, true)
end

-- Is there room to stand at ground point g?
DV.room_at = function(pc, g, ignore)
    return DV.box_hit(pc, { X = g.X, Y = g.Y, Z = g.Z + 260 }, { X = g.X, Y = g.Y, Z = g.Z + 100 },
        { X = 35, Y = 35, Z = 55 }, 0, ignore) == nil
end

DV.enter = function()
    local t = truck
    if drive or not t or not valid(t.actor) then return end
    local pc, pawn = pc_pawn()
    if not valid(pawn) or not valid(pawn.CharacterMovement) then return end
    if hoses[t.h.key] or (firehose and firehose.h and firehose.h.truck) then
        hint("Roll the fire hose up before driving off", 3); return
    end
    if pawn.Holding then hint("Put down what you're carrying first", 2); return end
    if t.mode then truck_stop() end
    local ignore = { pawn }
    for _, a in ipairs(t.parts) do if valid(a) then ignore[#ignore + 1] = a end end
    pawn.CharacterMovement:SetMovementMode(0, 0)
    pawn:SetActorEnableCollision(false)
    pawn:SetActorHiddenInGame(true)
    pawn:K2_SetActorLocation(truck_point(t, DV.SEAT), false, {}, true)
    pcall(function() pawn:K2_AttachToActor(t.actor, FName("None"), 1, 1, 1, false) end)
    pc:SetControlRotation({ Pitch = -15, Yaw = t.yaw, Roll = 0 })
    local r = t.actor:K2_GetActorRotation()
    drive = { v = 0, steer = 0, yaw = t.yaw, pos = { X = t.at.X, Y = t.at.Y, Z = t.at.Z },
        pitch = r.Pitch, roll = r.Roll, ignore = ignore }
    -- the game's look-at traces off: no prompts (the door's) in the cab, no picking tools up from it
    local ic = FindFirstOf("AC_PC_Interaction_C")
    if valid(ic) then pcall(function() ic:EnableInteractionTraces(false) end) end
    if not DV.hooked then DV.hook_frames() end
    DV.seen = tick
    hint("Driving the truck: the movement keys drive and steer, E gets out", 4)
end

truck_exit = function()
    local t = truck
    drive = nil
    local pc, pawn = pc_pawn()
    if not valid(pawn) then return end
    if DV.viewing then
        DV.viewing = false
        pcall(function() pc:SetViewTargetWithBlend(pawn, 0, 0, 0, false) end)
    end
    pcall(function() pawn:K2_DetachFromActor(1, 1, 1) end)
    local spot
    if t and valid(t.actor) then
        local l = t.actor:K2_GetActorLocation()
        t.at = { X = l.X, Y = l.Y, Z = l.Z }
        local ignore = { pawn }
        for _, a in ipairs(t.parts) do if valid(a) then ignore[#ignore + 1] = a end end
        for _, e in ipairs(DV.EXITS) do
            local p = truck_point(t, { X = e.X, Y = e.Y, Z = 0 })
            local g = trace({ X = p.X, Y = p.Y, Z = t.at.Z + 150 }, { X = p.X, Y = p.Y, Z = t.at.Z - 300 }, ignore)
            if g and math.abs(g.Z - t.at.Z) < 120 and DV.room_at(pc, g, ignore) then spot = g; break end
        end
        spot = spot or truck_point(t, { X = DV.EXITS[1].X, Y = DV.EXITS[1].Y, Z = 0 })
        -- the hose now attaches where the truck stands
        local y = math.rad(t.yaw)
        local o = truck_point(t, OUTLET_AT)
        t.h.X, t.h.Y, t.h.Z, t.h.outlet = o.X, o.Y, t.at.Z, o
        t.h.out_dir = { X = -math.cos(y), Y = -math.sin(y) }
    end
    if spot then pawn:K2_SetActorLocation({ X = spot.X, Y = spot.Y, Z = spot.Z + 95 }, false, {}, true) end
    pcall(function() pawn:K2_SetActorRotation({ Pitch = 0, Yaw = t and t.yaw or 0, Roll = 0 }, false) end)
    pawn:SetActorEnableCollision(true)
    pawn:SetActorHiddenInGame(false)
    local ic = FindFirstOf("AC_PC_Interaction_C")
    if valid(ic) then pcall(function() ic:EnableInteractionTraces(true) end) end
    if valid(pawn.CharacterMovement) then pawn.CharacterMovement:SetMovementMode(1, 0) end
    hint("Out of the truck", 2)
end

-- From the poll loop: drive from there if the frame hook isn't calling (it may not survive a level load).
local function drive_poll()
    if not drive then return end
    if tick - DV.seen > 3 then
        if not DV.fallback_logged then DV.fallback_logged = true; log("drive: no frames from the hook, driving from the poll loop") end
        pcall(DV.frame, 0.03)
        if tick % 66 == 0 then DV.hook_frames() end
    end
end

---------------------------------------------------------------------------------------------------
-- The mod's tools (KINDS above): the game's tool actor BP_InteractionBase with the kind's mesh and the
-- Carry hold pose, so the game's "hold E to pick up" works on them. The game drops a held tool as a
-- plain BP_InteractionBase without mesh or pose; the poll catches that drop (the pawn's DroppedItem)
-- and turns it back into the tool it was.
---------------------------------------------------------------------------------------------------
local tools = {}   -- address -> { actor =, kind = } (UE4SS gives a new Lua object per lookup)

local function load_mesh(path)
    local m = StaticFindObject(path)
    if not valid(m) then LoadAsset(path); m = StaticFindObject(path) end
    return valid(m) and m or nil
end

-- bar: the dark tool-bar thumbnail instead of the colour shop icon
local function load_icon(kind, bar)
    local path, key = kind.icon, "icon_obj"
    if bar then path, key = kind.bar_icon, "bar_obj" end
    if kind[key] == nil or (kind[key] and not valid(kind[key])) then
        -- the icons are in the HydrantTools pak; LoadAsset can't load from mod paks (it goes through
        -- the game's asset registry), AssetRegistryHelpers:GetAsset loads by path (as BPModLoaderMod does)
        local t = StaticFindObject(path)
        if not valid(t) then
            local pkg, name = path:match("^([^.]+)%.(.+)$")
            pcall(function()
                t = StaticFindObject("/Script/AssetRegistry.Default__AssetRegistryHelpers"):GetAsset({ PackageName = FName(pkg), AssetName = FName(name) })
            end)
        end
        kind[key] = valid(t) and t or false
    end
    return kind[key] or nil
end

local function fix_tool(a, kind)
    if not valid(a) then return end
    local item = a.Item
    if not valid(item) then return end
    local cur = item.StaticMesh
    if not valid(cur) or cur:GetFName():ToString() ~= kind.mesh_name then
        local m = load_mesh(kind.mesh)
        if not m then return end
        item:SetStaticMesh(m)
    end
    if a.OverlayState ~= CARRY then a.OverlayState = CARRY end
end

local function fix_tools()
    for k, t in pairs(tools) do
        if valid(t.actor) then fix_tool(t.actor, t.kind) else tools[k] = nil end
    end
end

-- Note: the game keeps a picked-up tool as a hidden actor at the map origin (its own tools too) and
-- spawns a new one on drop; the engine refuses to destroy that hidden actor, so it is left alone.

local function adopt(a, kind)
    tools[a:GetAddress()] = { actor = a, kind = kind, at = tick }
    fix_tool(a, kind)
end

spawn_tool = function(kind, loc, yaw)
    local cls = load_class(TOOL_CLASS)
    if not cls then log("tool class not found: " .. TOOL_CLASS); return nil end
    local ok, a = pcall(function()
        return FindFirstOf("World"):SpawnActor(cls, loc, { Pitch = 0, Yaw = yaw or 0, Roll = 0 })
    end)
    if not ok or not valid(a) then log("tool spawn failed: " .. tostring(a)); return nil end
    adopt(a, kind)
    return a
end

-- Which of the mod's tools the player is holding (nil if none).
local function held_kind(pawn)
    if not pawn.Holding or pawn.OverlayState ~= CARRY then return nil end
    local m = pawn.CurrentItem
    if not valid(m) then return nil end
    local n = m:GetFName():ToString()
    for _, k in ipairs(KIND_LIST) do if k.mesh_name == n then return k end end
    return nil
end

-- The tool bar (WBP_UI's nine WBP_ToolSlot, one per carried tool, shown for a moment on pick-up or a
-- switch with the mouse wheel). The game knows a slot only by its tool's kind (OverlayState); the mod's
-- tools are all the Carry kind, which has no picture (t_empty), and the game keeps one carried mesh for
-- every Carry slot: switching from a hydrant to a hose coil's slot left the hydrant in the hands, and
-- dropping it made the coil a hydrant (2026-12-11). So the mod remembers which of its tools went into
-- which slot (when it was picked up), shows its picture there and puts it in the hands on a switch.
local BAR = { map = {}, since = {} }
BAR.tick = function(pawn)
    if not valid(BAR.ui) then BAR.ui, BAR.map, BAR.since = FindFirstOf("WBP_UI_C"), {}, {} end
    local ui = BAR.ui
    if not valid(ui) then return end
    local slots = {}
    pcall(function() ui.AllToolSlots:ForEach(function(i, e) slots[i] = e:get() end) end)
    local emptied, gone = 0, nil
    for i = 1, 9 do
        local sl = slots[i]
        if not (valid(sl) and sl.OverlayState == CARRY) then
            if BAR.since[i] then emptied = emptied + 1 end
            if BAR.map[i] and i == BAR.cur then gone = BAR.map[i] end   -- left the hands and the inventory
            BAR.map[i], BAR.since[i] = nil, nil
        elseif not BAR.since[i] then BAR.since[i] = tick end
    end
    if gone and emptied == 1 then BAR.gone = { kind = gone, tick = tick } end   -- (more at once: a reset)
    -- A Carry tool dropped after a switch to its slot: the game takes it out of the inventory but drops
    -- nothing (2026-12-11, the coil was gone). If no dropped tool of that kind turned up and it wasn't used
    -- up (hose attached, hydrant set up), the mod puts one down in front of the player.
    local g = BAR.gone
    if g and tick - g.tick >= 8 then
        BAR.gone = nil
        local d = pawn.DroppedItem
        local t = valid(d) and tools[d:GetAddress()]
        local dropped = t and t.kind == g.kind and t.at and tick - t.at < 40
        if not dropped and not (BAR.used and tick - BAR.used < 40) then
            local me, yaw = pawn:K2_GetActorLocation(), pawn:K2_GetActorRotation().Yaw
            local x, y = me.X + math.cos(math.rad(yaw)) * 90, me.Y + math.sin(math.rad(yaw)) * 90
            local gr = ground_below(x, y, me.Z)
            local a = spawn_tool(g.kind, { X = x, Y = y, Z = (gr and gr.Z or me.Z - 90) + 30 }, yaw)
            log("tool bar: the " .. g.kind.key .. " left the inventory but the game dropped nothing; " .. (a and "put one down" or "putting one down failed"))
        end
    end
    local cur = ui.CurrentToolSlot + 1
    BAR.cur = cur
    if pawn.Holding and pawn.OverlayState == CARRY and BAR.since[cur] then
        local held, want = held_kind(pawn), BAR.map[cur]
        if want and want ~= held then
            local m = load_mesh(want.mesh)
            if m then
                pawn.CurrentItem = m
                if valid(pawn.StaticMesh) then pawn.StaticMesh:SetStaticMesh(m) end
                log("tool bar: slot " .. cur .. " holds the " .. want.key .. "; put it in the hands")
            end
        elseif held and not want and tick - BAR.since[cur] < 30 then
            BAR.map[cur] = held   -- just picked up into this slot
        end
    end
    for i, kind in pairs(BAR.map) do
        local sl, tex = slots[i], load_icon(kind, true)
        if valid(sl) and tex and valid(sl.img_Tool) then
            pcall(function()
                local r = sl.img_Tool.Brush.ResourceObject
                if not (valid(r) and r:GetFName():ToString() == tex:GetFName():ToString()) then
                    sl.img_Tool:SetBrushFromTexture(tex, false)
                end
            end)
        end
    end
end

-- Picking up a Carry tool (the mod's coil and hydrant; none of the game's own tools use that pose)
-- turns on the arms' two-hand grab (the anim instance's Grabbing), and the game never turns it off: it
-- stayed on with a generator or pump in the hands, whose grab rotations then follow the item that hangs
-- from the hand, so the item spun round the hand at about 900 degrees a second (2026-12-11, reproduced:
-- coil, rake, power cord, generator; switching Grabbing off stopped it at once). So it goes off as soon
-- as the hands hold anything else.
BAR.ungrab = function(pawn)
    if pawn.Holding and pawn.OverlayState == CARRY then return end
    local mesh = pawn.Mesh
    if not valid(mesh) then return end
    local ai = mesh:GetAnimInstance()
    if valid(ai) and ai.Grabbing then
        ai.Grabbing = false
        log("hands: the Carry grip was still on (overlay " .. tostring(pawn.OverlayState) .. "); switched it off")
    end
end

-- The kind's entry in the game's tool map: owned (bought) and selected (loaded into the van).
local function tool_counts(kind)
    local gi = FindFirstOf("GameInstance")
    if not valid(gi) then return 0, 0 end
    local owned, selected = 0, 0
    pcall(function()
        gi[TOOLS_MAP]:ForEach(function(k, v)
            if k:get():ToString() == kind.key then
                local e = v:get()
                if e[F_UNLOCKED] then owned, selected = e[F_OWNED], e[F_SELECTED] end
            end
        end)
    end)
    owned, selected = owned or 0, selected or 0
    return owned, math.min(selected, owned)
end

local function live_widget(class)
    for _, w in ipairs(FindAllOf(class) or {}) do
        if valid(w) and w:GetFullName():find("Transient") then return w end
    end
    return nil
end

-- Shop: a tile per tool next to the game's own. The tile is the game's WBP_ShopItem, so its Buy button
-- takes the money and adds the tool to the tool map like any other tool.
local function add_shop_tiles()
    local shop = live_widget("WBP_Shop_C")
    if not shop then return end
    local box, bucket = shop.WrapBoxTools, shop.WBP_ShopItem_5
    if not (valid(box) and valid(bucket) and bucket.Name:ToString() == "Bucket") then return end
    local have = {}
    for i = 0, box:GetChildrenCount() - 1 do
        local c = box:GetChildAt(i)
        if valid(c) and c:GetClass():GetFName():ToString() == "WBP_ShopItem_C" then have[c.Name:ToString()] = true end
    end
    local pc = FindFirstOf("PlayerController")
    for _, kind in ipairs(KIND_LIST) do
        if not have[kind.key] then
            local t = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, bucket:GetClass(), pc)
            if valid(t) then
                t.Name = kind.key
                t.ToolName = FText(kind.name)
                t.Description = FText(kind.desc)
                t.Price = bucket.Price * kind.buckets
                t.ToolIndex = 0
                t.Image = load_icon(kind) or bucket.Image
                t.Shop = shop
                box:AddChildToWrapBox(t)
                log(string.format("shop tile %s added, price %d", kind.key, t.Price))
            end
        end
    end
end

-- Equipment Selection ("load the van"): a row per owned tool, the game's own WBP_SelectableTool. Its
-- +/- buttons (More/Less) write the amount into the tool map and add to or take from the van's load.
-- The page rebuilds its rows each time it opens but keeps the van's load as a running total (first
-- worked out as the sum of amount x weight over the rows), so after adding the mod's rows the load is
-- set to that sum again, rows included.
local eq_rows = { addr = nil, n = -1, same = 0 }

local function add_equipment_rows()
    local eq = live_widget("WBP_EquipmentSelection_C")
    if not eq then return end
    local vb, van = eq.vb_Equipment, eq.WBP_Vehicle
    if not (valid(vb) and valid(van)) then return end
    local n = vb:GetChildrenCount()
    -- the page adds its rows over several frames when it opens: wait until their number has stayed the
    -- same for three polls (about a second), or the load would be summed over half the rows
    local addr = eq:GetAddress()
    if addr ~= eq_rows.addr or n ~= eq_rows.n then
        eq_rows.addr, eq_rows.n, eq_rows.same = addr, n, 0
        return
    end
    eq_rows.same = eq_rows.same + 1
    if n == 0 or eq_rows.same < 3 then return end
    local have, tpl = {}, nil
    for i = 0, n - 1 do
        local r = vb:GetChildAt(i)
        if valid(r) and r:GetClass():GetFName():ToString() == "WBP_SelectableTool_C" then
            tpl = tpl or r
            local key = r.ClassName:ToString()
            have[key] = true
            -- a mod row: +/- change the row's Amount but not the copy in its Tools struct, from which
            -- switching vehicles redraws the number; keep both the copy and the number in step
            if KINDS_BY_KEY[key] then
                local a = r.Amount
                pcall(function()
                    local t = r.Tools
                    if t.Amount_10_4544C55543D6A0D9297E26AC3B393481 ~= a then t.Amount_10_4544C55543D6A0D9297E26AC3B393481 = a end
                    if r.t_Amount:GetText():ToString() ~= tostring(a) then r.t_Amount:SetText(FText(tostring(a))) end
                end)
            end
        end
    end
    if not tpl then return end
    local pc = FindFirstOf("PlayerController")
    local added = {}
    for _, kind in ipairs(KIND_LIST) do
        local owned, selected = tool_counts(kind)
        if owned > 0 and not have[kind.key] then
            local r = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, tpl:GetClass(), pc)
            if valid(r) then
                r.WBP_EquipmentSelection = eq
                r.ClassName = kind.key
                r.Amount, r.MinAmount, r.MaxAmount, r.Weight, r.Price = selected, 0, owned, kind.weight, 0
                pcall(function()
                    local t = r.Tools
                    t.ClassName_32_44644AAA4EF30050E51A7C82CE661B16 = kind.key
                    t.Name_27_9F20BC544E2D411CDB1F3CBFDA038E6B = FText(kind.name)
                    t.Amount_10_4544C55543D6A0D9297E26AC3B393481 = selected
                    t.MinimumAmount_15_189998D94B242B365E3551BF2CBF291C = 0
                    t.MaximumAmount_16_CA5BD6A44E7512D654C15392A2596AAC = owned
                    t.Weight_26_196E62A947F457F02B9878B8CCC269F4 = kind.weight
                    t.unlocked_1_4D295B294245B0128C08DEA3BEE85186 = true
                end)
                vb:AddChildToVerticalBox(r)
                r.t_Tool:SetText(FText(kind.name))
                r.t_Amount:SetText(FText(tostring(selected)))
                pcall(function() r:f_MoreLessCheck() end)   -- the game's own +/- button visibility
                local icon = load_icon(kind)
                if icon then pcall(function() r.img_Tool:SetBrushFromTexture(icon, false) end) end
                added[#added + 1] = r
            end
        end
    end
    if #added == 0 then return end
    local total = 0
    for i = 0, vb:GetChildrenCount() - 1 do
        local r = vb:GetChildAt(i)
        if valid(r) and r:GetClass():GetFName():ToString() == "WBP_SelectableTool_C" then total = total + r.Amount * r.Weight end
    end
    van.CurrentWeight = total
    -- over the van's limit (a smaller van chosen): unload the mod's tools until it fits
    local max = van["Maximum Weight"]
    for _, r in ipairs(added) do
        while van.CurrentWeight > max and r.Amount > 0 do r:Less() end
    end
    van.tb_Weight:SetText(FText(tostring(van.CurrentWeight)))
    for _, r in ipairs(added) do
        log(string.format("equipment row %s: %d of %d loaded, van %d/%d", r.ClassName:ToString(), r.Amount, r.MaxAmount, van.CurrentWeight, max))
    end
end

-- Mission start: the tools loaded into the van lie next to the mission's wrench (the tool that opens
-- hydrants). Levels keep their tools somewhere first and move them in later (the Tutorial parks them in
-- a hidden pit), so they follow the wrench until the player has had the wrench or one of them in hand.
local stock = nil             -- { anchor =, last =, list = { actor... } } while the tools follow the wrench
local trucks_done = false
local tools_seen_at = nil

-- Move a tool. Its mesh (Item) simulates physics, so it doesn't follow the actor: move both.
local function move_tool(a, loc)
    a:K2_SetActorLocation(loc, false, {}, true)
    local item = a.Item
    if valid(item) then
        item:K2_SetWorldLocation(loc, false, {}, true)
        pcall(function() item:SetPhysicsLinearVelocity({ X = 0, Y = 0, Z = 0 }, false, FName("None")) end)
    end
end

local function place_by(anchor, list)
    local p = anchor:K2_GetActorLocation()
    local r = anchor:K2_GetActorRotation()
    local y = math.rad(r.Yaw)
    local rx, ry = -math.sin(y), math.cos(y)
    for i, c in ipairs(list) do
        if valid(c) then
            local x, yy = p.X + rx * 55 * i, p.Y + ry * 55 * i
            local g = ground_below(x, yy, p.Z + 40)
            move_tool(c, { X = x, Y = yy, Z = (g and g.Z or p.Z) + 10 })
        end
    end
    return { X = p.X, Y = p.Y, Z = p.Z }
end

local function stock_truck()
    local anchor
    for _, cn in ipairs({ "BP_Interaction_Wrench_C", "BP_Interaction_Bucket_C" }) do
        if not anchor then
            for _, t in ipairs(FindAllOf(cn) or {}) do if valid(t) then anchor = t; break end end
        end
    end
    if not anchor then return end
    -- give the level's own tools a few seconds to settle first
    if not tools_seen_at then tools_seen_at = tick; return end
    if tick - tools_seen_at < 100 then return end
    trucks_done = true
    local list, said = {}, {}
    for _, kind in ipairs(KIND_LIST) do
        local _, n = tool_counts(kind)
        for _ = 1, math.min(n, 10) do
            local c = spawn_tool(kind, anchor:K2_GetActorLocation(), 0)
            if c then list[#list + 1] = c end
        end
        if n > 0 then said[#said + 1] = n .. " " .. kind.key end
    end
    if #list == 0 then return end
    stock = { anchor = anchor, list = list }
    stock.last = place_by(anchor, list)
    log("brought " .. table.concat(said, ", ") .. ", next to the " .. anchor:GetClass():GetFName():ToString())
end

local function follow_anchor(pawn)
    if not stock then return end
    if not valid(stock.anchor) or (pawn.Holding and (pawn.OverlayState == WRENCH or held_kind(pawn))) then
        stock = nil   -- the player has the tools now: leave them where they are
        return
    end
    local p = stock.anchor:K2_GetActorLocation()
    local l = stock.last
    if (p.X - l.X) ^ 2 + (p.Y - l.Y) ^ 2 + (p.Z - l.Z) ^ 2 > 200 * 200 then
        stock.last = place_by(stock.anchor, stock.list)
        log("tools moved with the wrench")
    end
end

-- The held tool is used up (the hose laid, the hydrant set up): drop it with the game's own drop and
-- remove the dropped one. Returns true when it left the hands; callers set up the hydrant or lay the
-- hose only then.
-- The game's drop does nothing while the character's JustDropping is set: the tool stays in the hands
-- and DroppedItem keeps the previous drop (tested 2026-12-10). In a player's game it stayed set (cause
-- unknown) and every left-click set up one more hydrant from the same one in the hands, so a set flag
-- is cleared first.
local using_up = false
local function plain_tools()
    local s = {}
    for _, a in ipairs(FindAllOf("BP_InteractionBase_C") or {}) do
        if valid(a) and a:GetClass():GetFName():ToString() == "BP_InteractionBase_C" then s[a:GetAddress()] = a end
    end
    return s
end
use_up_tool = function(pawn)
    BAR.used = tick
    local kind = held_kind(pawn)
    local before = pawn.DroppedItem
    before = valid(before) and before:GetAddress() or nil
    local old = plain_tools()
    if pawn.JustDropping then log("use up: the character's JustDropping was stuck on; cleared it"); pawn.JustDropping = false end
    using_up = true
    pcall(function() pawn["F Drop Item"](pawn) end)
    if kind and held_kind(pawn) == kind then
        using_up = false
        local s = "?"
        pcall(function()
            s = string.format("JustDropping %s, Placed Item %s, LockInventory %s, HoldAnimation %s, overlay %s",
                tostring(pawn.JustDropping), tostring(pawn["Placed Item"]), tostring(pawn.LockInventory),
                tostring(pawn.HoldAnimation), tostring(pawn.OverlayState))
        end)
        log("use up: the drop failed, still holding the " .. kind.key .. " (" .. s .. ")")
        return false
    end
    -- only the actor this drop just spawned: DroppedItem keeps pointing at the last drop when nothing new
    -- drops, and that may be the wrench lying somewhere. (The new actor still has the game's Placeholder
    -- mesh at this point, so it can't be recognised by its mesh.) If DroppedItem isn't new, the new
    -- plain tool near the player is the one.
    local d = pawn.DroppedItem
    if not valid(d) or d:GetAddress() == before then
        d = nil
        local me = pawn:K2_GetActorLocation()
        for addr, a in pairs(plain_tools()) do
            if not old[addr] then
                local p = a:K2_GetActorLocation()
                if (p.X - me.X) ^ 2 + (p.Y - me.Y) ^ 2 < 500 * 500 then d = a; break end
            end
        end
        if not d then log("use up: out of the hands, but no new drop found"); return true end
    end
    if d:GetClass():GetFName():ToString() ~= "BP_InteractionBase_C" then log("use up: dropped something else, kept"); return true end
    d:K2_DestroyActor()
    return true
end

-- Something already where a hydrant would go: another hydrant set up within a metre, or a tool lying
-- there (13 hydrants stacked on one spot made a pump put there jump about, 2026-12-10).
local function spot_taken(at)
    for _, a in ipairs(placed) do
        if valid(a) then
            local p = a:K2_GetActorLocation()
            if (p.X - at.X) ^ 2 + (p.Y - at.Y) ^ 2 < 100 * 100 then return "There's a hydrant there already" end
        end
    end
    for _, a in ipairs(FindAllOf("BP_InteractionBase_C") or {}) do
        if valid(a) and not a.bHidden then
            local item = a.Item
            local p = valid(item) and item:K2_GetComponentLocation() or a:K2_GetActorLocation()
            if (p.X - at.X) ^ 2 + (p.Y - at.Y) ^ 2 < 70 * 70 and math.abs(p.Z - at.Z) < 150 then
                return "Something is in the way there"
            end
        end
    end
    return nil
end

-- Carrying the hydrant, left-click: set it up where the player aims (near, on ground that is flat enough).
local function set_up_hydrant(pawn)
    local loc, rot = camera()
    local p, y = math.rad(rot.Pitch), math.rad(rot.Yaw)
    local d = { X = math.cos(p) * math.cos(y), Y = math.cos(p) * math.sin(y), Z = math.sin(p) }
    local at, n = trace(loc, { X = loc.X + d.X * NOZZLE_REACH, Y = loc.Y + d.Y * NOZZLE_REACH, Z = loc.Z + d.Z * NOZZLE_REACH })
    if not at or not n or n.Z < 0.8 then hint("You can't set the hydrant up there: aim at flat ground nearby", 2); return end
    local me = pawn:K2_GetActorLocation()
    if (at.X - me.X) ^ 2 + (at.Y - me.Y) ^ 2 < 60 * 60 then hint("Too close: aim a little further away", 2); return end
    local taken = spot_taken(at)
    if taken then hint(taken, 2); return end
    -- out of the hands first: set it up only if it really left them (else each click made one more)
    if not use_up_tool(pawn) then hint("The hydrant didn't leave your hands. Try again", 3); return end
    if not place_hydrant_at(at, math.deg(math.atan(me.Y - at.Y, me.X - at.X))) then
        spawn_tool(KINDS.hydrant, { X = at.X, Y = at.Y, Z = at.Z + 30 }, 0)   -- not lost
        return
    end
    hint("Hydrant set up. Open it with the wrench; hold E (empty hands) to take it down", 4)
end

-- Level changes: stop touching the player controller while a map loads (its input object goes away
-- mid-load; polling it then crashed the game), and forget everything from the old level.
local loading = false
local resume_at = 0
pcall(RegisterLoadMapPreHook, function() loading = true; return nil end)
pcall(RegisterLoadMapPostHook, function()
    hyd = {}; by_addr = {}; session = nil; placed = {}; pending = nil; hoses = {}; firehose = nil; forget_hydrants()
    trucks_done = false; tools_seen_at = nil; tools = {}; stock = nil
    truck = nil; truck_from = tick + 300; truck_until = tick + 2300; drive = nil
    loading = false; resume_at = tick + 100
    return nil
end)

local function key(name) return { name = name, KeyName = FName(name) } end
local K = { E = key("E"), LMB = key("LeftMouseButton"), RMB = key("RightMouseButton") }
local was_down = {}

local function poll()
    tick = tick + 1
    if loading or tick < resume_at then return end
    local pc = FindFirstOf("PlayerController")
    if not valid(pc) or not valid(pc.PlayerInput) or not valid(pc.Pawn) then return end
    if pc.Pawn:GetClass():GetFName():ToString() ~= "BP_Character_C" then return end   -- menus, cutscenes
    if hint_clear_at and tick >= hint_clear_at then clear_hint() end
    -- The character's JustDropping stuck on stops every drop, the game's tools' too (see use_up_tool).
    -- No drop, swap, pump or bucket action turned it on in tests (2026-12-10), so 5 s on is stuck: clear it.
    if pc.Pawn.JustDropping then
        was_down.drop_stuck = was_down.drop_stuck or tick
        if tick - was_down.drop_stuck > 166 then
            log("the character's JustDropping was on for 5 s; cleared it")
            pc.Pawn.JustDropping = false
            was_down.drop_stuck = nil
        end
    else was_down.drop_stuck = nil end
    if session and session.down and not pc:IsInputKeyDown(LMB_KEY) then wrench_release(session, pc.Pawn) end
    if session and not pc.Pawn.Repairing then end_session() end
    BAR.tick(pc.Pawn)
    BAR.ungrab(pc.Pawn)
    if tick % 10 == 5 and pc.Pawn.Holding and pc.Pawn.OverlayState == WRENCH and not pc.Pawn.Repairing then valves_near(pc.Pawn) end
    -- E is read directly. The game's own E action still runs too (with the wrench: the valve).
    local e = pc:IsInputKeyDown({ KeyName = K.E.KeyName })
    if e and not was_down.E and not pending then on_interact() end
    was_down.E = e
    if pending and pending.nozzle then
        pending.ticks = pending.ticks + 1
        if e and pending.ticks == 12 then hint("Keep holding E to roll the fire hose up", 1.5) end
        if e and pending.ticks >= HOLD_TICKS then
            remove_hose(pending.nozzle); pending = nil
        elseif not e then
            local key = pending.nozzle
            pending = nil
            pick_up_end(key)
        end
    elseif pending and pc.Pawn.Holding then
        pending = nil   -- E picked something up (the game's own hold-E), it wasn't meant for a hydrant
    elseif pending then
        pending.ticks = pending.ticks + 1
        local held = e
        local is_placed = placed_at(pending.h) ~= nil
        if held and is_placed and pending.ticks == 8 then hint("Keep holding E to take the hydrant down", 1.5) end
        if held and is_placed and pending.ticks >= HOLD_TICKS then
            remove_hydrant(pending.h); pending = nil
        elseif not held then
            pending = nil
            hint("Take the wrench to open or close the hydrant" .. (is_placed and "; hold E to take it down" or ""), 3)
        end
    end
    local function pressed(k)
        local down = pc:IsInputKeyDown({ KeyName = k.KeyName })
        local edge = down and not was_down[k.name]
        was_down[k.name] = down
        return edge
    end
    if tick % 10 == 0 then
        fix_tools()
        add_shop_tiles()
        add_equipment_rows()
        if not trucks_done then stock_truck() end
        follow_anchor(pc.Pawn)
        if truck_from and tick >= truck_from and (trucks_done or tick > truck_from + 600) then
            local name = ""
            pcall(function() name = FindFirstOf("World"):GetFullName() end)
            if name:find("Hubworld") or name:find("Proxy") or tick > truck_until or place_water_truck() then truck_from = nil end
        end
        truck_tick()
    end
    drive_poll()
    local lmb, rmb = pressed(K.LMB), pressed(K.RMB)
    local pawn = pc.Pawn
    local kind = held_kind(pawn)
    -- The game's drop key (G) on the mod's tools: the game sets JustDropping and never finishes the drop
    -- in the Carry pose. The tool stayed in the hands, jumping about, and the flag blocked every drop
    -- after it, the game's tools' too (2026-12-10). So the drop is done here; the check below makes the
    -- dropped one the mod's tool again.
    if kind and pawn.JustDropping and not using_up then
        pawn.JustDropping = false
        pcall(function() pawn["F Drop Item"](pawn) end)
        kind = held_kind(pawn)
    end
    local was = was_down.kind
    if was and kind ~= was then
        -- the tool left the hands: the game dropped it as a plain tool (unless it was used up)
        local d = pawn.DroppedItem
        if not using_up and valid(d) and d:GetClass():GetFName():ToString() == "BP_InteractionBase_C"
            and (d.OverlayState == 0 or d.OverlayState == CARRY) then
            adopt(d, was)
        end
        using_up = false
    end
    if kind and kind ~= was and not firehose then hint(kind.hint, 4) end
    was_down.kind = kind
    if pawn.Repairing then return end
    if firehose then
        if firehose.carry then
            if pawn.Holding then cancel_laying(); return end
        elseif kind ~= KINDS.hose then cancel_laying("Hose detached"); return end
        laying_tick(pawn)
        if firehose then
            if lmb then place_nozzle()
            elseif rmb then cancel_laying("Hose detached") end
        end
    elseif kind == KINDS.hose and lmb then
        local h, th = targeted_hydrant(), targeted_truck()
        if h and th then
            -- both in reach: the one nearer the middle of the view (a hydrant beside the truck took the
            -- hose aimed at the truck, 2026-12-08)
            local loc, rot = camera()
            local y = math.rad(rot.Yaw)
            local function aim(p)
                local dx, dy = p.X - loc.X, p.Y - loc.Y
                return (dx * math.cos(y) + dy * math.sin(y)) / math.max(1, math.sqrt(dx * dx + dy * dy))
            end
            if aim(th.outlet) > aim(h) then h = th end
        end
        h = h or th
        if h then attach_hose(h) else hint("Left-click a fire hydrant or the back of the water truck to attach the fire hose", 2) end
    elseif kind == KINDS.hydrant and lmb then
        set_up_hydrant(pawn)
    end
end

-- One repeating callback on the game thread. (LoopAsync + a new ExecuteInGameThread closure every
-- tick crashed inside UE4SS during level loads, 2026-12-05.)
LoopInGameThreadWithDelay(30, function()
    local ok, err = pcall(poll)
    if not ok then log("error: " .. tostring(err)) end
end)

log("loaded: open hydrants with the wrench; fire hose and fire hydrant tools from the shop")
