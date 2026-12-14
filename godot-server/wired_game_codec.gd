extends RefCounted
## Original core and installed game/reward forms. The caller applies private
## ACC_SUPERWIRED authorization and resets history in its configuration TX.
const Common = preload("res://wired_companion_codec.gd")
const Text = preload("res://room_text.gd")
const KINDS := ["wf_act_give_score","wf_act_give_score_tm","wf_act_give_score_pp","wf_act_custom_addhighscore","wf_act_reset_highscores","wf_act_end_game","wf_act_stop_counter","wf_act_give_reward"]
const SCORES := ["wf_act_give_score","wf_act_give_score_tm","wf_act_custom_addhighscore"]
const MESSAGES := ["wf_act_give_score_pp","wf_act_reset_highscores"]
const TEAMS := ["NONE","RED","GREEN","BLUE","YELLOW","ONE","TWO","THREE","FOUR","FIVE","SIX","SEVEN","EIGHT","NINE","TEN"]
static func definitions() -> Dictionary:
	var result := {}
	for kind in KINDS:
		var defaults := {"delay":0};var parameters: Array = [];var text := "";var selection := "";var storage := "json"
		if kind in SCORES:
			defaults.merge({"score":0,"count":0});parameters = ["score","count"]
			if kind=="wf_act_give_score_tm":defaults.team = "RED";parameters.append("team")
		elif kind in MESSAGES:defaults.message = "0" if kind=="wf_act_give_score_pp" else "";text = "message";storage = "message_tabs"
		elif kind=="wf_act_stop_counter":defaults.itemIds = [];selection = "itemIds";storage = "selection_tabs"
		elif kind=="wf_act_end_game":storage = "delay_int"
		elif kind=="wf_act_give_reward":defaults.merge({"limit":0,"given":0,"reward_time":0,"unique_rewards":false,"limit_interval":0,"rewards":[]});parameters = ["reward_time","unique_rewards","limit","limit_interval"];text = "rewards"
		result[kind] = {"kind":"effect","storage":storage,"defaults":defaults,"parameters":parameters,"text":text,"selection":selection}
	return result
static func requires_user(kind: String) -> bool:return kind in ["wf_act_give_score","wf_act_give_score_pp","wf_act_custom_addhighscore","wf_act_reset_highscores","wf_act_give_reward"]
static func validate(kind: String,data: Dictionary,items: Array) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_settings_authority_pending"}
	var result: Dictionary = definitions()[kind].defaults.duplicate(true)
	for key in result:
		var value: Variant = data.get(key,result[key])
		if result[key] is bool:
			if not value is bool:return {"error":"wired_configuration_invalid","field":key}
		elif result[key] is String:
			if not value is String or value.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid","field":key}
		elif result[key] is Array:
			if not value is Array:return {"error":"wired_configuration_invalid","field":key}
		else:
			if not Common.integer(value):return {"error":"wired_configuration_invalid","field":key}
			value = int(value)
		result[key] = value
	if result.has("team") and str(result.team) not in TEAMS:return {"error":"wired_configuration_invalid","field":"team"}
	if result.has("itemIds"):
		var known := {};var ids: Array = []
		for item in items:
			if str(item.get("interaction_type",""))=="game_timer":known[int(item.id)] = true
		for id in result.itemIds:
			if not Common.integer(id) or int(id)<=0:return {"error":"wired_configuration_invalid","field":"itemIds"}
			if known.has(int(id)) and not ids.has(int(id)):ids.append(int(id))
		result.itemIds = ids
	if result.has("rewards"):
		var normalized: Array = []
		for reward in result.rewards:
			if not reward is Dictionary or not Common.integer(reward.get("id")) or not Common.integer(reward.get("probability")) or not reward.get("badge") is bool or not reward.get("data") is String or str(reward.data).to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid","field":"rewards"}
			normalized.append({"id":int(reward.id),"probability":int(reward.probability),"badge":bool(reward.badge),"data":str(reward.data)})
		result.rewards = normalized
	return result
static func decode(kind: String,raw: String,items: Array) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_settings_authority_pending"}
	if raw.to_utf8_buffer().size()>131072 or raw.to_utf8_buffer().has(0):return {"error":"wired_configuration_invalid"}
	var value: Dictionary = definitions()[kind].defaults.duplicate(true)
	if kind=="wf_act_end_game":
		if not preload("res://room_furniture.gd").java_integer(raw):return {"error":"wired_configuration_invalid"}
		value.delay = int(raw);return value
	if raw.begins_with("{"):
		var parsed: Variant = JSON.parse_string(raw)
		return validate(kind,parsed,items) if parsed is Dictionary else {"error":"wired_configuration_invalid"}
	var fields := Common.split_java(raw,";" if kind in SCORES else ":" if kind=="wf_act_give_reward" else "\t")
	if kind in SCORES:
		if fields.size()==(4 if kind=="wf_act_give_score_tm" else 3):
			for index in range(fields.size()):
				if not preload("res://room_furniture.gd").java_integer(fields[index]):return {"error":"wired_configuration_invalid"}
			value.score = int(fields[0]);value.count = int(fields[1]);value.delay = int(fields[-1])
			if kind=="wf_act_give_score_tm":
				if int(fields[2])<0 or int(fields[2])>=TEAMS.size():return {"error":"wired_configuration_invalid"}
				value.team = TEAMS[int(fields[2])]
	elif kind in MESSAGES:
		if fields.size()>=2:
			if not preload("res://room_furniture.gd").java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			value.delay = int(fields[0]);value.message = fields[1]
	elif kind=="wf_act_stop_counter":
		if not fields.is_empty() and not fields[0].is_empty():
			if not preload("res://room_furniture.gd").java_integer(fields[0]):return {"error":"wired_configuration_invalid"}
			value.delay = int(fields[0])
		if fields.size()==2 and fields[1].contains(";"):
			for id in Common.split_java(fields[1],";"):
				if not preload("res://room_furniture.gd").java_integer(id):return {"error":"wired_configuration_invalid"}
				value.itemIds.append(int(id))
	elif kind=="wf_act_give_reward":
		if fields.size()<6:return {"error":"wired_configuration_invalid"}
		for index in [0,1,2,4,5]:
			if not preload("res://room_furniture.gd").java_integer(fields[index]):return {"error":"wired_configuration_invalid"}
		value.limit = int(fields[0]);value.given = int(fields[1]);value.reward_time = int(fields[2]);value.unique_rewards = fields[3]=="1";value.limit_interval = int(fields[4]);value.delay = int(fields[5])
		if fields.size()>6 and fields[6]!="\t":
			for entry in Common.split_java(fields[6],";"):
				var parts := entry.split(",")
				if parts.size()!=4 or not preload("res://room_furniture.gd").java_integer(parts[0]) or not preload("res://room_furniture.gd").java_integer(parts[3]):continue
				value.rewards.append({"id":int(parts[0]),"badge":parts[1]=="0","data":parts[2],"probability":int(parts[3])})
	return validate(kind,value,items)
static func reward_text(data: Dictionary) -> String:
	var lines: Array[String] = []
	for reward in data.get("rewards",[]):lines.append("%s,%s,%d;" % ["0" if reward.badge else "1",str(reward.data),int(reward.probability)])
	return "".join(lines)
static func encode(kind: String,data: Dictionary) -> Dictionary:
	if kind=="wf_act_end_game":return {"stored":str(int(data.delay))}
	if kind in MESSAGES:return {"stored":"%d\t%s" % [int(data.delay),str(data.message)]}
	if kind=="wf_act_stop_counter":return {"stored":str(int(data.delay))+"\t"+"".join(data.itemIds.map(func(id):return str(int(id))+";"))}
	return {"stored":JSON.stringify(data)}
static func form(kind: String,data: Dictionary) -> Dictionary:
	var ints: Array = [];var names: Array = [];var text := "";var ids: Array = []
	if kind in SCORES:
		ints = [int(data.score),int(data.count)];names = ["score","count"]
		if kind=="wf_act_give_score_tm":ints.append(TEAMS.find(str(data.team)));names.append("team")
	elif kind in MESSAGES:text = str(data.message)
	elif kind=="wf_act_stop_counter":ids = data.itemIds.duplicate()
	elif kind=="wf_act_give_reward":ints = [int(data.reward_time),1 if data.unique_rewards else 0,int(data.limit),int(data.limit_interval)];names = ["reward_time","unique_rewards","limit","limit_interval"];text = reward_text(data)
	return {"intParams":ints,"stringParam":text,"furniIds":ids,"delay":int(data.delay),"parameterNames":names,"textField":"rewards" if kind=="wf_act_give_reward" else "message" if kind in MESSAGES else "","selection":"itemIds" if kind=="wf_act_stop_counter" else ""}
static func from_form(kind: String,request: Dictionary,items: Array,max_selection:=10,_max_message:=100,max_delay:=20) -> Dictionary:
	if kind not in KINDS:return {"error":"wired_settings_authority_pending"}
	var value: Dictionary = definitions()[kind].defaults.duplicate(true);var ints: Variant = request.get("intParams",[]);var text: Variant = request.get("stringParam","");var delay: Variant = request.get("delay",0)
	if not ints is Array or not text is String or not Common.integer(delay) or int(delay)>max_delay or str(text).to_utf8_buffer().has(0):return {"error":"invalid_wired_settings"}
	for integer in ints:
		if not Common.integer(integer):return {"error":"invalid_wired_settings"}
	value.delay = int(delay)
	if kind in SCORES:
		if ints.size()<(3 if kind=="wf_act_give_score_tm" else 2) or int(ints[0])<1 or int(ints[0])>100 or int(ints[1])<1 or int(ints[1])>10:return {"error":"invalid_wired_settings"}
		value.score = int(ints[0]);value.count = int(ints[1])
		if kind=="wf_act_give_score_tm":
			if int(ints[2])<1 or int(ints[2])>4:return {"error":"invalid_wired_settings"}
			value.team = TEAMS[int(ints[2])]
	elif kind in MESSAGES:value.message = str(text) if Text.java_length(str(text))<=100 else "0" if kind=="wf_act_give_score_pp" else ""
	elif kind=="wf_act_stop_counter":
		var ids: Variant = request.get("furniIds",[])
		if not ids is Array or ids.size()>max_selection:return {"error":"invalid_wired_selection"}
		for id in ids:
			if not Common.integer(id) or not items.any(func(item):return int(item.id)==int(id)):return {"error":"wired_selection_not_in_room"}
			# Original save ignores all non-timer furniture instead of selecting it.
			if items.any(func(item):return int(item.id)==int(id) and str(item.get("interaction_type",""))=="game_timer"):value.itemIds.append(int(id))
	elif kind=="wf_act_give_reward":
		if ints.size()<4:return {"error":"invalid_wired_settings"}
		value.reward_time = int(ints[0]);value.unique_rewards = int(ints[1])==1;value.limit = int(ints[2]);value.limit_interval = int(ints[3]);value.given = 0
		for line in Common.split_java(str(text),";"):
			var parts := Common.split_java(line,",")
			if parts.size()!=3 or parts[1].contains(":") or parts[1].contains(";") or not preload("res://room_furniture.gd").java_integer(parts[2]):return {"error":"invalid_wired_reward"}
			# The installed source initializes i=1 and never increments it.
			value.rewards.append({"id":1,"badge":parts[0].nocasecmp_to("0")==0,"data":parts[1],"probability":int(parts[2])})
	var validated := validate(kind,value,items)
	if validated.has("error"):return validated
	return {"configuration":validated,"stored":str(encode(kind,validated).stored)}
