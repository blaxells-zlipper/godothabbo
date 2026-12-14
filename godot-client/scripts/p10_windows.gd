extends RefCounted

static func batch(room) -> void:
	var game = room.game
	var content: VBoxContainer = game.services.window("command_batch","Ejecutar comandos",Vector2i(520,390))
	var input := TextEdit.new()
	input.placeholder_text = "Escribe un comando por línea"
	input.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(input)
	var status: Label = game.services.note(content,"")
	var token: int = room.generation
	var submit := Button.new()
	submit.text = "Ejecutar comandos"
	content.add_child(submit)
	submit.pressed.connect(func():
		if token!=room.generation:return
		submit.disabled = true
		var result: Dictionary = await room.backend.request("commands.multi.run",{"text":input.text,"request":"multi-ui-"+Crypto.new().generate_random_bytes(16).hex_encode()})
		if token!=room.generation or not is_instance_valid(status):return
		submit.disabled = false
		if result.has("error"):
			status.text = "No se pudo ejecutar la lista (%s)." % str(result.error)
			return
		var lines: Array[String] = []
		for row in result.get("lines",[]):
			lines.append("%d. %s · %s" % [int(row.index),str(row.get("command","")), "Ejecutado" if row.get("success",false) else str(row.get("error","Omitido"))])
		status.text = "\n".join(lines))
	input.grab_focus()

static func hotel(room,data := {}) -> void:
	var game = room.game
	var content: VBoxContainer = game.services.window("native_hotel_view","Vista del hotel",Vector2i(540,510))
	var view: Dictionary = await room.backend.request("hotelview.state",{}) if data.is_empty() else data
	if not is_instance_valid(content):return
	if view.has("error"):
		game.services.note(content,"No se pudo cargar la vista del hotel.");return
	var list := ScrollContainer.new();list.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(list)
	var body := VBoxContainer.new();body.size_flags_horizontal = Control.SIZE_EXPAND_FILL;list.add_child(body)
	game.services.note(body,"Salón de la fama")
	if view.get("winners",[]).is_empty():game.services.note(body,"Todavía no hay puntuaciones.")
	for entry in view.get("winners",[]):
		game.services.button(body,"%d. %s · %d" % [int(entry.rank),str(entry.name),int(entry.points)],func():game.profile_windows.show_profile(int(entry.userId)))
	for entry in view.get("news",[]):
		game.services.note(body,str(entry.title));game.services.note(body,str(entry.text))
		if str(entry.button_type)=="client" and not str(entry.button_text).is_empty():
			game.services.button(body,str(entry.button_text),func():room.open_wired_page(str(entry.button_link)))

static func offer(room) -> void:
	var game = room.game
	var content: VBoxContainer = game.services.window("target_offer","Oferta especial",Vector2i(470,320))
	game.native_economy.restore_pending()
	if str(game.native_economy.pending_purchase.get("kind",""))=="target":
		game.services.button(content,"Consultar compra pendiente",func():
			var resolved: Dictionary = await game.native_economy.retry_pending()
			if not is_instance_valid(content):return
			if resolved.has("error"):game.services.note(content,str(resolved.error))
			else:offer(room))
	var state: Dictionary = await room.backend.request("economy.target.state",{})
	if not is_instance_valid(content):return
	if state.has("error"):game.services.note(content,"No se pudo consultar la oferta.");return
	if not state.get("active",false):game.services.note(content,"No hay una oferta activa.");return
	var active: Dictionary = state.offer
	game.services.note(content,str(active.title));game.services.note(content,str(active.description))
	game.services.note(content,"%d créditos · %d puntos (%d) · %d disponibles" % [int(active.credits),int(active.points),int(active.pointsType),int(active.remaining)])
	var feedback: Label = game.services.note(content,"")
	var buy_button := Button.new();buy_button.text = "Comprar";buy_button.disabled = int(active.remaining)<=0;content.add_child(buy_button)
	buy_button.pressed.connect(func():
		buy_button.disabled = true
		var purchased: Dictionary = await game.native_economy.purchase("target",{"offerId":int(active.id),"quantity":1,"request":"target-"+Crypto.new().generate_random_bytes(16).hex_encode()})
		if not is_instance_valid(feedback):return
		if purchased.has("error"):
			feedback.text = str(purchased.error);buy_button.disabled = false
		else:offer(room))
