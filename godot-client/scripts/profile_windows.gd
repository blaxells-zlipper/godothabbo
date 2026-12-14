extends Node
const Ui = preload("res://scripts/ui_lifecycle.gd")
const LevelName = preload("res://scripts/level_name_style.gd")
var game
var busy := false;var generation := 0
var last_result: Dictionary = {};var last_method := ""
var current: Dictionary = {};var achievement_rows: Array = []
var preferences_sequence := 0
var safety: Dictionary = {}
var level_pass_request := ""
var update_open_level := Callable()
var level_content: VBoxContainer
var level_view_generation := 0
func _ready():
	game.cms.session_reset.connect(func():
		generation += 1;busy = false;current.clear();achievement_rows.clear();safety.clear();level_pass_request = "";update_open_level = Callable()
		level_content = null;level_view_generation += 1
		Ui.retire(game.services.windows.get("nux")))
	game.cms.native.event_received.connect(func(topic,data):
		if topic == "profile.badges" and game.units.has(int(data.get("userId",0))):game.units[int(data.userId)].set_meta("badges",data.badges)
		if topic=="profile.look" and int(data.userId)==int(game.self_id):
			game.services.identity.look = str(data.figure);game.services.identity.gender = str(data.gender)
		if topic=="profile.level.changed":
			game.hud.post_notice("Alcanzaste el nivel %d." % int(data.level) if data.get("levelUp",false) else "+%d XP del hotel" % int(data.gained))
			if update_open_level.is_valid():update_open_level.call(data)
		if topic=="profile.level.definitions" and Ui.current(level_content):show_level(level_content)
		if topic == "achievements.changed":refresh_awards(data.get("awards",[]))
		if topic == "companions.award" and int(data.get("userId",0)) == int(game.self_id):refresh_awards([data])
	)
func refresh_awards(values: Array):
	if not game.native_room.enabled:return
	if values.any(func(row):return row.get("unlocked",false)):game.native_economy.refresh()
	if values.any(func(row):return not row.get("talents",[]).is_empty()):game.native_room.load_inventory()
func dialog(title: String,size: Vector2i) -> VBoxContainer:return game.moderation_windows.dialog(title,size)
func note(parent: Node,value: String) -> Label:
	return game.services.note(parent,value)
func send(method: String,params: Dictionary = {}) -> Dictionary:
	var reading := method in ["profile.data","profile.friends","profile.badges","profile.preferences","profile.wardrobe","profile.level.state","achievements.state","talents.state","friends.find"]
	if busy and not reading:return {"error":"request_in_progress"}
	if method == "profile.preferences.save":preferences_sequence += 1
	var preference_token := preferences_sequence;var token := generation
	if not reading:busy = true
	var result: Dictionary = await game.cms.native.request(method,params)
	if token != generation:return {"cancelled":true,"error":"native_profile_session_changed"}
	if not reading:busy = false
	last_result = result;last_method = method
	if preference_token == preferences_sequence:
		if result.get("preferences") is Dictionary:game.audio.apply_account_preferences(result.preferences)
		elif method == "profile.preferences.save" and result.get("success",false):game.audio.apply_account_preferences(params.get("preferences",{}))
	if result.has("error"):game.status.text = {"native_profiles_not_enabled":"Los perfiles nativos todavía no están habilitados.","native_progression_not_enabled":"El progreso nativo todavía no está habilitado.","name_change_not_allowed":"Tu cuenta no tiene un cambio de nombre disponible.","name_check_required":"Primero comprueba que el nuevo nombre esté disponible.","username_exists":"Ese nombre ya está en uso.","invalid_profile_name":"Usa entre 3 y 15 caracteres permitidos.","invalid_profile_volume":"El volumen debe estar entre 0 y 100.","profile_not_found":"No se encontró el perfil.","database_commit_uncertain":"No se confirmó el guardado. Actualiza la ventana antes de repetirlo."}.get(str(result.error),"No se pudo completar el cambio de perfil.")
	return result
func show_profile(uid: int):
	var content = dialog("Perfil",Vector2i(470,460));var result := await send("profile.data",{"userId":uid})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	current = result.profile;var user: Dictionary = current
	var header: HBoxContainer = game.services.row(content)
	if not str(user.get("look","")).is_empty():
		var portrait := Control.new()
		portrait.custom_minimum_size = Vector2(68,86)
		portrait.clip_contents = true
		header.add_child(portrait)
		var avatar = preload("res://scripts/avatar.gd").new()
		avatar.configure(game.bank,game.metadata)
		portrait.add_child(avatar)
		avatar.position = Vector2(34,78)
		avatar.set_process(false)
		game.apply_figure(avatar,str(user.look))
	var bio: Label = game.services.note(header,"%s · %s\n%s\nPuntos de logros: %d · Amigos: %d\nRespetos recibidos: %d" % [str(user.username),"Conectado" if user.online else "Desconectado",str(user.motto),int(user.get("achievement_score",0)),int(user.friends),int(user.get("respects_received",0))])
	bio.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var pages := TabContainer.new()
	pages.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.add_child(pages)
	var overview: VBoxContainer = game.services.tab_page(pages,"Información")
	var actions: HBoxContainer = game.services.row(overview)
	game.add_button(actions,"Ver placas",func():show_badges(uid))
	game.add_button(actions,"Relaciones",func():show_relations(uid))
	var groups: ItemList = game.services.list(overview)
	for group in user.groups:
		var badge := preload("res://scripts/group_badge.gd").texture(game.bank,str(group.get("badge","")))
		var index := groups.add_item(str(group.name),badge)
		groups.set_item_metadata(index,int(group.id))
	groups.visible = groups.item_count > 0
	groups.item_activated.connect(func(index):game.group_windows.show_group(int(groups.get_item_metadata(index))))
	if uid == int(game.self_id):
		var settings: VBoxContainer = game.services.tab_page(pages,"Personaje")
		var motto = game.services.input(settings,"Mi lema",str(user.motto));motto.max_length = 127
		game.add_button(settings,"Guardar lema",func():
			var receipt := await send("profile.motto",{"motto":motto.text})
			if Ui.current(content) and receipt.get("success",false):show_profile(uid))
		var progress: HFlowContainer = game.services.flowing_controls(settings)
		game.add_button(progress,"Mis logros",show_achievements)
		game.add_button(progress,"Nivel del hotel",show_level)
		game.add_button(progress,"Ciudadanía y talentos",show_talents)
		game.add_button(progress,"Conjuntos guardados",show_wardrobe)
		game.add_button(settings,"Preferencias del personaje",show_preferences)
		game.add_button(settings,"Cambiar nombre",show_name)
		game.add_button(settings,"Recordatorio de seguridad",show_safety)
		game.add_button(settings,"Recorrido del hotel",start_nux)
func show_level(content: VBoxContainer = null):
	if content==null:content = dialog("Nivel del hotel",Vector2i(460,420))
	level_content = content;level_view_generation += 1
	var view_token := level_view_generation
	var state := await send("profile.level.state")
	if view_token!=level_view_generation or state.has("error") or not Ui.current(content):return
	for child in content.get_children():
		content.remove_child(child);child.queue_free()
	if not state.active:
		note(content,"El hotel tiene desactivado el sistema de niveles.");return
	var summary: Label = game.services.note(content,"Nivel %d de %d · %d XP" % [int(state.level),int(state.maximum),int(state.experience)])
	var progress := ProgressBar.new();progress.max_value = int(state.step);progress.value = int(state.step) if int(state.level)>=int(state.maximum) else int(state.cycleExperience)
	progress.show_percentage = false;content.add_child(progress)
	if state.hasPass:note(content,"Pase de niveles activo")
	elif state.has("passOffer"):
		var price := int(state.passOffer.price);var currency := int(state.passOffer.currency)
		var currency_name: String = {-1:"créditos",0:"duckets",5:"diamantes"}.get(currency,"moneda %d" % currency)
		game.add_button(content,"Pase de niveles · %d %s" % [price,currency_name],func():confirm_level_pass(price,currency,currency_name))
	var preview := RichTextLabel.new();preview.fit_content = true;preview.custom_minimum_size.y = 24;content.add_child(preview)
	var show := CheckBox.new();show.text = "Mostrar el nivel";show.button_pressed = bool(state.showLevel);content.add_child(show)
	var selectors := {}
	if state.styling:
		for style in ["prefixId","colorId"]:
			note(content,"Prefijo" if style=="prefixId" else "Color del nombre")
			var select := OptionButton.new();content.add_child(select);selectors[style] = select
			select.add_item("Predeterminado",0)
			for row in state.choices.get(style,[]):
				select.add_item(str(row.name),int(row.id))
				if int(row.id)==int(state[style]):select.select(select.item_count-1)
	var update_preview := func():
		var prefix := {};var tint := {}
		for style in selectors:
			var id: int = selectors[style].get_selected_id()
			var matches: Array = state.choices[style].filter(func(row):return int(row.id)==id)
			if not matches.is_empty():
				if style=="prefixId":prefix = matches[0]
				else:tint = matches[0]
		level_name(preview,str(game.services.identity.get("username",current.get("username",""))),str(state.levelPrefix) if show.button_pressed else "",prefix,tint)
	update_open_level = func(confirmed: Dictionary):
		if not Ui.current(content):return
		state.level = int(confirmed.level);state.experience = int(confirmed.experience)
		state.levelPrefix = str(state.levelFormat).replace("%level%",str(state.level))
		progress.value = int(state.step) if int(state.level)>=int(state.maximum) else int(state.experience)%int(state.step)
		summary.text = "Nivel %d de %d · %d XP" % [int(state.level),int(state.maximum),int(state.experience)]
		update_preview.call()
	show.toggled.connect(func(_enabled):update_preview.call())
	for select in selectors.values():select.item_selected.connect(func(_index):update_preview.call())
	update_preview.call()
	game.add_button(content,"Guardar personalización",func():
		var choices := {"showLevel":show.button_pressed}
		for style in selectors:choices[style] = selectors[style].get_selected_id()
		var result := await send("profile.level.save",choices)
		if Ui.current(content) and result.get("success",false):game.status.text = "Personalización del nivel guardada.")
func level_name(preview: RichTextLabel,username: String,level_prefix: String,prefix: Dictionary,tint: Dictionary) -> void:
	preview.clear()
	var style := {"levelPrefix":level_prefix,"prefix":str(prefix.get("prefix","")),"tint":tint}
	for run in LevelName.runs(username,style,preview.get_theme_color("default_color")):
		preview.push_color(run.color);preview.add_text(str(run.text));preview.pop()
func confirm_level_pass(price: int,currency: int,currency_name: String) -> void:
	var content = dialog("Pase de niveles",Vector2i(430,270))
	var status = game.services.note(content,"El pase cuesta %d %s e incluye las recompensas de los niveles que ya alcanzaste." % [price,currency_name])
	game.add_button(content,"Confirmar compra",func():
		if level_pass_request.is_empty():level_pass_request = Crypto.new().generate_random_bytes(16).hex_encode()
		var result := await send("profile.level.pass.buy",{"price":price,"currency":currency,"request":level_pass_request})
		if not Ui.current(content):return
		if result.get("success",false):
			level_pass_request = "";game.native_economy.refresh();show_level();return
		var error := str(result.get("error",""))
		if error not in ["request_in_progress","database_commit_uncertain","request_timeout","transport_closed"]:level_pass_request = ""
		status.text = {"level_pass_already_owned":"Ya tienes el pase.","level_pass_balance_insufficient":"No tienes saldo suficiente.","level_pass_price_changed":"El precio cambió. Abre el panel de niveles para ver el precio actual.","database_commit_uncertain":"El servidor no confirmó la compra. Puedes reintentar sin volver a pagar."}.get(error,"No se pudo confirmar la compra."))
	game.add_button(content,"Volver",show_level)
func show_relations(uid: int):
	var content = dialog("Relaciones",Vector2i(540,420));var result := await send("profile.friends",{"userId":uid})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	for friend in result.friends:game.add_button(content,str({1:"Corazón",2:"Sonrisa",3:"Calavera"}.get(int(friend.relation),"Amistad"))+" (%d): " % int(friend.count)+str(friend.username),func():show_profile(int(friend.id)))
	if result.friends.is_empty():note(content,"Este perfil no muestra relaciones.")
func badge_name(code: String) -> String:
	if game.services.room_texts.is_empty():game.services.room_texts = game.bank.json_file(game.bank.root.path_join("gamedata/ExternalTexts.json"))
	return str(game.services.room_texts.get("badge_name_"+code,code))
func show_badges(uid := 0):
	if uid <= 0:uid = int(game.self_id)
	var content = dialog("Placas",Vector2i(580,600));var result := await send("profile.badges",{"userId":uid})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	if uid != int(game.self_id):
		for row in result.badges:note(content,"%d · %s" % [int(row.slot_id),badge_name(str(row.badge_code))])
		if result.badges.is_empty():note(content,"Este personaje no lleva placas.")
		return
	var selectors: Array = []
	for slot in range(1,6):
		note(content,"Lugar "+str(slot));var options := OptionButton.new();options.add_item("Sin placa",0);content.add_child(options);selectors.append(options)
		for row in result.badges:
			options.add_item(badge_name(str(row.badge_code)),int(row.id));options.set_item_metadata(options.item_count-1,str(row.badge_code))
			if int(row.slot_id) == slot:options.select(options.item_count-1)
	game.add_button(content,"Guardar placas",func():
		var selection: Array = []
		for index in range(selectors.size()):
			var control: OptionButton = selectors[index]
			selection.append({"slot":index+1,"code":"" if control.get_selected_id() == 0 else str(control.get_item_metadata(control.selected))})
		var receipt := await send("profile.badges.wear",{"badges":selection})
		if receipt.get("success",false):game.status.text = "Placas guardadas.")
func show_achievements():
	var content: VBoxContainer = game.services.window("achievements","Mis logros",Vector2i(375,405),true)
	var message: Label = note(content,"Cargando logros…")
	var result := await send("achievements.state")
	if not Ui.current(content):return
	if result.has("error"):
		message.text = "No se pudieron cargar los logros."
		return
	content.remove_child(message)
	message.queue_free()
	achievement_rows = result.achievements
	var categories := {}
	for item in achievement_rows:
		var key := str(item.category)
		if not categories.has(key):categories[key] = []
		categories[key].append(item)
	show_achievement_categories(content,categories,int(result.score))

func show_achievement_categories(content: VBoxContainer,categories: Dictionary,score: int) -> void:
	game.services.clear_hotel_rows(content)
	var grid := achievement_grid(content,3)
	var total := Vector2i.ZERO
	for key in categories:
		var rows: Array = categories[key]
		var progress := achievement_totals(rows)
		total += progress
		var tile: Button = game.add_button(grid,"",show_achievement_category.bind(content,categories,score,key))
		tile.custom_minimum_size = Vector2(102,100)
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.tooltip_text = achievement_category_name(key)
		var face := VBoxContainer.new()
		face.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		face.mouse_filter = Control.MOUSE_FILTER_IGNORE
		face.alignment = BoxContainer.ALIGNMENT_CENTER
		tile.add_child(face)
		achievement_caption(face,achievement_category_name(key))
		var state := "active" if progress.x > 0 else "inactive"
		var picture := achievement_image(face,"achcategory_%s_%s.png" % [key,state],Vector2(68,64))
		var count := achievement_caption(picture,"%d / %d" % [progress.x,progress.y])
		count.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
		count.offset_top = -22
		count.offset_bottom = -8
	achievement_caption(content,"Puntuación de logros  %d" % score)
	var bar := achievement_progress(content,total)
	bar.custom_minimum_size.y = 19
	var count := achievement_caption(bar,"%d / %d" % [total.x,total.y])
	count.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

static func achievement_caption(parent: Node,value: String) -> Label:
	var caption := Label.new()
	caption.text = value
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	caption.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	parent.add_child(caption)
	return caption

func show_achievement_category(content: VBoxContainer,categories: Dictionary,score: int,key: String) -> void:
	game.services.clear_hotel_rows(content)
	var rows: Array = categories[key]
	var header: HBoxContainer = game.services.row(content)
	game.services.hotel_icon_button(header,game.services.hotel_art("back-arrow.png"),"Volver",show_achievement_categories.bind(content,categories,score))
	var description := VBoxContainer.new()
	description.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(description)
	var progress := achievement_totals(rows)
	note(description,"%s  %d/%d" % [achievement_category_name(key),progress.x,progress.y])
	achievement_progress(description,progress)
	achievement_image(header,"achicon_"+key+".png",Vector2(48,44))
	var grid := achievement_grid(content,5)
	var detail: HBoxContainer = game.services.row(content)
	var badge := achievement_image(detail,"",Vector2(48,48))
	var stats := VBoxContainer.new()
	stats.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail.add_child(stats)
	var title: Label = note(stats,"")
	var text: Label = note(stats,"")
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var bar := achievement_progress(stats,Vector2i.ZERO)
	var select := func(item: Dictionary):
		var code := achievement_code(item)
		badge.texture = achievement_texture(code,int(item.level)>0)
		title.text = badge_name(code)
		text.text = original_text("badge_desc_"+code,"Nivel %d/%d" % [int(item.level),int(item.maxLevel)])
		bar.max_value = maxi(1,int(item.next.get("progress_needed",item.progress)))
		bar.value = int(item.progress)
		bar.tooltip_text = "%d / %d" % [int(bar.value),int(bar.max_value)]
	var focus := ButtonGroup.new()
	for item in rows:
		var tile: Button = game.add_button(grid,"",select.bind(item))
		tile.icon = achievement_texture(achievement_code(item),int(item.level)>0)
		tile.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tile.custom_minimum_size = Vector2(57,54)
		tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tile.tooltip_text = badge_name(achievement_code(item))
		tile.toggle_mode = true
		tile.button_group = focus
		if item == rows[0]:tile.set_pressed_no_signal(true)
	if not rows.is_empty():select.call(rows[0])

func achievement_category_name(key: String) -> String:
	return original_text("quests."+key+".name",key.replace("_"," ").capitalize())

static func achievement_totals(rows: Array) -> Vector2i:
	var progress := Vector2i.ZERO
	for item in rows:
		progress.x += int(item.level)
		progress.y += int(item.maxLevel)
	return progress

static func achievement_code(item: Dictionary) -> String:
	var code := str(item.name)
	return (code if code.begins_with("ACH_") else "ACH_"+code)+str(maxi(1,int(item.level)))

func achievement_texture(code: String,earned: bool) -> Texture2D:
	var badge: Texture2D = game.services.hotel_art("badges/"+code+".png")
	if badge == null:badge = game.services.hotel_art("achievement_"+("active" if earned else "inactive")+".png")
	return badge

func achievement_image(parent: Node,file: String,dimensions: Vector2) -> TextureRect:
	var image := TextureRect.new()
	if not file.is_empty():image.texture = game.services.hotel_art(file)
	image.custom_minimum_size = dimensions
	image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	image.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	image.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(image)
	return image

static func achievement_grid(parent: Node,columns: int) -> GridContainer:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(scroll)
	var grid := GridContainer.new()
	grid.columns = columns
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(grid)
	return grid

static func achievement_progress(parent: Node,total: Vector2i) -> ProgressBar:
	var bar := ProgressBar.new()
	bar.max_value = maxi(1,total.y)
	bar.value = total.x
	bar.show_percentage = false
	bar.custom_minimum_size.y = 9
	parent.add_child(bar)
	return bar

func show_talents():
	var content = dialog("Ciudadanía y talentos",Vector2i(640,600));var result := await send("talents.state",{"type":"citizenship"})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	if not result.enabled:note(content,"Los talentos no están activados en este hotel.");return
	note(content,"Etapa actual: %d\nPermiso para comerciar: %s" % [int(result.level),"Obtenido" if result.trade else "Pendiente"])
	for row in result.tracks:
		note(content,"Etapa "+str(int(row.level)))
		for requirement in row.requirements:note(content,"%s: %d/%d" % [badge_name("ACH_"+str(requirement.name)+"1"),maxi(0,int(requirement.progress)),int(requirement.required)])
		if row.requirements.is_empty():note(content,"Esta etapa no tiene requisitos adicionales configurados.")
	game.add_button(content,"Ver formación de guía",func():show_helper_talents())
func show_helper_talents():
	var content = dialog("Formación de guía",Vector2i(520,400));var result := await send("talents.state",{"type":"helper"})
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	if result.get("tracks",[]).is_empty():note(content,"No hay etapas de guía configuradas en este hotel.")
	else:
		for row in result.tracks:note(content,"Etapa "+str(int(row.level)))
func show_preferences():
	var content = dialog("Preferencias del personaje",Vector2i(560,650));var result := await send("profile.preferences")
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	var saved: Dictionary = result.preferences;var toggles := {};var volumes := {}
	for entry in [["blockRoomInvites","block_roominvites","Bloquear invitaciones a salas"],["oldChat","old_chat","Preferir chat clásico"],["blockCameraFollow","block_camera_follow","Bloquear seguimiento de cámara"],["ignoreBots","ignore_bots","Ocultar mensajes de bots"],["ignorePets","ignore_pets","Ocultar mensajes de mascotas"]]:
		var toggle := CheckBox.new();toggle.text = entry[2];toggle.button_pressed = str(saved[entry[1]]) == "1";content.add_child(toggle);toggles[entry[0]] = toggle
	for entry in [["system","volume_system","Volumen del sistema"],["furniture","volume_furni","Volumen de muebles"],["music","volume_trax","Volumen de música"]]:
		note(content,entry[2]);var volume := SpinBox.new();volume.min_value = 0;volume.max_value = 100;volume.value = int(saved[entry[1]]);content.add_child(volume);volumes[entry[0]] = volume
	game.add_button(content,"Guardar preferencias",func():
		var values := {}
		for key in toggles:values[key] = toggles[key].button_pressed
		for key in volumes:values[key] = int(volumes[key].value)
		var receipt := await send("profile.preferences.save",{"preferences":values})
		if receipt.get("success",false):game.status.text = "Preferencias guardadas.")
func show_wardrobe():
	var content = dialog("Conjuntos guardados",Vector2i(560,500));var result := await send("profile.wardrobe")
	if result.has("error") or not preload("res://scripts/ui_lifecycle.gd").current(content):return
	for row in result.looks:
		game.add_button(content,"Usar conjunto "+str(int(row.slot_id)),func():
			var receipt := await send("profile.wardrobe.apply",{"slot":int(row.slot_id)})
			if Ui.current(content) and receipt.get("applied",false):game.status.text = "Conjunto colocado.")
	var slot := SpinBox.new();slot.min_value = 1;slot.max_value = 10;slot.value = 1;content.add_child(slot)
	game.add_button(content,"Guardar conjunto actual",func():
		var receipt := await send("profile.wardrobe.save",{"slot":int(slot.value),"useCurrent":true})
		if Ui.current(content) and receipt.get("success",false):show_wardrobe())
func show_name():
	var content = dialog("Cambiar nombre",Vector2i(480,340));note(content,"Necesitas un cambio de nombre disponible en tu cuenta.");var name = game.services.input(content,"Nuevo nombre");name.max_length = 15
	game.add_button(content,"Comprobar nombre",func():
		var receipt := await send("profile.name.check",{"name":name.text})
		if receipt.get("available",false):game.status.text = "Nombre disponible. Puedes confirmar el cambio.")
	game.add_button(content,"Confirmar nuevo nombre",func():
		var receipt := await send("profile.name.confirm",{"name":name.text})
		if Ui.current(content) and receipt.get("success",false):show_profile(int(game.self_id)))
func original_text(key: String,fallback := "") -> String:
	if game.services.room_texts.is_empty():game.services.room_texts = game.bank.json_file(game.bank.root.path_join("gamedata/ExternalTexts.json"))
	return str(game.services.room_texts.get(key,fallback))
func show_safety(page := 0):
	var content = dialog(original_text("safety.booklet.frame.subtitle","Seguridad en el hotel"),Vector2i(550,420))
	var prefix := "safety.booklet.page."+str(page)
	note(content,original_text(prefix+".title"))
	note(content,original_text(prefix+".description"))
	var row: HBoxContainer = game.services.row(content)
	if page>0:game.add_button(row,"Anterior",func():show_safety(page-1))
	if page<6:game.add_button(row,"Siguiente",func():show_safety(page+1))
	else:game.add_button(row,"Empezar cuestionario",start_safety_quiz)
func start_safety_quiz():
	var result := await send("profile.safety_quiz.start")
	if result.has("error"):return
	safety = result.duplicate(true);safety.selected = []
	safety.selected.resize(result.questions.size());safety.selected.fill(-1)
	show_safety_question(0)
func show_safety_question(index: int) -> void:
	if safety.is_empty():return
	var content = dialog(original_text("quiz.SafetyQuiz1.question.title","Quiz de seguridad"),Vector2i(580,560))
	var prefix := "quiz."+str(safety.code)
	var question := int(safety.questions[index])
	note(content,original_text(prefix+".question.page","%CURRENT_PAGE%/%PAGE_COUNT%").replace("%CURRENT_PAGE%",str(index+1)).replace("%PAGE_COUNT%",str(safety.questions.size())))
	note(content,original_text(prefix+".question."+str(question)))
	var navigation := HBoxContainer.new()
	var next := Button.new();next.text = "Enviar respuestas" if index+1==safety.questions.size() else "Siguiente"
	next.disabled = int(safety.selected[index])<0
	var group := ButtonGroup.new()
	for answer in int(safety.answerCount):
		var row: HBoxContainer = game.services.row(content)
		var choice := CheckBox.new();choice.button_group = group;choice.button_pressed = int(safety.selected[index])==answer;row.add_child(choice)
		var body: Label = game.services.note(row,original_text(prefix+".answer."+str(question)+"."+str(answer)))
		body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART;body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		choice.pressed.connect(func():safety.selected[index]=answer;next.disabled=false)
	content.add_child(navigation)
	if index>0:game.add_button(navigation,"Anterior",func():show_safety_question(index-1))
	navigation.add_child(next)
	next.pressed.connect(func():
		if index+1<safety.questions.size():show_safety_question(index+1)
		else:await submit_safety_quiz(content))
func submit_safety_quiz(content: Control) -> void:
	var result := await send("profile.safety_quiz.submit",{"quizId":str(safety.quizId),"answers":safety.selected})
	if not Ui.current(content) or result.has("error"):return
	var prefix := "quiz."+str(safety.code)
	var report = dialog(original_text(prefix+(".success.title" if result.passed else ".failure.title"),"Resultado"),Vector2i(590,580))
	if result.passed:
		note(report,original_text(prefix+".success.results").replace("%QUESTION_COUNT%",str(int(result.correct))))
		game.add_button(report,"Ciudadanía y talentos",show_talents)
	else:
		note(report,original_text(prefix+".failure.results").replace("%CORRECT_COUNT%",str(int(result.correct))).replace("%TOTAL_COUNT%",str(safety.questions.size())))
		var scroll := ScrollContainer.new();scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL;report.add_child(scroll)
		var answers := VBoxContainer.new();answers.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(answers)
		for entry in result.wrong:
			note(answers,original_text(prefix+".question."+str(int(entry.question))))
			note(answers,original_text(prefix+".explanation."+str(int(entry.question))+"."+str(int(entry.answer))))
		game.add_button(report,"Intentar de nuevo",start_safety_quiz)
	safety.clear()
func offer_nux() -> void:
	var token := generation
	var result: Dictionary = await game.cms.native.request("profile.nux.state")
	if token==generation and result.get("available",false) and not result.get("complete",true):
		var content: VBoxContainer = game.services.window("nux","Recorrido del hotel",Vector2i(360,180))
		game.services.button(content,"Empezar recorrido",start_nux)
func start_nux() -> void:
	var result := await send("profile.nux.start")
	if not result.has("error"):show_nux_step(result)
func nux_action(method: String,params: Dictionary) -> void:
	var result := await send("profile.nux."+method,params)
	if result.has("error"):return
	if result.get("complete",false):
		Ui.retire(game.services.windows.get("nux"))
		if result.get("gift",{}).has("id"):game.services.notify("Recibiste tu regalo de bienvenida.")
	else:show_nux_step(result)
func show_nux_step(state: Dictionary) -> void:
	var content: VBoxContainer = game.services.window("nux","Recorrido del hotel",Vector2i(470,310))
	if state.has("gifts"):
		for gift in state.gifts:
			game.services.button(content,str(gift.title) if not str(gift.title).is_empty() else str(gift.name),func():nux_action("claim",{"giftId":int(gift.id)}))
		game.services.button(content,"Terminar",func():nux_action("finish",{}))
		return
	note(content,str(state.text))
	var action: Callable
	match str(state.anchor):
		"BOTTOM_BAR_RECEPTION":action = game.activity_windows.show_reception
		"BOTTOM_BAR_NAVIGATOR":action = game.services.show_rooms
		"CHAT_INPUT":action = game.chat.grab_focus
		"CHAT_HISTORY_BUTTON":action = game.services.show_chat_history
		"MEMENU_CLOTHES":action = game.show_wardrobe
		"BOTTOM_BAR_CATALOGUE","CREDITS_BUTTON","DUCKETS_BUTTON","DIAMONDS_BUTTON":action = game.services.show_catalog
		"FRIENDS_BAR_ALL_FRIENDS":action = game.services.show_friends
	if action.is_valid():game.services.button(content,"Abrir",action)
	game.services.button(content,"Siguiente" if int(state.step)<11 else "Terminar",func():nux_action("advance",{"step":int(state.step)}))
func show_invite(selected: Array = []):
	var content = dialog("Invitar a mi sala",Vector2i(580,500));var list := ItemList.new();list.select_mode = ItemList.SELECT_MULTI;list.custom_minimum_size.y = 260;content.add_child(list)
	for friend in game.services.friends.values():
		if friend.get("online",false):
			var index := list.add_item(str(friend.name))
			list.set_item_metadata(index,int(friend.id))
			if int(friend.id) in selected:list.select(index,false)
	var message = game.services.input(content,"Mensaje de invitación");message.max_length = 255
	game.add_button(content,"Enviar invitaciones",func():
		var ids: Array = []
		for index in list.get_selected_items():ids.append(int(list.get_item_metadata(index)))
		var result := await send("friends.invite",{"users":ids,"message":message.text})
		if result.get("success",false):game.status.text = "Invitaciones enviadas: "+str(int(result.delivered)))
func find_friends():
	var result := await send("friends.find")
	if result.has("error"):return
	if not result.get("found",false):game.status.text = "Ahora no hay una sala disponible para conocer jugadores.";return
	await game.native_room.open(int(result.roomId))
