extends RefCounted
## Temporary, local frame and action trace for the selected playtest account.
const ACCOUNT_ID := 4275
const ACCOUNT_NAME := "Pimp"
const MAX_SESSION_US := 3600000000
var file: FileAccess
var origin := 0
var last_frame := 0
var last_write := 0
var rows := PackedStringArray()
var write_task := -1

func start(identity: Dictionary) -> void:
	if int(identity.get("userId",0)) != ACCOUNT_ID or str(identity.get("username","")) != ACCOUNT_NAME:
		stop("account_changed")
		return
	if active():return
	if "--no-pimp-fps" in OS.get_cmdline_user_args():return
	var local := OS.get_environment("LOCALAPPDATA")
	var directory := local.path_join("HittyNative/logs/performance") if not local.is_empty() else "user://performance"
	if DirAccess.make_dir_recursive_absolute(directory) != OK:return
	var stamp := Time.get_datetime_string_from_system(true).replace(":","-")
	var path := directory.path_join("pimp-%s-%d-%d.tsv" % [stamp,OS.get_process_id(),Time.get_ticks_msec()])
	file = FileAccess.open(path,FileAccess.WRITE)
	if file == null:return
	origin = Time.get_ticks_usec()
	last_frame = origin
	last_write = origin
	file.store_line("session_us\tkind\taction\troom\tframe_us\tengine_fps\tdetail")
	action("connected")
	flush(origin)

func active() -> bool:
	return file != null

func frame(room: int) -> void:
	if file == null:return
	var now := Time.get_ticks_usec()
	rows.append("%d\tframe\t\t%d\t%d\t%d\t" % [now-origin,room,now-last_frame,Engine.get_frames_per_second()])
	last_frame = now
	if now-last_write >= 1000000:flush(now)
	if now-origin >= MAX_SESSION_US:stop("time_limit")

func action(name: String,room := 0,detail := "") -> void:
	if file == null:return
	rows.append("%d\taction\t%s\t%d\t\t\t%s" % [Time.get_ticks_usec()-origin,name,room,detail])

func flush(now: int) -> void:
	if rows.is_empty():return
	if write_task != -1:
		if not WorkerThreadPool.is_task_completed(write_task):return
		finish_write()
	var batch := "\n".join(rows)+"\n"
	rows.clear()
	last_write = now
	write_task = WorkerThreadPool.add_task(write_batch.bind(file,batch),false,"Write playtest frame trace")

static func write_batch(destination: FileAccess, batch: String) -> void:
	destination.store_string(batch)
	destination.flush()

func finish_write() -> void:
	if write_task == -1:return
	WorkerThreadPool.wait_for_task_completion(write_task)
	write_task = -1

func stop(reason: String) -> void:
	if file == null:return
	action(reason)
	finish_write()
	flush(Time.get_ticks_usec())
	finish_write()
	file.close()
	file = null
