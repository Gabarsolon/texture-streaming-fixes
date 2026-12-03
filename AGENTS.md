# AGENTS.md

Fixes for textures that go blurry on graphics cards with little VRAM. Public repo: `Gabarsolon/texture-streaming-fixes` (the local folder may still carry the old name). Read `README.md` for causes, addresses and test evidence; for Onimusha read `onimusha/README.md`.

## Layout

| Path | What it is |
|---|---|
| `src/CRStreamingFix.cpp` | Shared code of the three Remedy ReShade add-ons: loading, timer, settings, menu tab |
| `src/backend_heap.h` | Control Resonant and Alan Wake 2 |
| `src/backend_tweakables.h` | Control (2019) |
| `src/game.h` | Names, versions and per-game offsets |
| `src/test_*.cpp` | Offline tests |
| `onimusha/` | REFramework Lua script for Onimusha: Way of the Sword |
| `third_party/` | Dear ImGui and ReShade headers, under their own licenses |
| `build/`, `dist/` | Output, ignored by git |

## Build and test (Remedy add-ons)

Needs Visual Studio 2022 or its Build Tools, x64.

- `build.bat` builds the three `.addon64` files into `build\`.
- `build.bat test` also runs the offline tests. No game is needed.
- `build.bat test "<path>\CONTROLResonant.exe" "<path>\AlanWake2.exe" "<path>\Control_DX12.exe"` also checks the add-ons against the games' own files. Any one of them is enough.

One source builds all three add-ons, so a change to shared code needs all of them tested.

## Onimusha script

- It holds `via.render.StreamingManager.VramBudgetLimitResolution` at or below a maximum, which is what fixes the blur, and raises `UsableVRAMSize` to a minimum, which alone does not.
- Do not read `via.render.RenderConfig`: its getters caused access violations in the game.
- The REFramework used for testing is a nightly build; the official release had no build for this game.
- Lua mock tests are in `onimusha/tests/` and require Python with `lupa`. Say how a change was checked (mock, in game, or not at all); mocks do not prove native safety or gameplay behavior.
- Low VRAM can be simulated by changing what DXGI reports to the game. That takes no memory away, so it says nothing about stutter or crashes on a real small card.

## Rules

- Ask before anything that leaves the machine: push, release, issue or comment reply, Nexus upload. A go-ahead covers that one action only.
- Never describe a build as working if nobody played it. State which game version and card it was tested on, and what was only checked offline.
- Do not commit private paths, user names, email addresses, game files or logs that contain them.
- Use the repo's configured noreply git identity.
- Do not launch a game while someone is using the machine, and do not close a running game without permission.
- Never touch a game folder's `_crack` directory.
- Signature lookups must match exactly once. If they do not, the add-on logs it and changes nothing.
- The add-ons and the script change no game files on disk.

## Releases

- For Nexus uploads, read `NEXUS_MODS_API_KEY` from the local `.env` file. Never print the key or include `.env` in commits or release archives. Uploads still require the user's go-ahead for that action.
- Tags: `v<version>` for Control Resonant, `aw2-v<version>`, `control-v<version>`, `onimusha-v<version>`.
- Mark a build as pre-release while its testing is limited.
- Keep a Nexus changelog under about 140 characters.
- Number the next version from the last one actually released, not from local drafts.

## Style

- Line endings are handled by `.gitattributes`: `.bat` and `.rc` are CRLF.
- Match the surrounding code. Keep user-facing text plain and factual.
