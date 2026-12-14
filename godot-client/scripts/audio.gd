extends Node
## Original audio with a shared bounded voice pool and persisted device settings.
const Assets = preload("res://scripts/nitro_assets.gd")
var settings_path := "user://audio.cfg"
var streams: Dictionary = {}
var recent: Array[String] = []
var voices: Array[AudioStreamPlayer] = []
var levels := {"Master":1.0,"Music":.55,"Effects":.45}
var account_levels := {"System":1.0,"Furniture":1.0,"Trax":1.0}
var account_revision := 0
var muted := false
const MAX_VOICES := 12
const MAX_STREAMS := 64

func _ready() -> void:
	for name in ["Music","Effects"]:
		if AudioServer.get_bus_index(name) < 0:
			AudioServer.add_bus(); AudioServer.set_bus_name(AudioServer.bus_count-1,name); AudioServer.set_bus_send(AudioServer.bus_count-1,"Master")
	for name in account_levels:
		if AudioServer.get_bus_index(name) < 0:
			AudioServer.add_bus();AudioServer.set_bus_name(AudioServer.bus_count-1,name)
		AudioServer.set_bus_send(AudioServer.get_bus_index(name),"Music" if name == "Trax" else "Effects")
	load_settings()

func load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(settings_path) == OK:
		for name in levels: levels[name] = clampf(float(config.get_value("levels",name,levels[name])),0,1)
		muted = bool(config.get_value("levels","muted",false))
	apply()

func apply() -> void:
	for name in levels:
		var index := AudioServer.get_bus_index(name)
		if index >= 0:
			AudioServer.set_bus_volume_db(index,linear_to_db(maxf(.0001,levels[name])))
			AudioServer.set_bus_mute(index,(muted if name == "Master" else false) or levels[name] <= 0)
	for name in account_levels:
		var index := AudioServer.get_bus_index(name)
		if index >= 0:
			AudioServer.set_bus_volume_db(index,linear_to_db(maxf(.0001,account_levels[name])))
			AudioServer.set_bus_mute(index,account_levels[name] <= 0)

func apply_account_preferences(values: Dictionary) -> void:
	# Original SoundManager keeps system/furni/trax as independent gains.
	# Device mute and local gains remain independent of this account's SQL data.
	for entry in [["System","volume_system","system"],["Furniture","volume_furni","furniture"],["Trax","volume_trax","music"]]:
		if values.has(entry[1]) or values.has(entry[2]):account_levels[entry[0]] = clampf(float(values.get(entry[1],values.get(entry[2],100)))/100.0,0,1)
	account_revision += 1;apply()

func save_settings() -> void:
	var config := ConfigFile.new()
	for name in levels: config.set_value("levels",name,levels[name])
	config.set_value("levels","muted",muted); config.save(settings_path)

func set_level(bus: String, value: float) -> void:
	if not levels.has(bus): return
	levels[bus] = clampf(value,0,1); apply(); save_settings()

func set_muted(value: bool) -> void:
	muted = value; apply(); save_settings()

func stream(path: String) -> AudioStream:
	if path.is_empty() or not FileAccess.file_exists(path): return null
	path = ProjectSettings.globalize_path(path).simplify_path()
	if not streams.has(path):
		var decoded: AudioStream
		if path.ends_with(".ogg"): decoded = AudioStreamOggVorbis.load_from_file(path)
		elif path.ends_with(".mp3"): decoded = AudioStreamMP3.load_from_file(path)
		if decoded == null:return null
		streams[path] = decoded
	recent.erase(path);recent.append(path)
	while recent.size() > MAX_STREAMS:streams.erase(recent.pop_front())
	return streams.get(path)

func play(path: String, bus := "System", pitch := 1.0) -> AudioStreamPlayer:
	if not account_levels.has(bus):return null
	# AudioStreamPlayer.stop() does not emit finished. Retire stopped players
	# explicitly so interrupted sounds cannot exhaust the shared pool forever.
	for voice in voices.duplicate():
		if not is_instance_valid(voice) or voice.is_queued_for_deletion():voices.erase(voice)
		elif not voice.playing:voices.erase(voice);voice.queue_free()
	if muted or voices.size() >= MAX_VOICES: return null
	var source := stream(path)
	if source == null: return null
	var voice := AudioStreamPlayer.new(); voice.stream = source; voice.bus = bus; voice.pitch_scale = clampf(pitch,.01,16.0)
	add_child(voice); voices.append(voice)
	voice.finished.connect(func():voices.erase(voice); voice.queue_free())
	voice.play(); return voice

func stop_effects() -> void:
	for voice in voices:
		if is_instance_valid(voice): voice.stop(); voice.queue_free()
	voices.clear()

func release() -> void:
	stop_effects()
	streams.clear();recent.clear()
	account_levels = {"System":1.0,"Furniture":1.0,"Trax":1.0};account_revision += 1;apply()

func show_settings(game) -> void:
	var content = game.services.window("audio","Sonido",Vector2i(460,330))
	var toggle := CheckBox.new(); toggle.text = "Silenciar todo"; toggle.button_pressed = muted
	content.add_child(toggle); toggle.toggled.connect(set_muted)
	for pair in [["Master","Volumen general"],["Music","Música"],["Effects","Efectos"]]:
		game.services.note(content,pair[1])
		var slider := HSlider.new(); slider.min_value = 0; slider.max_value = 1; slider.step = .01; slider.value = levels[pair[0]]
		content.add_child(slider); var bus: String = pair[0]
		slider.value_changed.connect(func(value):set_level(bus,value))
	game.services.button(content,"Probar sonido",func():play(Assets.external("res://../Pack Habboworld/cdm.habboworld.be/assets/sounds/credits.mp3")))
