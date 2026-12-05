# Onimusha: Way of the Sword texture budget fix

A REFramework script for blurry textures on low-VRAM graphics cards. Status: **0.3.0-test.2, experimental pre-release. A user confirmed sharper textures, correct NPC models and repaired pagoda geometry on an RTX 2050 Laptop 4 GB, game 01.000.001. Testing is still limited.**

The texture fix in 0.2.0 sharpened textures on an 8 GB card made to report 4 GB. A user subsequently confirmed sharper textures on a real 4 GB laptop GPU, but reported ordinary NPCs and some objects still loading incorrectly, including without the script. Optional model controls address those separate streaming restrictions. All model controls start off by default; existing settings are kept on upgrade.

## What causes the blur

Onimusha runs on RE Engine. Its texture streamer (`via.render.StreamingManager`) has a value called `VramBudgetLimitResolution`, a limit on texture resolution. The game raises it when it runs short of VRAM.

With the card reporting 3283 MiB of usable VRAM, as the 4 GB users' numbers indicate, on the Medium preset:

| | Game alone (limit 5) | With 0.2.0 (limit held at 3) |
|---|---|---|
| Textures use | 207 MiB | 659 MiB |
| Textures loaded | 697 | 1755 |
| Whole renderer | 3700 MiB | 4200 MiB |
| Look | blurry | sharper |

The two columns were read at different moments of one test session, so the numbers are not a controlled comparison.

## What the script does

- **Holds the resolution limit** at or below your maximum (default 3). A lower value of the game's own is left alone.
- **Raises the texture budget** (`UsableVRAMSize`) to your minimum (default 2048 MiB) when the game's own is lower. On its own this did **not** fix the blur.

It changes nothing on disk except its own settings and report files.

## The price

Sharper textures need more VRAM. In the test the renderer used about 900 MiB more than the card was said to have. The test card really had 8 GB, so nothing happened. **A real 4 GB card may stutter or crash.** If it does, raise the maximum to 4, or untick the fix, and please report it. Lowering other graphics settings or the render resolution should free VRAM; that is not tested.

## Install

1. Install [REFramework](https://github.com/praydog/REFramework-nightly/releases) for this game. The official release does not include this game; the nightly `REFramework.zip` worked. Put its `dinput8.dll` next to `OnimushaWotS.exe`.
2. Copy `reframework\autorun\onimusha_texture_fix.lua` from this download into the game's `reframework\autorun\` folder.
3. Start the game. Press **Insert** to open REFramework, open **Texture budget fix**.

Settings are saved in `reframework\data\OnimushaTextureFix.json`. To remove the mod, delete the Lua file.

Close the game before replacing an existing script. Keep only one copy. If you used the separate local `onimusha_streaming_test.lua` helper, remove that helper before using this build so two scripts do not control the same flags.

## Settings

- **Enabled.** Turns the whole script on or off.
- **Fix blurry textures (limit).** On by default.
- **Highest resolution limit allowed.** Default 3. Lower is sharper and uses more VRAM. 3 was tested with 0.2.0.
- **Minimum texture budget (MiB).** The budget is raised to this value if the game's own is lower.
- **Set exactly (can lower).** For testing only; at a small value everything turns blurry.

## Automatic texture budget (0.4.0-test.1, not played)

A user reported FPS falling the longer they played the open world. In reports from that 4 GB card the renderer used about 500-1200 MiB more than the 3368 MiB it reported, texture memory had grown to fill the budget (732 to 1493 MiB), and streamed meshes were about 30 MiB or less. The reports were taken at different places and times and record no frame rate, so **it is not confirmed that this causes the slowdown, or that this option helps.**

**Automatic texture budget (experimental)** is off by default. Every 5 seconds it compares the renderer's use with your VRAM plus an allowance (default 600 MiB). Above it, the texture budget goes down 128 MiB, to no less than 768 MiB. When use is 256 MiB or more under the allowance, the budget goes back up, to no more than **Minimum texture budget** after the safety cap. While it is on, that setting is a maximum, and a higher budget of the game's own is lowered to it. Textures may get less sharp. Switching it off returns to the normal behaviour.

## Release option and extra counters (0.4.0-test.2, not played)

In the same user's reports, automatic budget on gave a small gain, about 33 to 37 frames per second late in a session without generated frames, but the frame rate still fell while memory use stayed about level. The runs were not controlled, and no cause is confirmed.

- **Release unused textures (experimental).** Off by default. Sets `StreamingManager.ExpirationEnable` to true; their reports show the game has it false. What it does is inferred from the name. It may do nothing or cause pop-in. Switching it off restores the game's value.
- **Record extra counters (experimental).** Off by default. Adds the game's own available-VRAM figures, shadow map budget and use, and script engine counters to reports. These have not been read in game. Untick it if the game closes.

## Experimental NPC/model test

Open **Experimental NPC/model test** inside the script panel. All model options are off on a fresh install; the new meshlet option also starts off when upgrading. Keep your working texture settings while comparing them.

- **Test mesh budget.** Raises `StreamingResourceManager.MeshStreamingBudgetSize` to a minimum. Starts at 256 MiB; the slider permits 128-1024 MiB. A higher game budget is left alone. Negative game budgets are also left alone because their meaning has not been verified. This is a starting point for a test, not a value tuned in game.
- **Allow mesh overcommit (experimental).** Sets `StreamingResourceManager.AllowOverCommitMesh` to true only while the mesh-budget test is on. Try this separately if the budget alone does not help.
- **Allow meshlet overcommit (pagoda test).** Sets `StreamingResourceManager.AllowOverCommitMeshlet` to true independently of the other model options. Try this for malformed pagoda floors or stairs. It does not require raising the mesh budget or allowing ordinary mesh overcommit.

The issue reporter confirmed ordinary mesh overcommit fixed NPC models on an RTX 2050 Laptop 4 GB, while the mesh budget stayed at 256 MiB. It did not fix the pagoda. A separate local in-game test confirmed meshlet overcommit repaired the pagoda floor with ordinary mesh overcommit off. The reporter then confirmed the released 0.3.0-test.2 fixed all four pagoda floors and other world geometry with only meshlet overcommit enabled among the model options. These observations do not establish stability on every low-VRAM card. This build does not change model LOD settings or call `RenderConfig` getters.

Switching a model option off restores its previous game value if the script still owns the change. Disabling the script or resetting scripts also attempts to restore the model changes. Already loaded geometry can remain resident after overcommit is disabled, so an immediate visual comparison may require reloading the save or restarting. If a method is missing or fails, the panel reports that status. Restart the game to clear all in-memory changes, especially after a crash or a failed restoration.

Mesh changes can increase VRAM demand and cause stutter or crashes on a small card. The texture budget's reserve below does not cap mesh demand or guarantee free VRAM with overcommit enabled.

See [TESTING.txt](TESTING.txt) for the comparison steps, report files, and rollback instructions.

## VRAM safety cap

The script does not push the texture **budget** closer than 1536 MiB to the VRAM the renderer reports (`Renderer.get_VramSize64`). The cap does not apply to the resolution limit.

## Reporting a problem

Press **Save report**. It writes `reframework\data\OnimushaTextureReport.txt` and a copy for the current test stage: `OnimushaTextureReport-textures-only.txt`, `OnimushaTextureReport-mesh-budget.txt`, `OnimushaTextureReport-mesh-overcommit.txt`, or `OnimushaTextureReport-meshlet-overcommit.txt`. Combined stages add `-meshlet-overcommit` to the mesh-budget or mesh-overcommit filename. Each stage's file is overwritten when saved again; reports from the other stages are retained.

From 0.4.0-test.1 a report also has a history of the last 30 minutes, one row every 10 seconds: frame rate (without generated frames), longest frame, renderer use, use above VRAM, texture use and budget, mesh use, texture count, resolution limit and which options were on. It also has peak values and more streaming counters. The history is kept in memory only, so press **Save report** while the game is slow and before closing it.

Reports include mesh budget and usage, overcommit and VRAM-guard flags, loading and failed-mesh counters, and the script's write status. Unavailable values are shown as `n/a`. Send the stage reports with your GPU model, game version, settings, map location, and screenshots of the same affected NPC or object.

## If something goes wrong

- The game won't start or crashes: delete `dinput8.dll`. The game's protection may block REFramework on some builds.
- Stutter or crashes after installing the script: untick **Fix blurry textures (limit)**, or delete the Lua file.
- No "Texture budget fix" panel: check the REFramework log in the game folder for a Lua error and open an issue with it.

## Tested on

The older texture fix (0.2.0): RTX 5060 Laptop (8 GB), game 1.0.1.0, REFramework nightly 01441. The 4 GB case in that session was simulated by changing what DXGI reports to the game; no memory was actually taken away.

Pagoda experiment: RTX 5060 Laptop 8 GB reporting 3964 MiB dedicated VRAM and a 3283 MiB DXGI budget, REFramework nightly, TDB 82; the exact game version was not recorded for this run. With a separate two-flag test script, ordinary mesh overcommit alone left the floor broken at 1.125 MiB streamed meshes. Meshlet overcommit with ordinary mesh overcommit off repaired the floor as streamed meshes rose to about 64.75 MiB. The mesh budget stayed at 256 MiB and the texture resolution limit stayed at 5. The main texture-fix script was absent for this comparison. Screenshots, native counters, and the player's confirmation support this result. This simulation does not establish stutter or crash behavior on a physical 4 GB card.

0.3.0-test.2 combined script: 22 Lua 5.4 mock tests and 10 offline reflected-method signature checks passed, including independent meshlet control, restoration, unchanged default texture behavior, game-value changes, missing APIs, failed calls, config migration, and stage reports.

After release, [the reporter tested 0.3.0-test.2](https://github.com/Gabarsolon/texture-streaming-fixes/issues/2#issuecomment-7390276805) on an RTX 2050 Laptop 4 GB, game 01.000.001, REFramework v1.5.9.1+696-898a2848 as shown in their screenshots, at 1080p with DLSS Performance and FSR frame generation. Meshlet overcommit alone fixed all four pagoda floors and other world geometry, including after walking back from another location. Their report confirms mesh budget 256 MiB, ordinary mesh overcommit off and meshlet overcommit on. They also reported about 30 minutes of exploration and combat with all three model options enabled, no crashes, and initial stutter that eased during play. This is one user's short session, not a general stability or performance guarantee.

The downloadable 0.3.0-test.2 ZIP is unchanged from its initial upload. Its bundled validation notes describe the evidence available at that time; this page and the release notes include the subsequent user test.

Run the mock checks with Python and `lupa`: `python -m unittest discover -s onimusha/tests -v` from the repository root.
