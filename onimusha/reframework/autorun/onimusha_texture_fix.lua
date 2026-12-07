-- Onimusha: Way of the Sword - texture budget fix 0.4.1
--
-- Two settings of the game's texture streamer (via.render.StreamingManager) are held:
--
--  * VramBudgetLimitResolution, a limit on texture resolution. The game raises it when it
--    runs short of VRAM (3, 4 and 5 were seen; 5 came with blurry textures on a spoofed
--    4 GB card). The script does not let it go above your maximum (default 3).
--  * UsableVRAMSize, the texture budget. It is raised to your minimum when the game's own
--    value is lower. This alone did not fix the blur on low-VRAM cards.
--
-- On by default:
--  * Release unused textures: turns on the streamer's time-based texture release
--    (StreamingManager.ExpirationEnable), which the game leaves off. Without it, frame rate
--    fell during long sessions on a 4 GB card.
--  * Mesh overcommit and meshlet overcommit: let model and geometry streaming go over their
--    budget, which fixed NPC models and pagoda/world geometry on a 4 GB card.
--  * Automatic texture budget: while the renderer uses more than your VRAM plus an
--    allowance, the texture budget is lowered in steps, and raised again when there is room.
--    It reduced frame rate dips on a 4 GB card.
-- Off by default: mesh budget test, extra report counters.
-- Only values still owned by this script are restored when an option is switched off.
--
-- Panel: REFramework menu (Insert) -> "Texture budget fix".
-- Settings: reframework/data/OnimushaTextureFix.json
-- Report:   reframework/data/OnimushaTextureReport.txt

local VERSION = "0.4.1"
local CONFIG = "OnimushaTextureFix.json"
local REPORT = "OnimushaTextureReport.txt"
local MIB = 1048576
local RESERVE_MIB = 1536 -- never push the budget closer than this to the VRAM the renderer reports
local AUTO_MIN_MIB = 768 -- the automatic budget does not go below this
local AUTO_STEP_MIB = 128
local AUTO_GAP_MIB = 256 -- raise again only when this far under the allowance
local AUTO_SECONDS = 5
local HISTORY_SECONDS = 10
local HISTORY_ROWS = 180 -- 30 minutes

local SM = "via.render.StreamingManager"
local SRM = "via.render.StreamingResourceManager"
local RENDERER = "via.render.Renderer"

local cfg = {
    enabled = true, floor_mb = 2048, exact = false, res_fix = true, res_max = 3,
    mesh_test = false, mesh_floor_mb = 256, mesh_overcommit = true,
    meshlet_overcommit = true, auto_budget = true, auto_over_mb = 600,
    release_textures = true, extra_counters = false,
}
do
    local ok, loaded = pcall(json.load_file, CONFIG)
    if ok and type(loaded) == "table" then
        if type(loaded.enabled) == "boolean" then cfg.enabled = loaded.enabled end
        if type(loaded.floor_mb) == "number" then cfg.floor_mb = math.max(64, math.min(16384, loaded.floor_mb)) end
        if type(loaded.exact) == "boolean" then cfg.exact = loaded.exact end
        if type(loaded.res_fix) == "boolean" then cfg.res_fix = loaded.res_fix end
        if type(loaded.res_max) == "number" then cfg.res_max = math.max(0, math.min(8, math.floor(loaded.res_max))) end
        if type(loaded.mesh_test) == "boolean" then cfg.mesh_test = loaded.mesh_test end
        if type(loaded.mesh_floor_mb) == "number" then cfg.mesh_floor_mb = math.max(128, math.min(1024, math.floor(loaded.mesh_floor_mb))) end
        if type(loaded.mesh_overcommit) == "boolean" then cfg.mesh_overcommit = loaded.mesh_overcommit end
        if type(loaded.meshlet_overcommit) == "boolean" then cfg.meshlet_overcommit = loaded.meshlet_overcommit end
        if type(loaded.auto_budget) == "boolean" then cfg.auto_budget = loaded.auto_budget end
        if type(loaded.release_textures) == "boolean" then cfg.release_textures = loaded.release_textures end
        if type(loaded.extra_counters) == "boolean" then cfg.extra_counters = loaded.extra_counters end
        if type(loaded.auto_over_mb) == "number" then cfg.auto_over_mb = math.max(0, math.min(2048, math.floor(loaded.auto_over_mb))) end
    end
end
local function save() pcall(json.dump_file, CONFIG, cfg) end

local cache = {}
local function resolve(name)
    local c = cache[name]
    if c and c.inst then return c end
    local td = sdk.find_type_definition(name)
    local ok, inst = pcall(sdk.get_native_singleton, name)
    c = { td = td, inst = ok and inst or nil }
    cache[name] = c
    return c
end

local function call(name, m, ...)
    local c = resolve(name)
    if not (c.td and c.inst) then return false, "no instance" end
    return pcall(sdk.call_native_func, c.inst, c.td, m, ...)
end

local function num(name, m)
    local ok, v = call(name, m)
    if ok and type(v) == "number" then return v end
    return nil
end

local function scalar(name, m)
    local ok, v = call(name, m)
    if ok and (type(v) == "number" or type(v) == "boolean") then return v end
    return nil
end

local mesh_budget = { writes = 0, status = "Off" }
local mesh_overcommit = { writes = 0, status = "Off" }
local meshlet_overcommit = { writes = 0, status = "Off" }
local texture_release = { writes = 0, status = "Off" }

local function mesh_call(owner, method, ...)
    local c = resolve(owner)
    if not (c.td and c.inst) then return false, owner == SRM and "Mesh manager unavailable" or "Texture manager unavailable" end
    local ok, md = pcall(function() return c.td:get_method(method) end)
    if not ok or not md then return false, method .. " unavailable" end
    return call(owner, method, ...)
end

-- Track the last game value separately, so stopping the test does not leave a raised
-- mesh budget or overcommit behind. New game writes take ownership back from us.
local function hold_mesh_property(state, property, active, request, owner)
    owner = owner or SRM
    if not active and state.written == nil then state.status = "Off"; return end
    local ok, cur = mesh_call(owner, "get_" .. property)
    if not ok or type(cur) ~= type(request) then
        state.status = ok and "Unexpected value type" or tostring(cur)
        return
    end
    if cur ~= state.written then state.game, state.written = cur, nil end
    -- The reflected budget is signed. Preserve negative game values; their meaning
    -- (such as an automatic/unlimited sentinel) has not been verified.
    if type(cur) == "number" and cur < 0 then
        state.status = "Negative game mesh budget; left unchanged"
        return
    end
    local want = state.game
    if active then
        want = type(request) == "number" and math.max(state.game, request) or request
    end
    if cur ~= want then
        local applied, err = mesh_call(owner, "set_" .. property, want)
        if not applied then state.status = tostring(err); return end
        state.written = (want ~= state.game) and want or nil
        state.writes = state.writes + 1
    end
    state.status = active and "Active" or "Restored"
end

local function hold_mesh(enabled)
    hold_mesh_property(mesh_budget, "MeshStreamingBudgetSize", enabled and cfg.mesh_test, cfg.mesh_floor_mb * MIB)
    hold_mesh_property(mesh_overcommit, "AllowOverCommitMesh", enabled and cfg.mesh_overcommit, true)
    hold_mesh_property(meshlet_overcommit, "AllowOverCommitMeshlet", enabled and cfg.meshlet_overcommit, true)
    hold_mesh_property(texture_release, "ExpirationEnable", enabled and cfg.release_textures, true, SM)
end

-- RenderConfig is left out on purpose: reading it caused access violations in the game.
local diag_list = {
    { SM, "get_UsableVRAMSize" }, { SM, "get_UsedVRAMSize" }, { SM, "get_VramBudgetLimitResolution" },
    { SM, "get_StreamingBufferMarginSize" }, { SM, "get_UsedTextureCount" },
    { SM, "get_RegisteredStreamingTextureCount" },
    { SRM, "get_VRAMGuardSize" }, { SRM, "get_MeshStreamingBudgetSize" }, { SRM, "get_UsedMeshStreamingSize" },
    { SRM, "get_AllowOverCommitMesh" }, { SRM, "get_AllowOverCommitMeshlet" },
    { SRM, "get_MeshStreamingAwareVRAMGuard" },
    { SRM, "get_LoadingMeshCount" }, { SRM, "get_LoadedMeshVRAMSize" }, { SRM, "get_LoadFailedMeshCount" },
    { RENDERER, "get_VramSize64" }, { RENDERER, "get_UsedVramSize64" },
    { RENDERER, "get_TotalCommitedMemorySize" }, { RENDERER, "get_TotalPlacedMemorySize" },
    { RENDERER, "get_RealFramesPresentedPerSec" },
    { SRM, "get_LoadedTextureVRAMSize" }, { SRM, "get_LoadedTextureCount" }, { SRM, "get_LoadingTextureCount" },
    { SRM, "get_WaitLoadTextureCount" }, { SRM, "get_LoadFailedTextureCount" },
    { SM, "get_ExpirationEnable" }, { SM, "get_ExpirationFrameCount" }, { SM, "get_ExpirationStartRemainingRatio" },
    { SM, "get_ReleaseCountPerFrame" }, { SM, "get_ForceReleaseCountPerFrame" }, { SM, "get_RetryRequestCount" },
}

-- Extra counters. They are only read while "Record extra counters" is ticked, because
-- reading some game values has crashed the game before (see RenderConfig above).
local LIGHT = "via.render.LightRenderer"
local VM = "via.clr.VM"
local GRAPHICS = "app.GraphicsManager"
local extra_list = {
    { GRAPHICS, "get_VramSize" }, { GRAPHICS, "get_AvailableVramSize" }, { GRAPHICS, "get_AvailableVramSizeAverage" },
    { LIGHT, "get_UseShadowMapBudget" }, { LIGHT, "get_ShadowMapBudgetSize" },
    { LIGHT, "get_ShadowMapVRAMGuardSize" }, { LIGHT, "get_UsedShadowMapSize" },
    { VM, "get_GlobalRootCount" }, { VM, "get_CyclicRootCount" }, { VM, "get_CompactionCount" },
    { VM, "get_CompactionTotalSize" }, { VM, "get_FinalizeCount" },
}

-- app.GraphicsManager is a game object; the others are static engine methods.
local function extra_value(owner, method)
    local ok, v = pcall(function()
        if owner == GRAPHICS then return sdk.get_managed_singleton(owner):call(method) end
        return sdk.find_type_definition(owner):get_method(method):call(nil)
    end)
    if ok and (type(v) == "number" or type(v) == "boolean") then return v end
    return nil
end

local diag_rows = {}
local function read_diag()
    diag_rows = {}
    for _, e in ipairs(diag_list) do
        local v = scalar(e[1], e[2])
        diag_rows[#diag_rows + 1] = { e[1]:gsub("^via%.render%.", ""), e[2], v }
    end
    if not cfg.extra_counters then return end
    for _, e in ipairs(extra_list) do
        diag_rows[#diag_rows + 1] = { e[1]:gsub("^via%.render%.", ""), e[2], extra_value(e[1], e[2]) }
    end
end

local res_game, res_written, res_applied = nil, nil, 0

local budget = { game = nil, written = nil, limit = nil, last_t = nil, writes = 0, status = "Off" }
local started, history = os.clock(), {}
local frames, worst, frame_t, sample_t = 0, 0, nil, os.clock()
local peak_used, peak_over = nil, nil

local function to_mib(v) return v and string.format("%.0f", v / MIB) or "?" end

-- Frame rate is counted from script callbacks, so generated frames are not included.
local function record(now)
    if frame_t then worst = math.max(worst, now - frame_t) end
    frame_t = now
    frames = frames + 1
    local span = now - sample_t
    if span < HISTORY_SECONDS then return end
    local total, used = num(RENDERER, "get_VramSize64"), num(RENDERER, "get_UsedVramSize64")
    local over = (total and used) and used - total or nil
    if used then peak_used = math.max(peak_used or used, used) end
    if over then peak_over = math.max(peak_over or over, over) end
    local free, shadow, roots
    if cfg.extra_counters then
        free = extra_value(GRAPHICS, "get_AvailableVramSize")
        shadow = extra_value(LIGHT, "get_UsedShadowMapSize")
        roots = extra_value(VM, "get_GlobalRootCount")
    end
    history[#history + 1] = table.concat({
        string.format("%.0f", now - started),
        string.format("%.1f", frames / span),
        string.format("%.0f", worst * 1000),
        to_mib(used), to_mib(over),
        to_mib(num(SM, "get_UsedVRAMSize")), to_mib(num(SM, "get_UsableVRAMSize")),
        to_mib(num(SRM, "get_UsedMeshStreamingSize")),
        tostring(num(SM, "get_UsedTextureCount")),
        tostring(num(SM, "get_VramBudgetLimitResolution")),
        (cfg.enabled and "E" or "-") .. (cfg.auto_budget and "A" or "-") .. (cfg.mesh_test and "M" or "-")
            .. (cfg.mesh_overcommit and "O" or "-") .. (cfg.meshlet_overcommit and "L" or "-")
            .. (cfg.release_textures and "R" or "-"),
        to_mib(free), to_mib(shadow), tostring(roots or "?"),
    }, ", ")
    if #history > HISTORY_ROWS then table.remove(history, 1) end
    frames, worst, sample_t = 0, 0, now
end

local report_msg = ""
local function save_report()
    read_diag()
    local lines = {
        "Onimusha texture budget fix " .. VERSION,
        os.date("%Y-%m-%d %H:%M:%S"),
        "tdb: " .. tostring(select(2, pcall(function() return sdk.get_tdb_version() end))),
        "settings: enabled=" .. tostring(cfg.enabled) .. " floor_mb=" .. cfg.floor_mb .. " exact=" .. tostring(cfg.exact)
            .. " res_fix=" .. tostring(cfg.res_fix) .. " res_max=" .. cfg.res_max
            .. " mesh_test=" .. tostring(cfg.mesh_test) .. " mesh_floor_mb=" .. cfg.mesh_floor_mb
            .. " mesh_overcommit=" .. tostring(cfg.mesh_overcommit)
            .. " meshlet_overcommit=" .. tostring(cfg.meshlet_overcommit),
        "automatic budget: " .. tostring(cfg.auto_budget) .. " auto_over_mb=" .. cfg.auto_over_mb
            .. "; " .. budget.status .. "; write calls=" .. budget.writes,
        "game's own texture budget (MiB): " .. to_mib(budget.game),
        "release unused textures: " .. tostring(cfg.release_textures) .. "; " .. texture_release.status
            .. "; write calls=" .. texture_release.writes .. "; game's value: " .. tostring(texture_release.game),
        "extra counters: " .. tostring(cfg.extra_counters),
        "game's own resolution limit: " .. tostring(res_game),
        "game's mesh budget: " .. tostring(mesh_budget.game),
        "game's mesh overcommit: " .. tostring(mesh_overcommit.game),
        "game's meshlet overcommit: " .. tostring(meshlet_overcommit.game),
        "mesh budget: " .. mesh_budget.status .. "; write calls=" .. mesh_budget.writes,
        "mesh overcommit: " .. mesh_overcommit.status .. "; write calls=" .. mesh_overcommit.writes,
        "meshlet overcommit: " .. meshlet_overcommit.status .. "; write calls=" .. meshlet_overcommit.writes,
        "",
    }
    for _, r in ipairs(diag_rows) do
        local n = r[3]
        local extra = (type(n) == "number" and n >= 1000000) and string.format("  (%.0f MiB)", n / MIB) or ""
        lines[#lines + 1] = r[1] .. "  " .. r[2] .. " = " .. (n == nil and "n/a" or tostring(n)) .. extra
    end
    local total, used = num(RENDERER, "get_VramSize64"), num(RENDERER, "get_UsedVramSize64")
    lines[#lines + 1] = ""
    lines[#lines + 1] = "use above VRAM now (MiB): " .. to_mib((total and used) and used - total or nil)
    lines[#lines + 1] = "peak renderer use (MiB): " .. to_mib(peak_used)
    lines[#lines + 1] = "peak use above VRAM (MiB): " .. to_mib(peak_over)
    lines[#lines + 1] = string.format("script running for %.0f s", os.clock() - started)
    lines[#lines + 1] = ""
    lines[#lines + 1] = "history, one row per " .. HISTORY_SECONDS .. " s, sizes in MiB"
    lines[#lines + 1] = "flags: E enabled, A automatic budget, M mesh budget test, O mesh overcommit, L meshlet overcommit, R release unused textures"
    lines[#lines + 1] = "seconds, fps, worst_frame_ms, renderer_use, above_vram, texture_use, texture_budget, mesh_use, textures, res_limit, flags, game_available_vram, shadow_use, vm_global_roots"
    for _, row in ipairs(history) do lines[#lines + 1] = row end
    local f = io.open(REPORT, "w")
    if f then
        f:write(table.concat(lines, "\n") .. "\n")
        f:close()
        report_msg = "Saved reframework/data/" .. REPORT .. " (" .. os.date("%H:%M:%S") .. ")"
        local stage = "textures-only"
        if cfg.enabled and cfg.mesh_test then stage = cfg.mesh_overcommit and "mesh-overcommit" or "mesh-budget"
        elseif cfg.enabled and cfg.mesh_overcommit then stage = "mesh-overcommit" end
        if cfg.enabled and cfg.meshlet_overcommit then
            stage = stage == "textures-only" and "meshlet-overcommit" or stage .. "-meshlet-overcommit"
        end
        if cfg.enabled and cfg.auto_budget then stage = stage .. "-auto-budget" end
        if cfg.enabled and cfg.release_textures then stage = stage .. "-texture-release" end
        local stage_file = "OnimushaTextureReport-" .. stage .. ".txt"
        local sf = io.open(stage_file, "w")
        if sf then
            sf:write(table.concat(lines, "\n") .. "\n")
            sf:close()
            report_msg = report_msg .. "\nAlso saved " .. stage_file
        else
            report_msg = report_msg .. "\nCould not save " .. stage_file
        end
    else
        report_msg = "Could not write the report file"
    end
end

local raises, last_raise = 0, ""
local last_t, shown = 0, {}
local capped = false

local function write_budget(cur, want)
    if not call(SM, "set_UsableVRAMSize", want) then return false end
    budget.written = want
    budget.writes = budget.writes + 1
    return true
end

-- Gives the game's own value back after the automatic budget has been in control.
local function release_budget()
    if budget.limit == nil then return end
    local cur = num(SM, "get_UsableVRAMSize")
    if cur and cur == budget.written and budget.game and cur ~= budget.game then
        if not write_budget(cur, budget.game) then return end
    end
    budget.limit, budget.last_t = nil, nil
end

-- Moves the automatic limit one step at a time, depending on how far the renderer is over.
local function auto_limit(now, cur, want)
    local total, used = num(RENDERER, "get_VramSize64"), num(RENDERER, "get_UsedVramSize64")
    if not (total and total > 0 and used) then
        budget.status = "VRAM use unavailable"
        return nil
    end
    local least = math.min(AUTO_MIN_MIB * MIB, want)
    if not budget.limit then budget.limit, budget.last_t = math.max(cur, want), now end
    if now - budget.last_t >= AUTO_SECONDS then
        budget.last_t = now
        local over, allowed = used - total, cfg.auto_over_mb * MIB
        if over > allowed then
            budget.limit = math.max(least, budget.limit - AUTO_STEP_MIB * MIB)
        elseif over < allowed - AUTO_GAP_MIB * MIB then
            budget.limit = math.min(math.max(want, least), budget.limit + AUTO_STEP_MIB * MIB)
        end
    end
    budget.limit = math.max(least, math.min(budget.limit, math.max(want, least)))
    budget.status = string.format("Active, limit %.0f MiB", budget.limit / MIB)
    return budget.limit
end

local function hold_budget(now)
    local cur = num(SM, "get_UsableVRAMSize")
    if not cur then return end
    if cur ~= budget.written then budget.game, budget.written = cur, nil end
    local want = math.floor(cfg.floor_mb) * MIB
    -- Safety: keep a reserve free on cards with little VRAM. The game's own value always wins.
    local total = num(RENDERER, "get_VramSize64")
    capped = false
    if total and total > 0 then
        local cap = total - RESERVE_MIB * MIB
        if want > cap then want = math.max(cap, cur); capped = true end
    end
    local exact = cfg.exact
    if cfg.auto_budget then
        -- The most the automatic limit allows: the configured minimum (after the reserve), or the
        -- game's own budget when that is higher, so nothing is lowered while there is room.
        local ceiling = math.floor(cfg.floor_mb) * MIB
        if total and total > 0 then ceiling = math.min(ceiling, math.max(total - RESERVE_MIB * MIB, AUTO_MIN_MIB * MIB)) end
        if budget.game and budget.game > ceiling then ceiling = budget.game end
        local limit = auto_limit(now, cur, ceiling)
        if limit then want, exact = limit, true end
    else
        release_budget()
        budget.status = "Off"
        cur = num(SM, "get_UsableVRAMSize") or cur
    end
    if (exact and cur ~= want) or cur < want then
        if write_budget(cur, want) and cur < want then
            raises = raises + 1
            last_raise = string.format("%s: %.0f -> %.0f MiB", os.date("%H:%M:%S"), cur / MIB, want / MIB)
        end
    end
end

-- Keeps the limit at min(game's value, maximum); gives the game's value back when switched off.
local function hold_resolution()
    local rv = num(SM, "get_VramBudgetLimitResolution")
    if not rv then return nil end
    if rv ~= res_written then res_game, res_written = rv, nil end
    local want = res_game
    if cfg.enabled and cfg.res_fix then want = math.min(res_game, cfg.res_max) end
    if rv ~= want and call(SM, "set_VramBudgetLimitResolution", want) then
        res_written = (want ~= res_game) and want or nil
        res_applied = res_applied + 1
        return want
    end
    return rv
end

re.on_frame(function()
    local now = os.clock()
    if cfg.enabled then hold_budget(now) else release_budget(); budget.status = "Off" end
    local res = hold_resolution()
    hold_mesh(cfg.enabled)
    record(now)

    if now - last_t < 1.0 then return end
    last_t = now
    shown = {
        usable = num(SM, "get_UsableVRAMSize"),
        used = num(SM, "get_UsedVRAMSize"),
        tex = num(SM, "get_UsedTextureCount"),
        total = num(RENDERER, "get_VramSize64"),
        total_used = num(RENDERER, "get_UsedVramSize64"),
        res = res,
        mesh_budget = num(SRM, "get_MeshStreamingBudgetSize"),
        mesh_used = num(SRM, "get_UsedMeshStreamingSize"),
        mesh_overcommit = scalar(SRM, "get_AllowOverCommitMesh"),
        meshlet_overcommit = scalar(SRM, "get_AllowOverCommitMeshlet"),
    }
end)

-- REFramework invokes this before replacing the Lua state on a script reset.
if re.on_script_reset then re.on_script_reset(function() release_budget(); hold_mesh(false) end) end

local function mib(v) return v and string.format("%.0f MiB", v / MIB) or "?" end

re.on_draw_ui(function()
    if imgui.tree_node("Texture budget fix") then
        imgui.text("Version " .. VERSION)
        local ch, v = imgui.checkbox("Enabled", cfg.enabled)
        if ch then cfg.enabled = v; save() end
        imgui.separator()

        if imgui.tree_node("NPC models and geometry") then
            imgui.text("Model and geometry streaming options.")
            local cm, mt = imgui.checkbox("Test mesh budget", cfg.mesh_test)
            if cm then cfg.mesh_test = mt; save() end
            imgui.text("Minimum mesh budget (MiB)")
            local cb, mb = imgui.slider_int("##meshfloor", cfg.mesh_floor_mb, 128, 1024)
            if cb then cfg.mesh_floor_mb = mb; save() end
            imgui.text("Off by default. Start at 256. A higher game budget is left alone.")
            local co, mo = imgui.checkbox("Allow mesh overcommit (NPC models)", cfg.mesh_overcommit)
            if co then cfg.mesh_overcommit = mo; save() end
            imgui.text("Fixed NPC models on a 4 GB card.")
            local cl, ml = imgui.checkbox("Allow meshlet overcommit (pagoda, world geometry)", cfg.meshlet_overcommit)
            if cl then cfg.meshlet_overcommit = ml; save() end
            imgui.text("Fixed pagoda floors and world geometry on a 4 GB card.")
            imgui.text("Both work without Test mesh budget.")
            imgui.text("May cause stutter or crashes on low VRAM. Switch off if needed.")
            imgui.text("Mesh budget:  " .. mib(shown.mesh_budget))
            imgui.text("Meshes use:  " .. mib(shown.mesh_used))
            imgui.text("Mesh overcommit:  " .. tostring(shown.mesh_overcommit))
            imgui.text("Meshlet overcommit:  " .. tostring(shown.meshlet_overcommit))
            imgui.text("Budget test:  " .. mesh_budget.status)
            imgui.text("Overcommit test:  " .. mesh_overcommit.status)
            imgui.text("Meshlet test:  " .. meshlet_overcommit.status)
            imgui.tree_pop()
        end
        imgui.separator()

        local c4, rf = imgui.checkbox("Fix blurry textures (limit)", cfg.res_fix)
        if c4 then cfg.res_fix = rf; save() end
        imgui.text("Highest resolution limit allowed")
        local c5, rm = imgui.slider_int("##res", cfg.res_max, 0, 8)
        if c5 then cfg.res_max = rm; save() end
        imgui.text("Lower is sharper. Default 3.")
        imgui.separator()

        imgui.text("Minimum texture budget (MiB)")
        local c2, nv = imgui.slider_int("##floor", cfg.floor_mb, 64, 8192)
        if c2 then cfg.floor_mb = nv; save() end
        local c3, ev = imgui.checkbox("Set exactly (can lower)", cfg.exact)
        if c3 then cfg.exact = ev; save() end
        imgui.text("Testing only. Leave off.")
        imgui.separator()

        local ca, av = imgui.checkbox("Automatic texture budget", cfg.auto_budget)
        if ca then cfg.auto_budget = av; save() end
        imgui.text("Reduces FPS dips when VRAM is full. Textures may get less sharp.")
        imgui.text("Allowed use above your VRAM (MiB)")
        local cv, ov = imgui.slider_int("##autoover", cfg.auto_over_mb, 0, 2048)
        if cv then cfg.auto_over_mb = ov; save() end
        imgui.text("Lower frees more memory. Default 600.")
        imgui.text("Automatic budget:  " .. budget.status)
        imgui.separator()

        local ct, tv = imgui.checkbox("Release unused textures", cfg.release_textures)
        if ct then cfg.release_textures = tv; save() end
        imgui.text("Turns on a release setting the game leaves off. Stops FPS falling over time.")
        imgui.text("Release:  " .. texture_release.status)
        local ce, ev2 = imgui.checkbox("Record extra counters (experimental)", cfg.extra_counters)
        if ce then cfg.extra_counters = ev2; save() end
        imgui.text("More data in reports. Untick if the game closes.")
        imgui.separator()

        imgui.text("Resolution limit now:  " .. tostring(shown.res))
        imgui.text("Game's own limit:  " .. tostring(res_game))
        imgui.text("Budget now:  " .. mib(shown.usable))
        imgui.text("Textures use:  " .. mib(shown.used))
        imgui.text("Textures loaded:  " .. tostring(shown.tex))
        imgui.text("Renderer VRAM:  " .. mib(shown.total))
        imgui.text("Renderer uses:  " .. mib(shown.total_used))
        if capped then imgui.text("Budget limited by your VRAM") end
        imgui.text("Budget raised:  " .. raises .. " times")
        imgui.text("Limit lowered:  " .. res_applied .. " times")
        if last_raise ~= "" then imgui.text("Last:  " .. last_raise) end

        imgui.separator()
        if imgui.button("Save report") then save_report() end
        if report_msg ~= "" then imgui.text(report_msg) end

        if imgui.tree_node("Diagnostics (read-only)") then
            if imgui.button("Refresh") then read_diag() end
            for _, r in ipairs(diag_rows) do imgui.text(r[1] .. "  " .. r[2] .. " = " .. (r[3] == nil and "n/a" or tostring(r[3]))) end
            imgui.tree_pop()
        end
        imgui.tree_pop()
    end
end)
