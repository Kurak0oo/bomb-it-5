#!/usr/bin/env bash
# Linux counterpart of run_checks.ps1: same suites, same success patterns.
set -u
godot="${GODOT:-godot}"
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$("$godot" --version)"
[[ "$version" == 4.5.* ]] || { echo "Checks require Godot 4.5; received: $version" >&2; exit 1; }
# The project must start cleanly before any suite runs (tools/launch_gate.sh).
GODOT="$godot" "$root/tools/launch_gate.sh" || exit 1
suites=(
	"res://tests/command_boundary_check.gd|^PASS: [0-9]+ command boundary checks$"
	"res://tests/scheduler_check.gd|^PASS: [0-9]+ scheduler checks$"
	"res://tests/bomb_simulation_check.gd|^PASS: [0-9]+ bomb simulation checks$"
	"res://tests/round_play_check.gd|^PASS: [0-9]+ round play checks$"
	"res://tests/round_regression_check.gd|^PASS: [0-9]+ round regression checks$"
	"res://tests/fidelity_check.gd|^PASS: [0-9]+ fidelity checks$"
	"res://tests/game_scene_check.gd|^PASS: [0-9]+ game scene checks$"
	"res://tests/actor_display_check.gd|^PASS: [0-9]+ actor display checks$||^SKIP: actor display checks"
	"res://tests/walk_stop_check.gd|^PASS: [0-9]+ walk stop checks$||^SKIP: walk stop check needs the local actors pack"
	"res://tests/mode_seam_check.gd|^PASS: [0-9]+ mode seam checks$"
	"res://tests/layout_check.gd|^PASS: [0-9]+ layout checks$"
	"res://tests/session_check.gd|^PASS: [0-9]+ session checks$"
	"res://tests/game_board_check.gd|^PASS: [0-9]+ game board checks$"
	"res://tests/flow_scene_check.gd|^PASS: [0-9]+ flow scene checks$"
	"res://tests/start_error_check.gd|^PASS: [0-9]+ start error checks$"
	"res://tests/capture_focus_check.gd|^PASS: [0-9]+ capture focus checks$"
	"res://tests/round_start_hitch_check.gd|^PASS: [0-9]+ round start hitch checks \(worst frame [0-9.]+ ms\)$||^SKIP: round start hitch checks"
	"res://tests/difficulty_check.gd|^PASS: [0-9]+ difficulty checks$"
	"res://tests/controls_check.gd|^PASS: [0-9]+ controls checks$"
	"res://tests/touch_feedback_check.gd|^PASS: [0-9]+ touch feedback checks$"
	"res://tests/touch_input_check.gd|^PASS: [0-9]+ touch input checks$"
	"res://tests/looks_check.gd|^PASS: [0-9]+ looks checks$"
	"res://tests/dress_up_check.gd|^PASS: [0-9]+ dress-up checks$"
	"res://tests/dress_up_after_game_check.gd|^PASS: [0-9]+ dress-up after game checks$"
	"res://tests/unlock_tip_outfit_check.gd|^PASS: [0-9]+ unlock tip outfit checks \([0-9]+ combinations\)$||^SKIP: unlock tip outfit checks"
	"res://tests/kill_check.gd|^PASS: [0-9]+ kill checks$"
	"res://tests/green_zone_check.gd|^PASS: [0-9]+ green zone checks$"
	"res://tests/respawn_input_check.gd|^PASS: [0-9]+ respawn input checks$"
	"res://tests/pac_man_check.gd|^PASS: [0-9]+ pac-man checks$"
	"res://tests/stage_features_check.gd|^PASS: [0-9]+ stage feature checks$"
	"res://tests/art_catalog_check.gd|^PASS: [0-9]+ art catalogue checks"
	"res://tests/hitmove_check.gd|^PASS: [0-9]+ hitmove checks$"
	"res://tests/audio_check.gd|^PASS: [0-9]+ audio checks$"
	"res://tests/audio_exit_check.gd|^PASS: audio exit checks$"
	"res://tests/settings_data_check.gd|^PASS: [0-9]+ settings data checks$"
	"res://tests/quality_check.gd|^PASS: [0-9]+ quality checks$"
	"res://tests/ai_trace_check.gd|^PASS: [0-9]+ ai trace checks$"
	"res://tests/avm_random_check.gd|^PASS: [0-9]+ avm random checks$"
	"res://tools/playthrough_check.gd|^PASS: [0-9]+ full-board playthrough checks "
	"res://tests/playground_check.gd|^PASS: [0-9]+ playground checks$|--fixed-fps 35"
	"res://tests/playground_features_check.gd|^PASS: [0-9]+ playground feature checks$|--fixed-fps 35"
	"res://tests/unlock_tip_timeline_check.gd|^PASS: [0-9]+ unlock tip timeline checks$|--fixed-fps 35"
	"res://tests/playground_plugins_check.gd|^PASS: [0-9]+ playground plugin checks$|--fixed-fps 35"
	"res://tests/playground_tools_check.gd|^PASS: [0-9]+ playground tool checks$|--fixed-fps 35"
	"res://tests/playground_screen_check.gd|^PASS: [0-9]+ playground screen checks$|--fixed-fps 35"
	"res://tests/web_phone_check.gd|^PASS: web phone checks$"
	"res://tests/sheet_fetch_check.gd|^PASS: [0-9]+ sheet fetch checks$"
	"res://tests/swf_atlas_web_path_check.gd|^PASS: [0-9]+ swf atlas web path checks$"
	"res://tests/web_pack_check.gd|^PASS: web pack checks$"
	"res://tests/web_prefetch_check.gd|^PASS: web prefetch |--fixed-fps 35"
	"res://tests/phone_fit_check.gd|^PASS: [0-9]+ phone fit checks$|--fixed-fps 35"
	"res://tests/settings_hub_check.gd|^PASS: [0-9]+ settings hub checks$|--fixed-fps 35"
	"res://tests/playground_free_play_check.gd|^PASS: [0-9]+ playground free play checks$|--fixed-fps 35"
	"res://tests/playground_compare_mode_check.gd|^PASS: [0-9]+ playground compare mode checks$|--fixed-fps 35"
	"res://tests/playground_session_check.gd|^PASS: [0-9]+ playground session checks$|--fixed-fps 35"
	"res://tests/playground_capture_check.gd|^PASS: [0-9]+ playground capture checks$|--fixed-fps 35|^SKIP: playground capture checks"
	"res://tests/history_memory_check.gd|^PASS: [0-9]+ history memory checks$|--fixed-fps 35|^SKIP: history memory check"
	"res://tests/history_exactness_check.gd|^PASS: [0-9]+ history exactness checks$|--fixed-fps 35"
	"res://tests/history_display_check.gd|^PASS: [0-9]+ history display checks$|--fixed-fps 35"
	"res://tests/state_image_check.gd|^PASS: [0-9]+ state image checks$"
	"res://tests/session_file_check.gd|^PASS: [0-9]+ session file checks$"
	"res://tests/case_runner_resume_check.gd|^PASS: [0-9]+ case runner resume checks$"
	"res://tests/ai_batch_check.gd|^PASS ai batch"
	"res://tests/atlas_data_check.gd|^PASS atlas_data_check"
	"res://tests/board_art_check.gd|^PASS board art"
	"res://tests/live_apply_check.gd|^PASS live apply"
	"res://tests/next_level_flash_check.gd|^PASS: next_level_flash_check$"
	"res://tests/playground_score_check.gd|^PASS: [0-9]+ playground score checks$|--fixed-fps 35"
	"res://tests/swf_atlas_web_check.gd|^PASS: SwfAtlas non-Web"
	"res://tests/transition_timing_check.gd|^PASS: transition timing probe$"
	"res://tests/web_menu_ready_check.gd|^PASS web menu ready"
	"res://tests/round_host_check.gd|^PASS: [0-9]+ round host checks$"
	"res://tests/loading_wait_check.gd|^PASS: [0-9]+ loading wait checks$"
	"res://tests/score_warm_check.gd|^PASS: [0-9]+ score warm checks$||^SKIP: score warm checks"
	"res://tools/smoke_playthrough.gd|^PASS: smoke playthrough |--fixed-fps 35"
)
for suite in "${suites[@]}"; do
	IFS='|' read -r script pattern extra skip <<< "$suite"
	# shellcheck disable=SC2086
	output="$("$godot" --headless --path "$root" $extra --script "$script" 2>&1)"
	code=$?
	printf '%s\n' "$output"
	if [[ $code -ne 0 ]] || grep -qE '^(SCRIPT ERROR|ERROR):' <<<"$output"; then
		exit 1
	fi
	# A check that cannot run for a missing local pack reports SKIP (not a pass), and the
	# run continues: a clean checkout still succeeds without the original art.
	if [[ -n "$skip" ]] && grep -qE "$skip" <<<"$output"; then
		echo "SKIP: $script (local pack missing)"
		continue
	fi
	if ! grep -qE "$pattern" <<<"$output"; then
		exit 1
	fi
done