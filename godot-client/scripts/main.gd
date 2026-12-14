extends Node2D
const AssetBank = preload("res://scripts/nitro_assets.gd")
const Avatar = preload("res://scripts/avatar.gd")
const Furniture = preload("res://scripts/furniture.gd")
const Connection = preload("res://scripts/connection.gd")
const CmsSession = preload("res://scripts/cms_session.gd")
var bank = AssetBank.new()
var metadata: Dictionary
var furniture_data: Dictionary
var wall_furniture_data: Dictionary
var rooms: Array = []
var room: Dictionary = {}
var units: Dictionary = {}
var objects: Dictionary = {}
var world := Node2D.new()
var floor_layer = preload("res://scripts/room_surface.gd").new()
var actor_layer := Node2D.new()
var camera := Camera2D.new()
var net = Connection.new()
var cms = CmsSession.new()
var native_room = preload("res://scripts/native_room.gd").new()
var native_music = preload("res://scripts/native_music.gd").new()
var native_social = preload("res://scripts/native_social.gd").new()
var native_chat = preload("res://scripts/native_chat.gd").new()
var native_economy = preload("res://scripts/native_economy.gd").new()
var native_item_use = preload("res://scripts/native_item_use.gd").new()
var native_trade = preload("res://scripts/native_trade.gd").new()
var audio = preload("res://scripts/audio.gd").new()
var ui := CanvasLayer.new()
var status := Label.new()
var status_seen := ""
var status_remaining := 0.0
var status_width := -1.0
var runtime_title := "Hitty Clásico"
var title := Label.new()
var chat: LineEdit
var hud = preload("res://scripts/hud.gd").new()
var services
var minigames
var wired
var companions
var equipment
var stickies
var gifts
var chat_history: Array[String] = []
var right_walk := false
var right_walk_clock := 0.0
var dialog: Window
const AccessHome = preload("res://scripts/access_home.gd")
const Ui = preload("res://scripts/ui_lifecycle.gd")
var access_home: AccessHome
var local_avatar
var self_id := -1
var performance_trace := preload("res://scripts/performance_trace.gd").new()
var self_index := -1
var current_room := -1
var hover := Vector2i(-999,-999)
var heights: Dictionary = {}
var height_levels: Array[float] = [0.0]
var navigation := AStarGrid2D.new()
var local_route: Array[Vector2i] = []
var follow_camera := true
var camera_center := Vector2(0,200)
var camera_goal := Vector2(0,200)
var drag := false
var selected_object
var offline := true
var diagnostics := ""
var frame_ticks := 0.0
var sent_moves := 0
var last_walk := Vector2i(-999,-999)
var connected_room := 0
var pending_room := 0
var connection_status := ""
var login_feedback: Label
var account_windows
var group_windows
var moderation_windows
var help_windows
var profile_windows
var activity_windows
var crafting_windows
var voucher_windows
var marketplace_windows
var recycler_windows
var native_wired_windows
var effect_windows
var football_windows
var quick_poll_windows
var camera_windows
var pending_furniture: Dictionary = {}
var walking_art_key := ""
var walking_art_step := 0
var walking_art_direction := 0
var retiring_furniture: Array[Node2D] = []
var step_on_furniture: Dictionary = {}
var room_rights := 0
var pending_effects: Dictionary = {}
var reconnecting := false
var reconnect_attempts := 0

func get_diagnostics() -> Dictionary:
	var actors: Array = []
	for index in units:
		var a = units[index]
		actors.append({"index":index,"name":a.actor_name,"tile":[a.tile.x,a.tile.y,a.tile.z],"figure":a.figure,"local":a.is_local})
	return {"online":net.online or native_room.active,"nativeRoom":native_room.active,"room":current_room,"actors":actors,"furniture":objects.size(),"heights":heights.size(),"sent_moves":sent_moves,"packets":net.packets_received,"cms":cms.session_active,"status":status.text,"connection":connection_status}

func qa_connect_fixture(path: String, account_index = 0) -> void:
	# Development-only helper, never compiled into a release executable.
	if not OS.has_feature("editor"): return
	var index := int(account_index)
	var fixture = AssetBank.json_file(path)
	if fixture is Dictionary and index >= 0 and index < fixture.accounts.size():
		cms.login(fixture.accounts[index].name,fixture.accounts[index].password)

func disconnect_to_reference() -> void:
	net.close()
	cms.invalidate()
	if use_access_home():show_connect()

func reset_session() -> void:
	performance_trace.stop("disconnected")
	if is_instance_valid(dialog) and not dialog.get_meta("session_entry",false):preload("res://scripts/ui_lifecycle.gd").retire(dialog)
	native_room.reset()
	audio.release()
	net.close()
	offline = true; reconnecting = false; reconnect_attempts = 0
	right_walk = false; self_id = -1; self_index = -1; pending_room = 0; connected_room = 0
	if minigames != null: minigames.close()
	if wired != null: wired.close()
	if companions != null: companions.reset()
	if equipment != null: equipment.reset()
	if services != null: services.reset_session()
	hud.balances = ["",""]; hud.set_room_chat(false); hud.clear_notices()
	if use_access_home():
		clear_room()
		current_room = 0
		world.hide();hud.hide();status.hide()
	elif not rooms.is_empty(): load_reference(rooms[0])

func connection_lost() -> void:
	offline = true; right_walk = false; local_route.clear()
	status.text = connection_status
	if cms.session_active and net.retryable and not reconnecting: recover_connection()

func recover_connection() -> void:
	reconnecting = true
	var token: int = cms.generation
	for attempt in range(3):
		if token != cms.generation or not cms.session_active: return
		reconnect_attempts = attempt+1
		status.text = "Se perdió la conexión. Reconectando (%d/3)…" % reconnect_attempts
		await get_tree().create_timer(pow(2,attempt)).timeout
		if token != cms.generation: return
		await cms.refresh_session()
		var deadline := Time.get_ticks_msec()+16000
		while token == cms.generation and not net.online and Time.get_ticks_msec() < deadline:
			await get_tree().create_timer(.1).timeout
		if token != cms.generation: return
		if net.online:
			reconnecting = false; reconnect_attempts = 0
			return
		if not net.retryable: break
	if token == cms.generation:
		reconnecting = false
		show_connect()
		login_feedback.text = "No se pudo recuperar la conexión. Vuelve a iniciar sesión."

func set_camera_follow(enabled: bool) -> void:
	if follow_camera == enabled:return
	follow_camera = enabled
	var preferences := ConfigFile.new()
	preferences.load("user://classic-preferences.cfg")
	preferences.set_value("camera","follow_avatar",enabled)
	preferences.save("user://classic-preferences.cfg")

func center_room_camera(point: Vector2) -> void:
	camera_center = point
	camera_goal = point
	apply_room_camera()

func apply_room_camera() -> void:
	# Align the shared camera translation in physical pixels, with zoom and
	# stretch included. Static floor and furniture then shift together.
	var viewport := get_viewport()
	var stretch := viewport.get_stretch_transform().get_scale()
	var screen_center := get_viewport_rect().size*.5
	var screen_origin := stretch*(screen_center-camera_center*camera.zoom)
	var aligned := camera_center+(screen_origin-screen_origin.round())/(stretch*camera.zoom)
	if not camera.position.is_equal_approx(aligned):
		camera.position = aligned
		camera.force_update_scroll()

func update_room_camera(delta: float) -> void:
	if follow_camera and is_instance_valid(local_avatar):
		var safe := get_viewport_rect().size*Vector2(.28,.24)/camera.zoom
		var point := iso(local_avatar.render_tile())
		if absf(point.x-camera_goal.x) > safe.x:camera_goal.x = point.x
		if absf(point.y-camera_goal.y) > safe.y:camera_goal.y = point.y
		camera_center = camera_center.lerp(camera_goal,1-exp(-delta*12))
	apply_room_camera()

func _ready() -> void:
	var preferences := ConfigFile.new()
	if preferences.load("user://classic-preferences.cfg") == OK:
		follow_camera = bool(preferences.get_value("camera","follow_avatar",true))
	Engine.max_fps = 60
	var build_id := str(ProjectSettings.get_setting("hitty/build_id",""))
	if not build_id.is_empty():runtime_title += " · "+build_id
	if DisplayServer.get_name() != "headless":
		# Pace at one 60 Hz limit. Blocking on a second limiter can drop a
		# slightly late OpenGL frame to the following monitor refresh (30 Hz).
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	z_index = -4096
	get_viewport().gui_embed_subwindows = true
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	metadata = {"sets":AssetBank.json_file("res://data/figure_sets.json"),"palettes":AssetBank.json_file("res://data/palettes.json"),"libraries":AssetBank.json_file("res://data/figure_libraries.json")}
	furniture_data = AssetBank.json_file("res://data/furniture.json")
	wall_furniture_data = AssetBank.json_file("res://data/wall_furniture.json")
	bank.furniture_metadata = furniture_data;bank.wall_furniture_metadata = wall_furniture_data
	rooms = AssetBank.json_file("res://data/rooms.json")
	add_child(world)
	world.add_child(floor_layer)
	floor_layer.game = self
	world.add_child(actor_layer)
	actor_layer.y_sort_enabled = false
	add_child(camera)
	camera.position = camera_center
	camera.zoom = Vector2(0.85,0.85)
	add_child(net)
	add_child(cms)
	native_room.game = self; native_room.backend = cms.native; add_child(native_room)
	native_music.game = self; native_music.backend = cms.native; add_child(native_music)
	native_social.game = self; native_social.backend = cms.native; add_child(native_social)
	native_chat.game = self; native_chat.backend = cms.native; add_child(native_chat)
	native_economy.game = self; native_economy.backend = cms.native; add_child(native_economy)
	native_item_use.game = self; add_child(native_item_use)
	native_trade.game = self; native_trade.backend = cms.native; add_child(native_trade)
	cms.session_reset.connect(reset_session)
	cms.state_changed.connect(func(value):
		status.text = value
		if is_instance_valid(login_feedback): login_feedback.text = value)
	cms.session_ready.connect(func(ticket,room_id):
		pending_room = room_id
		net.login(ProjectSettings.get_setting("hitty/socket_url"),ticket))
	cms.native_authenticated.connect(performance_trace.start)
	cms.native_session_ready.connect(enter_native_hotel)
	cms.native.request_started.connect(func(method,id):performance_trace.action("rpc:"+method,current_room,str(id)))
	cms.native.request_finished.connect(func(method,id,elapsed,ok):
		if performance_trace.active():performance_trace.action("reply:"+method,current_room,"%d %d ms %s" % [id,elapsed,"ok" if ok else "error"]))
	cms.two_factor_required.connect(show_two_factor)
	net.packet.connect(_on_packet)
	net.state_changed.connect(func(value):
		connection_status = value
		status.text = value
		if is_instance_valid(login_feedback): login_feedback.text = value)
	net.authenticated.connect(func():
		offline = false
		clear_room()
		connected_room = 0
		if is_instance_valid(dialog): dialog.queue_free()
		if pending_room > 0: enter_room(pending_room))
	net.disconnected.connect(connection_lost)
	build_ui()
	if not use_access_home() and not rooms.is_empty(): load_reference(rooms[0])
	if DisplayServer.get_name() != "headless" and not "--preview" in OS.get_cmdline_user_args(): show_connect()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--session-file=") and OS.has_feature("editor") and not OS.has_feature("hitty_native"):
			var session = AssetBank.json_file(arg.trim_prefix("--session-file="))
			if session is Dictionary:
				pending_room = int(session.get("room",1498))
				net.login(session.get("url",ProjectSettings.get_setting("hitty/socket_url")),session.get("sso",""))
		if arg == "--smoke":
			get_tree().create_timer(4).timeout.connect(func():
				print("SMOKE rooms=",rooms.size()," sprites=",objects.size()," avatar_parts=",local_avatar.parts.size() if local_avatar else 0)
				get_tree().quit())

func enter_native_hotel(identity: Dictionary) -> void:
	clear_room()
	status.text = ""
	offline = false
	self_id = int(identity.userId)
	connected_room = 0
	native_room.enabled = true
	hud.layout()
	Ui.retire(dialog)
	services.identity = identity
	if access_home_visible():
		Ui.retire(access_home.page)
		access_home.hide()
	world.show()
	hud.show()
	native_social.activate()
	services.show_native_rooms()
	profile_windows.offer_nux()
	load_account_audio()

func load_account_audio() -> void:
	var token: int = cms.generation;var uid: int = self_id;var revision: int = audio.account_revision
	var result: Dictionary = await cms.native.request("profile.preferences")
	if token != cms.generation or uid != self_id or revision != audio.account_revision:return
	if result.get("preferences") is Dictionary:audio.apply_account_preferences(result.preferences)

func build_ui() -> void:
	add_child(audio)
	add_child(ui)
	# Keep transport/action feedback visible and owned by the scene.
	ui.add_child(status);status.hide()
	status.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	status.add_theme_font_override("font",preload("res://assets/Ubuntu-R.ttf"));status.add_theme_font_size_override("font_size",14)
	status.add_theme_color_override("font_color",Color.WHITE)
	status.max_lines_visible = 2
	status.add_theme_color_override("font_outline_color",Color("121a22"))
	status.add_theme_constant_override("outline_size",5)
	ui.add_child(title);title.hide()
	ui.add_child(hud)
	chat = hud.chat
	hud.set_room_chat(false)
	status.text = "Vista local · cambios sin guardar"
	hud.action.connect(on_hud_action)
	hud.message_edited.connect(func(text):
		if native_room.enabled: native_chat.input_changed(text))
	hud.message_submitted.connect(func(message):
		if message.strip_edges().is_empty(): return
		if native_room.enabled:
			native_chat.send_message(message)
			return
		if net.online:
			if message.begins_with(":shout "): net.send(2085,[message.substr(7),0])
			elif message.begins_with(":whisper "): net.send(1543,[message.substr(9),0])
			else: net.send(1314,[message,0])
		elif local_avatar:
			local_avatar.speech = message
			local_avatar.speech_time = 5.0
			chat_history.append(local_avatar.actor_name+": "+message))
	services = preload("res://scripts/services.gd").new()
	services.game = self
	add_child(services)
	stickies = preload("res://scripts/stickies.gd").new()
	stickies.game = self
	add_child(stickies)
	gifts = preload("res://scripts/gifts.gd").new()
	gifts.game = self
	add_child(gifts)
	minigames = preload("res://scripts/minigames.gd").new()
	minigames.game = self
	add_child(minigames)
	wired = preload("res://scripts/wired.gd").new()
	wired.game = self
	add_child(wired)
	companions = preload("res://scripts/actors.gd").new()
	companions.game = self
	add_child(companions)
	cms.native.event_received.connect(companions.receive)
	equipment = preload("res://scripts/equipment.gd").new()
	equipment.game = self
	add_child(equipment)

func on_hud_action(id: String) -> void:
	performance_trace.action("hud:"+id,current_room)
	match id:
		"character": services.show_actions()
		"wardrobe", "inventory": services.show_inventory()
		"home": services.show_rooms()
		"party": services.show_friends()
		"catalog": services.show_catalog()
		"logout": show_connect()
		"chat_style": native_chat.show_styles()
		"emoji": services.show_emojis()
		"settings": services.show_settings()
		"help": services.show_help()
		"trophy": services.show_reward_track()

func add_button(parent: Node, text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	if (not access_home_visible() or not access_home.is_ancestor_of(parent)) and (parent.get_window() == null or not parent.get_window().get_meta("classic_pixel_skin",false)):
		preload("res://scripts/client_window_skin.gd").style_action(b,text)
	b.pressed.connect(func():
		if preload("res://scripts/ui_lifecycle.gd").current(b):action.call())
	parent.add_child(b)
	return b

func make_dialog(caption: String, size := Vector2i(600,540)) -> VBoxContainer:
	if is_instance_valid(dialog):preload("res://scripts/ui_lifecycle.gd").retire(dialog)
	dialog = Window.new()
	dialog.title = caption
	dialog.size = size
	dialog.transient = true
	dialog.exclusive = false
	if services: dialog.theme = services.theme
	var opened_dialog := dialog
	dialog.close_requested.connect(func():preload("res://scripts/ui_lifecycle.gd").retire(opened_dialog))
	ui.add_child(dialog)
	var content: VBoxContainer = preload("res://scripts/client_window_skin.gd").install(dialog,services.theme if services else preload("res://scripts/client_window_skin.gd").create_theme())
	dialog.popup_centered()
	return content

func show_rooms() -> void:
	if native_room.enabled: services.show_native_rooms(); return
	var content := make_dialog("Salas · referencias del mundo actual")
	var note := Label.new()
	note.text = "Conectado: entrar a la sala compartida" if net.online else "Vista local: salas exportadas del servidor, sin jugadores online"
	content.add_child(note)
	var list := ItemList.new()
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(list)
	for reference in rooms:
		list.add_item("%s   ·   %d furnis   ·   #%d" % [reference.name,reference.items.size(),int(reference.id)])
	list.item_activated.connect(func(index):
		if net.online: enter_room(int(rooms[index].id))
		else: load_reference(rooms[index])
		dialog.queue_free())
	var row := HBoxContainer.new()
	content.add_child(row)
	var id := SpinBox.new()
	id.min_value = 1
	id.max_value = 10000000
	id.value = current_room
	row.add_child(id)
	add_button(row,"Entrar por ID",func():
		if net.online:
			enter_room(int(id.value))
			dialog.queue_free()
		else: note.text = "Conecta una sesión para entrar a otras salas.")

func ensure_native_windows() -> void:
	if account_windows == null:
		account_windows = preload("res://scripts/account_windows.gd").new();account_windows.game = self;add_child(account_windows)
	if group_windows == null:
		group_windows = preload("res://scripts/group_windows.gd").new();group_windows.game = self;add_child(group_windows)
	if moderation_windows == null:
		moderation_windows = preload("res://scripts/moderation_windows.gd").new();moderation_windows.game = self;add_child(moderation_windows)
	if help_windows == null:
		help_windows = preload("res://scripts/help_windows.gd").new();help_windows.game = self;add_child(help_windows)
	if profile_windows == null:
		profile_windows = preload("res://scripts/profile_windows.gd").new();profile_windows.game = self;add_child(profile_windows)
	if activity_windows == null:
		activity_windows = preload("res://scripts/activity_windows.gd").new();activity_windows.game = self;add_child(activity_windows)
	if crafting_windows == null:
		crafting_windows = preload("res://scripts/crafting_windows.gd").new();crafting_windows.game = self;add_child(crafting_windows)
	if voucher_windows == null:
		voucher_windows = preload("res://scripts/voucher_windows.gd").new();voucher_windows.game = self;add_child(voucher_windows)
	if marketplace_windows == null:
		marketplace_windows = preload("res://scripts/marketplace_windows.gd").new();marketplace_windows.game = self;add_child(marketplace_windows)
	if recycler_windows == null:
		recycler_windows = preload("res://scripts/recycler_windows.gd").new();recycler_windows.game = self;add_child(recycler_windows)
	if native_wired_windows == null:
		native_wired_windows = preload("res://scripts/native_wired_windows.gd").new();native_wired_windows.game = self;add_child(native_wired_windows)
	if effect_windows == null:
		effect_windows = preload("res://scripts/effect_windows.gd").new();effect_windows.game = self;add_child(effect_windows)
	if football_windows == null:
		football_windows = preload("res://scripts/football_windows.gd").new();football_windows.game = self;add_child(football_windows)
	if quick_poll_windows == null:
		quick_poll_windows = preload("res://scripts/quick_poll_windows.gd").new();quick_poll_windows.game = self;add_child(quick_poll_windows)
	if camera_windows == null:
		camera_windows = preload("res://scripts/camera_windows.gd").new();camera_windows.game = self;add_child(camera_windows)
func use_access_home() -> bool:
	return not cms.native_login_url.is_empty() and not get_meta("native_release_acceptance",false) and "--preview" not in OS.get_cmdline_user_args()

func access_home_visible() -> bool:
	return is_instance_valid(access_home) and access_home.visible

func entry_content(caption: String,dimensions: Vector2i) -> VBoxContainer:
	if use_access_home() and (access_home_visible() or not native_room.enabled):
		Ui.retire(dialog)
		world.hide();hud.hide();status.hide()
		if not is_instance_valid(access_home):
			access_home = AccessHome.new()
			ui.add_child(access_home)
		access_home.show()
		get_window().title = runtime_title+" | Acceso"
		return access_home.open_page(caption)
	var content := make_dialog(caption,dimensions)
	dialog.set_meta("session_entry",true)
	return content

func show_connect() -> void:
	ensure_native_windows()
	if use_access_home() and native_room.enabled:
		var signed_in := make_dialog("Conexión",Vector2i(370,170))
		add_button(signed_in,"Cerrar sesión",disconnect_to_reference)
		return
	var content := entry_content("Entrar a Hitty",Vector2i(460,410))
	var home := access_home_visible()
	if not home:services.note(content,"Entra con tu cuenta para jugar.")
	var username := LineEdit.new()
	username.placeholder_text = "Usuario o correo"
	content.add_child(username)
	var password := LineEdit.new()
	password.placeholder_text = "Contraseña"
	password.secret = true
	content.add_child(password)
	login_feedback = Label.new()
	login_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	content.add_child(login_feedback)
	var actions: Array[Button] = []
	var submitting := [false]
	var submit := func():
		if submitting[0] or not Ui.current(content):return
		if username.text.strip_edges().is_empty() or password.text.is_empty():
			login_feedback.text = "Escribe tu usuario y contraseña."
			return
		var user: String = username.text
		var pass_value: String = password.text
		password.clear()
		submitting[0] = true
		for action in actions:action.disabled = true
		await cms.login(user,pass_value)
		if not Ui.current(content):return
		submitting[0] = false
		for action in actions:action.disabled = false
	var login := add_button(content,"Iniciar sesión",submit)
	actions.append(login)
	if home:AccessHome.primary(login)
	if not cms.native_login_url.is_empty():
		actions.append(add_button(content,"Crear cuenta",account_windows.show_register))
		actions.append(add_button(content,"Recuperar cuenta",account_windows.show_recovery))
	password.text_submitted.connect(func(_value):submit.call())
	if net.online or native_room.enabled:
		add_button(content,"Cerrar sesión",func():
			disconnect_to_reference()
			show_connect())
	if not home:add_button(content,"Volver",func():dialog.queue_free())
	username.grab_focus()

func show_two_factor() -> void:
	var content := entry_content("Verificar acceso",Vector2i(400,180))
	services.note(content,"Escribe los seis dígitos de tu autenticador.")
	var code := LineEdit.new()
	code.placeholder_text = "Código de verificación"
	code.max_length = 6
	content.add_child(code)
	login_feedback = Label.new(); login_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	content.add_child(login_feedback)
	var actions: Array[Button] = []
	var verify := func():
		if not Ui.current(content):return
		var value: String = code.text
		code.clear()
		for action in actions:action.disabled = true
		await cms.verify_two_factor(value)
		if Ui.current(content):
			for action in actions:action.disabled = false
	var button := add_button(content,"Verificar",verify)
	actions.append(button)
	if access_home_visible():AccessHome.primary(button)
	actions.append(add_button(content,"Volver al acceso",func():cms.invalidate();show_connect()))
	code.grab_focus()

func show_catalog() -> void:
	var content := make_dialog("Biblioteca de furnis originales",Vector2i(640,580))
	var query := LineEdit.new()
	query.placeholder_text = "Buscar nombre o classname…"
	content.add_child(query)
	var note := Label.new()
	note.text = "Vista de recursos: colocar aquí no compra ni modifica tu inventario."
	content.add_child(note)
	var list := ItemList.new()
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(list)
	var matches: Array = []
	var search := func(value: String):
		list.clear(); matches.clear()
		for key in furniture_data:
			var item: Dictionary = furniture_data[key]
			if not value.to_lower() in (item.get("name","")+" "+item.classname).to_lower(): continue
			matches.append(item)
			list.add_item(item.get("name",item.classname)+"   ·   "+item.classname)
			if matches.size() >= 150: break
	search.call("chair")
	query.text_changed.connect(search)
	list.item_activated.connect(func(index):
		if net.online:
			note.text = "La compra y la colocación online siguen pendientes de migración."
			return
		var item: Dictionary = matches[index].duplicate()
		item.merge({"id":-objects.size()-1,"x":roundi(local_avatar.tile.x)+1,"y":roundi(local_avatar.tile.y),"z":0,"rot":2})
		spawn_furniture(item)
		status.text = "Furni añadido solo a la vista local · "+item.classname)

func iso(tile: Vector3) -> Vector2:
	return Vector2((tile.x-tile.y)*32,(tile.x+tile.y)*16-tile.z*32)

func from_screen(point: Vector2) -> Vector2i:
	var flat := Vector2(point.x/64+point.y/32,point.y/32-point.x/64)
	var result := Vector2i(roundi(flat.x),roundi(flat.y))
	var best := -INF
	for height in height_levels:
		var tile := Vector2i(roundi(flat.x+height),roundi(flat.y+height))
		if not heights.has(tile) or absf(float(heights[tile])-height) > .001: continue
		var projected := iso(Vector3(tile.x,tile.y,height))
		var delta := point-projected
		if absf(delta.x)/32+absf(delta.y)/16 > 1: continue
		var depth: float = preload("res://scripts/depth.gd").value(Vector3(tile.x,tile.y,height),bank.depth_origin)
		if depth > best: best = depth; result = tile
	return result

func clear_room() -> void:
	if native_chat != null:native_chat.clear_bubbles()
	if quick_poll_windows != null:quick_poll_windows.reset()
	if football_windows != null:football_windows.reset()
	if services != null:
		services.cancel_placement()
		if is_instance_valid(services.windows.get("furniture")):preload("res://scripts/ui_lifecycle.gd").retire(services.windows.furniture)
	if companions != null: companions.room_changed()
	room_rights = 0
	if stickies != null: stickies.close(false)
	if gifts != null: gifts.reset()
	if services and services.windows.has("mannequin") and is_instance_valid(services.windows.mannequin): services.windows.mannequin.hide()
	floor_layer.floor_id = "default"
	world.modulate = Color.WHITE;floor_layer.modulate = Color.WHITE
	floor_layer.wall_id = "default"
	floor_layer.hide_walls = false
	for node in actor_layer.get_children():
		actor_layer.remove_child(node)
		node.queue_free()
	units.clear(); objects.clear(); local_route.clear(); heights.clear()
	pending_furniture.clear()
	floor_layer.flat_window = Rect2i()
	retiring_furniture.clear()
	walking_art_key = ""
	right_walk = false
	step_on_furniture.clear()
	pending_effects.clear()
	local_avatar = null
	selected_object = null
	last_walk = Vector2i(-999,-999)

func load_reference(reference: Dictionary) -> void:
	clear_room()
	room = reference
	current_room = int(room.id)
	hud.set_room_chat(true)
	title.text = str(room.name)+"   /   Vista local"
	parse_heightmap(room.heightmap,int(room.get("origin_x",0)),int(room.get("origin_y",0)))
	for item in room.items: spawn_furniture(item)
	var x = float(room.get("door_x",1))
	var y = float(room.get("door_y",1))
	if not heights.has(Vector2i(int(x),int(y))):
		var first = heights.keys()[0] if not heights.is_empty() else Vector2i(1,1)
		x = first.x; y = first.y
	spawn_unit({"index":0,"id":0,"name":"Vista local","x":x,"y":y,"z":0,"direction":2,"type":1},true)
	build_navigation()
	center_room_camera(iso(local_avatar.tile))
	status.text = "Vista local · %d furnis de la sala original · cambios sin guardar" % objects.size()
	floor_layer.queue_redraw()

func parse_heightmap(model: String, ox := 0, oy := 0) -> void:
	var previous_window: Rect2i = floor_layer.flat_window
	floor_layer.revision += 1
	floor_layer.flat_window = Rect2i()
	if model.begins_with("hitty-window-v1:"):
		var values = model.split(":")
		if values.size() == 5:
			ox = int(values[1]); oy = int(values[2])
			var bounds := Rect2i(ox,oy,int(values[3]),int(values[4]))
			floor_layer.flat_window = bounds
			if previous_window.has_area() and not heights.is_empty():
				update_flat_heightmap(previous_window,bounds)
			else:
				heights.clear()
				write_height_rectangle(bounds,true)
		else:
			heights.clear()
	else:
		heights.clear()
		var rows = model.replace("\n","").split("\r")
		for y in range(rows.size()):
			if rows[y].length() != rows[0].length(): continue
			for x in range(rows[y].length()):
				var character: String = rows[y][x].strip_edges().to_lower()
				if character != "x":
					var level: int = 0 if character.is_empty() else (character.to_int() if character.is_valid_int() else 10+"ABCDEFGHIJKLMNOPQRSTUVWXYZ".find(character.to_upper()))
					heights[Vector2i(ox+x,oy+y)] = float(level)
	height_levels.clear()
	if floor_layer.flat_window.has_area():height_levels.append(0.0)
	else:
		for value in heights.values():
			if not float(value) in height_levels: height_levels.append(float(value))
	var origin := Vector2(ox,oy)
	if floor_layer.flat_window.has_area():
		origin = Vector2(floor_layer.flat_window.get_center())
		var offset: Vector2 = origin-bank.depth_origin
		# A 96x96 window reaches ±96 diagonal cells from its center.
		# Retain the reference across ordinary sector changes and keep Z
		# indices comfortably inside the renderer's ±4095 range.
		if previous_window.has_area() and absf(offset.x+offset.y) <= 120.0:
			origin = bank.depth_origin
	if bank.depth_origin != origin:
		bank.depth_origin = origin
		for object in objects.values():
			if object.is_visible_in_tree():object.refresh_depth()
	floor_layer.queue_redraw()

func update_flat_heightmap(previous: Rect2i,next: Rect2i) -> void:
	for removed in outside_height_rectangles(previous,next):
		write_height_rectangle(removed,false)
	for added in outside_height_rectangles(next,previous):
		write_height_rectangle(added,true)

static func outside_height_rectangles(area: Rect2i,other: Rect2i) -> Array[Rect2i]:
	var shared := area.intersection(other)
	if not shared.has_area():return [area]
	return [
		Rect2i(area.position,Vector2i(area.size.x,shared.position.y-area.position.y)),
		Rect2i(area.position.x,shared.end.y,area.size.x,area.end.y-shared.end.y),
		Rect2i(area.position.x,shared.position.y,shared.position.x-area.position.x,shared.size.y),
		Rect2i(shared.end.x,shared.position.y,area.end.x-shared.end.x,shared.size.y),
	]

func write_height_rectangle(area: Rect2i,include: bool) -> void:
	if not area.has_area():return
	if include:
		for y in range(area.position.y,area.end.y):
			for x in range(area.position.x,area.end.x):
				heights[Vector2i(x,y)] = 0.0
	else:
		for y in range(area.position.y,area.end.y):
			for x in range(area.position.x,area.end.x):
				heights.erase(Vector2i(x,y))

func build_navigation() -> void:
	if heights.is_empty(): return
	var min_point = Vector2i(100000,100000)
	var max_point = Vector2i(-100000,-100000)
	for p in heights:
		min_point = min_point.min(p); max_point = max_point.max(p)
	navigation.region = Rect2i(min_point,max_point-min_point+Vector2i.ONE)
	navigation.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	navigation.update()
	for y in range(min_point.y,max_point.y+1):
		for x in range(min_point.x,max_point.x+1):
			var p = Vector2i(x,y)
			navigation.set_point_solid(p,not heights.has(p))
	for item in room.get("items",[]):
		if str(item.get("allow_walk","0")) == "1" or str(item.get("allow_sit","0")) == "1": continue
		var size = Vector2i(int(item.get("width",1)),int(item.get("length",1)))
		if int(item.get("rot",0)) in [2,6]: size = Vector2i(size.y,size.x)
		for y in range(size.y):
			for x in range(size.x):
				var p = Vector2i(int(item.x)+x,int(item.y)+y)
				if navigation.is_in_boundsv(p): navigation.set_point_solid(p,true)

func spawn_furniture(item: Dictionary) -> void:
	var wall: bool = item.has("wall_position")
	var object = preload("res://scripts/wall_furniture.gd").new() if wall else Furniture.new()
	if not item.has("item_name") and item.has("sprite_id"):
		var def: Dictionary = (wall_furniture_data if wall else furniture_data).get(str(int(item.sprite_id)),{})
		item["item_name"] = def.get("classname","")
	if wall: object.configure_wall(bank,item,heights,floor_layer.wall_height)
	else: object.configure(bank,item)
	if objects.has(object.item_id):
		var old = objects[object.item_id]
		if is_instance_valid(selected_object) and selected_object == old: selected_object = object; object.selected = true
		actor_layer.remove_child(old); old.queue_free()
	actor_layer.add_child(object)
	objects[object.item_id] = object
	if wall and native_room.active and camera_windows!=null and object.backend_interaction=="external_image":
		camera_windows.queue_wall(object)
	if str(object.data.get("logicType","")) == "furniture_change_state_when_step_on":
		var id: int = object.item_id; step_on_furniture[id] = object
		object.tree_exiting.connect(func():
			if step_on_furniture.get(id) == object: step_on_furniture.erase(id))
	object.position = iso(object.grid)
	if native_room.active and item.has("highscore"):native_room.show_highscore(object,item.highscore)
	if services: services.refresh_mannequin(object.item_id)

func update_step_on_furniture(target: Variant) -> void:
	for object in step_on_furniture.values(): object.own_avatar_move(target)

func retire_streamed_furniture(object: Node2D) -> void:
	object.hide()
	object.process_mode = Node.PROCESS_MODE_DISABLED
	retiring_furniture.append(object)

func spawn_unit(unit: Dictionary, local := false) -> void:
	var index = int(unit.index)
	if units.has(index):
		var existing = units[index]
		existing.actor_name = unit.get("name",existing.actor_name)
		existing.set_meta("unit",unit)
		apply_figure(existing,unit.get("figure",existing.figure))
		if existing.unit_type == 2: existing.set_pet_gesture(str(unit.get("petGesture",""))); existing.set_pet_action(str(unit.get("petAction","")))
		return
	var avatar = preload("res://scripts/pet.gd").new() if int(unit.get("type",1)) == 2 else Avatar.new()
	avatar.process_priority = -10
	avatar.configure(bank,metadata)
	avatar.actor_name = str(unit.get("name","Jugador"))
	avatar.unit_type = int(unit.get("type",1))
	avatar.user_id = absi(int(unit.get("id",-1))) if avatar.unit_type in [3,4] else int(unit.get("id",-1))
	if unit.has("entityId"): avatar.user_id = int(unit.entityId)
	avatar.set_meta("unit",unit)
	avatar.step_seconds = float(unit.get("stepSeconds",.5))
	avatar.effect_id = int(unit.get("effect",0))
	if avatar.unit_type != 2: avatar.hand_item = int(unit.get("handItem",0))
	if avatar.unit_type != 2: avatar.dance = int(unit.get("dance",0)); avatar.idle = bool(unit.get("idle",false))
	if avatar.unit_type != 2 and unit.has("sign"): avatar.show_sign(int(unit.sign))
	avatar.tile = Vector3(float(unit.x),float(unit.y),float(unit.z))
	avatar.target = avatar.tile
	avatar.direction = int(unit.get("direction",2))
	avatar.posture = {"stand":"std","sit":"sit","lay":"lay"}.get(str(unit.get("posture","stand")),"std")
	if avatar.unit_type != 2: avatar.head_direction = int(unit.get("headDirection",avatar.direction))
	if avatar.unit_type != 2: avatar.posture_height = float(unit.get("postureHeight",0.0))
	avatar.is_local = local or (avatar.unit_type == 1 or unit.get("transformedAvatar",false)) and int(unit.get("id",-2)) == self_id
	if unit.has("figure"): apply_figure(avatar,unit.figure)
	# Authored plant postures are read from the figure's loaded pet bundle.
	# Applying grw/rip before the figure silently drops the initial action.
	if avatar.unit_type == 2: avatar.set_pet_gesture(str(unit.get("petGesture",""))); avatar.set_pet_action(str(unit.get("petAction","")))
	avatar.process_priority = -10
	actor_layer.add_child(avatar)
	units[index] = avatar
	if avatar.is_local:
		adopt_local_avatar(avatar,index)

func adopt_local_avatar(avatar, index: int) -> void:
	avatar.is_local = true; local_avatar = avatar; self_index = index
	hud.player_name = avatar.actor_name
	var portrait = Avatar.new()
	portrait.configure(bank,metadata); portrait.head_only = true; portrait.direction = 4
	apply_figure(portrait,str(avatar.get_meta("unit",{}).get("humanFigure",avatar.figure)))
	hud.set_portrait(portrait)
	center_room_camera(iso(avatar.tile))

func walk(point: Vector2i) -> void:
	if performance_trace.active():performance_trace.action("walk",current_room,"%d,%d" % [point.x,point.y])
	if native_room.active:
		if point == last_walk: return
		last_walk = point; sent_moves += 1; native_room.walk(point); return
	if net.online:
		if point == last_walk: return
		last_walk = point
		net.send(3320,[point.x,point.y])
		sent_moves += 1
	elif cms.session_active: return
	elif is_instance_valid(local_avatar):
		var current: Vector3 = local_avatar.target if local_avatar.interpolation < 1.0 else local_avatar.tile
		var start := Vector2i(roundi(current.x),roundi(current.y))
		if navigation.is_in_boundsv(start) and navigation.is_in_boundsv(point) and not navigation.is_point_solid(point):
			navigation.set_point_solid(start,false)
			local_route.assign(navigation.get_id_path(start,point))
			if not local_route.is_empty(): local_route.pop_front()
			advance_local_walk()

func advance_local_walk() -> void:
	if local_route.is_empty() or local_avatar.interpolation < 1.0:return
	var next: Vector2i = local_route.pop_front()
	var current := Vector2i(roundi(local_avatar.tile.x),roundi(local_avatar.tile.y))
	var delta := next-current
	var direction: int = native_room.WALK_DIRECTIONS.find(Vector2i(signi(delta.x),signi(delta.y)))
	local_avatar.head_direction = direction
	local_avatar.update_position(local_avatar.tile,Vector3(next.x,next.y,heights.get(next,0)),direction,true)

func figure_known(figure: String) -> bool:
	for token in figure.split("."):
		var fields := token.split("-")
		if fields.size() < 2 or not metadata.sets.has(fields[0]): continue
		if not metadata.sets[fields[0]].sets.has(fields[1]): return false
		var palette: Dictionary = metadata.palettes.get(str(int(metadata.sets[fields[0]].palette)),{})
		for index in range(2,fields.size()):
			if not palette.has(fields[index]): return false
	return true

func apply_figure(avatar, figure: String) -> void:
	avatar.wanted_figure = figure
	if figure_known(figure) or not cms.session_active: avatar.set_figure(figure)
	else: services.resolve_figure(avatar,figure)

func enter_room(id: int) -> void:
	if native_room.enabled: native_room.open(id); return
	if not net.online: return
	if id == 1576:
		minigames.open("lido"); return
	pending_room = id
	net.send(2312,[id,""])
	status.text = "Entrando a la sala #%d…" % id

func apply_pending_effects() -> void:
	var now := Time.get_ticks_msec()
	for index in pending_effects.keys():
		if units.has(index) and now >= int(pending_effects[index].at):
			units[index].effect_id = int(pending_effects[index].effect); pending_effects.erase(index)

func _process(delta: float) -> void:
	performance_trace.frame(current_room)
	if access_home_visible():return
	var status_changed := status.text != status_seen
	if status_changed:
		status_seen = status.text;status_remaining = 12.0
	status_remaining = maxf(0,status_remaining-delta)
	status.visible = status_remaining > 0 and not status.text.is_empty()
	var feedback_width := clampf(get_viewport_rect().size.x-32,1,380)
	# Keep the status in two lines even if text shaping completes on the next frame.
	if status_changed or not is_equal_approx(status_width,get_viewport_rect().size.x):
		status_width = get_viewport_rect().size.x
		status.size = Vector2(feedback_width,38)
		status.position = Vector2((status_width-feedback_width)/2,24)
	apply_pending_effects()
	if drag and not Input.is_mouse_button_pressed(MOUSE_BUTTON_MIDDLE): drag = false
	if is_instance_valid(local_avatar) and is_instance_valid(hud.portrait):
		var figure := str(local_avatar.get_meta("unit",{}).get("humanFigure",local_avatar.figure))
		if hud.portrait.wanted_figure != figure:apply_figure(hud.portrait,figure)
	warm_local_walking_art()
	process_pending_furniture()
	for avatar in units.values(): avatar.position = iso(avatar.tile if avatar.unit_type == 2 else avatar.render_tile())
	for avatar in units.values():
		if avatar.unit_type != 2: avatar.mounted = bool(avatar.get_meta("unit",{}).get("mounted",avatar.effect_id == 77))
	var posed_pets := {}
	for pet in units.values():
		if pet.unit_type != 2:continue
		var details: Dictionary = pet.get_meta("unit",{})
		if not (details.get("riding",false) or details.get("saddle",false)):continue
		var rider_id := int(details.get("riderId",-1))
		var rider = units.get(rider_id)
		var height := 1.01 if str(details.get("mountKind","")) == "rpg" else 1.0
		if is_instance_valid(rider) and rider.mounted and rider.tile.z-pet.tile.z >= .75:
			pose_riding_pet(pet,rider,height)
			posed_pets[pet] = true
			continue
		for candidate in units.values():
			if rider_id >= 0 and rider_id != int(candidate.user_id):continue
			if candidate.unit_type != 1 or not candidate.mounted or absf(candidate.tile.x-pet.tile.x)+absf(candidate.tile.y-pet.tile.y) > .1 or candidate.tile.z-pet.tile.z < .75:continue
			pose_riding_pet(pet,candidate,height)
			posed_pets[pet] = true
			break
	for pet in units.values():
		if pet.unit_type == 2 and is_instance_valid(pet.rider) and not posed_pets.has(pet):
			pet.sync_rider(null)
	if is_instance_valid(local_avatar):
		if offline:advance_local_walk()
	update_room_camera(delta)
	var point = from_screen(get_global_mouse_position())
	if point != hover and get_viewport().gui_get_hovered_control() == null:
		hover = point
		floor_layer.cursor.queue_redraw()
	frame_ticks += delta
	if frame_ticks > 1:
		frame_ticks = 0
		hud.queue_redraw()
		get_window().title = "%s | %d FPS | %s" % [runtime_title,Engine.get_frames_per_second(),"En línea" if cms.session_active else "Vista local"]
	if right_walk and (not Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT) or get_viewport().gui_get_hovered_control() != null):right_walk = false
	if right_walk and not drag:
		right_walk_clock += delta
		if right_walk_clock >= .1:
			right_walk_clock = 0
			walk(from_screen(get_global_mouse_position()))

func process_pending_furniture() -> void:
	var moving: bool = is_instance_valid(local_avatar) and local_avatar.walking
	var active_input: bool = moving
	var deadline := Time.get_ticks_usec()+(1450 if bank.outdoor and active_input else 2600)
	var keys := pending_furniture.keys()
	if bank.outdoor:
		keys = keys.slice(0,96)
		bank.prefetch_furniture(pending_furniture,keys)
	var spawned := 0
	for key in keys:
		if Time.get_ticks_usec() >= deadline or (bank.outdoor and spawned >= 20):break
		var item: Dictionary = pending_furniture[key]
		if bank.outdoor and bank.furniture_bundle_pending(item):continue
		pending_furniture.erase(key)
		spawn_furniture(item)
		spawned += 1
	for index in range(mini(8 if bank.outdoor else 24,retiring_furniture.size())):
		if index > 0 and Time.get_ticks_usec() >= deadline:break
		retiring_furniture.pop_back().queue_free()

func warm_local_walking_art() -> void:
	if not is_instance_valid(local_avatar) or local_avatar.figure.is_empty() or local_avatar.walking:return
	var horse = local_avatar.riding_pet
	var mount_figure := str(horse.figure) if is_instance_valid(horse) else ""
	var key: String = "%s:%d:%s:%s" % [local_avatar.figure,local_avatar.effect_id,str(local_avatar.mounted),mount_figure]
	if key != walking_art_key:
		walking_art_key = key
		walking_art_step = 0
		walking_art_direction = local_avatar.direction
	if walking_art_step >= 32:return
	var direction := posmod(walking_art_direction+walking_art_step/4,8)
	local_avatar.prepare_walk_frame(direction,walking_art_step%4)
	if local_avatar.mounted and is_instance_valid(horse):horse.prepare_walk_frame(direction,walking_art_step%4)
	walking_art_step += 1

func pose_riding_pet(pet,rider,height: float) -> void:
	pet.sync_rider(rider)
	pet.tile = rider.render_tile()-Vector3(0,0,height)
	pet.position = iso(pet.tile)
	var phase := maxi(0,rider.last_frame) if rider.walking else 0
	if pet.direction != rider.direction or pet.walking != rider.walking or int(pet.get_meta("ridden_phase",-1)) != phase:
		pet.set_meta("ridden_phase",phase)
		pet.direction = rider.direction; pet.walking = rider.walking; pet.queue_redraw(); rider.queue_redraw()

func _exit_tree() -> void:
	bank.stop_furniture_prefetch()
	performance_trace.stop("closed")

func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F11:
		var window := get_window()
		window.mode = Window.MODE_MAXIMIZED if window.mode == Window.MODE_FULLSCREEN else Window.MODE_FULLSCREEN
		get_viewport().set_input_as_handled()
		return
	if not performance_trace.active():return
	if event is InputEventMouseButton and event.pressed:
		performance_trace.action("click",current_room,"%d %d,%d" % [event.button_index,int(event.position.x),int(event.position.y)])

func _unhandled_input(event: InputEvent) -> void:
	if access_home_visible():return
	if event is InputEventKey and event.pressed:
		if not event.echo and (native_room.active or net.online) and event.unicode > 32 and not (event.ctrl_pressed or event.alt_pressed or event.meta_pressed) and not (event.keycode == KEY_R and not services.placement.is_empty()):
			if get_viewport().gui_get_focus_owner() == null or get_viewport().gui_get_focus_owner() == chat:
				var character := String.chr(event.unicode)
				chat.grab_focus()
				if chat.text.length() < chat.max_length:
					chat.insert_text_at_caret(character)
				get_viewport().set_input_as_handled()
				return
		if event.keycode == KEY_SPACE:
			set_camera_follow(true)
			if is_instance_valid(local_avatar):camera_goal = iso(local_avatar.render_tile())
		elif event.keycode == KEY_ENTER and chat.visible: chat.grab_focus()
		elif event.keycode == KEY_ESCAPE: services.cancel_placement()
		elif event.keycode == KEY_R and not services.placement.is_empty() and str(services.placement.get("type","")).to_upper() != "I": services.placement.rotation = (int(services.placement.rotation)+2)%8
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			camera.zoom = (camera.zoom*1.1).clamp(Vector2(0.4,0.4),Vector2(4,4))
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			camera.zoom = (camera.zoom/1.1).clamp(Vector2(0.4,0.4),Vector2(4,4))
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			drag = event.pressed
		elif event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			room_click(get_canvas_transform().affine_inverse()*event.position,event.double_click)
	elif event is InputEventMouseMotion and drag:
		set_camera_follow(false)
		center_room_camera(camera_center-event.relative/camera.zoom)

func room_click(point: Vector2, double_click := false) -> void:
	var tile := from_screen(point)
	if not services.placement.is_empty():
		if str(services.placement.get("type","")).to_upper() == "I": services.place_on_wall(point)
		else: services.place_at(tile)
		return
	var hit := preload("res://scripts/scene_picking.gd").pick(units,objects,point)
	if hit.get("kind","") == "avatar":
		var avatar = hit.object
		if native_room.active and avatar.unit_type in [2,3,4] and not avatar.get_meta("unit",{}).get("transformedAvatar",false): companions.show_native_inhabitant(avatar); return
		if native_room.active and native_room.room_tag_active and not avatar.is_local and avatar.unit_type==1:
			var tag: Dictionary = await cms.native.request("rooms.look",{"userId":int(avatar.user_id)})
			if tag.get("tagged",false) or not is_instance_valid(avatar):return
		if net.online and companions.show_context(avatar): return
		if (net.online or native_room.active) and not avatar.is_local: services.show_player(avatar)
		elif avatar.is_local: services.show_own_avatar_menu(avatar)
		return
	if is_instance_valid(selected_object): selected_object.selected = false; selected_object.queue_redraw()
	selected_object = hit.get("object") if hit.get("kind","") == "furniture" else null
	if is_instance_valid(selected_object):
		if wired.pick(selected_object.item_id): return
		if native_wired_windows != null and native_wired_windows.pick(selected_object.item_id):return
		selected_object.selected = true; selected_object.queue_redraw()
		if double_click:
			if native_room.active: native_room.use_item(selected_object.item_id,point)
			elif net.online: services.use_furniture(selected_object.item_id)
			else:
				selected_object.state = (selected_object.state+1)%3; selected_object.update_layers()
		elif (net.online or native_room.active): services.show_furniture(selected_object)
	elif native_room.active or net.online or offline:
		services.toggle_window("own_avatar")
		walk(tile)

func _on_packet(header: int, r) -> void:
	if wired != null and wired.handle(header,r): return
	if companions != null and companions.handle(header,r): return
	match header:
		780: room_rights = r.i()
		339: room_rights = 5
		2392: room_rights = 0
		2547,1453:
			for n in range(r.count() if header == 1453 else 1):
				var id: int = r.i() if header == 1453 else r.s().to_int()
				var value: String = r.object_data()
				if not r.valid: break
				if pending_furniture.has(id): pending_furniture[id].extra_data = value; pending_furniture[id].object_data = r.last_object_data.duplicate(true)
				if objects.has(id): objects[id].set_object_data(value,r.last_object_data); services.refresh_mannequin(id)
		1167:
			var index: int = r.i(); var effect: int = r.i(); var delay: int = r.i()
			if r.valid: pending_effects[index] = {"effect":effect,"at":Time.get_ticks_msec()+maxi(0,delay)}
		4000:
			net.retryable = false
			status.text = "El servidor cerró la sesión (código %d)." % r.i()
		3547:
			floor_layer.hide_walls = r.boolean()
			r.i(); r.i()
			floor_layer.queue_redraw()
		2725:
			self_id = r.i()
			var username: String = r.s()
			status.text = "Conectado como "+username
			for avatar in units.values():
				if avatar.unit_type == 1 and avatar.user_id == self_id:
					adopt_local_avatar(avatar,int(units.find_key(avatar)))
		2454:
			var kind: String = r.s()
			var value: String = r.s()
			if kind == "floor": floor_layer.floor_id = value
			elif kind == "wallpaper": floor_layer.wall_id = value
			floor_layer.queue_redraw()
		2233:
			var index: int = r.i()
			var dance: int = r.i()
			if units.has(index): units[index].dance = dance
		1631:
			var index: int = r.i()
			var expression: int = r.i()
			if units.has(index):
				units[index].perform_action(expression)
		2031:
			var model: String = r.s()
			var id: int = r.i()
			clear_room()
			current_room = id
			connected_room = id
			hud.set_room_chat(true)
			room = {"model":model,"items":[]}
			for reference in rooms:
				if int(reference.id) == id: room = reference.duplicate(); break
			title.text = str(room.get("name","Sala #%d"%id))+"   /   Online"
			net.send(2300)
		1301:
			r.boolean()
			floor_layer.wall_height = 3.6+maxi(0,r.i())
			parse_heightmap(r.s())
		1369:
			for n in range(r.count(5000)): r.i(); r.s()
			for n in range(r.count()):
				var item: Dictionary = r.wall_item()
				if r.valid: pending_furniture[int(item.id)] = item
		2187,2009:
			var item: Dictionary = r.wall_item()
			if r.valid: pending_furniture[int(item.id)] = item
		3208:
			var id: int = r.s().to_int()
			pending_furniture.erase(id)
			if objects.has(id): objects[id].queue_free(); objects.erase(id)
			if stickies.pending_id == id: stickies.close(false)
		2202:
			var id: int = r.s().to_int()
			var text: String = r.s()
			if r.valid: stickies.receive(id,text)
		1778:
			for n in range(r.count(5000)): r.i(); r.s()
			var items: Array = []
			for n in range(r.count()): items.append(r.floor_item())
			if r.valid:
				for item in items: pending_furniture[int(item.id)] = item
		1534,3776:
			var item: Dictionary = r.floor_item()
			if r.valid: pending_furniture[int(item.id)] = item
		2703:
			var id: int = r.s().to_int()
			pending_furniture.erase(id)
			if objects.has(id):
				objects[id].queue_free(); objects.erase(id)
			services.refresh_mannequin(id)
			gifts.removed(id)
		2234: gifts.configuration(r)
		56: gifts.opened(r)
		1517: services.notify("No se encontró al destinatario del regalo.")
		374:
			for unit in r.units(): spawn_unit(unit)
		1640:
			for n in range(r.count(2000)):
				var index: int = r.i()
				var pos := Vector3(r.i(),r.i(),r.s().to_float())
				var head: int = r.i()
				var dir: int = r.i()
				var actions: String = r.s()
				var next := pos
				var moving := false
				for action in actions.split("/"):
					if action.begins_with("mv "):
						var values = action.substr(3).split(",")
						if values.size() >= 3:
							next = Vector3(float(values[0]),float(values[1]),float(values[2])); moving = true
				if units.has(index) and r.valid:
					units[index].head_direction = head
					units[index].posture = "lay" if "/lay " in actions else ("sit" if "/sit " in actions else "std")
					if int(units[index].unit_type) != 2:
						units[index].posture_height = 0.0
						for state in actions.split("/"):
							var fields := state.split(" ",false)
							if fields.size() >= 2 and fields[0] in ["sit","lay"]: units[index].posture_height = absf(float(fields[1])) if fields[0] == "lay" else float(fields[1])
					units[index].update_position(pos,next,dir,moving)
		2661:
			var index: int = r.s().to_int()
			if units.has(index):
				units[index].queue_free(); units.erase(index)
		3920:
			var index: int = r.i()
			var figure: String = r.s()
			if index == -1: index = self_index
			if units.has(index):
				apply_figure(units[index],figure)
				if units[index].is_local and is_instance_valid(hud.portrait): apply_figure(hud.portrait,figure)
		1446,1036,2704:
			var index: int = r.i()
			var message: String = r.s()
			if units.has(index):
				chat_history.append(units[index].actor_name+": "+message)
				units[index].speech = message
				units[index].speech_kind = {1446:"talk",1036:"shout",2704:"whisper"}.get(header,"talk")
				units[index].speech_time = 5.0
		899:
			status.text = "El servidor no permitió entrar a esa sala."
	if services: services.on_packet(header,r)
	if not r.valid:
		push_warning("Invalid or unsupported packet structure: %d" % header)

func show_wardrobe() -> void:
	services.show_appearance()
