extends RefCounted
## Isolated codecs for installed furniture movement Wired. The shared codec
## delegates these kinds so editor forms cannot author hidden runtime settings.
const Furniture = preload("res://room_furniture.gd")
const Text = preload("res://room_text.gd")
const KINDS := ["wf_act_move_rotate","wf_act_chase","wf_act_flee","wf_act_move_to_dir","wf_act_move_furni_to","wf_act_dont_chase","wf_act_dont_chase_top","wf_act_move_furni_xyz","wf_act_tp_furni_to_habbo","wf_act_raise_furni","wf_act_lower_furni"]
const DIRECTIONS := ["NORTH","NORTH_EAST","EAST","SOUTH_EAST","SOUTH","SOUTH_WEST","WEST","NORTH_WEST"]
const HEIGHTS := ["wf_act_raise_furni","wf_act_lower_furni"]
const LEGACY_SELECTION := ["wf_act_chase","wf_act_flee","wf_act_dont_chase","wf_act_dont_chase_top","wf_act_tp_furni_to_habbo"]
static func integer(value: Variant) -> bool:return (value is int or value is float) and is_finite(float(value)) and float(value)==floorf(float(value)) and float(value)>=-2147483648.0 and float(value)<=2147483647.0
static func direction(value: int) -> String:
	var wrapped := value%8
	return DIRECTIONS[wrapped] if wrapped>=0 else "NORTH"
static func split_java(value: String,separator: String) -> PackedStringArray:
	var values := value.split(separator,true)
	while values.size()>1 and values[-1].is_empty():values.resize(values.size()-1)
	return values
static func fresh(kind: String) -> Dictionary:
	match kind:
		"wf_act_move_rotate":return {"direction":0,"rotation":0,"delay":0,"itemIds":[]}
		"wf_act_move_furni_to":return {"direction":0,"spacing":1,"delay":0,"itemIds":[]}
		"wf_act_move_to_dir":return {"start_direction":"NORTH","blocked_action":0,"items":[],"delay":0}
		"wf_act_move_furni_xyz":return {"message":"","delay":0,"itemIds":[]}
		"wf_act_raise_furni","wf_act_lower_furni":return {"offset":0,"itemIds":[]}
	return {"delay":0,"itemIds":[]} if kind in KINDS else {"error":"wired_movement_kind_unknown"}
static func definitions() -> Dictionary:
	var result := {}
	for kind in KINDS:
		var parameters: Array = ["direction","rotation"] if kind=="wf_act_move_rotate" else ["direction","spacing"] if kind=="wf_act_move_furni_to" else ["start_direction","blocked_action"] if kind=="wf_act_move_to_dir" else []
		result[kind] = {"kind":"effect","storage":"movement","defaults":fresh(kind),"parameters":parameters,"text":"message" if kind=="wf_act_move_furni_xyz" else "","selection":"items" if kind=="wf_act_move_to_dir" else "itemIds"}
	return result
static func index(items: Array) -> Dictionary:
	var result := {}
	for item in items:result[int(item.id)] = item
	return result
static func forbidden(item: Dictionary) -> bool:return str(item.get("interaction_type","")) in ["freeze_tile","freeze_block","freezeblock","freezetile","crackable"]
static func validate(kind: String,configuration: Dictionary,items: Array,filter_loaded := false) -> Dictionary:
	var result := fresh(kind)
	if result.has("error"):return result
	var known := index(items)
	for key in result:
		var value: Variant = configuration.get(key,result[key])
		if result[key] is int:
			if not integer(value):return {"error":"wired_configuration_invalid","field":key}
			value = int(value)
		elif result[key] is String:
			if not value is String or str(value).to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid","field":key}
		elif result[key] is Array and not value is Array:return {"error":"wired_configuration_invalid","field":key}
		result[key] = value
	if kind=="wf_act_move_to_dir":
		if str(result.start_direction) not in DIRECTIONS:return {"error":"wired_configuration_invalid","field":"start_direction"}
		var selected: Array = [];var seen := {}
		for entry in result.items:
			if not entry is Dictionary or not integer(entry.get("item_id")) or not integer(entry.get("rotation")) or str(entry.get("direction","")) not in DIRECTIONS:return {"error":"wired_configuration_invalid","field":"items"}
			var id := int(entry.item_id)
			if known.has(id) and not seen.has(id):selected.append({"item_id":id,"rotation":int(entry.rotation),"direction":str(entry.direction)});seen[id] = true
		result.items = selected
	else:
		var selected: Array = [];var seen := {}
		for id in result.itemIds:
			if not integer(id) or int(id)<=0:return {"error":"wired_configuration_invalid","field":"itemIds"}
			if not known.has(int(id)) or seen.has(int(id)):continue
			if (kind=="wf_act_tp_furni_to_habbo" or filter_loaded and kind=="wf_act_move_furni_xyz") and forbidden(known[int(id)]):continue
			selected.append(int(id));seen[int(id)] = true
		result.itemIds = selected
	return result
static func decode(kind: String,raw: String,items: Array) -> Dictionary:
	var result := fresh(kind)
	if result.has("error"):return result
	if raw.to_utf8_buffer().size()>131072 or raw.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid"}
	var json_kind := kind in ["wf_act_move_rotate","wf_act_chase","wf_act_flee","wf_act_move_to_dir","wf_act_move_furni_to","wf_act_move_furni_xyz"]
	if json_kind and raw.begins_with("{"):
		var parsed: Variant = JSON.parse_string(raw)
		if not parsed is Dictionary:return {"error":"wired_configuration_invalid"}
		for key in result:
			if not parsed.has(key):
				if result[key] is int:parsed[key] = 0
				else:return {"error":"wired_configuration_invalid","field":key}
		return validate(kind,parsed,items,true)
	if raw.is_empty():return result
	var fields := split_java(raw,"\t");var known := index(items)
	if kind in ["wf_act_move_rotate","wf_act_move_furni_to"]:
		if fields.size()==4:
			for field in [0,1,2]:
				if not Furniture.java_integer(fields[field]):return {"error":"wired_configuration_invalid"}
			result.direction = int(fields[0]);result["rotation" if kind=="wf_act_move_rotate" else "spacing"] = int(fields[1]);result.delay = int(fields[2])
			for token in split_java(fields[3],"\r"):
				if not Furniture.java_integer(token):return {"error":"wired_configuration_invalid"}
				result.itemIds.append(int(token))
	elif kind=="wf_act_move_to_dir":
		if fields.size()>=4:
			for field in [0,1,2,3]:
				if not Furniture.java_integer(fields[field]):return {"error":"wired_configuration_invalid"}
			result.delay = int(fields[0]);result.start_direction = direction(int(fields[1]));result.blocked_action = int(fields[2])
			if int(fields[3])>0:
				for token in fields.slice(4):
					var parts := token.split(":",true)
					if parts.size()<2:continue
					if not Furniture.java_integer(parts[0]) or not Furniture.java_integer(parts[1]) or parts.size()>2 and not Furniture.java_integer(parts[2]):return {"error":"wired_configuration_invalid"}
					var id := int(parts[0])
					if known.has(id):result.items.append({"item_id":id,"rotation":int(parts[2]) if parts.size()>2 else int(known[id].rot),"direction":direction(int(parts[1]))})
	elif kind in LEGACY_SELECTION+HEIGHTS:
		if kind in HEIGHTS and not raw.contains("\t"):return result
		if not Furniture.java_integer(fields[0]):
			if kind not in HEIGHTS:return {"error":"wired_configuration_invalid"}
		else:result["offset" if kind in HEIGHTS else "delay"] = int(fields[0])
		if fields.size()>=2 and (fields.size()==2 or kind in HEIGHTS) and fields[1].contains(";"):
			for token in split_java(fields[1],";"):
				if not Furniture.java_integer(token):return {"error":"wired_configuration_invalid"}
				result.itemIds.append(int(token))
	return validate(kind,result,items,true)
static func encode(kind: String,configuration: Dictionary) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_movement_kind_unknown"}
	if kind in LEGACY_SELECTION+HEIGHTS and kind not in ["wf_act_chase","wf_act_flee"]:
		var raw := str(int(configuration.get("offset",configuration.get("delay",0))))+"\t"
		for id in configuration.get("itemIds",[]):raw += str(int(id))+";"
		return {"stored":raw}
	return {"stored":JSON.stringify(configuration)}
static func save(kind: String,request: Dictionary,items: Array,maximum_selection := 5,maximum_message := 100,maximum_delay := 20) -> Dictionary:
	var result := fresh(kind)
	if result.has("error"):return result
	var schema: Dictionary = definitions()[kind];var parameters: Variant = request.get("intParams",[]);var ids: Variant = request.get("furniIds",[]);var text: Variant = request.get("stringParam","");var delay: Variant = request.get("delay",0)
	if not parameters is Array or not ids is Array or not text is String or not parameters.all(integer) or parameters.size()<schema.parameters.size() or parameters.size()>32:return {"error":"wired_settings_invalid_parameters"}
	if ids.size()>maxi(0,maximum_selection) or not ids.all(func(id):return integer(id) and int(id)>0):return {"error":"wired_selection_limit_or_invalid"}
	if Text.java_length(str(text))>maxi(0,maximum_message) or str(text).to_utf8_buffer().has(0):return {"error":"wired_message_invalid"}
	if not integer(delay) or int(delay)<0 or int(delay)>maxi(0,maximum_delay):return {"error":"wired_delay_invalid"}
	result["offset" if kind in HEIGHTS else "delay"] = int(delay)
	for position in schema.parameters.size():
		var field: String = schema.parameters[position];result[field] = direction(int(parameters[position])) if field=="start_direction" else int(parameters[position])
	if kind=="wf_act_move_to_dir" and (int(parameters[0]) not in [0,2,4,6] or int(parameters[1])<0 or int(parameters[1])>6):return {"error":"wired_settings_invalid_parameters"}
	if kind=="wf_act_move_furni_xyz":result.message = str(text)
	var known := index(items);var seen := {}
	for raw in ids:
		var id := int(raw)
		if not known.has(id):return {"error":"wired_selection_not_in_room"}
		if seen.has(id):continue
		seen[id] = true
		if kind=="wf_act_move_to_dir":result.items.append({"item_id":id,"rotation":int(known[id].rot),"direction":str(result.start_direction)})
		else:result.itemIds.append(id)
	var valid := validate(kind,result,items)
	if valid.has("error"):return valid
	return {"configuration":valid,"stored":encode(kind,valid).stored}
static func from_form(kind: String,request: Dictionary,items: Array,maximum_selection := 5,maximum_message := 100,maximum_delay := 20) -> Dictionary:return save(kind,request,items,maximum_selection,maximum_message,maximum_delay)
static func form(kind: String,configuration: Dictionary) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_movement_kind_unknown"}
	var schema: Dictionary = definitions()[kind];var parameters: Array = []
	for field in schema.parameters:parameters.append(DIRECTIONS.find(str(configuration.get(field,"NORTH"))) if str(field)=="start_direction" else int(configuration.get(field,0)))
	var selected: Array = configuration.get("itemIds",[]).duplicate() if kind!="wf_act_move_to_dir" else configuration.get("items",[]).map(func(entry):return int(entry.item_id))
	return {"intParams":parameters,"stringParam":str(configuration.get("message","")),"furniIds":selected,"delay":int(configuration.get("offset",configuration.get("delay",0))),"parameterNames":schema.parameters.duplicate(),"textField":str(schema.text),"selection":true}
