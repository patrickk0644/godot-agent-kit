# godot-agent-kit

Command-line tools for checking a Godot 4 project when nobody is sitting in front of it: an AI coding agent, a CI
job, or a script running overnight.

An agent that edits a Godot project cannot see the game. It can read the code, but "does it compile", "does it boot",
"what does it look like from here", "did this get slower" and "are two surfaces fighting for the same pixels" all need
the engine. This kit turns each of those questions into one command that prints one line an agent can read.

| Question | Command | Line printed |
| --- | --- | --- |
| Do my scripts compile? | `check_scripts.gd -- --changed` | `CHECK OK` / `CHECK FAIL` per script |
| Does the project boot? | `-- --quit-after=3` | engine errors, `ORPHANS n` |
| What does it look like from here? | `-- --screenshot=a.png --cam=… --look=…` | `SCREENSHOT_SAVED` |
| Does this key or button work? | `-- --keys=Escape@1 --click=640,360@2` | `KEY …`, `CLICK … on=<control>` |
| Did it get slower? | `-- --perf=6 --cam=… --look=…` | `PERF fps=… avg_ms=… p99_ms=…` |
| Does it stutter? | `-- --hitch` | `HITCH ms=… at=…` per slow frame, `HITCHES count=…` |
| What is in the running scene? | `-- --tree=2` | `TREE …`, `NODES …` |
| What does it look like from several places? | `-- --shots=viewpoints.txt` | `SCREENSHOT_SAVED` per shot, `SHOTS saved=n/n` |
| Is anything z-fighting? | `dump_scene.gd` + `zfight_scan.py` | `ZFIGHT tight=… near=… wide=…` |

Status: **0.1, young.** Developed and tested on Godot 4.7.2 on Windows. It only uses long-standing Godot 4 APIs, but
older 4.x versions and other platforms are untested so far. Reports from them are welcome.

## Install

Copy `addons/agent_kit/` into your project and enable **Agent Kit** in *Project Settings → Plugins*. Enabling the
plugin registers one autoload, `AgentCLI`. It reads the arguments after `--` and does nothing when there are none,
so it does not affect normal play.

The z-fight scanner is a separate Python script (`tools/zfight_scan.py`) and needs `numpy` and `scipy`:

```
pip install -r requirements.txt
```

In the commands below `godot` stands for your Godot executable. On Windows use the `_console.exe` build, otherwise
nothing is printed to the terminal.

## The tools

### 1. Batch script check

```
godot --headless --path . -s res://addons/agent_kit/check_scripts.gd -- --changed
```

`godot --check-only --script x.gd` starts a new engine process for every script and recompiles that script's whole
dependency closure each time. In the project this kit comes from, that was up to a minute per script. This tool
reloads all requested scripts in **one** process, so shared dependencies compile once.

| Argument | Scripts checked |
| --- | --- |
| `a.gd res://b.gd` | the listed files |
| `--changed` | what `git status` reports as modified or untracked |
| `--since=main` | everything changed since that branch or commit, plus the working tree |
| `--all` | every `.gd` under `res://` |
| `--all=res://scripts,res://tools` | every `.gd` under those folders |

```
SCRIPT ERROR: Parse Error: Cannot assign a value of type "String" as "int".
   at: GDScript::reload (res://demo/broken.gd:5)
CHECK FAIL res://demo/broken.gd
CHECK OK res://demo/demo.gd
CHECK OK res://addons/agent_kit/agent_cli.gd
CHECK OK res://addons/agent_kit/dump_scene.gd
CHECK OK res://addons/agent_kit/plugin.gd
CHECK RESULT 4/5 (48 ms)
```

Error details are the engine's own `Parse Error` / `Compile Error` lines, printed above the `CHECK FAIL` line
(shortened here). The exit code is the number of failing scripts (capped at 100). Scripts are compiled, never run.

### 2. `AgentCLI`: switches for the running project

Everything goes after `--`:

```
godot --path . -- --quit-after=3
godot --path . -- --no-focus --screenshot=shots/hall.png --shot-size=1920x1080 --cam=12,3,8 --look=12,1,0 --hide=Roof
godot --path . -- --no-focus --perf=6 --cam=12,3,8 --look=12,1,0
```

| Switch | Effect |
| --- | --- |
| `--scene=res://x.tscn` | open this scene instead of the main scene |
| `--quit-after=SEC` | quit after SEC seconds of real time |
| `--orphans` | with `--quit-after`: print the orphan node count before quitting |
| `--seed=N` | seed the global random number generator |
| `--window=WxH` | resize the window first |
| `--no-focus` | the window never takes keyboard focus, so it does not interrupt a person using the machine |
| `--tree[=DEPTH]` | print the scene tree (name, class, script) and node counts |
| `--keys=NAME@SEC[,NAME@SEC]` | press and release a key SEC seconds after the start: `Escape@1`, `Ctrl+S@2.5` |
| `--click=x,y@SEC[,x,y@SEC]` | left-click at this pixel of a screenshot (taken without `--shot-size`) |
| `--screenshot=PATH` | save a PNG or JPG and quit; exit code 0 means saved |
| `--frames=N` / `--delay=SEC` | wait N frames (default 30) or SEC seconds before the shot |
| `--cam=x,y,z --look=x,y,z --fov=DEG` | shoot from a temporary Camera3D |
| `--cam2d=x,y[,zoom]` | shoot from a temporary Camera2D |
| `--hide=NameA,Roof*` | hide matching nodes first (to look inside a building, for example) |
| `--no-ui` | hide every CanvasLayer |
| `--shot-size=WxH` | render the 3D view at this size, whatever the window size is |
| `--shots=FILE` | take every screenshot listed in FILE in one start and quit; exit code 0 means all were saved |
| `--perf[=SEC]` | measure frame times for SEC seconds (default 6), print, quit |
| `--perf-warmup=SEC` / `--perf-vsync` | warm-up before measuring (default 3) / keep vsync on |
| `--hitch[=MS]` | play normally, print every frame longer than MS (default 50), then a summary, and quit |
| `--hitch-time=SEC` / `--hitch-warmup=SEC` | how long to watch (default 10) / ignore the first seconds (default 2) |

`--keys` and `--click` let an agent open a menu and look at it. In the demo scene M opens a menu with one button, which
paints the crate red:

```
godot --path . -- --no-focus --keys=M@0.5 --click=640,320@1 --screenshot=shots/menu.png
```

```
KEY M at=0.51
CLICK 640,320 at=1.01 on=/root/Demo/Menu/Panel/PaintCrate
SCREENSHOT_SAVED shots/menu.png 1280x720
```

`on` is the control under the pointer, or `-` when there is none, so a click that missed is visible without opening the
image. The screenshot waits for the last key or click and counts its `--frames` from there. Key names are the ones Godot
uses (`Escape`, `Space`, `F5`, `Shift+Tab`). A name, position or time that cannot be read prints `AGENT_ERROR` and exits
with code 2 before anything is sent. `--keys` also works with `--headless`; `--click` needs a window.

Output of a `--perf` run:

```
PERF fps=2932.6 avg_ms=0.34 p50_ms=0.31 p99_ms=0.63 max_ms=0.99 frames=8798 draw_calls=40 objects=40 primitives=136 lights=1 renderer=forward_plus
PERFMS process=0.96 physics_step=0.01 steps_per_frame=0.02 physics_total=0.00 render_cpu=0.09 render_gpu=0.08 setup=0.00
```

Output of a `--hitch` run on `demo/hitch_demo.tscn`, a scene that stalls for 30, 60 and 120 ms in turn:

```
HITCH ms=62.0 at=1.53 frame=123 nodes=+0
HITCH ms=122.6 at=3.09 frame=255 nodes=+50
HITCH ms=71.1 at=3.49 frame=285 nodes=+0
HITCH ms=62.3 at=6.03 frame=480 nodes=+0
HITCH ms=123.1 at=7.59 frame=591 nodes=+50
HITCHES count=5 over_ms=50.0 worst_ms=123.1 hitch_total_ms=441.1 p50_ms=10.23 p99_ms=33.13 frames=790 sec=10.0
```

`at` is seconds since watching began and `nodes` is how many nodes the scene tree gained or lost during that frame: the
120 ms stall also spawns 50 nodes. The 71 ms line is not one of the scene's stalls. The CPU was fully loaded by other
programs during this run, and a hitch caused by them looks the same. The exit code is 0 without a hitch, 1 with at
least one and 2 for a bad argument.

Things to know:

- `--perf` averages over a still view and turns vsync off; `--hitch` changes no setting and looks for single bad frames.
  Run it twice before blaming your code: a real hitch comes back at the same moment, noise from the machine does not.
- `--hitch` and `--perf` quit by themselves. A shorter `--quit-after` ends the run before the summary is printed.
- A screenshot needs a renderer. With `--headless` the switch prints `AGENT_ERROR` and exits with code 2.
- `--perf` with `--headless` works but measures script, physics and animation only: there is no draw step.
- If your game re-activates its own camera every frame, it will take the view back from `--cam`.
- `process` and `physics_step` in `PERFMS` are the engine's monitors, which hold the worst value of the last second.
  Compare `avg_ms` and `p99_ms` between runs; use `PERFMS` to see where the time goes.
- Measure before and after from the same viewpoint, with nothing else heavy running.

#### Many viewpoints in one start

Starting a project often takes longer than the picture. `--shots` starts it once and walks through a list, which also
makes before/after sets repeatable. One shot per line: output file, camera position, target and an optional field of
view. This is `demo/viewpoints.txt` without its comments:

```
shots/overview.png   0,9,13    0,0,1
shots/crate.png      8,2,3     6,0.5,0
shots/decals.png    -6,6,3    -6,0,0    40
```

```
godot --path . -- --no-focus --shots=demo/viewpoints.txt
```

```
SCREENSHOT_SAVED shots/overview.png 1280x720
SCREENSHOT_SAVED shots/crate.png 1280x720
SCREENSHOT_SAVED shots/decals.png 1280x720
SHOTS saved=3/3 sec=1.6
```

`--frames` counts before every shot, `--delay` only before the first. The list is checked before the first shot: a line
that cannot be read prints `AGENT_ERROR` with its line number and exits with code 2. File names cannot contain spaces
or `#`. The list is for 3D viewpoints only.

### 3. Z-fight scan

Two surfaces in the same plane flicker as the camera moves, because the depth buffer cannot decide which is in front.
It is easy to create from code (a decal at floor height, a panel flush with a wall) and hard to catch: a still frame
often shows one clean winner, and no source file contains the overlap.

This is the demo scene, shot with `--screenshot`. A red decal and three orange tiles are also on that floor, exactly
in its plane. In this frame the floor wins every pixel, so they are simply missing:

![Demo scene: the coplanar red decal and orange tiles are not visible](docs/demo.png)

The scan works on the geometry of the **running** scene instead of on pixels:

```
godot --headless --path . -s res://addons/agent_kit/dump_scene.gd -- --out=zfight_dump
python tools/zfight_scan.py zfight_dump
```

`dump_scene.gd` instantiates the scene, waits until its geometry stops changing (so meshes built in `_ready` or over
several frames are included) and writes every visible triangle in world space. `zfight_scan.py` then finds triangles
whose centroid lies on the plane and inside the outline of another triangle facing the same way, and grades the gap:

| Grade | Gap | Meaning |
| --- | --- | --- |
| `tight` | ≤ 0.6 mm | flickers in game, fix first |
| `near` | ≤ 3 mm | flickers from a few metres away |
| `wide` | ≤ 15 mm | fine up close, may shimmer in the distance |
| `back_to_back` | < 1 mm, opposite-facing | one side is double-sided, so both get drawn |

Result for the demo scene:

```
ZFIGHT tight=8 near=2 wide=2 back_to_back=2 (triangles; same-material pairs ignored: 2, hidden pairs dropped: 2)

== TIGHT (gap <= 0.60 mm): flickers in game, fix first: 8 triangles, 4.170 m2 ==
  (-9.00, 0.00, 0.00) | 2 tris, 22500.0 cm2 | gap 0.00 mm | normal (0.00, 1.00, -0.00) | red <> floor | CoplanarDecal <> Floor
```

Every cluster gives the world position, the gap, the two materials and the two node paths, which is what an agent
needs to go and fix it. The same data is written to `zfight_report.json`. The exit code is 1 when a `tight` or
`back_to_back` pair exists (change with `--fail-on=near|wide|none`).

To keep the report short, pairs that cannot be seen are left out:

- same material and same vertex colour on both sides (identical whichever wins);
- transparent surfaces (draw order decides, not depth);
- a pair covered by another opaque surface 15 mm to 15 cm in front of it (cladding over an old wall);
- a pair inside a closed solid, or squeezed under a prop that rests on it (axis-aligned faces only).

`--no-occlusion` turns the last two off. Other options: `--skip=grass,npc`, `--wide`, `--near`, `--tight`,
`--clusters`, `--out`. `dump_scene.gd` takes `--scene`, `--rect=x0,z0,x1,z1`, `--y=y0,y1`, `--skip`, `--settle`,
`--mm-max`.

Limits of the scan:

- **MultiMesh needs a window.** With `--headless` the engine does not keep MultiMesh instance transforms, so those
  instances are skipped and a `DUMP_WARNING` says how many. Run the dump without `--headless` to include them.
- Skinned meshes, CSG shapes, particles and hidden nodes are not dumped.
- It finds coplanar overlap, not every cause of flicker (very distant geometry with a tiny depth range is a different
  problem).
- It reports; it does not move anything.

## Using it with a coding agent

[`docs/AGENTS-snippet.md`](docs/AGENTS-snippet.md) is a block of instructions to paste into `CLAUDE.md`, `AGENTS.md`
or whatever your agent reads. It tells the agent which command answers which question and what a passing result
looks like.

## Try the demo

This repository is itself a small Godot project. From its root:

```
godot --headless --path . --import
godot --headless --path . -s res://addons/agent_kit/check_scripts.gd -- --all
godot --headless --path . -- --quit-after=1 --tree=1
godot --path . -s res://addons/agent_kit/dump_scene.gd -- --out=zfight_dump
python tools/zfight_scan.py zfight_dump
```

`demo/demo.gd` lists the eight cases in the scene and what the scan should say about each.

## Where this comes from

These tools were extracted from the internal tooling of a co-op game that is being built in Godot 4 mostly through AI
coding agents. There they run many times a day. This repository is a cleaned-up, game-independent rewrite of the
parts that are useful in any project. The rewritten versions here are new and have so far been exercised on the
demo scene only.

## Contributing

Issues and pull requests are welcome, especially results from other Godot versions, Linux and macOS, and scenes where
the z-fight scan reports something that is not visible (or misses something that is).

## License

MIT. See [LICENSE](LICENSE).
