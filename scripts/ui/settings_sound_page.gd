extends Control
## The Settings hub's SOUND & DISPLAY tab (checkpoint 6, C6-S3, #95; the owner's mockup
## 02-Sound-and-Display; owner's decision 2026-12-16: sliders and vibration). MUSIC and SOUND FX
## are 0-100% levels (OriginalAudio `set_music_level` / `set_sound_level`, saved as SaveStore
## `music_level` / `sound_level`); the original's on/off switches still mute and unmute without
## losing the level. VIBRATION turns the phone's buzz on a bomb press and a hit on or off
## (Haptics, SaveStore `vibration`; a real phone only). QUALITY is the original's stage quality
## (Quality: LOW / MEDIUM / HIGH, for this session, as the original's own switch).
## RESET DEFAULTS puts back 100%, 100%, ON and HIGH.

const HubWidgets = preload("res://scripts/ui/hub_widgets.gd")
const HubDraw = preload("res://scripts/ui/hub_draw.gd")
const Haptics = preload("res://scripts/haptics.gd")
const Quality = preload("res://scripts/quality.gd")

const QUALITIES: Array[StringName] = [&"low", &"medium", &"high"]
const QUALITY_CAPTIONS: Array[String] = ["LOW", "MID", "HIGH"]
const ROWS := 4
const ICON := 120.0

var store: RefCounted
var audio: Node
var music: HubWidgets.LevelSlider
var sound: HubWidgets.LevelSlider
var vibration: HubWidgets.Toggle
var quality: HubWidgets.Segmented
var reset_button: BaseButton
var _box := Rect2()


func _init(save_store: RefCounted, original_audio: Node) -> void:
	store = save_store
	audio = original_audio
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	music = HubWidgets.LevelSlider.new(0, 100, int(audio.music_level))
	music.name = "Music"
	music.changed.connect(func(level: int) -> void: audio.set_music_level(level))
	add_child(music)
	sound = HubWidgets.LevelSlider.new(0, 100, int(audio.sound_level))
	sound.name = "SoundFx"
	sound.changed.connect(func(level: int) -> void: audio.set_sound_level(level))
	# A short sound at the new level when the finger lets go, so the level can be heard.
	sound.released.connect(func(_level: int) -> void: audio.menu_press())
	add_child(sound)
	vibration = HubWidgets.Toggle.new(bool(store.vibration))
	vibration.name = "Vibration"
	vibration.toggled_to.connect(_set_vibration)
	add_child(vibration)
	quality = HubWidgets.Segmented.new(QUALITIES, QUALITY_CAPTIONS, Quality.level)
	quality.name = "Quality"
	quality.changed.connect(_set_quality)
	add_child(quality)
	reset_button = HubWidgets.ResetPill.new("RESET DEFAULTS")
	reset_button.name = "ResetDefaults"
	reset_button.pressed.connect(reset_defaults)
	add_child(reset_button)


func _set_vibration(on: bool) -> void:
	store.vibration = on
	Haptics.enabled = on
	store.save_file()
	if on: Haptics.pulse(Haptics.BOMB_MS)


func _set_quality(level: StringName) -> void:
	Quality.level = level
	if is_inside_tree(): Quality.apply(get_viewport())


func reset_defaults() -> void:
	store.reset_sound_display()
	store.save_file()
	# Read the defaults first: each level setter saves both levels as the audio has them.
	var music_default := int(store.music_level)
	var sound_default := int(store.sound_level)
	audio.set_music_level(music_default)
	audio.set_sound_level(sound_default)
	Haptics.enabled = bool(store.vibration)
	music.set_value(music_default)
	sound.set_value(sound_default)
	vibration.set_on(bool(store.vibration))
	quality.set_value(&"high")
	_set_quality(&"high")


## The values may have changed elsewhere (the original's switches): show them as they are.
func sync() -> void:
	music.set_value(int(audio.music_level))
	sound.set_value(int(audio.sound_level))
	vibration.set_on(bool(store.vibration))
	quality.set_value(Quality.level)


func row_rect(index: int) -> Rect2:
	var h := _box.size.y / ROWS
	return Rect2(Vector2(_box.position.x, _box.position.y + h * index), Vector2(_box.size.x, h))


func layout(area: Vector2) -> void:
	size = area
	_box = Rect2(Vector2(4, 4), Vector2(area.x - 8, area.y - 96))
	# Clear of the longest label (VIBRATION, from x 175 at 46 units).
	var control_x := 175.0 + HubDraw.text_width("VIBRATION", 46) + 36.0
	for i in ROWS:
		var row := row_rect(i)
		var cy := row.get_center().y
		match i:
			0, 1:
				var slider: Control = music if i == 0 else sound
				slider.size = Vector2(row.end.x - 28 - control_x, 64)
				slider.position = Vector2(control_x, cy - 32)
			2:
				vibration.size = Vector2(220, 78)
				vibration.position = Vector2(row.end.x - 40 - vibration.size.x, cy - 39)
			3:
				quality.size = Vector2(minf(500.0, row.end.x - 28 - control_x), 78)
				quality.position = Vector2(row.end.x - 24 - quality.size.x, cy - 39)
	reset_button.size = Vector2(380, 56)
	reset_button.position = Vector2((area.x - reset_button.size.x) * 0.5, area.y - reset_button.size.y - 8)
	queue_redraw()


func _draw() -> void:
	HubDraw.fill(self, _box.grow(3.0), 40.0, HubWidgets.ROW_LINE)
	HubDraw.fill(self, _box, 38.0, HubWidgets.ROW_FILL, Color("f6e7c8"))
	var labels := ["MUSIC", "SOUND FX", "VIBRATION", "QUALITY"]
	for i in ROWS:
		var row := row_rect(i)
		var c := Vector2(row.position.x + 90, row.get_center().y)
		match i:
			0: HubDraw.music_notes(self, c, ICON)
			1: HubDraw.speaker(self, c + Vector2(8, 0), ICON, Color("43a3ff"), Color("1f73c9"))
			2: HubDraw.phone(self, c, ICON)
			3: HubDraw.picture(self, c, ICON)
		HubDraw.text_left(self, Vector2(row.position.x + 175, row.get_center().y), labels[i], 46, HubWidgets.LABEL,
			Color(0, 0, 0, 0), 0)
		if i > 0:
			draw_line(Vector2(row.position.x + 20, row.position.y), Vector2(row.end.x - 20, row.position.y), HubWidgets.ROW_LINE, 3.0, true)
