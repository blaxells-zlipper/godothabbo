extends Node
## Native private editor. The immutable save request is journaled before sending;
## room/view generations keep delayed responses out of a different editor.
var game
var generation := 0;var view_generation := 0;var room_generation := -1
var busy := false;var selecting := false
var current: Dictionary = {};var pending: Dictionary = {};var pending_owner := 0
var fields: Array = [];var selected: Array = [];var list: ItemList;var text: LineEdit;var delay: SpinBox;var feedback: Label
var last_result: Dictionary = {}
const LABELS := {"ownerOnly":"Solo el propietario","all":"Deben cumplirlo todos los muebles","lowerLimit":"Mínimo de jugadores","upperLimit":"Máximo de jugadores","state":"Comprobar estado","direction":"Comprobar orientación","position":"Comprobar posición","startDate":"Fecha inicial (hora del equipo)","endDate":"Fecha final (hora del equipo)","teamColor":"Equipo","effectId":"Número de efecto o cantidad","cycles":"Tiempo (segundos)","handItem":"Objeto en mano","score":"Puntuación","repeatTime":"Intervalo (segundos)","executeTime":"Tiempo de espera (segundos)"}
static func date_value(value: String,bias_minutes: int) -> Dictionary:
	if value.is_empty():return {"value":0}
	var pattern := RegEx.new();pattern.compile("^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})$")
	var parsed := pattern.search(value)
	if parsed == null:return {"error":"invalid_wired_date"}
	var year := int(parsed.get_string(1));var month := int(parsed.get_string(2));var day := int(parsed.get_string(3))
	if year < 1 or month < 1 or month > 12 or int(parsed.get_string(4)) > 23 or int(parsed.get_string(5)) > 59 or int(parsed.get_string(6)) > 59:return {"error":"invalid_wired_date"}
	var leap := year%4 == 0 and (year%100 != 0 or year%400 == 0)
	var maximum := int([31,29 if leap else 28,31,30,31,30,31,31,30,31,30,31][month-1])
	if day < 1 or day > maximum:return {"error":"invalid_wired_date"}
	# Time's parser logs engine errors for malformed dates; call it only after
	# validating the real calendar, then honor the original signed Java field.
	var timestamp := Time.get_unix_time_from_datetime_string(value)-bias_minutes*60
	return {"value":timestamp} if timestamp > 0 and timestamp <= 2147483647 else {"error":"invalid_wired_date"}
func _ready():game.cms.session_reset.connect(func():generation += 1;busy = false;pending.clear();pending_owner = 0;close())
func _process(_delta):
	if not current.is_empty() and (not game.native_room.active or game.native_room.generation != room_generation or game.native_room.room_id != int(current.roomId)):close()
func ticket() -> int:view_generation += 1;return view_generation
func close():
	view_generation += 1;selecting = false;current.clear();fields.clear()
	if is_instance_valid(game.services.windows.get("native_wired")):game.services.windows.native_wired.queue_free()
func path(uid: int) -> String:return "user://native-wired-%d.json" % uid
func restore():
	var uid := int(game.self_id)
	if pending_owner == uid:return
	pending_owner = uid;pending.clear()
	if uid <= 0 or not FileAccess.file_exists(path(uid)):return
	var value: Variant = JSON.parse_string(FileAccess.get_file_as_string(path(uid)))
	if value is Dictionary and int(value.get("owner",0)) == uid and value.get("params") is Dictionary and value.params.get("request") is String:pending = value
func journal() -> bool:
	var destination := ProjectSettings.globalize_path(path(pending_owner));var temporary := destination+".tmp-"+str(OS.get_process_id());var file := FileAccess.open(temporary,FileAccess.WRITE)
	if file == null:return false
	file.store_string(JSON.stringify(pending));file.flush();var okay := file.get_error() == OK;file.close()
	if okay and DirAccess.rename_absolute(temporary,destination) == OK:return true
	DirAccess.remove_absolute(temporary);return false
func show(data: Dictionary, expected_ticket := -1):
	if expected_ticket != -1 and expected_ticket != view_generation:return
	if not game.native_room.active or int(data.get("roomId",0)) != game.native_room.room_id:return
	close();restore();current = data.duplicate(true);room_generation = game.native_room.generation
	var content = game.services.window("native_wired","Configurar Wired",Vector2i(470,590))
	game.services.windows.native_wired.close_requested.connect(close)
	var scroll := ScrollContainer.new();scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL;content.add_child(scroll)
	var form := VBoxContainer.new();form.size_flags_horizontal = Control.SIZE_EXPAND_FILL;scroll.add_child(form)
	var names: Array = current.form.parameterNames;fields.clear()
	for index in names.size():
		var name := str(names[index]);var value := int(current.form.intParams[index]);var control: Control;var scale := 1.0
		if name in ["ownerOnly","all","state","position","unique_rewards"] or name=="direction" and str(current.interaction) not in ["wf_act_move_rotate","wf_act_move_furni_to"]:
			var option := CheckBox.new();option.text = str(LABELS.get(name,"Premios sin repetir"));option.button_pressed = value == 1;control = option
		elif name in ["teamColor","team"]:
			game.services.note(form,"Equipo");var option := OptionButton.new()
			for label in ["Sin equipo","Rojo","Verde","Azul","Amarillo","Uno","Dos","Tres","Cuatro","Cinco","Seis","Siete","Ocho","Nueve","Diez"]:option.add_item(label)
			if str(current.interaction) in ["wf_act_join_team","wf_act_give_score_tm"]:
				for team in option.item_count:option.set_item_disabled(team,team not in [1,2,3,4])
			option.select(clampi(value,0,14));control = option
		elif name in ["startDate","endDate"]:
			game.services.note(form,str(LABELS[name]));var input := LineEdit.new();input.placeholder_text = "AAAA-MM-DDTHH:MM:SS"
			input.text = Time.get_datetime_string_from_unix_time(value+int(Time.get_time_zone_from_system().bias)*60) if value > 0 else "";control = input
		else:
			game.services.note(form,str(LABELS.get(name,"Valor")))
			if name in ["cycles","executeTime","repeatTime"]:scale = 5.0 if str(current.interaction) == "wf_trg_period_long" else .5
			var spin := SpinBox.new();spin.min_value = -2147483648.0*scale;spin.max_value = 2147483647.0*scale;spin.step = scale;spin.value = value*scale;control = spin
		form.add_child(control);fields.append({"name":name,"control":control,"scale":scale})
	text = null
	if not str(current.form.textField).is_empty():
		game.services.note(form,"Texto o nombre que debe coincidir")
		text = game.services.input(form,"Texto",str(current.form.stringParam));text.max_length = 131072 if str(current.interaction)=="wf_act_give_reward" else int(current.maximumMessage)
	delay = null
	if str(current.kind) == "effect":
		game.services.note(form,"Retraso (segundos)");delay = SpinBox.new();delay.min_value = 0;delay.max_value = int(current.maximumDelay)*.5;delay.step = .5;delay.value = int(current.form.delay)*.5;form.add_child(delay)
	selected = current.form.furniIds.map(func(id):return int(id));selecting = bool(current.form.selection)
	if selecting:
		game.services.note(form,"Selecciona muebles de esta sala, aquí o haciendo clic sobre ellos. Máximo: "+str(int(current.maximumSelection)))
		list = ItemList.new();list.custom_minimum_size.y = 150;form.add_child(list)
		for item in game.objects.values():
			if item.get("is_wall") == true or int(item.item_id) == int(current.itemId):continue
			var info: Dictionary = game.furniture_data.get(str(item.sprite_id),{})
			list.add_item(("✓ " if selected.has(int(item.item_id)) else "   ")+str(info.get("name",item.library)));list.set_item_metadata(list.item_count-1,int(item.item_id))
		list.item_activated.connect(func(index):pick(int(list.get_item_metadata(index))))
	feedback = game.services.note(form,"")
	game.services.button(content,"Guardar",submit)
	if not pending.is_empty():game.services.button(content,"Comprobar guardado pendiente",retry)
	game.services.button(content,"Cerrar",close)
func pick(id: int) -> bool:
	if not selecting or current.is_empty() or not is_instance_valid(game.services.windows.get("native_wired")):return false
	if id == int(current.itemId):return true
	if selected.has(id):selected.erase(id)
	elif selected.size() < int(current.maximumSelection):selected.append(id)
	else:feedback.text = "Has alcanzado el límite de muebles.";return true
	if is_instance_valid(list):
		for index in list.item_count:
			if int(list.get_item_metadata(index)) == id:list.set_item_text(index,("✓ " if selected.has(id) else "   ")+list.get_item_text(index).trim_prefix("✓ ").strip_edges())
	return true
func submit():
	if busy or current.is_empty():return
	restore()
	if not pending.is_empty():feedback.text = "Comprueba el guardado pendiente antes de enviar otro.";return
	var parameters: Array = []
	for field in fields:
		var control: Control = field.control;var value := 0
		if control is CheckBox:value = 1 if control.button_pressed else 0
		elif control is OptionButton:value = control.selected
		elif control is LineEdit:
			var date := date_value(control.text,int(Time.get_time_zone_from_system().bias))
			if date.has("error"):feedback.text = "Revisa la fecha y hora indicada.";return
			value = int(date.value)
		else:value = int(control.value/float(field.scale))
		parameters.append(value)
	var params := {"itemId":int(current.itemId),"version":str(current.version),"request":"wired-"+Crypto.new().generate_random_bytes(16).hex_encode(),"intParams":parameters,"stringParam":text.text if is_instance_valid(text) else "","furniIds":selected.duplicate(),"delay":int(delay.value*2) if is_instance_valid(delay) else 0}
	pending = {"owner":pending_owner,"roomId":int(current.roomId),"params":params}
	if not journal():pending.clear();feedback.text = "No se pudo guardar la solicitud. Inténtalo de nuevo.";return
	await retry()
func retry():
	restore()
	if busy or pending.is_empty() or pending_owner != int(game.self_id):return
	if not game.native_room.active or game.native_room.room_id != int(pending.roomId):game.status.text = "Vuelve a la sala del guardado pendiente para comprobarlo.";return
	var token := generation;var owner := pending_owner;var key := str(pending.params.request);var item := int(pending.params.itemId);var room := int(pending.roomId)
	busy = true
	var result: Dictionary = await game.cms.native.request("wired.save",pending.params.duplicate(true))
	if token != generation or owner != int(game.self_id) or pending.is_empty() or str(pending.params.request) != key:return
	busy = false;last_result = result
	var error := str(result.get("error",""));var confirmed := not result.has("error") and result.has("version")
	var definitive := error in ["wired_configuration_changed","room_rights_required","furniture_not_found","wired_selection_not_in_room","wired_selection_limit_or_invalid","wired_message_invalid","wired_delay_invalid","wired_team_invalid","wired_settings_invalid_parameters","wired_settings_invalid_request","wired_version_required","invalid_operation_request","wired_settings_authority_pending","native_wired_not_enabled","operation_request_conflict"]
	if confirmed or definitive:DirAccess.remove_absolute(ProjectSettings.globalize_path(path(owner)));pending.clear()
	if confirmed:
		game.status.text = "Configuración Wired guardada."
		if not current.is_empty() and int(current.itemId) == item and int(current.roomId) == room and room_generation == game.native_room.generation:
			current.version = result.version;current.form = result.form
			if is_instance_valid(feedback):feedback.text = "Guardado."
	else:
		var message := {"wired_configuration_changed":"La configuración cambió. Abre de nuevo el mueble antes de guardar.","room_rights_required":"Ya no tienes permiso para configurar este mueble.","wired_selection_not_in_room":"Uno de los muebles ya no está en esta sala.","database_commit_uncertain":"Falta confirmar el guardado. Comprueba la misma solicitud pendiente.","database_unavailable":"No se pudo confirmar el guardado. Conservamos la solicitud para comprobarla."}.get(error,"No se pudo guardar. Revisa la sala y la selección antes de repetir.")
		game.status.text = message
		if not current.is_empty() and int(current.itemId) == item and is_instance_valid(feedback):feedback.text = message
