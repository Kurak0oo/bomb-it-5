param(
    [string]$Godot = (Join-Path $PSScriptRoot '../.scratch/godot-4.5/Godot_v4.5-stable_win64_console.exe')
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$version = & $Godot --version
if ($LASTEXITCODE -ne 0 -or "$version" -notmatch '^4\.5\.') {
    throw "Checks require Godot 4.5; received: $version"
}

$suites = @(
    @{ Script = 'res://tests/command_boundary_check.gd'; Success = '^PASS: \d+ command boundary checks$' }
    @{ Script = 'res://tests/scheduler_check.gd'; Success = '^PASS: \d+ scheduler checks$' }
    @{ Script = 'res://tests/bomb_simulation_check.gd'; Success = '^PASS: \d+ bomb simulation checks$' }
    @{ Script = 'res://tests/round_play_check.gd'; Success = '^PASS: \d+ round play checks$' }
    @{ Script = 'res://tests/round_regression_check.gd'; Success = '^PASS: \d+ round regression checks$' }
    @{ Script = 'res://tests/fidelity_check.gd'; Success = '^PASS: \d+ fidelity checks$' }
    @{ Script = 'res://tests/game_scene_check.gd'; Success = '^PASS: \d+ game scene checks$' }
    @{ Script = 'res://tests/actor_display_check.gd'; Success = '^PASS: \d+ actor display checks$'; Skip = '^SKIP: actor display checks' }
    @{ Script = 'res://tests/walk_stop_check.gd'; Success = '^PASS: \d+ walk stop checks$'; Skip = '^SKIP: walk stop check needs the local actors pack' }
    @{ Script = 'res://tests/mode_seam_check.gd'; Success = '^PASS: \d+ mode seam checks$' }
    @{ Script = 'res://tests/layout_check.gd'; Success = '^PASS: \d+ layout checks$' }
    @{ Script = 'res://tests/session_check.gd'; Success = '^PASS: \d+ session checks$' }
    @{ Script = 'res://tests/game_board_check.gd'; Success = '^PASS: \d+ game board checks$' }
    @{ Script = 'res://tests/flow_scene_check.gd'; Success = '^PASS: \d+ flow scene checks$' }
    @{ Script = 'res://tests/start_error_check.gd'; Success = '^PASS: \d+ start error checks$' }
    @{ Script = 'res://tests/capture_focus_check.gd'; Success = '^PASS: \d+ capture focus checks$' }
    @{ Script = 'res://tests/round_start_hitch_check.gd'; Success = '^PASS: \d+ round start hitch checks \(worst frame [0-9.]+ ms\)$'; Skip = '^SKIP: round start hitch checks' }
    @{ Script = 'res://tests/difficulty_check.gd'; Success = '^PASS: \d+ difficulty checks$' }
    @{ Script = 'res://tests/controls_check.gd'; Success = '^PASS: \d+ controls checks$' }
    @{ Script = 'res://tests/touch_feedback_check.gd'; Success = '^PASS: \d+ touch feedback checks$' }
    @{ Script = 'res://tests/looks_check.gd'; Success = '^PASS: \d+ looks checks$' }
    @{ Script = 'res://tests/dress_up_check.gd'; Success = '^PASS: \d+ dress-up checks$' }
    @{ Script = 'res://tests/dress_up_after_game_check.gd'; Success = '^PASS: \d+ dress-up after game checks$' }
    @{ Script = 'res://tests/kill_check.gd'; Success = '^PASS: \d+ kill checks$' }
    @{ Script = 'res://tests/green_zone_check.gd'; Success = '^PASS: \d+ green zone checks$' }
    @{ Script = 'res://tests/respawn_input_check.gd'; Success = '^PASS: \d+ respawn input checks$' }
    @{ Script = 'res://tests/pac_man_check.gd'; Success = '^PASS: \d+ pac-man checks$' }
    @{ Script = 'res://tests/stage_features_check.gd'; Success = '^PASS: \d+ stage feature checks$' }
    @{ Script = 'res://tests/art_catalog_check.gd'; Success = '^PASS: \d+ art catalogue checks' }
    @{ Script = 'res://tests/hitmove_check.gd'; Success = '^PASS: \d+ hitmove checks$' }
    @{ Script = 'res://tests/audio_check.gd'; Success = '^PASS: \d+ audio checks$' }
    @{ Script = 'res://tests/audio_exit_check.gd'; Success = '^PASS: audio exit checks$' }
    @{ Script = 'res://tests/web_phone_check.gd'; Success = '^PASS: web phone checks$' }
    @{ Script = 'res://tests/sheet_fetch_check.gd'; Success = '^PASS: \d+ sheet fetch checks$' }
    @{ Script = 'res://tests/swf_atlas_web_path_check.gd'; Success = '^PASS: \d+ swf atlas web path checks$' }
    @{ Script = 'res://tests/web_pack_check.gd'; Success = '^PASS: web pack checks$' }
    @{ Script = 'res://tests/web_prefetch_check.gd'; Success = '^PASS: web prefetch '; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/settings_data_check.gd'; Success = '^PASS: \d+ settings data checks$' }
    @{ Script = 'res://tests/quality_check.gd'; Success = '^PASS: \d+ quality checks$' }
    @{ Script = 'res://tests/ai_trace_check.gd'; Success = '^PASS: \d+ ai trace checks$' }
    @{ Script = 'res://tests/avm_random_check.gd'; Success = '^PASS: \d+ avm random checks$' }
    @{ Script = 'res://tests/session_file_check.gd'; Success = '^PASS: \d+ session file checks$' }
    @{ Script = 'res://tests/state_image_check.gd'; Success = '^PASS: \d+ state image checks$' }
    @{ Script = 'res://tests/case_runner_resume_check.gd'; Success = '^PASS: \d+ case runner resume checks$' }
    @{ Script = 'res://tools/playthrough_check.gd'; Success = '^PASS: \d+ full-board playthrough checks ' }
    @{ Script = 'res://tests/touch_input_check.gd'; Success = '^PASS: \d+ touch input checks$' }
    @{ Script = 'res://tests/unlock_tip_outfit_check.gd'; Success = '^PASS: \d+ unlock tip outfit checks \(\d+ combinations\)$'; Skip = '^SKIP: unlock tip outfit checks' }
    @{ Script = 'res://tests/playground_check.gd'; Success = '^PASS: \d+ playground checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_features_check.gd'; Success = '^PASS: \d+ playground feature checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/unlock_tip_timeline_check.gd'; Success = '^PASS: \d+ unlock tip timeline checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_plugins_check.gd'; Success = '^PASS: \d+ playground plugin checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_tools_check.gd'; Success = '^PASS: \d+ playground tool checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_screen_check.gd'; Success = '^PASS: \d+ playground screen checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/phone_fit_check.gd'; Success = '^PASS: \d+ phone fit checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/settings_hub_check.gd'; Success = '^PASS: \d+ settings hub checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_free_play_check.gd'; Success = '^PASS: \d+ playground free play checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_compare_mode_check.gd'; Success = '^PASS: \d+ playground compare mode checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_session_check.gd'; Success = '^PASS: \d+ playground session checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/playground_capture_check.gd'; Success = '^PASS: \d+ playground capture checks$'; Skip = '^SKIP: playground capture checks'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/history_memory_check.gd'; Success = '^PASS: \d+ history memory checks$'; Skip = '^SKIP: history memory check'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/history_exactness_check.gd'; Success = '^PASS: \d+ history exactness checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/history_display_check.gd'; Success = '^PASS: \d+ history display checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/ai_batch_check.gd'; Success = '^PASS ai batch' }
    @{ Script = 'res://tests/atlas_data_check.gd'; Success = '^PASS atlas_data_check' }
    @{ Script = 'res://tests/board_art_check.gd'; Success = '^PASS board art' }
    @{ Script = 'res://tests/live_apply_check.gd'; Success = '^PASS live apply' }
    @{ Script = 'res://tests/next_level_flash_check.gd'; Success = '^PASS: next_level_flash_check$' }
    @{ Script = 'res://tests/playground_score_check.gd'; Success = '^PASS: \d+ playground score checks$'; Args = @('--fixed-fps', '35') }
    @{ Script = 'res://tests/swf_atlas_web_check.gd'; Success = '^PASS: SwfAtlas non-Web' }
    @{ Script = 'res://tests/transition_timing_check.gd'; Success = '^PASS: transition timing probe$' }
    @{ Script = 'res://tests/web_menu_ready_check.gd'; Success = '^PASS web menu ready' }
    @{ Script = 'res://tests/round_host_check.gd'; Success = '^PASS: \d+ round host checks$' }
    @{ Script = 'res://tests/loading_wait_check.gd'; Success = '^PASS: \d+ loading wait checks$' }
    @{ Script = 'res://tests/score_warm_check.gd'; Success = '^PASS: \d+ score warm checks$'; Skip = '^SKIP: score warm checks' }
    @{ Script = 'res://tools/smoke_playthrough.gd'; Success = '^PASS: smoke playthrough '; Args = @('--fixed-fps', '35') }
)
foreach ($suite in $suites) {
    $extra = if ($suite.Args) { $suite.Args } else { @() }
    $output = & $Godot --headless --path $projectRoot @extra --script $suite.Script 2>&1
    $checkExitCode = $LASTEXITCODE
    $output | ForEach-Object { Write-Output $_ }
    if ($checkExitCode -ne 0 -or ($output -match '^(SCRIPT ERROR|ERROR):')) {
        exit 1
    }
    # A check that cannot run for a missing local pack reports SKIP (not a pass), and the
    # run continues: a clean checkout still succeeds without the original art.
    if ($suite.Skip -and ($output -match $suite.Skip)) {
        Write-Output "SKIP: $($suite.Script) (local pack missing)"
        continue
    }
    if (-not ($output -match $suite.Success)) {
        exit 1
    }
}
exit 0
