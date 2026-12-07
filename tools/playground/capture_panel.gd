extends Node
## Dev playground plugin: screenshots and recordings of the 700×510 stage, without the
## playground's UI or overlays (the stage viewport's own image).
##
## - Screenshot…: one PNG of the frame shown, to a file the person picks. With "Also the
##   Reference" and a reference loaded (Compare mode), the original's frame is saved next to it
##   as `<name>-reference.png`.
## - Record…: the next N frames from the frame shown, stepped one by one, as
##   `frame_00000.png`… in a folder the person picks; then `record.gif` and `record.mp4` when
##   ffmpeg is on the PATH (otherwise the PNGs alone, and the note says so).
## - Rolling buffer: the last S seconds of the play up to the session's furthest frame. The
##   history rebuilds any of those frames exactly, so "Go to buffer start" lets the person step
##   through them with the transport, and "Save buffer…" writes them as a recording does.
## Nothing is written anywhere the person did not pick.

const FPS := 35
const DEFAULT_FRAMES := 70
const DEFAULT_SECONDS := 10
const FRAME_NAME := "frame_%05d.png"

var playground = null
var reference_box: CheckBox
var frames_spin: SpinBox
var seconds_spin: SpinBox
var _dialog: FileDialog = null
## True while a recording or a buffer save is stepping frames.
var busy := false


func setup(playground_node) -> void:
	name = "Capture"
	playground = playground_node
	var section: VBoxContainer = playground.add_section("Capture", false)
	var shot_row := HBoxContainer.new()
	section.add_child(shot_row)
	shot_row.add_child(_button("Screenshot…", func() -> void: _ask(true, _on_shot_path)))
	reference_box = CheckBox.new()
	reference_box.text = "Also the Reference"
	reference_box.tooltip_text = "Compare mode: save the original's frame of the load point next to it"
	shot_row.add_child(reference_box)
	var record_row := HBoxContainer.new()
	section.add_child(record_row)
	frames_spin = _spin(1, 3500, DEFAULT_FRAMES, " frames")
	record_row.add_child(frames_spin)
	record_row.add_child(_button("Record…", func() -> void: _ask(false, _on_record_folder)))
	var buffer_row := HBoxContainer.new()
	section.add_child(buffer_row)
	seconds_spin = _spin(1, 120, DEFAULT_SECONDS, " s")
	buffer_row.add_child(seconds_spin)
	buffer_row.add_child(_button("Go to buffer start", func() -> void: playground.seek(buffer_range().x)))
	buffer_row.add_child(_button("Save buffer…", func() -> void: _ask(false, _on_buffer_folder)))


func _button(text: String, pressed: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.pressed.connect(pressed)
	return button


func _spin(low: int, high: int, value: int, suffix: String) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = low
	spin.max_value = high
	spin.value = value
	spin.suffix = suffix
	return spin


## The stage as drawn for the frame shown: waits for the next draw, then reads the 700×510
## viewport. Null when nothing is drawn (headless runs have no renderer).
func grab_stage() -> Image:
	# (headless: no draw ever happens, so frame_post_draw would never come)
	if DisplayServer.get_name() == "headless":
		return null
	await RenderingServer.frame_post_draw
	var texture: Texture2D = playground.viewport.get_texture()
	var image: Image = texture.get_image() if texture != null else null
	if image == null or image.is_empty():
		return null
	image.convert(Image.FORMAT_RGBA8)
	return image


## The reference image of the loaded capture, or null (free play, or no local reference).
func reference_image() -> Image:
	var peek = playground.get_node_or_null("ReferencePeek")
	if peek == null:
		for child in playground.get_children():
			if child.has_method("load_reference"):
				peek = child
	if peek == null:
		return null
	var texture = peek.get("_texture")
	return texture.get_image() if texture is Texture2D else null


## Save the frame shown as a PNG at `path` (and the reference next to it when asked and loaded).
func screenshot(path: String, with_reference := false) -> Error:
	var image := await grab_stage()
	if image == null:
		playground.note("Screenshot failed: the stage has no drawn image (is the window rendering?).")
		return ERR_UNAVAILABLE
	var error := image.save_png(path)
	if error != OK:
		playground.note("Screenshot failed: could not write %s (%s)." % [path, error_string(error)])
		return error
	var message := "Saved the stage at frame %d to %s." % [playground._game_frame(), path]
	if with_reference:
		var reference := reference_image()
		if reference == null:
			message += " No Reference to add: it exists only for a loaded capture with a local reference."
		else:
			var reference_path := path.get_basename() + "-reference.png"
			reference.save_png(reference_path)
			message += " Reference: %s." % reference_path
	playground.note(message)
	return OK


## Save `count` frames starting with the frame shown into `folder`, stepping one frame between
## them. Returns how many were saved.
func record(folder: String, count: int) -> int:
	if busy:
		return 0
	busy = true
	playground.set_playing(false)
	DirAccess.make_dir_recursive_absolute(folder)
	var saved := 0
	for index in count:
		if index > 0:
			await playground.step(1)
		var image := await grab_stage()
		if image == null or image.save_png(folder.path_join(FRAME_NAME % index)) != OK:
			break
		saved += 1
	busy = false
	return saved


## The rolling buffer's frames: the last `seconds_spin` seconds up to the furthest frame.
func buffer_range() -> Vector2i:
	var last: int = maxi(int(playground.head_frame), playground._game_frame())
	return Vector2i(maxi(0, last - int(seconds_spin.value) * FPS), last)


## Save the rolling buffer into `folder` and come back to the frame shown before.
func save_buffer(folder: String) -> int:
	var span := buffer_range()
	var back: int = playground._game_frame()
	playground.set_playing(false)
	await playground.seek(span.x)
	var saved := await record(folder, span.y - span.x + 1)
	await playground.seek(back)
	return saved


## Make record.gif and record.mp4 from the PNGs in `folder` with ffmpeg. Returns the files
## made (empty when ffmpeg is not found).
func encode(folder: String) -> PackedStringArray:
	var made := PackedStringArray()
	var input := folder.path_join("frame_%05d.png")
	var gif := folder.path_join("record.gif")
	if _ffmpeg(["-y", "-loglevel", "error", "-framerate", str(FPS), "-i", input, "-vf",
			"split[a][b];[a]palettegen[p];[b][p]paletteuse", gif]) == 0:
		made.append(gif)
	var video := folder.path_join("record.mp4")
	if _ffmpeg(["-y", "-loglevel", "error", "-framerate", str(FPS), "-i", input, "-c:v", "libx264",
			"-pix_fmt", "yuv420p", video]) == 0:
		made.append(video)
	return made


func _ffmpeg(args: Array) -> int:
	return OS.execute("ffmpeg", PackedStringArray(args))


func _finish(folder: String, saved: int, wanted: int) -> void:
	if saved == 0:
		playground.note("Nothing saved: the stage has no drawn image or %s is not writable." % folder)
		return
	var message := "Saved %d of %d frames to %s." % [saved, wanted, folder]
	var made := encode(folder)
	message += " Also %s." % ", ".join(made) if not made.is_empty() \
		else " No GIF or video: ffmpeg was not found on the PATH."
	playground.note(message)


func _on_shot_path(path: String) -> void:
	if not path.ends_with(".png"):
		path += ".png"
	screenshot(path, reference_box.button_pressed)


func _on_record_folder(folder: String) -> void:
	var wanted := int(frames_spin.value)
	_finish(folder, await record(folder, wanted), wanted)


func _on_buffer_folder(folder: String) -> void:
	var span := buffer_range()
	_finish(folder, await save_buffer(folder), span.y - span.x + 1)


## A native file dialog: a PNG file to save (`file`) or a folder to fill.
func _ask(file: bool, chosen: Callable) -> void:
	if busy:
		return
	if _dialog != null:
		_dialog.queue_free()
	_dialog = FileDialog.new()
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.use_native_dialog = true
	if file:
		_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
		_dialog.filters = PackedStringArray(["*.png ; PNG image"])
		_dialog.current_file = "stage-%05d.png" % playground._game_frame()
		_dialog.file_selected.connect(chosen)
	else:
		_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		_dialog.dir_selected.connect(chosen)
	add_child(_dialog)
	_dialog.popup_centered(Vector2i(800, 500))
