"""Offline behavior checks for the real Lua script; requires lupa (Lua 5.4).

These mocks do not validate native memory access, gameplay, or VRAM stability.
Run: python -m unittest discover -s onimusha/tests -v
"""
from pathlib import Path
import unittest

from lupa.lua54 import LuaRuntime

SCRIPT = Path(__file__).resolve().parents[1] / 'reframework/autorun/onimusha_texture_fix.lua'
MIB = 1048576
SM = 'via.render.StreamingManager'
SRM = 'via.render.StreamingResourceManager'

MOCK = r'''
mock_clock = 0
os.clock = function() return mock_clock end
state = {
    ['via.render.StreamingManager'] = {
        UsableVRAMSize=100*1048576, UsedVRAMSize=80*1048576,
        VramBudgetLimitResolution=5, UsedTextureCount=697,
        StreamingBufferMarginSize=16*1048576, RegisteredStreamingTextureCount=2000,
        ExpirationEnable=false,
    },
    ['via.render.StreamingResourceManager'] = {
        MeshStreamingBudgetSize=128*1048576, UsedMeshStreamingSize=64*1048576,
        AllowOverCommitMesh=false, AllowOverCommitMeshlet=false, MeshStreamingAwareVRAMGuard=true,
        VRAMGuardSize=256*1048576, LoadingMeshCount=2, LoadedMeshVRAMSize=64*1048576,
        LoadFailedMeshCount=0,
    },
    ['via.render.Renderer'] = { VramSize64=3283*1048576, UsedVramSize64=3700*1048576 },
    ['via.render.LightRenderer'] = { UsedShadowMapSize=200*1048576 },
    ['via.clr.VM'] = { GlobalRootCount=5000 },
}
extra_reads = 0
missing_methods = {}
failed_calls = {}
missing_singletons = {}
writes = {}
files = {}
ui_changes = {}
ui_buttons = {}
ui_text = {}
json = {
    load_file=function() return initial_config end,
    dump_file=function(_, value) saved_config=value end,
}
sdk = {
    find_type_definition=function(name)
        assert(not name:find('RenderConfig'), 'RenderConfig must not be accessed')
        return {name=name, get_method=function(_, method)
            if missing_methods[method] then return nil end
            local property = method:sub(5)
            if state[name] and state[name][property] ~= nil then
                return { call=function() extra_reads=extra_reads+1; return state[name][property] end }
            end
            return nil
        end}
    end,
    get_managed_singleton=function(name)
        assert(name=='app.GraphicsManager')
        return { call=function(_, method)
            extra_reads=extra_reads+1
            if method=='get_AvailableVramSize' then return 3000*1048576 end
            error('mock: no '..method)
        end }
    end,
    get_native_singleton=function(name)
        if missing_singletons[name] then return nil end
        return name
    end,
    call_native_func=function(inst, td, method, value)
        assert(inst==td.name)
        if missing_methods[method] or failed_calls[method] then error('mock API failure: '..method) end
        local property=method:sub(5)
        if method:sub(1,4)=='get_' then return state[inst][property] end
        assert(method:sub(1,4)=='set_', method)
        state[inst][property]=value
        writes[#writes+1]={owner=inst, method=method, value=value}
    end,
    get_tdb_version=function() return 82 end,
}
re = {
    on_frame=function(fn) frame=fn end,
    on_draw_ui=function(fn) draw_ui=fn end,
    on_script_reset=function(fn) reset=fn end,
}
local function control(label, current)
    if ui_changes[label]~=nil then
        local value=ui_changes[label]
        ui_changes[label]=nil
        return true,value
    end
    return false,current
end
imgui = {
    tree_node=function() return true end, tree_pop=function() end,
    separator=function() end, checkbox=control, slider_int=control,
    text=function(value) ui_text[#ui_text+1]=value end,
    button=function(label)
        local value=ui_buttons[label] or false
        ui_buttons[label]=nil
        return value
    end,
}
io.open=function(path, mode)
    assert(mode=='w')
    if fail_report then return nil end
    files[path]=''
    return {
        write=function(_, value) files[path]=files[path]..value end,
        close=function() end,
    }
end
'''


class ScriptTests(unittest.TestCase):
    def start_defaults(self, **config):
        return self.start_raw(**config)

    def start(self, **config):
        # Most tests start from everything off; test_shipped_defaults checks the real defaults.
        base = dict(mesh_overcommit=False, meshlet_overcommit=False, release_textures=False, auto_budget=False)
        base.update(config)
        return self.start_raw(**base)

    def start_raw(self, **config):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.g = self.lua.globals()
        self.g.initial_config = self.lua.table_from(config)
        self.lua.execute(MOCK)
        self.lua.execute(SCRIPT.read_text(encoding='utf-8'))
        return self.g.state[SRM]

    def frame(self):
        self.g.mock_clock += 1.1
        self.g.frame()

    def change(self, **options):
        for key, value in options.items():
            self.g.ui_changes[key] = value
        self.g.draw_ui()

    def report(self):
        self.g.ui_buttons['Save report'] = True
        self.g.draw_ui()
        return self.g.files['OnimushaTextureReport.txt']

    def mesh_writes(self):
        return [v for v in self.g.writes.values() if v['owner'] == SRM]

    def test_default_preserves_texture_fix_without_mesh_writes(self):
        self.start()
        self.frame()
        self.assertEqual(self.g.state[SM]['UsableVRAMSize'], 1747 * MIB)
        self.assertEqual(self.g.state[SM]['VramBudgetLimitResolution'], 3)
        self.assertEqual(self.mesh_writes(), [])
        self.g.reset()
        self.assertEqual(self.mesh_writes(), [])

    def test_old_settings_migrate_with_mesh_options_off(self):
        self.start(enabled=True, floor_mb=1500, res_fix=True, res_max=3, exact=False)
        self.frame()
        self.assertEqual(self.g.state[SM]['UsableVRAMSize'], 1500 * MIB)
        self.assertEqual(self.mesh_writes(), [])
        self.assertIn('mesh_test=false mesh_floor_mb=256 mesh_overcommit=false', self.report())
        self.assertIn('meshlet_overcommit=false', self.report())

    def test_meshlet_works_without_mesh_budget_or_mesh_overcommit(self):
        mesh = self.start()
        self.change(**{'Allow meshlet overcommit (pagoda, world geometry)': True})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)
        self.assertFalse(mesh['AllowOverCommitMesh'])
        self.assertTrue(mesh['AllowOverCommitMeshlet'])
        self.assertTrue(self.g.saved_config['meshlet_overcommit'])
        self.assertEqual([v['method'] for v in self.mesh_writes()], ['set_AllowOverCommitMeshlet'])
        self.change(**{'Allow meshlet overcommit (pagoda, world geometry)': False})
        self.frame()
        self.assertFalse(mesh['AllowOverCommitMeshlet'])

    def test_meshlet_restores_on_global_disable_and_reset(self):
        for action in ('disable', 'reset'):
            with self.subTest(action=action):
                mesh = self.start(meshlet_overcommit=True)
                self.frame()
                self.assertTrue(mesh['AllowOverCommitMeshlet'])
                if action == 'disable':
                    self.change(**{'Enabled': False})
                    self.frame()
                else:
                    self.g.reset()
                self.assertFalse(mesh['AllowOverCommitMeshlet'])

    def test_meshlet_preserves_existing_true_and_game_updates(self):
        mesh = self.start(meshlet_overcommit=True)
        mesh['AllowOverCommitMeshlet'] = True
        self.frame()
        self.g.reset()
        self.assertTrue(mesh['AllowOverCommitMeshlet'])
        self.assertEqual(self.mesh_writes(), [])
        mesh['AllowOverCommitMeshlet'] = False
        self.frame()
        self.assertTrue(mesh['AllowOverCommitMeshlet'])
        self.g.reset()
        self.assertFalse(mesh['AllowOverCommitMeshlet'])

    def test_meshlet_missing_api_wrong_type_and_failed_restore(self):
        for method in ('get_AllowOverCommitMeshlet', 'set_AllowOverCommitMeshlet'):
            with self.subTest(method=method):
                self.start(meshlet_overcommit=True)
                self.g.missing_methods[method] = True
                self.frame()
                self.assertEqual(self.mesh_writes(), [])
                self.assertIn(method + ' unavailable', self.report())
        mesh = self.start(meshlet_overcommit=True)
        mesh['AllowOverCommitMeshlet'] = 1
        self.frame()
        self.assertEqual(self.mesh_writes(), [])
        self.assertIn('Unexpected value type', self.report())
        mesh['AllowOverCommitMeshlet'] = False
        self.frame()
        self.g.failed_calls['set_AllowOverCommitMeshlet'] = True
        self.change(**{'Allow meshlet overcommit (pagoda, world geometry)': False})
        self.frame()
        self.assertTrue(mesh['AllowOverCommitMeshlet'])
        self.g.failed_calls['set_AllowOverCommitMeshlet'] = False
        self.frame()
        self.assertFalse(mesh['AllowOverCommitMeshlet'])

    def test_meshlet_reports_preserve_other_stages(self):
        self.start()
        self.frame()
        baseline = self.report()
        self.assertIn('get_AllowOverCommitMeshlet = false', baseline)
        self.change(**{'Allow meshlet overcommit (pagoda, world geometry)': True})
        self.frame()
        meshlet = self.report()
        self.assertIn('get_AllowOverCommitMeshlet = true', meshlet)
        self.assertIn("game's meshlet overcommit: false", meshlet)
        self.assertIn('meshlet overcommit: Active; write calls=1', meshlet)
        self.change(**{'Test mesh budget': True, 'Allow mesh overcommit (NPC models)': True})
        self.frame()
        combined = self.report()
        self.assertEqual(self.g.files['OnimushaTextureReport-textures-only.txt'], baseline)
        self.assertEqual(self.g.files['OnimushaTextureReport-meshlet-overcommit.txt'], meshlet)
        self.assertEqual(self.g.files['OnimushaTextureReport-mesh-overcommit-meshlet-overcommit.txt'], combined)

    def test_budget_toggle_and_lowering_slider_restore_original(self):
        mesh = self.start()
        self.change(**{'Test mesh budget': True})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 256 * MIB)
        self.assertFalse(mesh['AllowOverCommitMesh'])
        self.change(**{'##meshfloor': 128})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)
        self.change(**{'##meshfloor': 512})
        self.frame()
        self.change(**{'Test mesh budget': False})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)

    def test_higher_game_budget_is_never_lowered(self):
        mesh = self.start(mesh_test=True)
        mesh['MeshStreamingBudgetSize'] = 768 * MIB
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 768 * MIB)
        self.assertEqual(self.mesh_writes(), [])

    def test_negative_game_budget_is_left_unchanged(self):
        mesh = self.start(mesh_test=True)
        mesh['MeshStreamingBudgetSize'] = -1
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], -1)
        self.assertEqual(self.mesh_writes(), [])
        self.assertIn('Negative game mesh budget; left unchanged', self.report())

    def test_game_updates_are_remembered_for_restoration(self):
        mesh = self.start(mesh_test=True)
        self.frame()
        mesh['MeshStreamingBudgetSize'] = 192 * MIB
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 256 * MIB)
        self.change(**{'Test mesh budget': False})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 192 * MIB)

    def test_game_update_before_disable_is_not_overwritten(self):
        mesh = self.start(mesh_test=True)
        self.frame()
        mesh['MeshStreamingBudgetSize'] = 384 * MIB
        self.change(**{'Test mesh budget': False})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 384 * MIB)

    def test_overcommit_works_without_budget_test_and_restores_false(self):
        mesh = self.start(mesh_overcommit=True)
        self.frame()
        self.assertTrue(mesh['AllowOverCommitMesh'])
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)
        self.change(**{'Allow mesh overcommit (NPC models)': False})
        self.frame()
        self.assertFalse(mesh['AllowOverCommitMesh'])
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)

    def test_overcommit_already_true_is_left_true(self):
        mesh = self.start(mesh_test=True, mesh_overcommit=True)
        mesh['AllowOverCommitMesh'] = True
        self.frame()
        self.change(**{'Test mesh budget': False})
        self.frame()
        self.assertTrue(mesh['AllowOverCommitMesh'])
        self.assertFalse(any(v['method'] == 'set_AllowOverCommitMesh' for v in self.mesh_writes()))

    def test_global_disable_restores_both_mesh_options(self):
        mesh = self.start(mesh_test=True, mesh_overcommit=True)
        self.frame()
        self.change(**{'Enabled': False})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)
        self.assertFalse(mesh['AllowOverCommitMesh'])

    def test_script_reset_restores_both_mesh_options(self):
        mesh = self.start(mesh_test=True, mesh_overcommit=True)
        self.frame()
        self.g.reset()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)
        self.assertFalse(mesh['AllowOverCommitMesh'])

    def test_missing_apis_and_wrong_types_do_not_write(self):
        for method in ('get_MeshStreamingBudgetSize', 'set_MeshStreamingBudgetSize'):
            with self.subTest(method=method):
                mesh = self.start(mesh_test=True)
                self.g.missing_methods[method] = True
                self.frame()
                self.assertEqual(self.mesh_writes(), [])
                self.assertIn(method + ' unavailable', self.report())
        mesh = self.start(mesh_test=True)
        mesh['MeshStreamingBudgetSize'] = 'bad'
        self.frame()
        self.assertEqual(self.mesh_writes(), [])
        self.assertIn('Unexpected value type', self.report())

    def test_missing_singleton_and_failed_calls_are_recoverable(self):
        mesh = self.start(mesh_test=True)
        self.g.missing_singletons[SRM] = True
        self.frame()
        self.assertEqual(self.mesh_writes(), [])
        self.assertIn('Mesh manager unavailable', self.report())
        self.g.missing_singletons[SRM] = False
        self.g.failed_calls['get_MeshStreamingBudgetSize'] = True
        self.frame()
        self.assertEqual(self.mesh_writes(), [])
        self.g.failed_calls['get_MeshStreamingBudgetSize'] = False
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 256 * MIB)

    def test_failed_restore_is_retried(self):
        mesh = self.start(mesh_test=True, mesh_overcommit=True)
        self.frame()
        self.g.failed_calls['set_MeshStreamingBudgetSize'] = True
        self.change(**{'Test mesh budget': False})
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 256 * MIB)
        self.assertTrue(mesh['AllowOverCommitMesh'])  # independent of the budget test
        self.g.failed_calls['set_MeshStreamingBudgetSize'] = False
        self.frame()
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)

    def test_reports_keep_each_stage_and_boolean_false(self):
        self.start()
        self.frame()
        baseline = self.report()
        self.assertIn('get_AllowOverCommitMesh = false', baseline)
        self.assertIn('get_LoadFailedMeshCount = 0', baseline)
        self.change(**{'Test mesh budget': True})
        self.frame()
        budget = self.report()
        self.change(**{'Allow mesh overcommit (NPC models)': True})
        self.frame()
        overcommit = self.report()
        self.assertEqual(self.g.files['OnimushaTextureReport-textures-only.txt'], baseline)
        self.assertEqual(self.g.files['OnimushaTextureReport-mesh-budget.txt'], budget)
        self.assertEqual(self.g.files['OnimushaTextureReport-mesh-overcommit.txt'], overcommit)
        self.assertIn('get_AllowOverCommitMesh = true', overcommit)
        self.assertNotEqual(baseline, budget)

    def test_config_bounds_and_save(self):
        for value, expected in ((-100, 128), (99999, 1024), ('bad', 256)):
            with self.subTest(value=value):
                self.start(mesh_floor_mb=value)
                self.change(**{'Test mesh budget': True})
                self.assertEqual(self.g.saved_config['mesh_floor_mb'], expected)

    def test_report_write_failure_does_not_break_ui(self):
        self.start()
        self.g.fail_report = True
        self.report()
        self.assertIn('Could not write the report file', list(self.g.ui_text.values()))

    def run_seconds(self, seconds):
        for _ in range(seconds):
            self.g.mock_clock += 1
            self.g.frame()

    def budget(self):
        return self.g.state[SM]['UsableVRAMSize'] / MIB

    def vram(self, used):
        renderer = self.g.state['via.render.Renderer']
        renderer['VramSize64'], renderer['UsedVramSize64'] = 3368 * MIB, used * MIB

    def test_auto_budget_off_by_default(self):
        self.start(floor_mb=1500)
        self.vram(4600)
        self.run_seconds(60)
        self.assertEqual(self.budget(), 1500)

    def test_auto_budget_steps_down_to_minimum_and_back(self):
        self.start(floor_mb=1500, auto_budget=True)
        self.vram(4600)
        self.run_seconds(1)
        self.assertEqual(self.budget(), 1500)
        self.run_seconds(5)
        self.assertEqual(self.budget(), 1372)
        self.run_seconds(100)
        self.assertEqual(self.budget(), 768)
        self.vram(3368 + 500)  # inside the gap: hold
        self.run_seconds(30)
        self.assertEqual(self.budget(), 768)
        self.vram(3500)
        self.run_seconds(100)
        self.assertEqual(self.budget(), 1500)

    def test_auto_budget_restores_game_value(self):
        for action in ('disable', 'reset'):
            with self.subTest(action=action):
                self.start(floor_mb=1500, auto_budget=True)
                self.vram(4600)
                self.run_seconds(20)
                if action == 'disable':
                    self.change(**{'Enabled': False})
                    self.run_seconds(1)
                else:
                    self.g.reset()
                self.assertEqual(self.budget(), 100)

    def test_auto_budget_switched_off_returns_to_minimum_setting(self):
        self.start(floor_mb=1500, auto_budget=True)
        self.vram(4600)
        self.run_seconds(40)
        self.change(**{'Automatic texture budget': False})
        self.run_seconds(1)
        self.assertEqual(self.budget(), 1500)

    def test_auto_budget_without_vram_numbers_keeps_normal_behavior(self):
        self.start(floor_mb=1500, auto_budget=True)
        self.g.failed_calls['get_UsedVramSize64'] = True
        self.run_seconds(20)
        self.assertEqual(self.budget(), 1500)
        self.assertIn('VRAM use unavailable', self.report())

    def test_report_has_history_and_peaks(self):
        self.start(floor_mb=1500)
        self.vram(4600)
        self.run_seconds(25)
        text = self.report()
        self.assertIn('peak use above VRAM (MiB): 1232', text)
        self.assertIn("game's own texture budget (MiB): 100", text)
        self.assertIn('10, 1.0, 1000, 4600, 1232, 80, 1500, 64, 697, 3, E-----, ?, ?, ?', text)
        self.assertIn('get_LoadedTextureCount = n/a', text)

    def test_history_is_bounded(self):
        self.start()
        self.run_seconds(2000)
        rows = [line for line in self.report().splitlines() if line.endswith('E-----, ?, ?, ?')]
        self.assertEqual(len(rows), 180)

    def test_texture_release_is_off_by_default_then_restores(self):
        self.start()
        self.frame()
        self.assertFalse(self.g.state[SM]['ExpirationEnable'])
        for action in ('untick', 'disable', 'reset'):
            with self.subTest(action=action):
                self.start(release_textures=True)
                self.frame()
                self.assertTrue(self.g.state[SM]['ExpirationEnable'])
                if action == 'reset':
                    self.g.reset()
                else:
                    label = 'Enabled' if action == 'disable' else 'Release unused textures'
                    self.change(**{label: False})
                    self.frame()
                self.assertFalse(self.g.state[SM]['ExpirationEnable'])

    def test_extra_counters_are_not_read_unless_ticked(self):
        self.start()
        self.run_seconds(25)
        self.report()
        self.assertEqual(self.g.extra_reads, 0)

    def test_extra_counters_in_report_and_history(self):
        self.start(floor_mb=1500, extra_counters=True)
        self.vram(4600)
        self.run_seconds(25)
        text = self.report()
        self.assertIn('E-----, 3000, 200, 5000', text)
        self.assertIn('clr.VM  get_GlobalRootCount = 5000', text.replace('via.', ''))
        self.assertIn('get_AvailableVramSizeAverage = n/a', text)

    def test_report_names_keep_option_runs_apart(self):
        self.start(auto_budget=True, release_textures=True)
        self.frame()
        self.report()
        self.assertIn('OnimushaTextureReport-textures-only-auto-budget-texture-release.txt', list(self.g.files.keys()))

    def test_shipped_defaults(self):
        mesh = self.start_defaults()
        self.frame()
        self.assertTrue(mesh['AllowOverCommitMesh'])
        self.assertTrue(mesh['AllowOverCommitMeshlet'])
        self.assertEqual(mesh['MeshStreamingBudgetSize'], 128 * MIB)
        self.assertTrue(self.g.state[SM]['ExpirationEnable'])
        self.assertEqual(self.g.state[SM]['VramBudgetLimitResolution'], 3)
        self.vram(4600)
        self.run_seconds(60)
        self.assertEqual(self.budget(), 768)  # automatic budget is on and steps down to its minimum
        self.assertEqual(self.g.extra_reads, 0)  # extra counters stay off
        text = self.report()
        self.assertIn('automatic budget: true', text)
        self.assertIn('OnimushaTextureReport-mesh-overcommit-meshlet-overcommit-auto-budget-texture-release.txt', list(self.g.files.keys()))
        self.g.reset()
        self.assertFalse(mesh['AllowOverCommitMesh'])
        self.assertFalse(mesh['AllowOverCommitMeshlet'])
        self.assertFalse(self.g.state[SM]['ExpirationEnable'])
        self.assertEqual(self.budget(), 100)

    def test_auto_budget_keeps_a_higher_game_budget_while_there_is_room(self):
        self.start(auto_budget=True)
        renderer = self.g.state['via.render.Renderer']
        renderer['VramSize64'], renderer['UsedVramSize64'] = 8000 * MIB, 5000 * MIB
        self.g.state[SM]['UsableVRAMSize'] = 3000 * MIB
        self.run_seconds(60)
        self.assertEqual(self.budget(), 3000)
        self.assertEqual([v for v in self.g.writes.values() if v['method'] == 'set_UsableVRAMSize'], [])
        renderer['UsedVramSize64'] = 9000 * MIB
        self.run_seconds(11)
        self.assertEqual(self.budget(), 3000 - 3 * 128)  # checks at 61, 66 and 71 s
        renderer['UsedVramSize64'] = 5000 * MIB
        self.run_seconds(30)
        self.assertEqual(self.budget(), 3000)


if __name__ == '__main__':
    unittest.main()
