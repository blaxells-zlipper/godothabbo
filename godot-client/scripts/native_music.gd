extends Node
## Local synchronized Trax voices and the room jukebox editor. The server owns
## playback state, position, rights and disc ownership.
const Assets = preload("res://scripts/nitro_assets.gd")
const Trax = preload("res://scripts/trax_sequence.gd")
const Ui = preload("res://scripts/ui_lifecycle.gd")
const SAMPLE_ROOT := "res://../Pack Habboworld/cdm.habboworld.be/dcr/hof_furni/mp3"
var game
var backend
var room_id := 0
var sequence := 0
var reference_ms := 0
var playback_limit := 0
var lanes: Array = []
var source_files: Dictionary = {}
var editor
var latest: Dictionary = {}
var generation := 0
var busy := false
var preview_disk := 0

func _ready() -> void:
	set_process(false)
	backend.event_received.connect(receive)
	game.cms.session_reset.connect(reset)

static func sample_path(id: int) -> String:
	return Assets.external(SAMPLE_ROOT.path_join("sound_machine_sample_%d.mp3" % id))

func sample_duration(id: int) -> float:
	if not source_files.has(id):source_files[id] = game.audio.stream(sample_path(id))
	var found: AudioStream = source_files[id]
	return found.get_length() if found!=null else 0.0

func enter(id: int) -> void:
	reset()
	if id<=0:return
	room_id = id
	var token := generation
	var result: Dictionary = await backend.request("rooms.music.state",{})
	if token!=generation or int(result.get("roomId",0))!=room_id:return
	apply(result.get("playback",{}))

func reset() -> void:
	generation += 1
	room_id = 0
	busy = false
	preview_disk = 0
	latest.clear()
	if is_instance_valid(editor):Ui.retire(game.services.windows.get("jukebox"))
	editor = null
	stop()
	sequence = 0

func stop() -> void:
	for lane in lanes:
		lane.voice.stop()
		lane.voice.queue_free()
	lanes.clear()
	source_files.clear()
	set_process(false)

func apply(value: Dictionary) -> void:
	var id := int(value.get("sequence",0))
	if id<sequence:return
	if preview_disk>0:
		sequence = id
		return
	if not value.get("playing",false):
		stop()
		sequence = id
		return
	if id<=0 or id==sequence:return
	var song: Dictionary = value.get("song",{})
	sequence = id
	play(song,int(value.get("positionMs",0)))

func play(song: Dictionary,position: int) -> void:
	stop()
	var audio := Trax.compile(str(song.get("track","")),sample_duration)
	if audio.has("error"):return
	reference_ms = Time.get_ticks_msec()-maxi(0,position)
	playback_limit = mini(int(audio.duration),maxi(1,int(song.get("length",audio.duration))))
	for channel in audio.channels:
		var voice := AudioStreamPlayer.new()
		voice.bus = "Trax"
		add_child(voice)
		lanes.append({"runs":channel,"voice":voice,"index":0,"loop":-1})
	set_process(true)
	advance(Time.get_ticks_msec())

func _process(_delta: float) -> void:advance(Time.get_ticks_msec())

func advance(stamp: int) -> void:
	var offset := float(stamp-reference_ms)/1000.0
	if offset>=playback_limit:
		for lane in lanes:lane.voice.stop()
		set_process(false)
		if preview_disk>0:end_preview()
		return
	for lane in lanes:
		var runs: Array = lane.runs
		while int(lane.index)<runs.size() and offset>=float(runs[int(lane.index)].end):
			lane.index = int(lane.index)+1
			lane.loop = -1
			lane.voice.stop()
		if int(lane.index)>=runs.size():continue
		var run: Dictionary = runs[int(lane.index)]
		if int(run.id)<=0 or float(run.duration)<=0:continue
		var relative := maxf(0,offset-float(run.start))
		var loop := floori(relative/float(run.period))
		if loop==int(lane.loop):continue
		lane.loop = loop
		var seek := fposmod(relative,float(run.period))
		if seek>=float(run.duration):continue
		lane.voice.stream = source_files[int(run.id)]
		lane.voice.play(seek)

func sound_block(object, previous: String) -> AudioStreamPlayer:
	if not is_instance_valid(object) or previous==str(object.server_state) or str(object.data.get("logicType",""))!="furniture_soundblock":return null
	var sample: Dictionary = object.data.get("logic",{}).get("soundSample",{})
	var id := int(sample.get("id",0))
	if id<=0:return null
	return game.audio.play(sample_path(id),"Furniture",pitch(float(object.grid.z),bool(sample.get("noPitch",false))))

static func pitch(height: float,no_pitch: bool) -> float:
	if no_pitch:return 1.0
	var semitones := height*2.0
	if semitones>12.0:semitones = minf(0.0,-12.0+semitones-13.0)
	return pow(2.0,semitones/12.0)

func receive(topic: String,data: Dictionary) -> void:
	if room_id<=0 or int(data.get("roomId",0))!=room_id:return
	if topic=="rooms.music.playback":
		var playback: Dictionary = data.get("playback",{})
		apply(playback)
		latest.playback = playback
		if is_instance_valid(editor):editor_refresh()
	elif topic=="rooms.music.playlist" or topic=="rooms.item" and (int(data.get("itemId",0))==int(latest.get("jukeboxId",0))):
		if is_instance_valid(editor) and not busy:refresh()

func open(result: Dictionary) -> void:
	if int(result.get("roomId",0))!=room_id:return
	apply(result.get("playback",{}))
	latest = result
	editor = game.services.window("jukebox","Jukebox",Vector2i(680,425))
	game.services.windows.jukebox.close_requested.connect(func():
		editor = null
		if preview_disk>0:end_preview())
	editor_refresh()

func editor_refresh() -> void:
	if not is_instance_valid(editor):return
	for child in editor.get_children():
		editor.remove_child(child)
		child.queue_free()
	if int(latest.get("jukeboxId",0))<=0:
		game.services.note(editor,"La sala ya no tiene un jukebox.")
		return
	var playback: Dictionary = latest.get("playback",{})
	var current: Dictionary = playback.get("song",{})
	var editable := bool(latest.get("canEdit",false))
	var columns: HBoxContainer = game.services.row(editor)
	columns.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var library := VBoxContainer.new()
	library.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(library)
	library.visible = editable
	var queue := VBoxContainer.new()
	queue.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(queue)
	var playlist: Array = latest.get("playlist",[])
	game.services.note(queue,"Lista de reproducción · %d/%d" % [playlist.size(),int(latest.get("capacity",0))])
	game.services.note(queue,"Sonando · "+str(current.get("name","")) if playback.get("playing",false) else "Detenido")
	var queued := song_list(playlist)
	queue.add_child(queued)
	if not editable:return
	var queue_actions: HBoxContainer = game.services.row(queue)
	game.services.button(queue_actions,"Retirar disco",func():choose("remove",queued))
	game.services.note(library,"Mis discos")
	var owned := song_list(latest.get("inventory",[]))
	library.add_child(owned)
	var buttons: HBoxContainer = game.services.row(library)
	game.services.button(buttons,"Añadir disco",func():choose("add",owned))
	game.services.button(buttons,"Detener muestra" if preview_disk>0 else "Escuchar disco",func():
		if preview_disk>0:end_preview()
		else:choose("preview",owned))
	var playing: bool = playback.get("playing",false)
	var toggle: Button = game.services.button(queue_actions,"Detener" if playing else "Reproducir",func():act("toggle",{"playing":not playing}))
	toggle.disabled = playlist.is_empty()

func song_list(songs: Array) -> ItemList:
	var result := ItemList.new()
	result.custom_minimum_size.y = 110
	result.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for song in songs:
		var index := result.add_item("%s  ·  %s" % [str(song.name),str(song.author)])
		result.set_item_metadata(index,int(song.itemId))
	return result

func choose(action: String,list: ItemList) -> void:
	var selected := list.get_selected_items()
	if selected.is_empty():return
	var item := int(list.get_item_metadata(selected[0]))
	if action=="preview":start_preview(item)
	else:act(action,{"itemId":item})

func start_preview(disk: int) -> void:
	var token := generation
	var result: Dictionary = await backend.request("rooms.music.preview",{"itemId":disk})
	if token!=generation or not is_instance_valid(editor) or not Ui.current(editor):return
	if result.has("error"):
		game.status.text = "No se pudo escuchar este disco."
		return
	preview_disk = disk
	play(result.song,0)
	editor_refresh()

func end_preview() -> void:
	if preview_disk<=0:return
	preview_disk = 0
	stop()
	editor_refresh()
	if room_id<=0:return
	var token := generation
	var resumed: Dictionary = await backend.request("rooms.music.state",{})
	if token!=generation or preview_disk>0 or int(resumed.get("roomId",0))!=room_id:return
	var state: Dictionary = resumed.get("playback",{})
	if int(state.get("sequence",0))<sequence:return
	sequence = -1
	apply(state)
	latest.playback = state
	editor_refresh()

func act(method: String,params: Dictionary) -> Dictionary:
	if busy or room_id<=0:return {"error":"jukebox_busy"}
	busy = true
	var token := generation
	params.jukeboxId = int(latest.get("jukeboxId",0))
	var result: Dictionary = await backend.request("rooms.music."+method,params)
	if token!=generation:return {"cancelled":true}
	busy = false
	if result.has("error"):
		game.status.text = {"jukebox_playlist_full":"La lista está llena.","room_rights_required":"La sala requiere permisos para editar la música.","jukebox_empty":"Añade un disco para reproducir música.","soundtrack_unavailable":"El disco carece de una pista válida."}.get(str(result.error),"No se pudo actualizar el jukebox.")
		return result
	receive_state(result)
	return result

func refresh() -> void:
	var token := generation
	var result: Dictionary = await backend.request("rooms.music.state",{"editor":true})
	if token==generation and not result.has("error"):receive_state(result)

func receive_state(result: Dictionary) -> void:
	if int(result.get("roomId",0))!=room_id:return
	latest = result
	apply(result.get("playback",{}))
	editor_refresh()
