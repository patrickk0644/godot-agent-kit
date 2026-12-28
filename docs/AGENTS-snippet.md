# Snippet for your agent instructions

Paste this into the file your coding agent reads at the start of a session (`CLAUDE.md`, `AGENTS.md`, or similar)
and replace `godot` with the path of your Godot console executable.

```markdown
## Verifying changes (Godot)

Never report a change as done without running the checks below. Read the printed lines, not the exit of the editor.

- After editing any .gd file, compile-check everything you touched in one process:
  `godot --headless --path . -s res://addons/agent_kit/check_scripts.gd -- --changed`
  Every script must print `CHECK OK`. The exit code is the number of failing scripts.
- Smoke test: the project must boot and run 3 seconds without printing `ERROR` or `SCRIPT ERROR`:
  `godot --headless --path . -- --quit-after=3`
- After a visual change, take a screenshot from a fixed viewpoint and LOOK at the image:
  `godot --path . -- --no-focus --screenshot=shots/check.png --shot-size=1920x1080 --cam=x,y,z --look=x,y,z`
  A screenshot needs a window; it does not work with `--headless`.
- Before and after a change that may cost frame time, measure from the same viewpoint and compare `avg_ms` and `p99_ms`:
  `godot --path . -- --no-focus --perf=6 --cam=x,y,z --look=x,y,z`
  Close other heavy programs first, and never compare a headless number with a windowed one.
- After placing or moving geometry, scan for z-fighting (no window needed unless the scene uses MultiMesh):
  `godot --headless --path . -s res://addons/agent_kit/dump_scene.gd -- --out=zfight_dump`
  `python tools/zfight_scan.py zfight_dump`
  `ZFIGHT tight=0` is the goal. Each reported cluster names both nodes and the world position.
- To look at several places, or to compare before and after, list the viewpoints in a file instead of starting the
  project once per picture. One line per shot: `shots/hall.png x,y,z x,y,z` (camera, then target).
  `godot --path . -- --no-focus --shots=viewpoints.txt`
  `SHOTS saved=n/n` must show the same number twice. LOOK at every image.
- Run one Godot process at a time. Two at once make each other slow and the timings meaningless.
```
