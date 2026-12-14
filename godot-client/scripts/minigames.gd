extends Node
## Native windows; the existing game services own rules, matchmaking and scores.
const GameAssets = preload("res://scripts/minigame_assets.gd")
const GAME_LABELS := {"snowstorm":"SnowStorm","battleball":"BattleBall","lido":"Lido Diving"}
const Ui = preload("res://scripts/ui_lifecycle.gd")
var game
var kind := ""
var window: Window
var canvas: Control
var art
var state: Dictionary = {}
var frames: Array = []
var commands: Array = []
var busy := false
var active := false
var generation := 0
var sequence := 0
var elapsed := 0.0
var received := 0.0
var stamp := 0.0
var clock_offset := 0.0
var clock_ready := false
var last_time := 0.0
var lobby: VBoxContainer
var stage: Label
var scores: Label
var message: Label
var roster: ItemList
var action_row: HBoxContainer
var play_button: Button
var practice_button: Button
var rematch_button: Button
var power_button: Button
var reload_button: Button
var team_button: Button
var suit_button: Button
var queue_button: Button
var pool_button: Button
var dive_controls: HBoxContainer
var rating_controls: HBoxContainer
var chat: LineEdit
var instructions: Label
var sound := true
var audio: AudioStreamPlayer
var music: AudioStreamPlayer
var last_stage := ""
var last_sound := 0.0
var last_error := ""
var native_transport := false

func native_game(id: String) -> bool:
	return id in ["snowstorm","battleball","lido"] and (native_transport if active and id == kind else game.native_room.enabled or game.cms.native.online)

func connected(id: String) -> bool:
	return game.cms.session_active and (game.cms.native.online if native_game(id) else game.net.online)

static func native_error(error: String) -> String:
	if error in ["native_minigames_not_enabled","minigame_authority_pending","minigame_storage_order_migration_required","minigame_state_invalid","minigame_storage_missing","minigame_state_streaming_pending","minigame_scope_invalid"]:return "Este juego no está disponible en este momento."
	if error in ["snowstorm_arenas_full","battleball_arenas_full"]:return "Todas las arenas están ocupadas. Inténtalo en un momento."
	if error in ["native_minigame_session_required","native_minigame_session_changed_after_commit","account_unavailable","account_owned_by_legacy_service"]:return "Vuelve a iniciar sesión para entrar al juego."
	if error == "minigame_rate_limited":return "Espera un momento antes de hacer otra acción."
	if error in ["snowstorm_invalid_destination","battleball_invalid_tile"]:return "Elige una casilla válida del escenario."
	if error == "battleball_team_full":return "Ese equipo está completo."
	if error == "battleball_invalid_team":return "Elige uno de los equipos disponibles."
	if error == "lido_swimsuit_required":return "Ponte un bañador antes de entrar al trampolín."
	if error == "lido_leave_water_first":return "Sal del agua para cambiarte."
	if error == "lido_vote_unavailable":return "La votación de ese salto no está disponible."
	if error in ["lido_full","lido_queue_full"]:return "La piscina o la cola están completas. Inténtalo en un momento."
	if error == "lido_queue_unreachable":return "Acércate a la cola del trampolín desde la terraza."
	if error == "database_commit_uncertain":return "No se confirmó la acción. Actualiza la partida antes de repetirla."
	return "No se pudo completar la acción. Comprueba la conexión e inténtalo de nuevo."

func available_games() -> Array:
	var result: Dictionary = await game.cms.native.request("games.list")
	return result.get("games",[]).filter(func(id):return GAME_LABELS.has(id) and GameAssets.can_load(str(id)))

func show_launcher() -> void:
	if not game.cms.native.online:game.show_connect();return
	var content: VBoxContainer = game.services.window("games","Juegos",Vector2i(350,245),true)
	var feedback: Label = game.services.note(content,"Cargando juegos…")
	var available := await available_games()
	if not Ui.current(content):return
	feedback.text = "Los juegos no están disponibles en esta instalación." if available.is_empty() else "Elige un juego."
	for id in available:
		game.services.button(content,GAME_LABELS[id],func():
			Ui.retire(content.get_window())
			open(str(id)))

func label(parent: Node, text := "") -> Label:
	var item := Label.new(); item.text = text
	parent.add_child(item)
	return item

func button(parent: Node, text: String, action: Callable) -> Button:
	return game.add_button(parent,text,action)

func open(id: String) -> void:
	if not connected(id): game.show_connect(); return
	var chosen_native := native_game(id)
	if active:
		if kind == id: window.grab_focus(); return
		await close()
	generation += 1
	native_transport = chosen_native
	kind = id; active = true; busy = false; commands.clear(); frames.clear(); state.clear()
	sequence = 0; clock_ready = false; last_time = 0; last_stage = ""; elapsed = 0
	art = GameAssets.new(); art.configure(game,kind)
	window = Window.new()
	window.title = {"battleball":"BattleBall","snowstorm":"SnowStorm","lido":"Lido Diving"}[kind]
	window.size = Vector2i(1080,720); window.min_size = Vector2i(640,500)
	window.transient = true; window.theme = game.services.theme
	window.close_requested.connect(request_exit)
	game.ui.add_child(window)
	var panel := PanelContainer.new(); panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT); window.add_child(panel)
	var body := VBoxContainer.new(); panel.add_child(body)
	var header := HBoxContainer.new(); body.add_child(header)
	stage = label(header,"Conectando…"); stage.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scores = label(header)
	button(header,"Sonido",func():
		sound = not sound
		if is_instance_valid(music): music.stream_paused = not sound
		if not sound and is_instance_valid(audio): audio.stop())
	button(header,"Salir",request_exit)
	action_row = HBoxContainer.new(); body.add_child(action_row)
	play_button = button(action_row,"Buscar partida",func():command("join",{"mapId":1,"arena":"havana1"}))
	practice_button = button(action_row,"Practicar con bots",func():command("practice",{"mapId":1,"arena":"havana1"}))
	rematch_button = button(action_row,"Volver a jugar",func():command("rematch",{"mapId":1,"arena":"havana1","practice":state.get("room",{}).get("practice",false)}))
	team_button = button(action_row,"Cambiar equipo",func():command("team",{"team":1-int(me().get("team",0))}))
	power_button = button(action_row,"Usar potenciador · Espacio",func():command("power"))
	reload_button = button(action_row,"Crear bola · Espacio",func():command("make"))
	suit_button = button(action_row,"Cambiar bañador",show_suits)
	queue_button = button(action_row,"Cola del trampolín",func():command("queue"))
	pool_button = button(action_row,"Ir a la piscina",func():command("area",{"area":"diving" if me().get("area","") == "pool" else "pool"}))
	var center := HBoxContainer.new(); center.size_flags_vertical = Control.SIZE_EXPAND_FILL; body.add_child(center)
	canvas = {"battleball":preload("res://scripts/battleball_view.gd"),"snowstorm":preload("res://scripts/snowstorm_view.gd"),"lido":preload("res://scripts/lido_view.gd")}[kind].new()
	canvas.controller = self; canvas.art = art
	canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL; canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.custom_minimum_size = Vector2(400,300); center.add_child(canvas)
	roster = ItemList.new(); roster.custom_minimum_size.x = 180; center.add_child(roster)
	dive_controls = HBoxContainer.new(); body.add_child(dive_controls)
	for key in ["a","d","space","w","e","s","z","x"]:
		var control := button(dive_controls,"Saltar" if key == "space" else key.to_upper(),func():command("key",{"key":key}))
		if key in ["a","d"]:
			control.button_down.connect(func():canvas.hold_run(key,true))
			control.button_up.connect(func():canvas.hold_run(key,false))
	button(dive_controls,"Cancelar salto",func():command("cancel"))
	rating_controls = HBoxContainer.new(); body.add_child(rating_controls)
	label(rating_controls,"Puntuar salto:")
	for value in range(1,11): button(rating_controls,str(value),func():command("rate",{"value":value,"diveId":state.get("lastDive",{}).get("id","")}))
	chat = LineEdit.new(); chat.placeholder_text = "Escribe un mensaje…"; chat.visible = kind == "lido"; body.add_child(chat)
	chat.text_submitted.connect(func(text):
		if not text.strip_edges().is_empty():
			if native_transport:game.native_chat.send_message(text)
			else:game.net.send(1314,[text,0])
			chat.clear())
	instructions = label(body,{"battleball":"Clic para saltar a una casilla · Espacio para usar tu potenciador","snowstorm":"Clic para caminar · Clic en un rival para lanzar · Shift/Ctrl: tiro elevado · Espacio: crear bola","lido":"Clic para caminar · Bañador para entrar al agua · A/D: carrera · Espacio: salto · W/E/S/Z/X: figuras"}[kind])
	instructions.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message = label(body); message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	audio = AudioStreamPlayer.new(); audio.bus = "System"; window.add_child(audio)
	music = AudioStreamPlayer.new(); music.bus = "Trax"; music.volume_db = -18; window.add_child(music)
	window.window_input.connect(on_window_input)
	window.focus_exited.connect(func():
		if kind == "lido" and is_instance_valid(canvas):
			for key in canvas.held_keys.keys(): canvas.hold_run(key,false))
	window.popup_centered()
	update_ui()
	command("join" if kind == "lido" else "state")

func close() -> void:
	if not active: return
	var previous := kind
	var previous_window := window
	var previous_art = art
	var previous_native := native_transport
	active = false; generation += 1; commands.clear()
	# Stop at the user's exit, even while the authoritative leave is in flight.
	if is_instance_valid(audio):audio.stop()
	if is_instance_valid(music):music.stop()
	var token := generation
	if is_instance_valid(window): window.hide()
	# Leave the game before releasing assets; a late response cannot reopen it.
	if game.cms.session_active:
		if previous_native:await game.cms.native.request("games."+previous,{"action":"leave","seq":sequence+1})
		elif game.net.online:await game.cms.api("/"+previous+"-api.php",{"action":"leave","seq":sequence+1})
	if is_instance_valid(previous_window): previous_window.queue_free()
	if previous_art != null: previous_art.release()
	if token == generation:
		art = null; state.clear(); frames.clear();native_transport = false

func request_exit() -> void:
	var room = state.get("room")
	if room is Dictionary and room.get("status","") == "playing" and not room.get("practice",false):
		var confirm := ConfirmationDialog.new()
		confirm.title = "Salir de la partida"; confirm.dialog_text = "Tu equipo seguirá jugando. ¿Quieres salir?"
		confirm.ok_button_text = "Salir"; confirm.cancel_button_text = "Seguir jugando"
		window.add_child(confirm); confirm.confirmed.connect(close); confirm.confirmed.connect(confirm.queue_free); confirm.canceled.connect(confirm.queue_free)
		confirm.popup_centered()
	else: close()

func command(action: String, params: Dictionary = {}) -> void:
	if not active: return
	if action == "move":
		commands = commands.filter(func(item):return item.action != "move")
	if commands.size() >= 12: return
	var payload := params.duplicate(true)
	for key in ["x","y","lob","mapId","team","value","diveId","revision"]:
		if payload.has(key): payload[key] = int(payload[key])
	payload.action = action
	if kind == "snowstorm" and action in ["throw","make"]:
		var position: Vector2 = canvas.stop_position()
		payload.px = position.x; payload.py = position.y
	sequence += 1; payload.seq = sequence
	commands.append(payload)
	pump()

func pump() -> void:
	if busy or not active or commands.is_empty(): return
	busy = true
	var token := generation
	var payload: Dictionary = commands.pop_front()
	var room = state.get("room")
	if room is Dictionary:
		for key in ["machines","objectHits"]:
			if room.has(key) and room[key] is not Dictionary: room[key] = {}
		if kind == "battleball":
			payload.knownRoom = room.id; payload.knownMap = int(room.mapId)
			if not frames.is_empty(): payload.since = frames.back().at
		elif kind == "snowstorm": payload.map = room.arena
	var result: Dictionary = await game.cms.native.request("games."+kind,payload) if native_transport else await game.cms.api("/"+kind+"-api.php",payload)
	if token != generation or not active: return
	busy = false
	if result.has("error"):
		message.text = native_error(str(result.error)) if native_transport else str(result.error)
		last_error = str(payload.action)+": "+str(result.error)
	else:
		accept(result)
		if payload.action != "state": message.text = ""; last_error = ""
	pump()

func accept(data: Dictionary) -> void:
	if data.get("now",0) < state.get("now",0): return
	var previous_player := me()
	var previous = state.get("room")
	var room = data.get("room")
	if room is Dictionary:
		for key in ["machines","objectHits"]:
			if room.has(key) and room[key] is not Dictionary: room[key] = {}
		var same: bool = previous is Dictionary and previous.get("id") == room.get("id") and previous.get("mapId",previous.get("arena")) == room.get("mapId",room.get("arena"))
		if same and not room.has("map"): room.map = previous.get("map",{})
		if not same or room.get("framesReset",false): frames.clear()
		for frame in room.get("frames",[]):
			if frames.is_empty() or frame.at > frames.back().at: frames.append(frame)
		while frames.size() > 100: frames.pop_front()
		if kind == "snowstorm": canvas.accept(data)
	state = data
	var current_player := me()
	if not previous_player.is_empty() and not current_player.is_empty():
		if kind == "snowstorm":
			if current_player.get("ammo",0) > previous_player.get("ammo",0): play_sound("HBSTG_snowwar_get_snowball.mp3")
			if current_player.get("lastThrow",0) > previous_player.get("lastThrow",0): play_sound("HBSTG_snowwar_throw.mp3")
			if current_player.get("lastHit",0) > previous_player.get("lastHit",0): play_sound("HBSTG_snowwar_hit1.mp3")
		elif kind == "battleball":
			if current_player.get("power",0) > previous_player.get("power",0): play_sound("SFX-18-poweruppickup.mp3")
			if current_player.get("effect","") in ["broken","stun"] and current_player.get("effect") != previous_player.get("effect"): play_sound("SFX-10-stunned.mp3")
	received = Time.get_ticks_msec()/1000.0
	stamp = float(data.get("now",0))
	var measured := stamp-received
	clock_offset = measured if not clock_ready else lerpf(clock_offset,measured,.08)
	clock_ready = true
	sequence = maxi(sequence,int(me().get("seq",0)))
	if kind == "lido" and data.get("dive") is Dictionary and int(data.dive.user) == int(data.get("me",0)):
		# A new window must not restart its held-key revision below the value
		# already persisted by the previous client; otherwise run/release inputs
		# remain ignored after reconnecting in the middle of a dive.
		canvas.run_revision = maxi(int(canvas.run_revision),int(data.dive.get("runRevision",0)))
	update_ui()

func server_time() -> float:
	if not clock_ready: return 0
	last_time = maxf(last_time,Time.get_ticks_msec()/1000.0+clock_offset)
	return last_time

func me() -> Dictionary:
	var players: Array = state.get("players",[]) if kind == "lido" else (state.room.get("players",[]) if state.get("room") != null else [])
	for player in players:
		if str(player.id) == str(state.get("me",0)): return player
	return {}

func _process(delta: float) -> void:
	if not active: return
	if not connected(kind):
		close(); return
	elapsed += delta
	if elapsed >= .2:
		elapsed = 0
		update_ui()
		if not busy and commands.is_empty():
			var extra: Dictionary = {"running":not canvas.held_keys.is_empty(),"revision":canvas.run_revision} if kind == "lido" else {}
			command("state",extra)

func on_window_input(event: InputEvent) -> void:
	if event is InputEventKey and kind == "lido": canvas.key_input(event)
	if not event is InputEventKey or not event.pressed or event.echo: return
	if window.gui_get_focus_owner() is LineEdit: return
	if event.keycode == KEY_SPACE or (kind == "snowstorm" and event.keycode == KEY_G):
		if kind == "battleball": command("power")
		elif kind == "snowstorm": command("make")
		if kind in ["battleball","snowstorm"]: window.set_input_as_handled()
	if event.keycode == KEY_ESCAPE: close()

func update_ui() -> void:
	if not is_instance_valid(stage): return
	var room: Dictionary = state.room if state.get("room") is Dictionary else {}
	var status: String = room.get("status","lobby") if kind != "lido" else "lido"
	var players: Array = state.get("players",[]) if kind == "lido" else room.get("players",[])
	var own := me()
	var waiting: bool = status == "waiting"
	var preparing: bool = status == "preparing"
	var playing: bool = status == "playing"
	play_button.visible = status == "lobby"; practice_button.visible = status == "lobby"
	rematch_button.visible = status == "ended"
	team_button.visible = kind == "battleball" and (waiting or preparing)
	power_button.visible = kind == "battleball" and playing
	power_button.disabled = int(own.get("power",0)) <= 0
	reload_button.visible = kind == "snowstorm" and playing
	reload_button.disabled = int(own.get("ammo",5)) >= 5 or own.get("stun",0) > server_time() or own.get("making",0) > server_time()
	for control in [suit_button,queue_button,pool_button]: control.visible = kind == "lido"
	dive_controls.visible = kind == "lido" and state.get("dive") != null and int(state.dive.user) == int(state.get("me",0))
	rating_controls.visible = kind == "lido" and state.get("lastDive") != null and int(state.lastDive.user) != int(state.get("me",0)) and state.lastDive.until > server_time()
	var remaining := maxi(0,ceili(float(room.get("ends",0))-server_time()))
	stage.text = {"lobby":"Elige partida o práctica","waiting":"Buscando jugadores…","preparing":"Sorteando escenario…","countdown":"¡Prepárate!","playing":"%d:%02d" % [remaining/60,remaining%60],"ended":"Resultados","lido":"Cola del trampolín: "+str(state.get("queue",[]).size())}.get(status,status)
	if waiting or preparing:
		var deadline: float = room.get("prepareEnds",room.get("deadline",0)) if preparing else room.get("matchEnds",room.get("deadline",0))
		stage.text += " · %d s" % maxi(0,ceili(deadline-server_time()))
	if kind == "lido":
		scores.text = ""
		pool_button.text = "Volver al trampolín" if own.get("area","") == "pool" else "Ir a la piscina"
		if own.get("suitPrompt",0) > 0 and not canvas.suit_prompted.has(own.suitPrompt):
			canvas.suit_prompted[own.suitPrompt] = true; show_suits()
	else:
		var points: Array = room.get("score",[0,0])
		scores.text = ("Azul %d · Rojo %d" if kind == "snowstorm" else "Rojo %d · Azul %d") % [int(points[0]),int(points[1])]
		if kind == "snowstorm" and playing: scores.text += " · Bolas %d/5 · Vida %d/5" % [int(own.get("ammo",0)),int(own.get("hp",0))]
	roster.clear()
	if status == "ended": players = players.duplicate(); players.sort_custom(func(a,b):return a.score > b.score)
	for player in players: roster.add_item(str(player.name)+(" · %d" % int(player.get("score",0)) if kind != "lido" else ""))
	if status == "lobby":
		roster.add_item("Clasificación")
		for leader in state.get("leaders",[]): roster.add_item(str(leader.name)+" · "+str(int(leader.score)))
	if last_stage != status:
		last_stage = status
		if kind == "battleball":
			if status == "playing":
				var path: String = art.directory.path_join("BB2-musicloop.mp3")
				if FileAccess.file_exists(path):
					var stream := AudioStreamMP3.load_from_file(path); stream.loop = true
					music.stream = stream; music.play(); music.stream_paused = not sound
			elif status == "ended":
				music.stop()
				var points: Array = room.get("score",[0,0])
				play_sound("LS-C64-win-1.mp3" if points[int(own.get("team",0))] >= points[1-int(own.get("team",0))] else "LS-C64-loose-1.mp3")

func show_suits() -> void:
	var content = game.services.window("swimsuit","Bañador",Vector2i(380,360))
	for choice in [["Rojo","#de3d35"],["Azul","#48a9df"],["Amarillo","#e8cd36"],["Verde","#5cab49"],["Violeta","#9c5ec4"]]:
		button(content,choice[0],func():command("swimsuit",{"suit":choice[1]}); game.services.windows.swimsuit.queue_free())
	button(content,"Quitar bañador",func():command("swimsuit",{"remove":true}); game.services.windows.swimsuit.queue_free())

func play_sound(file: String) -> void:
	if not sound or art == null or not is_instance_valid(audio) or Time.get_ticks_msec()-last_sound < 120: return
	var path: String = art.directory.path_join(file)
	if not FileAccess.file_exists(path): path = art.directory.path_join("sounds/"+file)
	if not FileAccess.file_exists(path): return
	audio.stream = AudioStreamMP3.load_from_file(path)
	if audio.stream: audio.play(); last_sound = Time.get_ticks_msec()
