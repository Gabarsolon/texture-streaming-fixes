-- Onimusha: Way of the Sword - texture budget fix 0.3.0-test.2
--
-- Two settings of the game's texture streamer (via.render.StreamingManager) are held:
--
--  * VramBudgetLimitResolution, a limit on texture resolution. The game raises it when it
--    runs short of VRAM (3, 4 and 5 were seen; 5 came with blurry textures on a spoofed
--    4 GB card). The script does not let it go above your maximum (default 3).
--  * UsableVRAMSize, the texture budget. It is raised to your minimum when the game's own
--    value is lower. This alone did not fix the blur on low-VRAM cards.
--
-- Optional model controls: raise the mesh budget, allow mesh overcommit, or
-- independently allow meshlet overcommit. All are off by default.
-- Only values still owned by this script are restored when the experiment stops.
--
-- Panel: REFramework menu (Insert) -> "Texture budget fix".
-- Settings: reframework/data/OnimushaTextureFix.json
-- Report:   reframework/data/OnimushaTextureReport.txt

local VERSION = "0.3.0-test.2"
local CONFIG = "OnimushaTextureFix.json"
local REPORT = "OnimushaTextureReport.txt"
local MIB = 1048576
local RESERVE_MIB = 1536 -- never push the budget closer than this to the VRAM the renderer reports

local SM = "via.render.StreamingManager"
local SRM = "via.render.StreamingResourceManager"
local RENDERER = "via.render.Renderer"

local cfg = {
    enabled = true, floor_mb = 2048, exact = false, res_fix = true, res_max = 3,
    mesh_test = false, mesh_floor_mb = 256, mesh_overcommit = false,
    meshlet_overcommit = false,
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

local function mesh_call(method, ...)
    local c = resolve(SRM)
    if not (c.td and c.inst) then return false, "Mesh manager unavailable" end
    local ok, md = pcall(function() return c.td:get_method(method) end)
    if not ok or not md then return false, method .. " unavailable" end
    return call(SRM, method, ...)
end

-- Track the last game value separately, so stopping the test does not leave a raised
-- mesh budget or overcommit behind. New game writes take ownership back from us.
local function hold_mesh_property(state, property, active, request)
    if not active and state.written == nil then state.status = "Off"; return end
    local ok, cur = mesh_call("get_" .. property)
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
        local applied, err = mesh_call("set_" .. property, want)
        if not applied then state.status = tostring(err); return end
        state.written = (want ~= state.game) and want or nil
        state.writes = state.writes + 1
    end
    state.status = active and "Active" or "Restored"
end

local function hold_mesh(enabled)
    hold_mesh_property(mesh_budget, "MeshStreamingBudgetSize", enabled and cfg.mesh_test, cfg.mesh_floor_mb * MIB)
    hold_mesh_property(mesh_overcommit, "AllowOverCommitMesh", enabled and cfg.mesh_test and cfg.mesh_overcommit, true)
    hold_mesh_property(meshlet_overcommit, "AllowOverCommitMeshlet", enabled and cfg.meshlet_overcommit, true)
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
}

local diag_rows = {}
local function read_diag()
    diag_rows = {}
    for _, e in ipairs(diag_list) do
        local v = scalar(e[1], e[2])
        diag_rows[#diag_rows + 1] = { e[1]:gsub("^via%.render%.", ""), e[2], v }
    end
end

local res_game, res_written, res_applied = nil, nil, 0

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
    local f = io.open(REPORT, "w")
    if f then
        f:write(table.concat(lines, "\n") .. "\n")
        f:close()
        report_msg = "Saved reframework/data/" .. REPORT .. " (" .. os.date("%H:%M:%S") .. ")"
        local stage = "textures-only"
        if cfg.enabled and cfg.mesh_test then stage = cfg.mesh_overcommit and "mesh-overcommit" or "mesh-budget" end
        if cfg.enabled and cfg.meshlet_overcommit then
            stage = stage == "textures-only" and "meshlet-overcommit" or stage .. "-meshlet-overcommit"
        end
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

local function hold_budget()
    local cur = num(SM, "get_UsableVRAMSize")
    if not cur then return end
    local want = math.floor(cfg.floor_mb) * MIB
    -- Safety: keep a reserve free on cards with little VRAM. The game's own value always wins.
    local total = num(RENDERER, "get_VramSize64")
    capped = false
    if total and total > 0 then
        local cap = total - RESERVE_MIB * MIB
        if want > cap then want = math.max(cap, cur); capped = true end
    end
    if (cfg.exact and cur ~= want) or cur < want then
        if call(SM, "set_UsableVRAMSize", want) then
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
    if cfg.enabled then hold_budget() end
    local res = hold_resolution()
    hold_mesh(cfg.enabled)

    local now = os.clock()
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
if re.on_script_reset then re.on_script_reset(function() hold_mesh(false) end) end

local function mib(v) return v and string.format("%.0f MiB", v / MIB) or "?" end

re.on_draw_ui(function()
    if imgui.tree_node("Texture budget fix") then
        imgui.text("Version " .. VERSION .. " - experimental test build")
        local ch, v = imgui.checkbox("Enabled", cfg.enabled)
        if ch then cfg.enabled = v; save() end
        imgui.separator()

        if imgui.tree_node("Experimental NPC/model test") then
            imgui.text("Optional model controls. Keep off unless testing a model problem.")
            local cm, mt = imgui.checkbox("Test mesh budget", cfg.mesh_test)
            if cm then cfg.mesh_test = mt; save() end
            imgui.text("Minimum mesh budget (MiB)")
            local cb, mb = imgui.slider_int("##meshfloor", cfg.mesh_floor_mb, 128, 1024)
            if cb then cfg.mesh_floor_mb = mb; save() end
            imgui.text("Start at 256. A higher game budget is left alone.")
            local co, mo = imgui.checkbox("Allow mesh overcommit (experimental)", cfg.mesh_overcommit)
            if co then cfg.mesh_overcommit = mo; save() end
            imgui.text("Overcommit applies only while Test mesh budget is on.")
            local cl, ml = imgui.checkbox("Allow meshlet overcommit (pagoda test)", cfg.meshlet_overcommit)
            if cl then cfg.meshlet_overcommit = ml; save() end
            imgui.text("Independent of Test mesh budget and mesh overcommit.")
            imgui.text("Fixed pagoda geometry in a separate test with simulated 4 GB.")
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
