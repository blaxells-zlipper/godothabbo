extends Node
## Standard Nitro Wired definitions, controls and save protocol; execution is server-owned.
const Assets = preload("res://scripts/nitro_assets.gd")
var game
var schemas: Dictionary = Assets.json_file("res://data/wired_controls.json")
var definition: Dictionary = {}
var schema: Dictionary = {}
var fields: Array = []
var text_fields: Array = []
var rewards: Array = []
var furni_list: ItemList
var delay: SpinBox
var selection: OptionButton
var feedback: Label
var pending_id := 0
var saved_count := 0
var selecting := false
var revision := 0

func handle(header: int, reader) -> bool:
	match header:
		1830:
			game.net.send(99,[reader.i(),0]); return true
		383,1434,1108:
			var kind: String = {383:"trigger",1434:"action",1108:"condition"}[header]
			var data: Dictionary = reader.wired(kind)
			if reader.valid: edit(data)
			return true
		1155:
			saved_count += 1
			if pending_id == int(definition.get("id",0)):
				game.status.text = "Configuración Wired guardada."
				close()
			pending_id = 0
			return true
		156:
			var error: String = reader.s()
			if is_instance_valid(feedback): feedback.text = error
			game.status.text = error; pending_id = 0
			return true
	return false

func close() -> void:
	selecting = false
	for id in definition.get("items",[]):
		if game.objects.has(id): game.objects[id].modulate = Color.WHITE
	if game.services.windows.has("wired") and is_instance_valid(game.services.windows.wired): game.services.windows.wired.queue_free()

func edit(data: Dictionary) -> void:
	close()
	revision += 1
	definition = data
	schema = schemas.get(data.kind+":"+str(int(data.code)),{})
	fields.clear(); text_fields.clear(); rewards.clear()
	var services = game.services
	var info: Dictionary = game.furniture_data.get(str(int(data.sprite_id)),{})
	var content = services.window("wired",info.get("name","Wired"),Vector2i(520,620))
	services.windows.wired.close_requested.connect(close)
	services.note(content,info.get("description","Configura cómo se activa y qué debe ocurrir."))
	var scroll := ScrollContainer.new(); scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL; content.add_child(scroll)
	var form := VBoxContainer.new(); form.size_flags_horizontal = Control.SIZE_EXPAND_FILL; scroll.add_child(form)
	if schema.is_empty():
		services.note(form,"Este tipo de Wired aún no tiene un editor disponible.")
		return
	for index in range(schema.fields.size()):
		var spec: Dictionary = schema.fields[index]
		var value: int = int(data.params[index]) if index < data.params.size() else 0
		var control: Control
		if spec.get("toggle",false):
			var check := CheckBox.new(); check.text = spec.label; check.button_pressed = value == 1; form.add_child(check); control = check
		elif spec.get("date",false):
			services.note(form,spec.label)
			control = services.input(form,"AAAA-MM-DDTHH:MM:SS",Time.get_datetime_string_from_unix_time(value) if value > 0 else "")
		else:
			services.note(form,spec.label+(" (segundos)" if spec.get("scale",1) == 2 else ""))
			var spin := SpinBox.new(); spin.min_value = minf(spec.min,value); spin.max_value = maxf(spec.max,value)
			spin.step = spec.get("step",1); spin.value = float(value)/spec.get("scale",1)
			form.add_child(spin); control = spin
		fields.append(control)
	if schema.get("reward",false):
		services.note(form,"Premios")
		for raw in str(data.text).split(";",false):
			var parts := raw.split(",",false)
			if parts.size() == 3: reward_row(form,parts[0] == "0",parts[1],int(parts[2]))
		services.button(form,"Añadir premio",func():reward_row(form,false,"",100))
	elif schema.get("text",false):
		var parts: PackedStringArray = str(data.text).split("\t") if schema.get("split",false) else PackedStringArray([data.text])
		var count := 2 if schema.get("split",false) else 1
		for index in range(count):
			var caption: String = "Nombre del bot" if "Bot" in schema.component and index == 0 else "Apariencia" if "Figure" in schema.component else "Mensaje" if "Chat" in schema.component or "Says" in schema.component or "Talk" in schema.component or "Mute" in schema.component else "Nombre o código"
			services.note(form,caption)
			text_fields.append(services.input(form,caption,parts[index] if index < parts.size() else ""))
		if "Figure" in schema.component:
			services.button(form,"Usar mi apariencia",func():
				if is_instance_valid(game.local_avatar): text_fields.back().text = game.local_avatar.figure)
	if data.kind == "action":
		services.note(form,"Retraso (segundos)")
		delay = SpinBox.new(); delay.min_value = 0; delay.max_value = 10; delay.step = .5; delay.value = float(data.delay)/2; form.add_child(delay)
	selecting = int(schema.get("selection",0)) > 0
	if selecting:
		services.note(form,"Selecciona hasta %d muebles en la sala o en esta lista." % int(data.limit))
		selection = OptionButton.new()
		for entry in [["Muebles seleccionados",0],["Mismo tipo de mueble",1],["Mueble que activa el evento",2]]:
			if entry[1] >= int(schema.selection): break
			selection.add_item(entry[0],entry[1])
		selection.select(clampi(int(data.selection),0,selection.item_count-1)); form.add_child(selection)
		furni_list = ItemList.new(); furni_list.custom_minimum_size.y = 140; form.add_child(furni_list)
		for item in game.objects.values():
			if item.get("is_wall") == true or item.item_id == data.id: continue
			var item_info: Dictionary = game.furniture_data.get(str(item.sprite_id),{})
			furni_list.add_item(("✓ " if item.item_id in data.items else "   ")+str(item_info.get("name",item.library)))
			furni_list.set_item_metadata(furni_list.item_count-1,item.item_id)
		furni_list.item_activated.connect(func(index):pick(int(furni_list.get_item_metadata(index))))
		for id in data.items:
			if game.objects.has(id): game.objects[id].modulate = Color(1,.75,.4)
	feedback = services.note(content,"")
	services.button(content,"Guardar",save)
	services.button(content,"Cancelar",close)

func reward_row(form: VBoxContainer, badge: bool, code: String, probability: int) -> void:
	var row = game.services.row(form)
	var type := OptionButton.new(); type.add_item("Furni",1); type.add_item("Placa",0); type.select(1 if badge else 0); row.add_child(type)
	var name = game.services.input(row,"Código del premio",code); name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var chance := SpinBox.new(); chance.min_value = 1; chance.max_value = 100; chance.value = probability; row.add_child(chance)
	var data := {"row":row,"type":type,"code":name,"chance":chance}; rewards.append(data)
	game.services.button(row,"Quitar",func():rewards.erase(data); row.queue_free())

func pick(id: int) -> bool:
	if not selecting or definition.is_empty() or not game.services.windows.has("wired") or not is_instance_valid(game.services.windows.wired): return false
	if id == int(definition.id): return true
	if id in definition.items: definition.items.erase(id)
	elif definition.items.size() < int(definition.limit): definition.items.append(id)
	else:
		feedback.text = "Has alcanzado el límite de muebles."; return true
	if game.objects.has(id): game.objects[id].modulate = Color(1,.75,.4) if id in definition.items else Color.WHITE
	if is_instance_valid(furni_list):
		for index in range(furni_list.item_count):
			if int(furni_list.get_item_metadata(index)) == id:
				var text := furni_list.get_item_text(index).trim_prefix("✓ ").strip_edges()
				furni_list.set_item_text(index,("✓ " if id in definition.items else "   ")+text)
	return true

func save() -> void:
	if definition.is_empty() or pending_id > 0: return
	var params: Array = definition.params.duplicate()
	for index in range(fields.size()):
		var control = fields[index]; var spec: Dictionary = schema.fields[index]
		var value := 0
		if control is CheckBox: value = 1 if control.button_pressed else 0
		elif control is SpinBox: value = roundi(control.value*spec.get("scale",1))
		else:
			if control.text.is_empty(): value = 0
			else: value = int(Time.get_unix_time_from_datetime_string(control.text))
		if index < params.size(): params[index] = value
		else: params.append(value)
	var text: String = definition.text
	if schema.get("reward",false):
		var entries: PackedStringArray = []
		for reward in rewards:
			if not reward.code.text.strip_edges().is_empty(): entries.append("%d,%s,%d" % [reward.type.get_selected_id(),reward.code.text.strip_edges(),int(reward.chance.value)])
		text = ";".join(entries)
	elif not text_fields.is_empty():
		var values: PackedStringArray = []
		for field in text_fields: values.append(field.text)
		text = "\t".join(values)
	var selected: Array = definition.items if selecting else []
	var payload: Array = [int(definition.id),params.size()]
	payload.append_array(params); payload.append(text); payload.append(selected.size()); payload.append_array(selected)
	if definition.kind == "action": payload.append(roundi(delay.value*2))
	payload.append(selection.get_selected_id() if selecting else int(definition.selection))
	pending_id = int(definition.id)
	game.net.send({"trigger":1520,"action":2281,"condition":3203}[definition.kind],payload)
	feedback.text = "Guardando…"
