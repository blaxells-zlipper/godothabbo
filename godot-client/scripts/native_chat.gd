extends Node
const LevelName = preload("res://scripts/level_name_style.gd")
var game
var backend
var last_message := 0
var bank_journal = preload("res://scripts/bank_journal.gd").new()
var typing_clock = preload("res://scripts/typing_clock.gd").new()
var typing_generation := -1
var style_generation := 0
var style_result: Dictionary = {}
var style_busy := false
var mentions: Array = []
var bubble_layer: Control
var bubbles: Array = []
const Bubble = preload("res://scripts/original_chat_bubble.gd")

func _ready() -> void: backend.event_received.connect(receive)
func reset() -> void:
	mentions.clear()
	if is_instance_valid(game.services.windows.get("mentions")):game.services.windows.mentions.queue_free()
	style_generation += 1;style_result.clear();style_busy = false
	typing_clock.reset(); typing_generation = -1
	last_message = 0; game.chat_history.clear()
	clear_bubbles()
	bank_journal.reset()
	if is_instance_valid(game.chat): game.chat.clear()

func show_styles():
	if not game.native_room.active:game.services.notify("Entra a una sala para elegir tu estilo de chat.");return
	style_generation += 1;style_busy = false;var token := style_generation;var room_token := int(game.native_room.generation)
	if game.services.toggle_window("chat_styles"):return
	var content: VBoxContainer = game.services.window("chat_styles","Estilos de chat",Vector2i(350,310))
	game.services.place_chat_picker(content,-1)
	var feedback = game.services.note(content,"Cargando estilos…")
	var response: Dictionary = await backend.request("rooms.chat.styles",{})
	if token != style_generation or room_token != int(game.native_room.generation) or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	style_result = response
	if style_result.has("error"):feedback.text = "No se pudieron cargar los estilos. Vuelve a intentarlo.";return
	feedback.hide()
	var scrolling := ScrollContainer.new();scrolling.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scrolling.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(scrolling)
	var grid := GridContainer.new();grid.columns = 3;grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scrolling.add_child(grid)
	for entry in style_result.get("styles",[]):
		var control := Button.new();control.custom_minimum_size = Vector2(68,38);control.size_flags_horizontal = Control.SIZE_EXPAND_FILL;control.tooltip_text = str(entry.name).replace("_"," ").capitalize()
		control.set_meta("chat_style",int(entry.id));control.toggle_mode = true;control.button_pressed = int(entry.id) == int(style_result.selected)
		var skin := preload("res://scripts/original_chat_bubble.gd").style(int(entry.id))
		control.icon = preload("res://scripts/original_chat_bubble.gd").texture(str(skin.body),0);control.add_theme_constant_override("icon_max_width",48);control.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		grid.add_child(control);control.pressed.connect(save_style.bind(int(entry.id),feedback,grid,token,room_token))
	game.services.button(content,"Historial del chat",game.services.show_chat_history)

func save_style(id: int,feedback: Label,grid: GridContainer,token: int,room_token: int):
	if style_busy or token != style_generation or room_token != int(game.native_room.generation):return
	style_busy = true
	var response: Dictionary = await backend.request("rooms.chat.style",{"style":id})
	if token != style_generation or room_token != int(game.native_room.generation):return
	style_busy = false;style_result = response
	if not preload("res://scripts/ui_lifecycle.gd").current(feedback):return
	feedback.text = "Estilo guardado." if style_result.get("saved",false) else "No se pudo guardar el estilo. Vuelve a intentarlo."
	if style_result.get("saved",false):
		feedback.hide()
		for control in grid.get_children():control.set_pressed_no_signal(int(control.get_meta("chat_style",-1)) == id)
		feedback.get_window().close_requested.emit()
	else:feedback.show()

func room_changed() -> void:
	style_generation += 1;style_busy = false
	var window = game.services.windows.get("chat_styles")
	if is_instance_valid(window):preload("res://scripts/ui_lifecycle.gd").retire(window)
	game.services.windows.erase("chat_styles")
	typing_clock.reset(); typing_generation = int(game.native_room.generation)

func ensure_typing_session() -> bool:
	if typing_generation != int(game.native_room.generation): room_changed()
	return game.native_room.enabled and game.native_room.active

func input_changed(text: String) -> void:
	if not ensure_typing_session(): return
	var edge: Variant = typing_clock.edit(text,Time.get_ticks_msec()/1000.0)
	if edge != null: publish_typing(bool(edge))

func _process(_delta: float) -> void:
	if not bubbles.is_empty():layout_bubbles()
	if not is_instance_valid(game) or not ensure_typing_session(): return
	var edge: Variant = typing_clock.tick(Time.get_ticks_msec()/1000.0)
	if edge != null: publish_typing(bool(edge))

func publish_typing(value: bool) -> void:
	if not ensure_typing_session(): return
	var token := typing_generation
	await backend.request("rooms.typing",{"roomId":int(game.native_room.room_id),"typing":value})
	if token != int(game.native_room.generation): return

static func error_message(error: String) -> String:
	return {"room_message_too_long":"El mensaje supera el límite de la sala.","account_muted":"Tu cuenta está silenciada.","room_message_rate_limited":"Espera un momento antes de volver a hablar.","whisper_target_not_in_room":"Ese jugador no está en esta sala.","invalid_whisper_target":"Escribe :whisper nombre mensaje para susurrar.","chat_command_authority_pending":"Ese comando todavía no está migrado.","moderation_report_pending":"Ese mensaje requiere una regla de moderación todavía no migrada.","database_commit_uncertain":"No se confirmó el registro del mensaje. No se ha anunciado una entrega.","room_session_required":"Entra a una sala para hablar."}.get(error,"No se pudo enviar el mensaje de sala.")

func send_message(original: String) -> Dictionary:
	if ensure_typing_session():
		var edge: Variant = typing_clock.submit()
		if edge != null: publish_typing(bool(edge))
	var token: int = game.native_room.generation
	var params := {"message":original,"kind":"talk"}
	if original.begins_with(":"):params.request = "chat-"+Crypto.new().generate_random_bytes(16).hex_encode()
	var bank := bank_journal.identify(original)
	if not bank.is_empty() and game.native_room.active:
		var restored: Dictionary = bank_journal.restore(int(game.self_id))
		if restored.has("error"):game.status.text = "No se pudo leer la confirmación pendiente del banco.";return restored
		if not bank_journal.pending.is_empty():
			var confirmation: Dictionary = await resolve_bank_pending()
			if confirmation.has("error"):return confirmation
			if confirmation.get("confirmed",false):return {"handled":true,"delivered":false,"bankConfirmed":true}
		var operation: Dictionary = bank_journal.begin(int(game.self_id),bank)
		if operation.has("error"):game.status.text = "No se pudo guardar la solicitud de banco; no se ha enviado.";return operation
		params.request = str(operation.request)
	if original.begins_with(":shout "): params.message = original.substr(7); params.kind = "shout"
	elif original.begins_with(":whisper "):
		var text := original.substr(9); var separator := text.find(" ")
		params.kind = "whisper"; params.target = text.substr(0,separator) if separator >= 0 else text
		params.message = text.substr(separator+1) if separator >= 0 else ""
	var result: Dictionary
	if not game.native_room.active: result = {"error":"room_session_required"}
	elif params.kind == "whisper" and str(params.message).is_empty(): result = {"error":"invalid_whisper_target"}
	else: result = await backend.request("chat.send",params)
	if token != game.native_room.generation or not game.native_room.enabled: return {"cancelled":true}
	if not bank.is_empty() and not result.has("error"):bank_journal.clear()
	if result.has("error"):
		game.status.text = error_message(str(result.error)) if bank.is_empty() else "El movimiento de banco no está confirmado. Usa ‘Confirmar banco pendiente’ para consultar su estado antes de repetirlo."
		# HUD clears synchronously after emitting its signal. Restore only if
		# the player has not started a different message or changed sessions.
		await get_tree().process_frame
		if token == game.native_room.generation and game.chat.text.is_empty(): game.chat.text = original
	elif result.get("muted",false): game.status.text = "Has enviado mensajes demasiado rápido. Tu cuenta está silenciada temporalmente."
	return result
func resolve_bank_pending() -> Dictionary:
	var owner := int(game.self_id);var token: int = game.cms.generation
	var restored: Dictionary = bank_journal.restore(owner)
	if restored.has("error"):game.status.text = "No se pudo leer la confirmación pendiente del banco.";return restored
	if bank_journal.pending.is_empty():game.status.text = "No hay movimientos de banco pendientes.";return {"confirmed":false}
	var request: Dictionary = bank_journal.pending.duplicate(true);request.erase("owner")
	var result: Dictionary = await backend.request("economy.bank.receipt",request)
	if int(game.self_id) != owner or game.cms.generation != token:return {"cancelled":true,"error":"La sesión cambió."}
	if result.has("error"):game.status.text = "El movimiento de banco sigue pendiente de confirmación. Conservamos su solicitud.";return result
	bank_journal.clear()
	game.status.text = "Movimiento anterior confirmado. Repite el comando solo si deseas otro movimiento." if result.get("confirmed",false) else "El movimiento anterior no se guardó; puedes repetirlo."
	game.native_economy.refresh()
	return result

func receive(topic: String, data: Dictionary) -> void:
	if topic=="commands.mentions_open" and game.native_room.enabled:
		show_mentions()
		return
	if topic=="commands.mention" and game.native_room.enabled:
		mentions.push_front(data.duplicate(true))
		if mentions.size()>100:mentions.pop_back()
		if is_instance_valid(game.services.windows.get("mentions")):show_mentions()
		else:game.services.notify("%s te mencionó." % str(data.name))
		return
	if topic=="commands.find_furni" and game.native_room.enabled:
		var found: VBoxContainer = game.services.notify(str(data.message))
		game.services.button(found,str(data.name),func():
			await game.services.show_native_catalog()
			await game.services.load_native_offers(int(data.pageId)))
		return
	if topic=="commands.room_game" and game.native_room.enabled:
		var invite: VBoxContainer = game.services.notify("%s · %s\n%s" % [str(data.roomName),str(data.name),str(data.message)])
		game.services.button(invite,"Ir a la sala",func():await game.native_room.open(int(data.roomId)))
		return
	if topic=="commands.mod_tag" and game.native_room.enabled:
		var mod_alert: VBoxContainer = game.services.notify(str(data.message))
		game.services.button(mod_alert,"Ir a la sala",func():await game.native_room.open(int(data.targetRoomId)))
		return
	if topic == "commands.notice" and game.native_room.enabled:
		var notice: VBoxContainer = game.services.notify(str(data.message))
		var url := str(data.get("url",""))
		if url.begins_with("http://") or url.begins_with("https://"):game.services.button(notice,"Abrir enlace",func():OS.shell_open(url))
		return
	if topic != "chat.message" or not game.native_room.active or int(data.get("roomId",0)) != game.native_room.room_id: return
	var id := int(data.get("messageId",0)); var uid := int(data.get("userId",0))
	if id <= last_message or (not game.units.has(uid) and str(data.kind) != "whisper" and not data.get("staffCopy",false)): return
	last_message = id
	if game.units.has(uid):
		var actor = game.units[uid]
		show_bubble(actor,str(data.message),str(data.kind),int(data.get("bubble",0)),data.get("nameStyle",{}))
		actor.set_meta("level_chat_style",data.get("nameStyle",{}))
		actor.chat_emotion = int(data.get("emotion",0))
		actor.chat_emotion_until = actor.clock+2.0; actor.queue_redraw()
	append_history(LevelName.plain(str(data.name),data.get("nameStyle",{}))+(" (susurro)" if data.kind == "whisper" else "")+": "+str(data.message))

func append_history(line: String) -> void:
	game.chat_history.append(line)
	while game.chat_history.size() > 200: game.chat_history.pop_front()
	game.services.refresh_chat_history()

func show_bubble(actor, text: String, kind: String, style: int, name_style: Dictionary = {}) -> void:
	actor.speech = text; actor.speech_time = 5.0; actor.speech_kind = kind; actor.speech_style = style
	actor.set_meta("chat_overlay",true)
	if actor.original_bubble != null:actor.original_bubble.hide()
	if not is_instance_valid(bubble_layer):
		bubble_layer = Control.new()
		bubble_layer.name = "RoomChatBubbles"
		bubble_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		game.ui.add_child(bubble_layer)
	var bubble := Bubble.new()
	bubble.actor = actor
	bubble.message = {"text":text,"kind":kind,"style":style,"nameStyle":name_style}
	bubble_layer.add_child(bubble)
	bubble.sync()
	actor.speech_layout = bubble.paragraph
	actor.speech_box = bubble.box
	actor.speech_layout_key = bubble.key
	bubbles.append({"node":bubble,"expires":Time.get_ticks_msec()+5000})
	if bubbles.size() > 12:
		var oldest: Dictionary = bubbles.pop_front()
		oldest.node.hide()
		oldest.node.queue_free()
	layout_bubbles()

func layout_bubbles() -> void:
	var now := Time.get_ticks_msec()
	var occupied: Array[Rect2] = []
	var view: Vector2 = game.get_viewport_rect().size
	for index in range(bubbles.size()-1,-1,-1):
		var entry: Dictionary = bubbles[index]
		var bubble: Bubble = entry.node
		if now >= int(entry.expires) or not is_instance_valid(bubble.actor):
			bubble.hide();bubble.queue_free();bubbles.remove_at(index)
			continue
		bubble.sync()
		var anchor: Vector2 = bubble.actor.get_global_transform_with_canvas() * Vector2(0,-87)
		var position := anchor-Vector2(bubble.size.x/2,bubble.size.y)
		position.x = clampf(position.x,6,maxf(6,view.x-bubble.size.x-6))
		for placed in occupied:
			if Rect2(position,bubble.size).grow(4).intersects(placed):position.y = placed.position.y-bubble.size.y-8
		bubble.position = position
		bubble.visible = position.y>=0 and anchor.y<view.y+12 and anchor.x>=0 and anchor.x<view.x
		if bubble.visible:
			occupied.append(Rect2(position,bubble.size))
			occupied.sort_custom(func(a: Rect2,b: Rect2):return a.position.y>b.position.y)

func clear_bubbles() -> void:
	for entry in bubbles:
		entry.node.hide()
		entry.node.queue_free()
	bubbles.clear()

func show_mentions() -> void:
	var content: VBoxContainer = game.services.window("mentions","Menciones",Vector2i(480,420))
	if mentions.is_empty():
		game.services.note(content,"Todavía no hay menciones.")
		return
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(rows)
	for entry in mentions:
		var id := int(entry.roomId)
		game.services.note(rows,"%s · %s" % [str(entry.name),str(entry.message)])
		game.services.button(rows,"Ir a la sala",func():await game.native_room.open(id))
