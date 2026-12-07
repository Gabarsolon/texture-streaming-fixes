# Onimusha: Way of the Sword texture budget fix

A REFramework script for low-VRAM graphics cards. It fixes blurry textures, broken NPC models and world geometry, and a frame rate that falls the longer you play. Status: **0.4.1. One user tested its predecessor on an RTX 2050 Laptop 4 GB (game 01.000.001). Testing is limited: see "Tested on".**

## What it fixes

**Blurry textures.** Onimusha runs on RE Engine. Its texture streamer (`via.render.StreamingManager`) has a value called `VramBudgetLimitResolution`, a limit on texture resolution. The game raises it when it runs short of VRAM. The script holds it at or below your maximum (default 3).

With the card reporting 3283 MiB of usable VRAM, as the 4 GB users' numbers indicate, on the Medium preset:

| | Game alone (limit 5) | With the fix (limit held at 3) |
|---|---|---|
| Textures use | 207 MiB | 659 MiB |
| Textures loaded | 697 | 1755 |
| Whole renderer | 3700 MiB | 4200 MiB |
| Look | blurry | sharper |

The two columns were read at different moments of one test session, so the numbers are not a controlled comparison.

**NPC models and world geometry.** The game's model streaming has budgets that low-VRAM cards run into. *Allow mesh overcommit* fixed NPC models, and *Allow meshlet overcommit* fixed the stairs and floors of a pagoda and other world geometry, on a real 4 GB card.

**Frame rate falling over time.** On the same 4 GB card the frame rate (without generated frames) fell from about 59 to about 33 within about 6 minutes in the open world. The reports show the game's time-based texture release (`StreamingManager.ExpirationEnable`) is off, and textures it no longer needs stay loaded. *Release unused textures* turns it on. With it on, the frame rate held. Why the frame rate fell is not fully explained.

## What is on by default

| Option | Default | |
|---|---|---|
| Fix blurry textures, highest limit 3 | on | |
| Release unused textures | **on** | |
| Allow mesh overcommit (NPC models) | **on** | |
| Allow meshlet overcommit (pagoda, world geometry) | **on** | |
| Automatic texture budget, allowance 600 MiB | **on** | new default in 0.4.1 |
| Minimum texture budget | 2048 MiB | capped, see below |
| Test mesh budget | off | did nothing in any report |
| Record extra counters | off | |

Existing settings in `OnimushaTextureFix.json` are kept; only options that file does not have get the new defaults. **If you changed any option in 0.4.0, the file holds Automatic texture budget as off: tick it yourself.** Mesh overcommit used to apply only while *Test mesh budget* was on. It no longer depends on it.

## Install

1. Install [REFramework](https://github.com/praydog/REFramework-nightly/releases) for this game. The official release does not include this game; the nightly `REFramework.zip` worked. Put its `dinput8.dll` next to `OnimushaWotS.exe`.
2. Copy `reframework\autorun\onimusha_texture_fix.lua` from this download into the game's `reframework\autorun\` folder.
3. Start the game. Press **Insert** to open REFramework, open **Texture budget fix**.

Settings are saved in `reframework\data\OnimushaTextureFix.json`. To remove the mod, delete the Lua file. The script changes no game files on disk.

Close the game before replacing an existing script. Keep only one copy. If you used the separate local `onimusha_streaming_test.lua` helper, remove it so two scripts do not control the same flags.

## Settings

- **Enabled.** Turns the whole script on or off.
- **Fix blurry textures (limit).** On by default.
- **Highest resolution limit allowed.** Default 3. Lower is sharper and uses more VRAM.
- **Minimum texture budget (MiB).** The budget is raised to this value if the game's own is lower, but never closer than 1536 MiB to the VRAM the renderer reports. With *Automatic texture budget* on, the budget can go below this while VRAM is over.
- **Set exactly (can lower).** For testing only; at a small value everything turns blurry.
- **Release unused textures.** Sets `StreamingManager.ExpirationEnable` to true. Switching it off restores the game's value. Some users may see textures load in again more often; none was seen in testing.
- **Automatic texture budget.** Every 5 seconds it compares the renderer's use with your VRAM plus an allowance (default 600 MiB). Above it, the texture budget goes down 128 MiB, to no less than 768 MiB. When use is 256 MiB or more under the allowance, it goes back up, to the minimum texture budget or the game's own budget, whichever is higher. Textures may get less sharp. A lower allowance acts earlier; a higher one keeps textures sharper and may allow more dips. 600 is an estimate, not a tuned value.
- **Record extra counters (experimental).** Adds the game's own available-VRAM figures, shadow map budget and use, and script engine counters to reports. Untick it if the game closes.

### NPC models and geometry

- **Allow mesh overcommit (NPC models).** Sets `StreamingResourceManager.AllowOverCommitMesh` to true.
- **Allow meshlet overcommit (pagoda, world geometry).** Sets `StreamingResourceManager.AllowOverCommitMeshlet` to true.
- **Test mesh budget.** Raises `StreamingResourceManager.MeshStreamingBudgetSize` to a minimum (256 MiB, slider 128-1024). A higher game budget is left alone, and so is a negative one. It did nothing in the reports, because the game's budget was already 256 MiB.

Switching an option off restores its previous game value if the script still owns the change. Disabling the script or resetting scripts also attempts to restore them. Already loaded geometry can remain resident after overcommit is disabled, so a visual comparison may need a save reload or a restart. This script does not change model LOD settings or call `RenderConfig` getters.

**The price.** Sharper textures and overcommit need more VRAM. On the 4 GB card the renderer used about 300 to 900 MiB more than the 3368 MiB it reported. The user saw no crash, but a card with less memory may stutter or crash. If it does, switch off the overcommit options, raise the highest resolution limit to 4, or untick the fix, and please report it. Lowering other graphics settings or the render resolution should free VRAM; that is not tested.

## Reporting a problem

Press **Save report**. It writes `reframework\data\OnimushaTextureReport.txt` and a copy named for the options that were on, for example `OnimushaTextureReport-mesh-overcommit-meshlet-overcommit-texture-release.txt`. Each file is overwritten when saved again.

Reports include the game's own values, the script's write status, streaming counters, peak values and a history of the last 30 minutes, one row every 10 seconds: frame rate (without generated frames), longest frame, renderer use, use above VRAM, texture use and budget, mesh use, texture count, resolution limit and which options were on. The history is kept in memory only, so press **Save report** while the game is slow and before closing it. Send the reports with your GPU model, game version, settings, map location, and screenshots. See [TESTING.txt](TESTING.txt).

## If something goes wrong

- The game won't start or crashes: delete `dinput8.dll`. The game's protection may block REFramework on some builds.
- Stutter or crashes after installing the script: untick the overcommit options and **Release unused textures**, or delete the Lua file.
- The game closes when you press Save report: untick **Record extra counters**.
- No "Texture budget fix" panel: check the REFramework log in the game folder for a Lua error and open an issue with it.

## Tested on

**One user, real 4 GB card.** RTX 2050 Laptop 4 GB, game 01.000.001, REFramework nightly, 1080p with DLSS Performance and FSR frame generation.
- 0.3.0-test.2: meshlet overcommit alone fixed all four pagoda floors and other world geometry. Ordinary mesh overcommit fixed NPC models. About 30 minutes with all three model options on, no crash.
- 0.4.0-test.2, same route each time, base frame rate (not one controlled comparison; fights and time differed):

| Options | Frame rate |
|---|---|
| Automatic budget off, release off | fell to about 33 after about 6 minutes, stayed there to 13 minutes |
| Automatic budget on, release off | about 39 to 41 from 4 to 14 minutes |
| Automatic budget on, release on | about 41 to 45 from 4 to 16 minutes |
| Automatic budget on, release on, 75 minutes | 44 to 47 across the last 30 minutes, no frame drops reported |

The 75 minute session also included missions and boss fights. In it the automatic budget moved between 768 and 1500 MiB. In the 16 minute run with release on, the user noticed more stutter, which the recorded longest-frame times do not show.

A later session of about an hour compared the release option with and without the automatic budget:

| Release on | Automatic budget off (last 30 minutes) | Automatic budget on (last 7 minutes) |
|---|---|---|
| Average frame rate | 45 | 44 |
| 10 second samples under 40 | 23 of 180 | 2 of 44 |
| Most texture memory | 1353 MiB | 874 MiB |
| Most use above VRAM | 1135 MiB | 763 MiB |

The user found the dips in combat much better with it on. The two parts were not the same fights, and the second is short.

The 0.4.1 defaults match the options of the 75 minute session. **0.4.1 itself has not been played.** Its one code change, not lowering a higher budget of the game's own while there is room, was checked with mock tests only.

**Simulated 4 GB.** RTX 5060 Laptop 8 GB made to report 4 GB by changing what DXGI reports, game 1.0.1.0 for the texture test (0.2.0) and an unrecorded version for the pagoda test, REFramework nightly. That takes no memory away, so it says nothing about stutter or crashes on a real small card.

**Offline.** 35 Lua 5.4 mock tests with mocked game calls. They do not prove native safety or gameplay behavior. The method signatures were checked against the game's own type table.

Run the mock checks with Python and `lupa`: `python -m unittest discover -s onimusha/tests -v` from the repository root.
