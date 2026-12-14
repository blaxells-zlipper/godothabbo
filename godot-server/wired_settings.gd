extends RefCounted
## Private configuration codec. Captures snapshots from server-owned room items;
## neither actor state nor snapshots can be supplied by an editor request.
const Clocks = preload("res://wired_clocks.gd")
const Furniture = preload("res://room_furniture.gd")
const Text = preload("res://room_text.gd")
const Movement = preload("res://wired_movement_codec.gd")
const Companions = preload("res://wired_companion_codec.gd")
const Games = preload("res://wired_game_codec.gd")
const HEIGHT_SNAPSHOTS := ["wf_act_plus_match_furni_state","wf_act_match_to_sshot_height"]
const TEAMS := ["NONE","RED","GREEN","BLUE","YELLOW","ONE","TWO","THREE","FOUR","FIVE","SIX","SEVEN","EIGHT","NINE","TEN"]
var definitions: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/wired-settings.json")).definitions

static func integer(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value)) and float(value) == floor(float(value)) and float(value) >= -2147483648.0 and float(value) <= 2147483647.0

static func java_split(value: String, separator: String) -> PackedStringArray:
	var parts := value.split(separator,true)
	while parts.size() > 1 and parts[-1].is_empty():parts.resize(parts.size()-1)
	return parts

func fresh(kind: String) -> Dictionary:
	return definitions[kind].defaults.duplicate(true) if definitions.has(kind) else {"error":"wired_settings_authority_pending"}

static func room_index(items: Array) -> Dictionary:
	var found := {}
	for item in items:found[int(item.id)] = item
	return found

func validate(kind: String, value: Dictionary, items: Array) -> Dictionary:
	if kind in Movement.KINDS:return Movement.validate(kind,value,items)
	if kind in Companions.KINDS:return Companions.validate(kind,value,items)
	if kind in Games.KINDS:return Games.validate(kind,value,items)
	if not definitions.has(kind):return {"error":"wired_settings_authority_pending"}
	var schema: Dictionary = definitions[kind];var result := fresh(kind)
	for key in result:
		var input: Variant = value.get(key,result[key])
		match typeof(result[key]):
			TYPE_BOOL:
				if not input is bool:return {"error":"wired_configuration_invalid","field":key}
			TYPE_INT,TYPE_FLOAT:
				if not integer(input):return {"error":"wired_configuration_invalid","field":key}
				input = int(input)
			TYPE_STRING:
				if not input is String or input.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid","field":key}
			TYPE_ARRAY:
				if not input is Array:return {"error":"wired_configuration_invalid","field":key}
		result[key] = input
	var known := room_index(items)
	if schema.selection == "itemIds":
		var selection: Array = [];var seen := {}
		for id in result.itemIds:
			if not integer(id) or int(id) <= 0:return {"error":"wired_configuration_invalid","field":"itemIds"}
			if known.has(int(id)) and not seen.has(int(id)):selection.append(int(id));seen[int(id)] = true
		result.itemIds = selection
	if schema.selection == "settings":
		var snapshots: Array = []
		for snapshot in result.settings:
			if not snapshot is Dictionary:return {"error":"wired_configuration_invalid","field":"settings"}
			for field in ["item_id","rotation","x","y"]:
				if not integer(snapshot.get(field)):return {"error":"wired_configuration_invalid","field":"settings."+field}
			if not snapshot.get("state") is String or str(snapshot.state).to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid","field":"settings.state"}
			var entry := {"item_id":int(snapshot.item_id),"state":str(snapshot.state),"rotation":int(snapshot.rotation),"x":int(snapshot.x),"y":int(snapshot.y)}
			if kind in HEIGHT_SNAPSHOTS and snapshot.has("z"):
				if not (snapshot.z is int or snapshot.z is float) or not is_finite(float(snapshot.z)):return {"error":"wired_configuration_invalid","field":"settings.z"}
				entry.z = float(snapshot.z)
			snapshots.append(entry)
		result.settings = snapshots
	if result.has("teamColor") and str(result.teamColor) not in TEAMS:return {"error":"wired_configuration_invalid","field":"teamColor"}
	return result

func decode(kind: String, raw: String, items: Array) -> Dictionary:
	if kind in Movement.KINDS:return Movement.decode(kind,raw,items)
	if kind in Companions.KINDS:return Companions.decode(kind,raw,items)
	if kind in Games.KINDS:return Games.decode(kind,raw,items)
	if not definitions.has(kind):return {"error":"wired_settings_authority_pending"}
	if raw.to_utf8_buffer().size() > 131072 or raw.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid"}
	var schema: Dictionary = definitions[kind];var result := fresh(kind)
	if schema.storage == "empty":return result
	if str(schema.storage) == "raw_text":result[str(schema.text)] = raw;return validate(kind,result,items)
	if kind in Clocks.REPEAT+Clocks.ONCE:return Clocks.decode(kind,raw)
	if not raw.begins_with("{") and kind in ["wf_act_mute_triggerer","wf_act_give_respect"]:
		var fields := java_split(raw,"\t")
		var count := 3 if kind=="wf_act_mute_triggerer" else 2
		if fields.size()>=count and Furniture.java_integer(fields[0]) and Furniture.java_integer(fields[1]):
			result.delay = int(fields[0])
			if count==3:result.length = int(fields[1]);result.message = fields[2]
			else:result.amount = int(fields[1])
		return validate(kind,result,items)
	if str(schema.storage) == "message_tabs":
		var fields := java_split(raw,"\t")
		if fields.size() >= 2:
			if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			result.delay = int(fields[0]);result.message = fields[1]
		return validate(kind,result,items)
	if raw.begins_with("{") and str(schema.storage) == "json":
		var parsed: Variant = JSON.parse_string(raw)
		if not parsed is Dictionary:return {"error":"wired_configuration_invalid"}
		if kind == "wf_act_match_to_sshot" and parsed.has("items"):parsed.settings = parsed.items;parsed.erase("items")
		if kind == "wf_act_join_team" and parsed.has("team"):parsed.teamColor = parsed.team;parsed.erase("team")
		if parsed.has("handItemId"):parsed.handItem = parsed.handItemId
		# Missing primitive fields in original Gson objects are zero/false,
		# distinct from constructors such as the positive count's upper50.
		for key in result:
			if not parsed.has(key):
				match typeof(result[key]):
					TYPE_INT,TYPE_FLOAT:parsed[key] = 0
					TYPE_BOOL:parsed[key] = false
					_:return {"error":"wired_configuration_invalid","field":key}
		return validate(kind,parsed,items)
	if str(schema.storage) == "json" and result.has("message") and result.has("delay") and result.size() == 2:
		var fields := java_split(raw,"\t")
		if fields.size() >= 2:
			if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			result.delay = int(fields[0]);result.message = fields[1]
		return validate(kind,result,items)
	if kind == "wf_act_leave_team":
		if not Furniture.java_integer(raw):return {"error":"wired_configuration_invalid"}
		result.delay = int(raw);return validate(kind,result,items)
	if kind == "wf_act_join_team":
		var fields := java_split(raw,"\t")
		if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
		result.delay = int(fields[0])
		if fields.size() >= 2:
			if not Furniture.java_integer(fields[1]) or int(fields[1]) < 0 or int(fields[1]) >= TEAMS.size():return {"error":"wired_configuration_invalid"}
			result.teamColor = TEAMS[int(fields[1])]
		return validate(kind,result,items)
	if str(schema.storage)=="selection_tabs" or kind in ["wf_act_teleport_to","wf_act_walk_to_furni","wf_act_toggle_state","wf_act_call_stacks","wf_act_toggle_to_rnd"]:
		var fields := java_split(raw,"\t")
		if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
		result.delay = int(fields[0])
		if fields.size() == 2 and fields[1].contains(";"):
			for id in java_split(fields[1],";"):
				if not Furniture.java_integer(id):return {"error":"wired_configuration_invalid"}
				result.itemIds.append(int(id))
		return validate(kind,result,items)
	if raw.is_empty():
		if kind in ["wf_cnd_stuff_is","wf_cnd_not_stuff_is","wf_cnd_trggrer_on_frn","wf_cnd_not_trggrer_on","wf_cnd_furnis_hv_avtrs","wf_cnd_not_hv_avtrs","wf_cnd_wearing_effect","wf_cnd_not_wearing_fx"] or result.has("lowerLimit") or result.has("settings"):return {"error":"wired_configuration_invalid"}
		return result
	var parts: PackedStringArray
	if str(schema.storage) == "date_tabs" or result.has("startDate"):
		parts = java_split(raw,"\t")
		if parts.size() == 2 and Furniture.java_integer(parts[0]) and Furniture.java_integer(parts[1]):result.startDate = int(parts[0]);result.endDate = int(parts[1])
	elif str(schema.storage) == "command_tabs" or result.has("ownerOnly"):
		parts = java_split(raw,"\t")
		if parts.size() == 2:result.ownerOnly = parts[0] == "1";result.key = parts[1].replace(":","") if str(schema.storage) == "command_tabs" else parts[1]
	elif result.has("settings"):
		parts = java_split(raw,":")
		var effect := kind == "wf_act_match_to_sshot" or kind in HEIGHT_SNAPSHOTS
		if parts.size() < (6 if effect else 5) or not Furniture.java_integer(parts[0]) or not effect and int(parts[0]) < 0:return {"error":"wired_configuration_invalid"}
		var snapshots := java_split(parts[1],";")
		if not effect and int(parts[0]) > snapshots.size():return {"error":"wired_configuration_invalid"}
		for index in snapshots.size() if effect else int(parts[0]):
			var fields := java_split(snapshots[index],"-")
			if fields.size() < 5:continue
			var valid := true
			for field in [0,2,3,4]:
				if not Furniture.java_integer(fields[field]):valid = false
			if not valid:
				if effect:continue # Original effect catches each malformed setting.
				return {"error":"wired_configuration_invalid"}
			var entry := {"item_id":int(fields[0]),"state":fields[1].replace("\t\t\t"," "),"rotation":int(fields[2]),"x":int(fields[3]),"y":int(fields[4])}
			if kind in HEIGHT_SNAPSHOTS and fields.size()>=6:
				var height := "-".join(fields.slice(5))
				if not height.is_valid_float() or not is_finite(float(height)):continue
				entry.z = float(height)
			result.settings.append(entry)
		result.state = parts[2] == "1";result.direction = parts[3] == "1";result.position = parts[4] == "1"
		if effect:
			if not Furniture.java_integer(parts[5]):return {"error":"wired_configuration_invalid"}
			result.delay = int(parts[5])
	elif result.has("itemIds"):
		var ids := raw
		if kind.begins_with("wf_trg_") and kind != "wf_trg_bot_reached_stf":
			parts = java_split(raw,":")
			if parts.size() < 3:return result
			ids = parts[2]
			if result.has("delay"):
				if not Furniture.java_integer(parts[0]):return {"error":"wired_configuration_invalid"}
				result.delay = int(parts[0])
		elif result.has("botName"):
			parts = java_split(raw,":");result.botName = parts[0]
			ids = parts[1] if parts.size() == 2 else ""
		elif result.has("all") or kind in ["wf_cnd_furnis_hv_avtrs","wf_cnd_not_hv_avtrs"]:
			parts = java_split(raw,":")
			if not result.has("all") and parts.size() < 2:return {"error":"wired_configuration_invalid"}
			if result.has("all"):result.all = parts[0] == "1"
			ids = parts[1] if parts.size() == 2 else ""
		for id in java_split(ids,";"):
			if id.is_empty() or id == "\t":continue
			if not Furniture.java_integer(id):return {"error":"wired_configuration_invalid"}
			result.itemIds.append(int(id))
	elif result.has("lowerLimit"):
		parts = java_split(raw,":")
		if parts.size() < 2 or not Furniture.java_integer(parts[0]) or not Furniture.java_integer(parts[1]):return {"error":"wired_configuration_invalid"}
		result.lowerLimit = int(parts[0]);result.upperLimit = int(parts[1])
	elif result.has("teamColor"):
		result.teamColor = TEAMS[int(raw)] if Furniture.java_integer(raw) and int(raw) >= 0 and int(raw) < TEAMS.size() else "RED"
	elif result.size() == 1:
		var key: String = result.keys()[0]
		if result[key] is String:result[key] = raw
		elif Furniture.java_integer(raw):result[key] = int(raw)
		elif key not in ["score","cycles","handItem","delay"]:return {"error":"wired_configuration_invalid"}
	return validate(kind,result,items)

func encode(kind: String, data: Dictionary) -> Dictionary:
	if kind in Movement.KINDS:return Movement.encode(kind,data)
	if kind in Companions.KINDS:return Companions.encode(kind,data)
	if kind in Games.KINDS:return Games.encode(kind,data)
	if not definitions.has(kind):return {"error":"wired_settings_authority_pending"}
	var schema: Dictionary = definitions[kind];var raw := ""
	match str(schema.storage):
		"raw_text":raw = str(data[str(schema.text)])
		"date_tabs":raw = "%d\t%d" % [int(data.startDate),int(data.endDate)]
		"command_tabs":raw = ("1" if bool(data.ownerOnly) else "0")+"\t"+str(data.key)
		"message_tabs":raw = str(int(data.delay))+"\t"+str(data.message)
		"selection_colons":
			raw = str(int(data.get("delay",0)))+":\t:"
			if data.itemIds.is_empty():raw += "\t"
			else:
				for id in data.itemIds:raw += str(int(id))+";"
		"selection_tabs":
			raw = str(int(data.delay))+"\t"
			for id in data.itemIds:raw += str(int(id))+";"
		"snapshots_height":
			var settings := ""
			for item in data.settings:
				settings += "%d-%s-%d-%d-%d%s;" % [int(item.item_id),str(item.state).replace(" ","\t\t\t"),int(item.rotation),int(item.x),int(item.y),"-"+str(item.z) if item.has("z") else ""]
			if settings.is_empty():settings = ";"
			raw = "%d:%s:%d:%d:%d:%d" % [data.settings.size(),settings,int(data.state),int(data.direction),int(data.position),int(data.delay)]
		"json":
			var stored := data.duplicate(true)
			if stored.has("handItem"):stored.handItemId = stored.handItem;stored.erase("handItem")
			if kind == "wf_act_match_to_sshot":stored.items = stored.settings;stored.erase("settings")
			if kind == "wf_act_join_team":stored.team = stored.teamColor;stored.erase("teamColor")
			raw = JSON.stringify(stored)
	return {"stored":raw}

func save(kind: String, request: Dictionary, items: Array, maximum_selection := 10, maximum_message := 100, maximum_delay := 20) -> Dictionary:
	if kind in Movement.KINDS:return Movement.save(kind,request,items,maximum_selection,maximum_message,maximum_delay)
	if kind in Companions.KINDS:return Companions.from_form(kind,request,items,maximum_selection,maximum_message,maximum_delay)
	if kind in Games.KINDS:return Games.from_form(kind,request,items,maximum_selection,maximum_message,maximum_delay)
	if not definitions.has(kind):return {"error":"wired_settings_authority_pending"}
	var schema: Dictionary = definitions[kind];var result := fresh(kind)
	var parameters: Variant = request.get("intParams",[]);var ids: Variant = request.get("furniIds",[]);var text: Variant = request.get("stringParam","")
	if not parameters is Array or not ids is Array or not text is String:return {"error":"wired_settings_invalid_request"}
	if parameters.size() < schema.parameters.size() or parameters.size() > 32 or not parameters.all(integer):return {"error":"wired_settings_invalid_parameters"}
	if ids.size() > maxi(0,maximum_selection) or not ids.all(func(id):return integer(id) and int(id) > 0):return {"error":"wired_selection_limit_or_invalid"}
	if Text.java_length(text) > maxi(0,maximum_message) or text.to_utf8_buffer().has(0):return {"error":"wired_message_invalid"}
	if kind in Clocks.REPEAT+Clocks.ONCE:result = Clocks.saved(kind,int(parameters[0]))
	elif schema.parameters == ["teamColor"]:
		if int(parameters[0]) < 0 or int(parameters[0]) >= TEAMS.size():return {"error":"wired_team_invalid"}
		if kind == "wf_act_join_team" and int(parameters[0]) not in [1,2,3,4]:return {"error":"wired_team_invalid"}
		result.teamColor = TEAMS[int(parameters[0])]
	else:
		for index in schema.parameters.size():
			var key: String = schema.parameters[index]
			result[key] = int(parameters[index]) == 1 if result[key] is bool else int(parameters[index])
	if not str(schema.text).is_empty():
		if schema.get("numericText",false):
			if not Furniture.java_integer(str(text)):return {"error":"wired_settings_invalid_parameters"}
			result[str(schema.text)] = int(text)
		else:result[str(schema.text)] = str(text).replace(":","") if kind == "wf_trg_says_command" else str(text)
	if result.has("delay"):
		var delay: Variant = request.get("delay",0)
		if not integer(delay) or int(delay) < 0 or int(delay) > maxi(0,maximum_delay):return {"error":"wired_delay_invalid"}
		result.delay = int(delay)
	var known := room_index(items);var seen := {};var selected: Array = []
	for id in ids:
		if not known.has(int(id)):return {"error":"wired_selection_not_in_room"}
		if seen.has(int(id)):continue
		seen[int(id)] = true;selected.append(int(id))
	if schema.selection == "itemIds":result.itemIds = selected
	elif schema.selection == "settings":
		for id in selected:
			var item: Dictionary = known[id]
			var state := str(item.extra_data).replace("\t\t\t"," ")
			if (kind == "wf_act_match_to_sshot" or kind in HEIGHT_SNAPSHOTS) and not preload("res://wired_reset_policy.gd").allowed(str(item.get("interaction_type","default"))):state = " "
			var captured := {"item_id":id,"state":state,"rotation":int(item.rot),"x":int(item.x),"y":int(item.y)}
			if kind in HEIGHT_SNAPSHOTS:captured.z = float(item.z)
			result.settings.append(captured)
	var valid := validate(kind,result,items)
	if valid.has("error"):return valid
	return {"configuration":valid,"stored":encode(kind,valid).stored}

func form(kind: String, configuration: Dictionary) -> Dictionary:
	if kind in Movement.KINDS:return Movement.form(kind,configuration)
	if kind in Companions.KINDS:return Companions.form(kind,configuration)
	if kind in Games.KINDS:return Games.form(kind,configuration)
	if not definitions.has(kind):return {"error":"wired_settings_authority_pending"}
	var schema: Dictionary = definitions[kind];var parameters: Array = []
	for key in schema.parameters:
		var value: Variant = configuration[key]
		if key == "teamColor":value = TEAMS.find(str(value))
		elif key == "repeatTime":value = int(value)/(5000 if kind == "wf_trg_period_long" else 500)
		elif key == "executeTime":value = int(value)/500
		parameters.append(1 if value is bool and value else 0 if value is bool else int(value))
	var ids: Array = configuration.get("itemIds",[]).duplicate()
	if schema.selection == "settings":ids = configuration.settings.map(func(snapshot):return int(snapshot.item_id))
	return {"intParams":parameters,"stringParam":str(configuration.get(str(schema.text),"")),"furniIds":ids,"delay":int(configuration.get("delay",0)),"parameterNames":schema.parameters.duplicate(),"textField":str(schema.text),"selection":not str(schema.selection).is_empty()}
