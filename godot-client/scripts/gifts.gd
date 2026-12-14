extends Node
## Original gift card and wrapping metadata, native widgets and binary protocol.
var game
var wrapping: Dictionary = {}
var item_id := 0
var pending_open := 0
var opened_result: Dictionary = {}
var content: VBoxContainer
var paper: Control
var feedback: Label
var preview
var serial := 0
var native

func _ready():
	native = preload("res://scripts/native_gifts.gd").new();native.host = self;native.game = game;add_child(native)

static func limited_message(text: String) -> String:
	var units := 0
	for index in range(text.length()):
		units += 2 if text.unicode_at(index) > 65535 else 1
		if units > 140: return text.substr(0,index)
	return text

func reset() -> void:
	if native != null:native.reset()
	serial += 1
	item_id = 0; pending_open = 0; wrapping.clear()
	opened_result.clear()
	if game.services.windows.has("gift") and is_instance_valid(game.services.windows.gift): game.services.windows.gift.queue_free()

func window(title: String) -> VBoxContainer:
	serial += 1
	var box = game.services.window("gift",title,Vector2i(340,280))
	game.services.windows.gift.min_size = Vector2i(340,200); game.services.windows.gift.size = Vector2i(340,280)
	content = box; return box

func card(parent: Node, message: String, sender: String, figure: String, editable := false) -> TextEdit:
	var container := Control.new(); container.custom_minimum_size = Vector2(306,159); container.size = Vector2(306,159); container.size_flags_horizontal = Control.SIZE_SHRINK_CENTER; parent.add_child(container); paper = container
	var background := TextureRect.new(); background.texture = preload("res://assets/ui/gifts/gift_tag.png"); background.position.y = 5; background.size = Vector2(306,149)
	background.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST; background.mouse_filter = Control.MOUSE_FILTER_IGNORE; container.add_child(background)
	if sender.is_empty() and not editable:
		var incognito := TextureRect.new(); incognito.texture = preload("res://assets/ui/gifts/incognito.png"); incognito.position = Vector2(14,55); container.add_child(incognito)
	elif not figure.is_empty():
		var clip := Control.new(); clip.position = Vector2(12,54); clip.size = Vector2(40,50); clip.clip_contents = true; clip.mouse_filter = Control.MOUSE_FILTER_IGNORE; container.add_child(clip)
		var avatar = preload("res://scripts/avatar.gd").new(); avatar.configure(game.bank,game.metadata); avatar.position = Vector2(20,90); clip.add_child(avatar); avatar.set_process(false); game.apply_figure(avatar,figure)
	var text := TextEdit.new(); text.position = Vector2(75,24); text.size = Vector2(207,105); text.text = message; text.editable = editable; text.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	for state in ["normal","focus","read_only"]: text.add_theme_stylebox_override(state,StyleBoxEmpty.new())
	for state in ["font_color","font_readonly_color"]: text.add_theme_color_override(state,Color.BLACK)
	text.add_theme_font_size_override("font_size",12); container.add_child(text)
	if not sender.is_empty():
		var name := Label.new(); name.position = Vector2(75,129); name.size.x = 207; name.text = "De: "+sender; name.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT; name.add_theme_color_override("font_color",Color.BLACK); name.add_theme_font_size_override("font_size",12); container.add_child(name)
	return text

func show(id: int) -> void:
	if not game.objects.has(id): return
	item_id = id; pending_open = 0
	var object = game.objects[id]; var values: Dictionary = object.object_data.get("values",{})
	var sender := str(values.get("PURCHASER_NAME","")); var message := str(values.get("MESSAGE",""))
	var box := window("Regalo" if sender.is_empty() else "Regalo de "+sender)
	card(box,message,sender,str(values.get("PURCHASER_FIGURE","")))
	if object.owner_id == game.self_id or game.native_room.enabled:
		game.services.button(box,"Abrir regalo",func():
			if pending_open > 0 or not game.objects.has(id): return
			if game.native_room.enabled:native.open(id);return
			pending_open = id; game.net.send(3558,[id]))
		if game.native_room.enabled:game.services.button(box,"Reintentar apertura pendiente",native.retry)
	else: game.services.note(box,"Solo su propietario puede abrirlo.")

func opened(r) -> void:
	var result := {"type":r.s(),"sprite_id":r.i(),"product":r.s(),"id":r.i(),"placed_type":r.s(),"placed":r.boolean(),"pet_figure":r.s()}
	if not r.valid or pending_open <= 0: return
	present(result)

func present(result: Dictionary) -> void:
	opened_result = result.duplicate(true)
	pending_open = 0; item_id = 0
	var box := window("Has abierto tu regalo")
	var product := {"type":result.type,"sprite_id":result.sprite_id}
	game.services.note(box,game.services.item_name(product))
	var view := SubViewportContainer.new(); view.custom_minimum_size = Vector2(128,128); view.size_flags_horizontal = Control.SIZE_SHRINK_CENTER; view.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST; box.add_child(view)
	var viewport := SubViewport.new(); viewport.size = Vector2i(128,128); viewport.transparent_bg = true; viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS; view.add_child(viewport)
	var definition: Dictionary = (game.wall_furniture_data if str(result.type).to_upper() == "I" else game.furniture_data).get(str(int(result.sprite_id)),{})
	if not definition.is_empty():
		var object = preload("res://scripts/furniture.gd").new(); object.configure(game.bank,{"item_name":definition.classname,"id":0,"rot":2}); viewport.add_child(object); object.position = Vector2(64,96); object.set_process(false)
	game.services.button(box,"Colocar en la sala",func():
		if result.get("placed",false): game.services.windows.gift.hide(); return
		if game.services.inventory.has(int(result.id)):
			game.services.begin_placement(game.services.inventory[int(result.id)]); game.services.windows.gift.hide()
		else:
			if game.native_room.enabled:game.native_room.load_inventory()
			else:game.net.send(3150,[])
			game.services.notify("Actualizando el inventario. Vuelve a pulsar para colocarlo."))
	game.services.button(box,"Ver mis cosas",game.services.show_inventory)

func removed(id: int) -> void:
	if id == item_id and pending_open != id:
		item_id = 0
		if game.services.windows.has("gift") and is_instance_valid(game.services.windows.gift): game.services.windows.gift.hide()

func configuration(r) -> void:
	wrapping = {"enabled":r.boolean(),"price":r.i()}
	for key in ["wrappers","boxes","ribbons","furnis"]:
		wrapping[key] = []
		for n in range(r.count(1000)): wrapping[key].append(r.i())
	if not r.valid: wrapping.clear()

func compose(page: int, offer: Dictionary) -> void:
	if not offer.get("giftable",false): return
	if game.native_room.enabled:native.compose(page,offer);return
	var revision := serial
	if wrapping.is_empty():
		game.net.send(418,[])
		var end := Time.get_ticks_msec()+5000
		while wrapping.is_empty() and game.net.online and Time.get_ticks_msec() < end: await get_tree().process_frame
	if revision != serial: return
	if wrapping.is_empty() or not wrapping.get("enabled",false): game.services.notify("El envoltorio de regalos no está disponible."); return
	var box := window("Enviar regalo"); game.services.windows.gift.size.y = 500
	var recipient = game.services.input(box,"Nombre del destinatario")
	var message := card(box,"",game.local_avatar.actor_name if is_instance_valid(game.local_avatar) else "",game.local_avatar.figure if is_instance_valid(game.local_avatar) else "",true)
	var wrapper := OptionButton.new(); box.add_child(wrapper)
	for id in wrapping.wrappers: wrapper.add_item(game.services.item_name({"type":"S","sprite_id":id}),id)
	var colors := OptionButton.new(); box.add_child(colors)
	for id in wrapping.boxes: colors.add_item("Envoltorio "+str(id),id)
	var ribbons := OptionButton.new(); box.add_child(ribbons)
	for id in wrapping.ribbons: ribbons.add_item("Lazo "+str(id),id)
	var face := CheckBox.new(); face.text = "Mostrar mi nombre y mi avatar"; face.button_pressed = true; box.add_child(face)
	feedback = game.services.note(box,"Coste del envoltorio: "+str(int(wrapping.price))+" créditos")
	game.services.button(box,"Comprar y enviar",func():
		if recipient.text.strip_edges().is_empty() or wrapper.item_count == 0 or colors.item_count == 0 or ribbons.item_count == 0: return
		game.net.send(1411,[page,int(offer.id),"",recipient.text.strip_edges(),limited_message(message.text),wrapper.get_selected_id(),colors.get_selected_id(),ribbons.get_selected_id(),face.button_pressed])
		game.services.windows.gift.hide())
