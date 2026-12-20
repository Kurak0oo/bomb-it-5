extends SceneTree


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var plan: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	for name in plan:
		var pack := PCKPacker.new()
		if pack.pck_start(args[1].path_join(name + ".pck")) != OK:
			quit(1)
			return
		for path in plan[name]:
			if pack.add_file(path, plan[name][path]) != OK:
				push_error("Cannot pack " + path)
				quit(1)
				return
		if pack.flush() != OK:
			quit(1)
			return
	quit()
