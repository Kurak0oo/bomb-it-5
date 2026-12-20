# Projectstar worker environment

- In the Mac worker sandbox, use `GODOT=/Applications/Godot.app/Contents/MacOS/Godot` and `"$GODOT" --headless --version`.
- If logging aborts, use `--log-file "$PWD/.scratch/<ID>/godot.log"` with a declared log path and existing parent.
- For missing import caches, run `"$GODOT" --headless --path . --import` with the same logging workaround. Keep generated files out of the patch.
- The ignored pack lives at `/Users/eiji/Github/projectstar/original/`. WS1 answer B prohibited symlinks. Keep worktrees pack-free and rerun affected checks on the exact candidate with the pack.
- On f7a1e82 without the pack, phone_fit_check failed five title backgrounds and one bomb image. With the pack, base passed 624 checks. The 845 threshold depends on C6-R3b.
- On that pack-free base, flow_scene_check failed the Cinema board and unlock tip checks. Reproduce before attributing failures to a change.
- The launch gate intermittently reported `tools/compare/case_runner.gd` still in use after playground exit on f7a1e82. Report each occurrence.
- Headless Chrome aborted with signal 6 on this Mac during WS1. Browser boot was optional there. Report SKIPPED if unavailable and follow the current gate.
