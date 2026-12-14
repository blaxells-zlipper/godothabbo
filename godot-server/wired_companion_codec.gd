extends RefCounted
## Original seven bot forms and the installed avatar-to-pet effect. Kept apart
## from the shared codec so the integrator can merge authorities explicitly.
const Text = preload("res://room_text.gd")
const Furniture = preload("res://room_furniture.gd")
const KINDS := ["wf_act_bot_teleport","wf_act_bot_move","wf_act_bot_talk","wf_act_bot_give_handitem","wf_act_bot_follow_avatar","wf_act_bot_clothes","wf_act_bot_talk_to_avatar","wf_act_make_pet"]
const TALK := ["wf_act_bot_talk","wf_act_bot_talk_to_avatar"]
const SELECT := ["wf_act_bot_teleport","wf_act_bot_move"]
static func definitions() -> Dictionary:
	var result := {}
	for kind in KINDS:
		var defaults := {"botName":"","delay":0};var parameters: Array = [];var selection := ""
		if kind in TALK:defaults.merge({"mode":0,"message":""});parameters = ["mode"]
		elif kind=="wf_act_bot_give_handitem":defaults.handItem = 0;parameters = ["handItem"]
		elif kind=="wf_act_bot_follow_avatar":defaults.mode = 0;parameters = ["mode"]
		elif kind=="wf_act_bot_clothes":defaults.look = ""
		elif kind in SELECT:defaults.itemIds = [];selection = "itemIds"
		elif kind=="wf_act_make_pet":defaults = {"message":"","delay":0}
		result[kind] = {"kind":"effect","storage":"message_tabs" if kind=="wf_act_make_pet" else "json","defaults":defaults,"parameters":parameters,"text":"message" if kind=="wf_act_make_pet" else "botName","selection":selection}
	return result
static func requires_user(kind: String) -> bool:return kind in ["wf_act_bot_give_handitem","wf_act_bot_follow_avatar","wf_act_bot_talk_to_avatar","wf_act_make_pet"]
static func integer(value: Variant) -> bool:return (value is int or value is float) and is_finite(float(value)) and float(value)==floorf(float(value)) and float(value)>=-2147483648 and float(value)<=2147483647
static func split_java(value: String,delimiter: String) -> PackedStringArray:
	var result := value.split(delimiter,true)
	while result.size()>1 and result[-1].is_empty():result.resize(result.size()-1)
	return result
static func validate(kind: String,data: Dictionary,items: Array) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_settings_authority_pending"}
	var result: Dictionary = definitions()[kind].defaults.duplicate(true)
	for key in result:
		var value: Variant = data.get(key,result[key])
		if result[key] is String:
			if not value is String or value.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid","field":key}
		elif result[key] is Array:
			if not value is Array:return {"error":"wired_configuration_invalid","field":key}
		else:
			if not integer(value):return {"error":"wired_configuration_invalid","field":key}
			value = int(value)
		result[key] = value
	if result.has("itemIds"):
		var found: Array = [];var known := {}
		for item in items:known[int(item.id)] = true
		for id in result.itemIds:
			if not integer(id) or int(id)<=0:return {"error":"wired_configuration_invalid","field":"itemIds"}
			if known.has(int(id)) and (kind=="wf_act_bot_move" or not found.has(int(id))):found.append(int(id))
		result.itemIds = found
	return result
static func decode(kind: String,raw: String,items: Array) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_settings_authority_pending"}
	if raw.to_utf8_buffer().size()>131072 or raw.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid"}
	var result: Dictionary = definitions()[kind].defaults.duplicate(true)
	if kind=="wf_act_make_pet":
		var fields := split_java(raw,"\t")
		if fields.size()>=2:
			if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			result.delay = int(fields[0]);result.message = fields[1]
		return validate(kind,result,items)
	if raw.begins_with("{"):
		var parsed: Variant = JSON.parse_string(raw)
		if not parsed is Dictionary:return {"error":"wired_configuration_invalid"}
		var names := {"bot_name":"botName","items":"itemIds","item_id":"handItem"}
		for key in names:
			if parsed.has(key):parsed[names[key]] = parsed[key]
		for key in result:
			if not parsed.has(key):
				if result[key] is String or result[key] is Array:return {"error":"wired_configuration_invalid","field":key}
				parsed[key] = 0
		return validate(kind,parsed,items)
	var fields := split_java(raw,"\t")
	if kind in SELECT:
		if fields.size()>=2:
			if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			result.delay = int(fields[0]);var selected := split_java(fields[1],";")
			if selected.size()>1:
				result.botName = selected[0]
				for offset in range(1,selected.size()):
					if not Furniture.java_integer(selected[offset]):return {"error":"wired_configuration_invalid"}
					result.itemIds.append(int(selected[offset]))
	elif kind=="wf_act_bot_clothes":
		if fields.size()>=3:
			if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			result.delay = int(fields[0]);result.botName = fields[1];result.look = fields[2]
	elif fields.size()==(4 if kind in TALK else 3):
		if not Furniture.java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
		result.delay = int(fields[0]);result.botName = fields[2]
		if kind=="wf_act_bot_give_handitem":
			if not Furniture.java_integer(fields[1]):return {"error":"wired_configuration_invalid"}
			result.handItem = int(fields[1])
		else:result.mode = 1 if fields[1].nocasecmp_to("1")==0 else 0
		if kind in TALK:result.message = fields[3]
	return validate(kind,result,items)
static func encode(kind: String,data: Dictionary) -> Dictionary:
	if kind=="wf_act_make_pet":return {"stored":str(int(data.delay))+"\t"+str(data.message)}
	var stored := data.duplicate(true)
	for pair in [["botName","bot_name"],["itemIds","items"],["handItem","item_id"]]:
		if stored.has(pair[0]):stored[pair[1]] = stored[pair[0]];stored.erase(pair[0])
	return {"stored":JSON.stringify(stored)}
static func form(kind: String,data: Dictionary) -> Dictionary:
	var definition: Dictionary = definitions()[kind];var parameters: Array = []
	for key in definition.parameters:parameters.append(int(data[key]))
	var message := str(data.get("message",data.get("botName","")))
	if kind in TALK:message = str(data.botName)+"\t"+str(data.message)
	elif kind=="wf_act_bot_clothes":message = str(data.botName)+"\t"+str(data.look)
	return {"intParams":parameters,"stringParam":message,"furniIds":data.get("itemIds",[]).duplicate(),"delay":int(data.get("delay",0)),"parameterNames":definition.parameters.duplicate(),"textField":"botName + tab + message" if kind in TALK else "botName + tab + look" if kind=="wf_act_bot_clothes" else str(definition.text),"selection":kind in SELECT}
static func from_form(kind: String,request: Dictionary,items: Array,maximum_selection := 10,maximum_message := 100,maximum_delay := 20) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_settings_authority_pending"}
	var definition: Dictionary = definitions()[kind];var data: Dictionary = definition.defaults.duplicate(true)
	var parameters: Variant = request.get("intParams",[]);var ids: Variant = request.get("furniIds",[]);var text: Variant = request.get("stringParam","");var delay: Variant = request.get("delay",0)
	if not parameters is Array or parameters.size()<definition.parameters.size() or not parameters.all(integer) or not ids is Array or not ids.all(integer) or not text is String or text.to_utf8_buffer().has(0):return {"error":"wired_settings_invalid_request"}
	if not integer(delay) or int(delay)>maximum_delay:return {"error":"wired_delay_invalid"}
	data.delay = int(delay)
	if kind in TALK or kind=="wf_act_bot_clothes":
		var fields := split_java(str(text),"\t")
		if fields.size()!=2:return {"error":"wired_message_invalid"}
		data.botName = Text.java_cut(fields[0],maxi(0,maximum_message))
		if kind in TALK:data.message = Text.java_cut(fields[1],maxi(0,maximum_message))
		else:data.look = fields[1]
	elif kind=="wf_act_make_pet":data.message = str(text) if Text.java_length(str(text))<=100 else ""
	else:data.botName = Text.java_cut(str(text).replace("\t","") if kind=="wf_act_bot_follow_avatar" else str(text),maxi(0,maximum_message))
	for offset in definition.parameters.size():data[definition.parameters[offset]] = int(parameters[offset])
	if data.has("mode") and int(data.mode) not in [0,1]:return {"error":"wired_settings_invalid_parameters"}
	if data.has("handItem"):data.handItem = maxi(0,int(data.handItem))
	if kind in SELECT:
		if ids.size()>maxi(0,maximum_selection):return {"error":"wired_selection_limit_or_invalid"}
		for id in ids:
			if not items.any(func(item):return int(item.id)==int(id)):return {"error":"wired_selection_not_in_room"}
		data.itemIds = ids.duplicate()
	var valid := validate(kind,data,items)
	if valid.has("error"):return valid
	return {"configuration":valid,"stored":encode(kind,valid).stored}
