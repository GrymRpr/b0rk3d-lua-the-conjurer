-- the_conjurer.lua
-- A stage-magic act for free roam: pull a formation of floating props out of a
-- puff of smoke, spin them around you, then finish with a trick.
--
-- Networking: the props are created as networked objects and the smoke, bursts
-- and prop trails use the START_NETWORKED_PARTICLE_FX natives, so everyone in
-- the session sees the show. The coloured glow lights are DRAW_LIGHT_WITH_RANGE,
-- which is an immediate-mode draw with no network version - only you see those.
--
-- Housekeeping: hit Vanish before you Unload/Reload or the spawned props leak.

natives.load_natives()

local TITLE   = "The Conjurer"
local VERSION = "2.0"

local function now() return MISC.GET_GAME_TIMER() end

-- plain HSV->RGB, everything 0..1. used for the glow light colours.
local function hsv(h, s, v)
    h = (h % 1.0) * 6.0
    local i = math.floor(h)
    local f = h - i
    local p, q, t = v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))
    if i == 0 then return v, t, p
    elseif i == 1 then return q, v, p
    elseif i == 2 then return p, v, t
    elseif i == 3 then return p, q, v
    elseif i == 4 then return t, p, v
    else return v, p, q end
end

local function player_ped()
    local h = PLAYER.PLAYER_PED_ID()
    if h == 0 or not ENTITY.DOES_ENTITY_EXIST(h) then return nil end
    return h
end

local function player_coords()
    local h = player_ped()
    if not h then return nil end
    local c = ENTITY.GET_ENTITY_COORDS(h, false, true)
    return c:get_x(), c:get_y(), c:get_z()
end

-- ---- what can be conjured -------------------------------------------------

-- every model here comes from b0rk3d's own scripts or the map editor's object
-- list. model_ok() still checks each one at spawn time and quietly drops any
-- that this build doesn't have.
local PROP_SETS = {
    { name = "Mixed",        models = { "p_pumpkin_01x", "p_lantern_brass_001", "mp005_p_mp_predhunt_skull01x",
                                        "p_candle01x", "p_horseshoe01x", "p_butcherknife01x" } },
    { name = "Skulls",       models = { "mp005_p_mp_predhunt_skull01x", "mp005_p_mp_predhunt_skull02x",
                                        "mp005_p_mp_predhunt_skull03x", "mp005_p_mp_predhunt_skull04x" } },
    { name = "Lanterns",     models = { "p_lantern_brass_001", "p_candle01x" } },
    { name = "Pumpkins",     models = { "p_pumpkin_01x", "p_pumpkin_02x" } },
    { name = "Horseshoes",   models = { "p_horseshoe01x" } },
    { name = "Knives",       models = { "p_butcherknife01x" } },
    { name = "Campfire kit", models = { "p_campfire03x", "p_campfirecook01x", "p_campfirerock01x", "p_lantern_brass_001" } },
    { name = "Parlour",      models = { "p_chair07x", "p_chair02x", "p_stool01x", "p_pianochair01x" } },
    { name = "Signs",        models = { "p_sign01x", "p_sign03x", "p_sandwichboard01x", "p_helpwantedsign01x" } },
    { name = "Fence posts",  models = { "p_chickenfencepost" } },
    { name = "Custom model", models = {} },
}

local FORMATIONS = {
    "Flat ring",
    "Vertical wheel",
    "Double ring",
    "Helix",
    "Crown",
    "Figure eight",
}

-- entrance/exit puffs. the odd fellows smoke takes a colour; the firework
-- burst uses the same asset as Frontier Spectacle's shells.
local EFFECTS = {
    { name = "Purple smoke",   dict = "scr_odd_fellows", fx = "scr_river5_magician_smoke", r = 0.831, g = 0.247, b = 0.972 },
    { name = "Orange smoke",   dict = "scr_odd_fellows", fx = "scr_river5_magician_smoke", r = 1.0,   g = 0.4,   b = 0.1 },
    { name = "Green smoke",    dict = "scr_odd_fellows", fx = "scr_river5_magician_smoke", r = 0.2,   g = 1.0,   b = 0.3 },
    { name = "Firework burst", dict = "scr_lom_train",   fx = "scr_ind1_firework_burst" },
    { name = "None" },
}

-- looped effects parented to every prop while it floats.
local TRAILS = {
    { name = "None" },
    { name = "Small flames", dict = "core", fx = "ent_amb_campfire_sma",         scale = 0.4 },
    { name = "Smoulder",     dict = "core", fx = "ent_amb_campfire_smolder",     scale = 0.6 },
    { name = "Fireflies",    dict = "core", fx = "ent_amb_insect_firefly_swarm", scale = 0.8 },
}

local TRICKS = {
    "Scatter",
    "Fountain",
    "Rain down",
    "Implode",
    "Gather",
}

local function names_of(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = v.name end
    return out
end

-- IS_MODEL_VALID alone lies - plenty of leftover hashes report valid but aren't
-- in this build's cdimage, and CREATE_OBJECT just silently no-ops on those.
local function model_ok(hash)
    return STREAMING.IS_MODEL_VALID(hash) and STREAMING.IS_MODEL_IN_CDIMAGE(hash)
end

local S = {
    objects   = {},     -- live props: { ent, base angle, model, trail }
    act       = false,  -- is the formation currently running?
    pending   = nil,    -- spawn request waiting on models/assets to stream in
    models_rq = {},     -- model hashes we asked for
    anchor    = nil,
    implode   = nil,    -- start time while an implode is shrinking the formation

    set_idx   = 1,
    custom    = "",
    formation = 1,
    effect    = 1,
    trail     = 1,
    trick     = 1,

    count     = 6,
    radius    = 4.0,
    height    = 1.6,
    spin      = 1.0,
    bob       = 0.2,
    reverse   = false,
    follow    = true,
    lights    = true,
    pulse     = true,

    trick_power = 9.0,
    conjured  = 0,      -- lifetime counter, just for the Lab readout
}

-- ---- streaming ------------------------------------------------------------

local function asset_ready(dict)
    if not dict then return true end
    if STREAMING.HAS_NAMED_PTFX_ASSET_LOADED(dict) then return true end
    STREAMING.REQUEST_NAMED_PTFX_ASSET(dict)
    return false
end

-- resolve the chosen set to hashes, dropping anything that won't load.
local function chosen_models()
    local set = PROP_SETS[S.set_idx] or PROP_SETS[1]
    local names = set.models
    if set.name == "Custom model" then
        names = { S.custom }
    end
    local out = {}
    for _, n in ipairs(names) do
        if n and n ~= "" then
            local h = util.joaat(n)
            if model_ok(h) then out[#out + 1] = h end
        end
    end
    return out, set.name
end

-- ---- effects (networked) --------------------------------------------------

-- one puff at a point using the chosen effect. networked, so the whole
-- session sees it. the colour call only matters for the smoke entries.
local function puff(x, y, z, effect)
    local e = effect or EFFECTS[S.effect]
    if not e or not e.fx then return end
    if not asset_ready(e.dict) then return end
    GRAPHICS.USE_PARTICLE_FX_ASSET(e.dict)
    if e.r then
        GRAPHICS.SET_PARTICLE_FX_NON_LOOPED_COLOUR(e.r, e.g, e.b)
    end
    GRAPHICS.START_NETWORKED_PARTICLE_FX_NON_LOOPED_AT_COORD(e.fx, x, y, z, 0.0, 0.0, 0.0, 1.0, false, false, false)
end

local function start_trail(o)
    local t = TRAILS[S.trail]
    if not t or not t.fx or not asset_ready(t.dict) then return end
    GRAPHICS.USE_PARTICLE_FX_ASSET(t.dict)
    local fx = GRAPHICS.START_NETWORKED_PARTICLE_FX_LOOPED_ON_ENTITY(t.fx, o.ent:get_handle(),
        0.0, 0.0, 0.0, 0.0, 0.0, 0.0, t.scale, false, false, false)
    if fx and fx ~= 0 then o.trail = fx end
end

local function stop_trail(o)
    if o.trail and GRAPHICS.DOES_PARTICLE_FX_LOOPED_EXIST(o.trail) then
        GRAPHICS.STOP_PARTICLE_FX_LOOPED(o.trail, false)
    end
    o.trail = nil
end

local function delete_all()
    for _, o in ipairs(S.objects) do
        stop_trail(o)
        if o.ent and o.ent:is_valid() then o.ent:delete() end
    end
    S.objects = {}
end

-- ---- the act --------------------------------------------------------------

-- kick off a conjure: pick models, start streaming them and the effect assets,
-- and stash a pending request. service_pending does the spawn once it's all in.
local function request_conjure()
    local x, y, z = player_coords()
    if not x then
        notify.warn(TITLE, "No player ped yet - try again once you're in the world.")
        return
    end
    local models, set_name = chosen_models()
    if #models == 0 then
        if set_name == "Custom model" then
            notify.error(TITLE, "Type a model name in 'Custom model' and press Enter first.")
        else
            notify.error(TITLE, "None of the props in '" .. set_name .. "' are valid in this build.")
        end
        return
    end
    delete_all()
    S.act       = false
    S.implode   = nil
    S.models_rq = {}
    S.pending   = { models = models, cx = x, cy = y, cz = z + S.height, t0 = now() }
    for _, h in ipairs(models) do
        STREAMING.REQUEST_MODEL(h, false)
        S.models_rq[#S.models_rq + 1] = h
    end
    asset_ready(EFFECTS[S.effect].dict)
    asset_ready(TRAILS[S.trail].dict)
end

-- runs every frame: once every model (and the effect assets, within 2 s) is
-- ready, spawn the whole formation in one go.
local function service_pending()
    if not S.pending then return end
    for _, h in ipairs(S.models_rq) do
        if not STREAMING.HAS_MODEL_LOADED(h) then
            STREAMING.REQUEST_MODEL(h, false)
            return
        end
    end
    local assets_in = asset_ready(EFFECTS[S.effect].dict) and asset_ready(TRAILS[S.trail].dict)
    if not assets_in and now() - S.pending.t0 < 2000 then return end

    local p   = S.pending
    local n   = S.count
    S.anchor  = { x = p.cx, y = p.cy, z = p.cz }
    puff(p.cx, p.cy, p.cz)

    for i = 1, n do
        -- cycle through the set so a formation bigger than the set still fills out
        local model = p.models[((i - 1) % #p.models) + 1]

        local handle = OBJECT.CREATE_OBJECT(model, p.cx, p.cy, p.cz, true, false, true, false, true)
        if handle ~= 0 and ENTITY.DOES_ENTITY_EXIST(handle) then
            local ent = Entity.new(handle)
            ent:force_control()
            ent:set_collision(false, false)
            ENTITY.SET_ENTITY_HAS_GRAVITY(handle, false)
            local o = {
                ent   = ent,
                base  = (i - 1) / n * math.pi * 2.0,
                model = model,
            }
            start_trail(o)
            S.objects[#S.objects + 1] = o
            S.conjured = S.conjured + 1
        end
    end

    for _, h in ipairs(p.models) do
        STREAMING.SET_MODEL_AS_NO_LONGER_NEEDED(h)
    end

    S.pending   = nil
    S.models_rq = {}
    S.act       = #S.objects > 0
    if S.act then
        notify.success(TITLE, string.format("%d objects conjured.", #S.objects))
    else
        notify.error(TITLE, "The game refused to spawn the props.")
    end
end

-- where prop i sits in the chosen formation, relative to the centre.
-- ang already includes the spin; shrink scales the radius (used by Implode).
local function formation_offset(i, n, ang, secs, shrink)
    local r   = S.radius * shrink
    local bob = math.sin(secs * 2.0 + i) * S.bob
    local f   = S.formation

    if f == 2 then
        return math.cos(ang) * r, 0.0, math.sin(ang) * r + bob
    elseif f == 3 then
        if i % 2 == 0 then
            local a = -ang
            return math.cos(a) * r * 0.55, math.sin(a) * r * 0.55, 0.8 + bob
        end
        return math.cos(ang) * r, math.sin(ang) * r, bob
    elseif f == 4 then
        local rise = ((i - 1) / math.max(n - 1, 1)) * 3.0 - 1.5
        return math.cos(ang) * r * 0.6, math.sin(ang) * r * 0.6, rise + bob
    elseif f == 5 then
        return math.cos(ang) * r * 0.45, math.sin(ang) * r * 0.45, 1.2 + bob * 0.5
    elseif f == 6 then
        return math.sin(ang) * r, math.sin(ang) * math.cos(ang) * r, bob
    end
    return math.cos(ang) * r, math.sin(ang) * r, bob
end

local function vanish(quiet)
    local x, y, z = player_coords()
    if x then puff(x, y, z + S.height) end
    delete_all()
    S.act     = false
    S.pending = nil
    S.implode = nil
    if not quiet then
        notify.info(TITLE, "Vanished. Safe to Unload or Reload the script now.")
    end
end

-- the formation itself. called every frame while the act is running.
local function drive_act(t)
    if not S.act or #S.objects == 0 then return end

    local cx, cy, cz
    if S.follow then
        local px, py, pz = player_coords()
        if px then cx, cy, cz = px, py, pz + S.height end
    elseif S.anchor then
        cx, cy, cz = S.anchor.x, S.anchor.y, S.anchor.z
    end
    if not cx then
        local px, py, pz = player_coords()
        if not px then return end
        cx, cy, cz = px, py, pz + S.height
    end

    -- implode: pull everything into the centre over 0.8 s, then poof it away
    local shrink = 1.0
    if S.implode then
        shrink = 1.0 - (t - S.implode) / 800.0
        if shrink <= 0.0 then
            vanish(true)
            notify.info(TITLE, "Imploded.")
            return
        end
    end

    local secs = t / 1000.0
    local dir  = S.reverse and -1.0 or 1.0
    local n    = #S.objects

    for i, o in ipairs(S.objects) do
        if o.ent and o.ent:is_valid() then
            local ang = o.base + secs * S.spin * dir
            local ox, oy, oz = formation_offset(i, n, ang, secs, shrink)
            local px, py, pz = cx + ox, cy + oy, cz + oz

            o.ent:set_position(Vector3.new(px, py, pz))
            o.ent:set_rotation(Vector3.new(0.0, 0.0, math.deg(ang) * 2.0 % 360.0), 2)

            if S.lights then
                local shift = S.pulse and secs * 0.15 or 0.0
                local r, g, b = hsv(i / n + shift, 0.85, 1.0)
                GRAPHICS.DRAW_LIGHT_WITH_RANGE(px, py, pz,
                    math.floor(r * 255), math.floor(g * 255), math.floor(b * 255),
                    3.0, 5.0)
            end
        end
    end
end

-- ---- tricks ---------------------------------------------------------------

-- hand every prop back to physics: gravity and collision on, then a shove.
-- push(dx, dy) returns the velocity for a prop whose outward direction is dx, dy.
local function release_all(push)
    local cx, cy = player_coords()
    if not cx then return end
    for _, o in ipairs(S.objects) do
        if o.ent and o.ent:is_valid() then
            local p  = o.ent:get_position()
            local dx = p:get_x() - cx
            local dy = p:get_y() - cy
            local len = math.sqrt(dx * dx + dy * dy)
            if len < 0.001 then dx, dy, len = 1.0, 0.0, 1.0 end
            dx, dy = dx / len, dy / len

            local h = o.ent:get_handle()
            ENTITY.SET_ENTITY_HAS_GRAVITY(h, true)
            o.ent:set_collision(true, true)
            o.ent:set_velocity(push(dx, dy))
        end
    end
    S.act = false
end

local function gather()
    for _, o in ipairs(S.objects) do
        if o.ent and o.ent:is_valid() then
            local h = o.ent:get_handle()
            ENTITY.SET_ENTITY_HAS_GRAVITY(h, false)
            o.ent:set_collision(false, false)
            o.ent:set_velocity(Vector3.new(0.0, 0.0, 0.0))
        end
    end
    S.act = true
end

local function perform_trick()
    if #S.objects == 0 then
        notify.warn(TITLE, "Nothing to perform with - conjure something first.")
        return
    end
    local trick = TRICKS[S.trick]
    local x, y, z = player_coords()
    if not x then return end
    local pw = S.trick_power

    if trick == "Scatter" then
        puff(x, y, z + S.height, EFFECTS[2])
        release_all(function(dx, dy) return Vector3.new(dx * pw, dy * pw, 2.0 + pw * 0.3) end)
    elseif trick == "Fountain" then
        puff(x, y, z + S.height, EFFECTS[3])
        release_all(function(dx, dy) return Vector3.new(dx * pw * 0.25, dy * pw * 0.25, pw * 1.3) end)
    elseif trick == "Rain down" then
        for _, o in ipairs(S.objects) do
            if o.ent and o.ent:is_valid() then
                local p = o.ent:get_position()
                o.ent:set_position(Vector3.new(p:get_x(), p:get_y(), p:get_z() + 12.0))
            end
        end
        release_all(function() return Vector3.new(0.0, 0.0, 0.0) end)
    elseif trick == "Implode" then
        if not S.act then gather() end
        S.implode = now()
    elseif trick == "Gather" then
        gather()
    end
end

-- ---- saved settings ------------------------------------------------------
-- your settings are kept in scripts/config/the_conjurer_saves.json by b0rk3d's
-- storage library. they load before the menu is built, so every control opens
-- where you left it, and once a second the main loop writes them back if any
-- changed. only settings are saved, never whether something is running. on an
-- older b0rk3d build without storage the script just uses its defaults.
local SAVED = { "set_idx", "custom", "formation", "effect", "trail", "trick", "count", "radius", "height", "spin", "bob", "reverse", "follow", "lights", "pulse", "trick_power" }
local SAVED_MAX = { set_idx = #PROP_SETS, formation = #FORMATIONS, effect = #EFFECTS, trail = #TRAILS, trick = #TRICKS }
local HAS_STORAGE = type(storage) == "table"
local saved_defaults = {}
local saved_last = nil
local saved_check = 0
for _, k in ipairs(SAVED) do saved_defaults[k] = S[k] end

local function settings_now()
    local out = {}
    for _, k in ipairs(SAVED) do out[k] = S[k] end
    return out
end

local function settings_same(a, b)
    for _, k in ipairs(SAVED) do
        if a[k] ~= b[k] then return false end
    end
    return true
end

-- a saved value of the wrong kind, or a dropdown pick past the end of its
-- list, is skipped and keeps the default.
local function load_settings()
    if not HAS_STORAGE then return end
    local ok, saved = pcall(storage.load, "settings")
    if ok and type(saved) == "table" then
        for _, k in ipairs(SAVED) do
            local v = saved[k]
            local max = SAVED_MAX[k]
            if type(v) == type(saved_defaults[k]) and (not max or (v >= 1 and v <= max)) then
                S[k] = v
            end
        end
    end
    saved_last = settings_now()
end

local function save_settings_if_changed()
    if not HAS_STORAGE or not saved_last then return end
    local t = MISC.GET_GAME_TIMER()
    if t < saved_check then return end
    saved_check = t + 1000
    local cur = settings_now()
    if settings_same(cur, saved_last) then return end
    saved_last = cur
    local ok, wrote = pcall(storage.save, "settings", cur)
    if not ok or not wrote then
        log.warn(TITLE .. ": couldn't write the settings file")
    end
end

-- puts every setting back to its default and forgets the saved file. the menu
-- controls keep showing the old values until the script is reloaded.
local function reset_settings()
    for _, k in ipairs(SAVED) do S[k] = saved_defaults[k] end
    saved_last = settings_now()
    if HAS_STORAGE then pcall(storage.delete, "settings") end
    notify.info(TITLE, "Settings back to defaults. Reload the script to see them in the menu.")
end

load_settings()

-- the custom model box can't be pre-filled, so say which name came back.
if S.custom ~= "" then
    notify.info(TITLE, "Custom model restored: " .. S.custom)
end


-- ---- menu ----------------------------------------------------------------

local sub = menu.add_submenu(TITLE)

local act = sub:add_category("The Act")
act:add_text("Pull a formation of floating props out of a puff of smoke.\nThe props, smoke and trails are networked - the whole session sees them.")
act:add_separator()
act:add_combo("Props", names_of(PROP_SETS), S.set_idx, function(idx) S.set_idx = idx end)
act:add_input_text("Custom model", "model name, then Enter (pick 'Custom model' above)", function(text)
    S.custom = text
    notify.info(TITLE, "Custom model: " .. text)
end)
act:add_combo("Formation", FORMATIONS, S.formation, function(idx) S.formation = idx end)
act:add_combo("Entrance effect", names_of(EFFECTS), S.effect, function(idx) S.effect = idx end)
act:add_combo("Prop trail", names_of(TRAILS), S.trail, function(idx) S.trail = idx end)
act:add_separator()
act:add_button("Conjure", request_conjure)
act:add_button("Vanish / clean up", function() vanish(false) end)
act:add_text("Props, entrance effect and trail apply on the next Conjure.\nFormation, size and spin change live.")

local shape = sub:add_category("Formation")
shape:add_int_slider("Objects", 3, 16, S.count, function(v) S.count = v end)
shape:add_float_slider("Radius (m)", 1.0, 10.0, S.radius, function(v) S.radius = v end)
shape:add_float_slider("Height (m)", 0.0, 4.0, S.height, function(v) S.height = v end)
shape:add_float_slider("Spin speed", 0.1, 4.0, S.spin, function(v) S.spin = v end)
shape:add_float_slider("Bob", 0.0, 1.0, S.bob, function(v) S.bob = v end)
shape:add_checkbox("Reverse spin", S.reverse, function(on) S.reverse = on end)
shape:add_checkbox("Follow me (formation tracks you as you walk)", S.follow, function(on) S.follow = on end)
shape:add_separator()
shape:add_checkbox("Glow lights (only you see these)", S.lights, function(on) S.lights = on end)
shape:add_checkbox("Pulse colours", S.pulse, function(on) S.pulse = on end)

local tricks = sub:add_category("Tricks")
tricks:add_text("Finish the act. Gather pulls scattered props back into the formation.")
tricks:add_separator()
tricks:add_combo("Trick", TRICKS, S.trick, function(idx) S.trick = idx end)
tricks:add_float_slider("Trick power", 3.0, 20.0, S.trick_power, function(v) S.trick_power = v end)
tricks:add_button("Perform trick", perform_trick)

local lab = sub:add_category("Lab")
lab:add_text(TITLE .. " v" .. VERSION .. "  -  Lua " .. _VERSION .. " / " .. (jit and jit.version or "?"))
lab:add_separator()
lab:add_button("Objects conjured so far", function()
    notify.info(TITLE, string.format("%d objects this session", S.conjured))
end)
lab:add_button("Reset / clean up", function() vanish(false) end)
lab:add_button("Reset settings to defaults", reset_settings)

log.info(TITLE .. " v" .. VERSION .. " loaded")
notify.success(TITLE, "Loaded - open \"" .. TITLE .. "\" in the left menu.")

-- main loop. pcall the whole frame so one bad native call can't kill the script;
-- cap the log spam at 5 so a persistent error doesn't flood the console.
script.run_in_callback(function()
    local errors = 0
    while true do
        menu.process_callbacks()
        save_settings_if_changed()

        local ok, err = pcall(function()
            service_pending()
            drive_act(now())

            -- prune anything the game deleted out from under us (streamed out, etc.)
            local keep = {}
            for _, o in ipairs(S.objects) do
                if o.ent and o.ent:is_valid() then
                    keep[#keep + 1] = o
                else
                    stop_trail(o)
                end
            end
            S.objects = keep
        end)

        if not ok then
            errors = errors + 1
            if errors <= 5 then log.warn("frame error: " .. tostring(err)) end
        end

        script.yield(0)
    end
end)
