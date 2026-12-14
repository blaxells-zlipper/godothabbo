extends RefCounted
## Opt-in ordinary-room generic bots. World inhabitants retain their indexed
## continental authority; these mutations never take over a world NPC.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://bot_rules.gd")
const Geometry = preload("res://room_geometry.gd")
const Text = preload("res://room_text.gd")
const Inhabitants = preload("res://room_actor_identity.gd")
const BotText = preload("res://bot_text.gd")
const Numeric = preload("res://pet_rules.gd")
const VISITOR = preload("res://room_visitor_bots.gd")
const TYPES := ["generic","bartender","visitor_log"]
var html_text := BotText.new()
var butlers
var visitors
var companions
var authority
var database
var enabled := false
var clock_seconds: Callable = func():return int(Time.get_unix_time_from_system())
var walk_random := RandomNumberGenerator.new()
var choose_tile: Callable
var variables := {"key_owner":"%owner%","key_item_count":"%item_count%","key_name":"%name%","key_roomname":"%roomname%","key_user_count":"%user_count%"}
func _init(service):
	companions = service; authority = service.authority; database = service.database
	butlers = preload("res://room_butlers.gd").new(self)
	visitors = VISITOR.new(self)
	walk_random.randomize(); choose_tile = func(count):return walk_random.randi_range(0,count-1)
	authority.runtime.bot_cycle.connect(cycle)
func available(room: Dictionary) -> bool:
	return enabled and not room.is_empty()
func storage() -> Dictionary:
	var selected: Dictionary = await database.query("SELECT TABLE_NAME AS name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('bots','users','rooms')")
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.size() != 3 or selected.rows.any(func(row):return str(row.engine).to_lower() != "innodb"): return {"error":"bot_transaction_storage_required"}
	return {}
static func inventory_view(row: Dictionary, placeable: bool) -> Dictionary:
	return {"id":int(row.id),"name":str(row.name),"owner_id":int(row.user_id),"owner_name":str(row.get("owner_name","")),"figure":str(row.figure),"gender":str(row.gender),"motto":str(row.motto),"placeable":placeable and str(row.type) in TYPES}
func actor(row: Dictionary, map) -> Dictionary:
	var at := Vector2i(int(row.x),int(row.y))
	if not map.tiles.has(at): at = map.door
	var value := {"id":Inhabitants.key(int(row.id),false),"unit_type":3,"name":str(row.name),"figure":str(row.figure),"gender":str(row.gender),"motto":str(row.motto),"at":at,"z":float(row.z),"direction":posmod(int(row.rot),8),"head_direction":posmod(int(row.rot),8),"route":[],"goal":at,"posture":"stand","moving":false,"can_walk":true,"dance":int(row.dance),"bot_managed":true,"bot_state":Rules.initial(row,int(clock_seconds.call())),"view":{"entityId":int(row.id),"owner_id":int(row.user_id),"owner_name":str(row.get("owner_name","")),"effect":int(row.effect),"botManaged":true,"bubble":int(row.bubble_id)}}
	value.bot_type = str(row.get("type","generic"))
	return value
func prepare(id: int, map) -> Dictionary:
	if enabled:
		var texts: Dictionary = await database.query("SELECT `key`,value FROM emulator_texts WHERE `key` IN ('wired.variable.owner','wired.variable.item_count','wired.variable.name','wired.variable.roomname','wired.variable.user_count')")
		if texts.has("error"): return {"error":"database_unavailable"}
		variables = {"key_owner":"%owner%","key_item_count":"%item_count%","key_name":"%name%","key_roomname":"%roomname%","key_user_count":"%user_count%"}
		for text in texts.rows: variables["key_"+str(text.key).trim_prefix("wired.variable.")] = str(text.value)
	var selected: Dictionary = await database.query("SELECT b.*,u.username AS owner_name FROM bots b JOIN users u ON u.id=b.user_id WHERE b.room_id=%d ORDER BY b.id LIMIT 501" % id)
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"actors":{}}
	if not enabled: return {"error":"room_bot_authority_pending"}
	var ready := await storage()
	if ready.has("error"): return ready
	if selected.rows.size() > 500: return {"error":"room_bot_limit"}
	var values := {}
	for row in selected.rows:
		var behavior := await configure_type(str(row.type))
		if behavior.has("error"):return behavior
		var value := actor(row,map); values[int(value.id)] = value
	return {"actors":values}
func configure_type(kind: String) -> Dictionary:
	if kind not in TYPES:return {"error":"bot_type_authority_pending"}
	if kind=="bartender":return await butlers.configure()
	if kind==VISITOR.TYPE:return await visitors.configure()
	return {}
func current(uid: int, peer: int, member: Dictionary, room: Dictionary) -> bool:
	return companions.transfers.valid(uid,peer,member,room)
func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not authority.valid_id(params.get("botId")): return {"error":"invalid_bot"}
	var member: Dictionary = authority.runtime.membership.get(uid,{}).duplicate()
	var room: Dictionary = authority.runtime.rooms.get(int(member.get("room",0)),{})
	if not current(uid,peer,member,room): return {"error":"room_session_required"}
	if not available(room): return {"error":"room_bot_authority_pending"}
	if method not in ["rooms.bots.place","rooms.bots.pickup","rooms.bots.info","rooms.bots.settings","rooms.bots.save"]: return {"error":"unknown_bot_method"}
	if room.get("mutating",false): return {"error":"room_mutation_busy"}
	if method == "rooms.bots.place":
		for field in ["x","y"]:
			if not authority.catalog.integer(params.get(field)) or int(params[field]) < 0 or int(params[field]) > 32767: return {"error":"invalid_bot_tile"}
	var ready := await storage()
	if ready.has("error"): return ready
	room.mutating = true
	if (await database.begin()).has("error"): room.mutating = false; return {"error":"database_unavailable"}
	var result := await mutate(uid,room,method,params)
	if result.has("error") or not current(uid,peer,member,room):
		await database.rollback(); room.mutating = false
		return result if result.has("error") else {"error":"room_session_required"}
	var committed: Dictionary = await database.commit(); room.mutating = false
	if committed.has("error"):
		if method not in ["rooms.bots.info","rooms.bots.settings"]: authority.invalidate(int(room.id))
		return {"error":"database_commit_uncertain"}
	if not current(uid,peer,member,room):
		if method not in ["rooms.bots.info","rooms.bots.settings"]: authority.invalidate(int(room.id))
		return {"error":"room_session_required"}
	var row: Dictionary = result.row; var unit := Inhabitants.key(int(row.id),false)
	if method == "rooms.bots.place":
		var value := actor(row,room.geometry); room.inhabitants[unit] = value
		authority.runtime.emit_room(int(room.id),"rooms.joined",{"unit":authority.runtime.actor_view(value)})
		var greetings := ["Yo!","Hello I'm a real party animal!","Hello!"]
		say(room,value,greetings[int(companions.simulation.choose.call(greetings.size()))])
	elif method == "rooms.bots.pickup":
		room.inhabitants.erase(unit); authority.runtime.emit_room(int(room.id),"rooms.left",{"userId":unit})
	elif method == "rooms.bots.save":
		var previous: Dictionary = room.inhabitants[unit]
		previous.name = str(row.name); previous.motto = str(row.motto); previous.figure = str(row.figure); previous.gender = str(row.gender); previous.dance = int(row.dance); previous.view.effect = int(row.effect)
		var state: Dictionary = previous.bot_state
		state.can_walk = str(row.freeroam) == "1"
		if int(params.get("setting",0)) == 2:
			var fresh := Rules.initial(row,int(clock_seconds.call()))
			for key in ["chat_auto","chat_random","chat_delay"]: state[key] = fresh[key]
			state.lines = row.get("_chat_lines",fresh.lines)
			if row.get("_chat_reset_delay",true): state.chat_timeout = fresh.chat_timeout
		authority.runtime.emit_room(int(room.id),"rooms.bot_updated",{"unit":authority.runtime.actor_view(previous)})
	authority.runtime.refresh_occupancy(room)
	var view := inventory_view(row,available(room)); view.can_edit = result.get("can_edit",false); view.can_pickup = result.get("can_pickup",false)
	if method in ["rooms.bots.place","rooms.bots.pickup"]: authority.runtime.emit_to(int(room.id),peer,"rooms.bot_inventory",{"bot":view,"removed":method == "rooms.bots.place"})
	if row.has("_mute_remaining"): authority.runtime.emit_to(int(room.id),peer,"rooms.account_muted",{"userId":uid,"seconds":int(row._mute_remaining)})
	var response := {"backend":"godot","bot":view,"roomId":int(room.id)}
	if method in ["rooms.bots.settings","rooms.bots.save"]:
		response.settings = {"chat":str(row.chat_lines),"auto":str(row.chat_auto) == "1","random":str(row.chat_random) == "1","delay":int(row.chat_delay),"walk":str(row.freeroam) == "1","dance":int(row.dance)}
	return response
func mutate(uid: int, cached: Dictionary, method: String, params: Dictionary) -> Dictionary:
	var user: Dictionary = await account(uid)
	if user.has("error"): return user
	if not await authority.owns(int(cached.id)): return {"error":"room_authority_not_migrated"}
	var selected: Dictionary = await database.query("SELECT owner_id,users FROM rooms WHERE id=%d FOR UPDATE" % int(cached.id))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or int(selected.rows[0].users) > 0: return {"error":"room_owned_by_legacy_service"}
	var room: Dictionary = selected.rows[0]
	var permissions: Dictionary = await database.query("SELECT acc_anyroomowner,acc_placefurni,acc_unlimited_bots,acc_chat_no_filter FROM permissions WHERE id=%d" % int(user.rank))
	if permissions.has("error"): return {"error":"database_unavailable"}
	var rights: Dictionary = permissions.rows[0] if not permissions.rows.is_empty() else {}
	var admin: bool = str(rights.get("acc_anyroomowner","0")) == "1"
	var can_edit: bool = int(room.owner_id) == uid or admin
	selected = await database.query("SELECT * FROM bots WHERE id=%d FOR UPDATE" % int(params.botId))
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"bot_not_found"}
	var row: Dictionary = selected.rows[0]
	var behavior := await configure_type(str(row.type))
	if behavior.has("error"):return behavior
	if int(row.user_id) == uid: row.owner_name = str(user.username)
	else:
		var owner := await account(int(row.user_id))
		if owner.has("error"): return owner
		row.owner_name = str(owner.username)
	var unit := Inhabitants.key(int(row.id),false)
	var live: Dictionary = cached.inhabitants.get(unit,{})
	var placing := method == "rooms.bots.place"
	if placing:
		if int(row.user_id) != uid or int(row.room_id) != 0: return {"error":"inventory_bot_required"}
		for loaded in authority.runtime.rooms.values():
			if loaded.inhabitants.has(unit): return {"error":"bot_already_present"}
	else:
		if int(row.room_id) != int(cached.id) or live.is_empty() or not live.get("bot_managed",false): return {"error":"bot_not_in_room"}
	var can_pickup: bool = int(row.user_id) == uid or admin
	if method in ["rooms.bots.info","rooms.bots.settings"]:
		if method == "rooms.bots.settings" and not can_edit: return {"error":"bot_room_permission_required"}
		return {"row":row,"can_edit":can_edit,"can_pickup":can_pickup}
	if placing:
		var at := Vector2i(int(params.x),int(params.y)); var people := false; var other_bots := false; var count := 0
		for person in cached.actors.values():
			if person.at == at: people = true
		for actor_value in cached.inhabitants.values():
			if int(actor_value.get("unit_type",0)) in [3,4]:
				count += 1
				if actor_value.at == at: other_bots = true
		var admission := Rules.placement(user,room,rights,count,people,other_bots,cached.geometry.tiles.get(at,{}))
		if admission.has("error"): return admission
		row.room_id = int(cached.id); row.x = at.x; row.y = at.y; row.z = float(cached.geometry.tiles[at].stack); row.rot = 4; row.owner_name = str(user.username)
	elif method == "rooms.bots.pickup":
		if not can_pickup: return {"error":"bot_owner_required"}
		selected = await database.query("SELECT COUNT(*) AS n FROM bots WHERE user_id=%d AND room_id=0" % uid)
		if selected.has("error"): return {"error":"database_unavailable"}
		if int(selected.rows[0].n) >= 25 and str(rights.get("acc_unlimited_bots","0")) != "1": return {"error":"bot_inventory_full"}
		row.user_id = uid; row.owner_name = str(user.username); row.room_id = 0; row.dance = 0
	elif method == "rooms.bots.save":
		if not can_edit: return {"error":"bot_room_permission_required"}
		var changed := await settings(row,live,user,rights,params)
		if changed.has("error"): return changed
	var saved: Dictionary = await database.query("UPDATE bots SET user_id=%d,room_id=%d,x=%d,y=%d,z=%.17f,rot=%d,name=%s,motto=%s,figure=%s,gender=%s,freeroam=%s,dance=%d,effect=%d,chat_lines=%s,chat_auto=%s,chat_random=%s,chat_delay=%d WHERE id=%d" % [int(row.user_id),int(row.room_id),int(row.x),int(row.y),float(row.z),int(row.rot),Mysql.sql_text(str(row.name)),Mysql.sql_text(str(row.motto)),Mysql.sql_text(str(row.figure)),Mysql.sql_text(str(row.gender)),Mysql.sql_text(str(row.freeroam)),int(row.dance),int(row.effect),Mysql.sql_text(str(row.chat_lines)),Mysql.sql_text(str(row.chat_auto)),Mysql.sql_text(str(row.chat_random)),int(row.chat_delay),int(row.id)])
	if saved.has("error"): return {"error":"database_unavailable"}
	return {"row":row,"can_edit":can_edit,"can_pickup":int(row.user_id) == uid or admin}
func account(uid: int) -> Dictionary:
	# Lock only the account, not a joined shared permissions/rank row.
	var selected: Dictionary = await database.query("SELECT id,username,`rank`,online,disabled FROM users WHERE id=%d FOR UPDATE" % uid)
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty() or str(selected.rows[0].disabled) != "0": return {"error":"account_unavailable"}
	if str(selected.rows[0].online) != "0": return {"error":"account_owned_by_legacy_service"}
	return selected.rows[0]
func settings(row: Dictionary, live: Dictionary, user: Dictionary, rights: Dictionary, params: Dictionary) -> Dictionary:
	if not authority.catalog.integer(params.get("setting")): return {"error":"invalid_bot_setting"}
	var kind := int(params.setting)
	match kind:
		1:
			var appearance: Dictionary = await database.query("SELECT look,gender FROM users WHERE id=%d" % int(user.id))
			if appearance.has("error") or appearance.rows.is_empty(): return {"error":"database_unavailable"}
			row.figure = str(appearance.rows[0].look); row.gender = str(appearance.rows[0].gender)
			row.effect = int(authority.runtime.rooms[int(row.room_id)].actors[int(user.id)].get("view",{}).get("effect",0))
		3: row.freeroam = "0" if live.bot_state.can_walk else "1"
		4: row.dance = posmod(int(live.get("dance",0))+1,5)
		5:
			if not params.get("value") is String: return {"error":"invalid_bot_name"}
			var loaded := await filter_rules()
			if loaded.has("error"): return loaded
			var accepted := Rules.name(str(params.value),loaded.filter)
			if accepted.has("error"): return accepted
			row.name = accepted.value
		9:
			if not params.get("value") is String: return {"error":"invalid_bot_motto"}
			var limit: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='motto.max_length' LIMIT 1")
			if limit.has("error"): return {"error":"database_unavailable"}
			var maximum := 38 if limit.rows.is_empty() else int(limit.rows[0].value)
			if Text.java_length(str(params.value)) > maximum: return {"error":"invalid_bot_motto"}
			row.motto = str(params.value)
		2:
			if not params.get("value") is String or Text.java_length(str(params.value)) > 5112: return {"error":"invalid_bot_chat"}
			var accepted := await chat_settings(str(params.value),rights)
			if accepted.has("error"): return accepted
			row._chat_lines = accepted.lines; row._chat_reset_delay = not accepted.get("clear",false)
			row.chat_lines = ""
			for line in accepted.lines: row.chat_lines += str(line)+"\r"
			if not accepted.get("clear",false):
				row.chat_auto = "1" if accepted.auto else "0"; row.chat_random = "1" if accepted.random else "0"; row.chat_delay = int(accepted.delay)
			if not accepted.get("mutes",[]).is_empty() and str(rights.get("acc_no_mute","0")) != "1":
				# Installed Habbo.mute asks for literal acc_no_mute, whereas this
				# hotel's base column is acc_nomute. Do not silently alias the two.
				var saved_mute := await mute(int(user.id),accepted.mutes)
				if saved_mute.has("error"): return saved_mute
				row._mute_remaining = int(saved_mute.seconds)
		_: return {"error":"invalid_bot_setting"}
	return {}
func filter_rules() -> Dictionary:
	# WordFilter.filter(String, Habbo) uses loaded words independently of the
	# room-chat enable switch. That overload also contains a literal '(?i)'.
	var config: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.wordfilter.normalise' LIMIT 1")
	var words: Dictionary = await database.query("SELECT w.key,w.replacement,w.mute AS mute_time FROM wordfilter w ORDER BY w.key")
	if config.has("error") or words.has("error"): return {"error":"database_unavailable"}
	var filter := Text.new(); filter.normalise = not config.rows.is_empty() and str(config.rows[0].value) == "1"; filter.words = words.rows
	return {"filter":filter}
func chat_settings(value: String, rights: Dictionary) -> Dictionary:
	var parts := Rules.split_java(value,";#;")
	if parts.size() < 3: return {"error":"invalid_bot_chat"}
	var loaded := await filter_rules()
	if loaded.has("error"): return loaded
	var filter = loaded.filter; var lines: Array = []; var length := 0; var mutes: Array = []
	for index in maxi(0,parts.size()-3):
		if length > 120: break
		for line in Rules.split_java(str(parts[index]),"\r"):
			var parsed := html_text.stable(str(line))
			if parsed.has("error"): return parsed
			if parsed.get("clear",false): return {"clear":true,"lines":[],"mutes":mutes}
			var result: String = filter.filter(str(parsed.value))
			if result.is_empty(): continue
			if str(rights.get("acc_chat_no_filter","0")) != "1":
				var normalized: String = filter.normalized(result) if filter.normalise else result
				for word in filter.words:
					if normalized.to_lower().contains(str(word.key).to_lower()) and int(word.mute_time) > 0: mutes.append(int(word.mute_time))
				result = filter.filter(result)
			result = Text.java_cut(result,mini(120-length,Text.java_length(result)))
			lines.append(result); length += Text.java_length(result)
	var raw_speed := str(parts[-2]); var pattern := RegEx.new(); pattern.compile("^[+-]?[0-9]+$")
	var speed := 7
	if pattern.search(raw_speed) != null and raw_speed.is_valid_int() and int(raw_speed) >= -2147483648 and int(raw_speed) <= 2147483647: speed = maxi(7,int(raw_speed))
	return {"lines":lines,"auto":str(parts[-3]).to_lower() == "true","random":str(parts[-1]).to_lower() == "true","delay":Rules.chat_delay(speed),"mutes":mutes}
func mute(uid: int, durations: Array) -> Dictionary:
	var engine: Dictionary = await database.query("SELECT ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='users_settings'")
	if engine.has("error"): return {"error":"database_unavailable"}
	if engine.rows.size() != 1 or str(engine.rows[0].engine).to_lower() != "innodb": return {"error":"bot_transaction_storage_required"}
	var selected: Dictionary = await database.query("SELECT mute_end_timestamp FROM users_settings WHERE user_id=%d FOR UPDATE" % uid)
	if selected.has("error"): return {"error":"database_unavailable"}
	if selected.rows.is_empty(): return {"error":"account_settings_required"}
	var stamp := Numeric.java_int(int(clock_seconds.call())); var end := int(selected.rows[0].mute_end_timestamp)
	for duration in durations:
		if maxi(0,Numeric.java_int(end-stamp)) == 0: end = stamp
		end = Numeric.java_int(end+int(duration))
	var saved: Dictionary = await database.query("UPDATE users_settings SET mute_end_timestamp=%d WHERE user_id=%d" % [end,uid])
	return {"error":"database_unavailable"} if saved.has("error") else {"seconds":maxi(0,Numeric.java_int(end-stamp))}
func cycle(room: Dictionary, actor_value: Dictionary, _now: float) -> void:
	if not available(room) or not actor_value.get("bot_managed",false): return
	visitors.tick(room,actor_value)
	var walking: bool = actor_value.at != actor_value.goal
	var allowed: bool = room.payload.get("allowBotsWalk",true)
	# Original Bot.cycle(false) suppresses new wandering goals while an
	# existing route and automatic speech continue to their normal completion.
	var values := variables.duplicate()
	values.merge({"owner":str(room.payload.get("ownerName","")),"item_count":str(room.payload.get("furniture",[]).size()),"name":str(actor_value.name),"roomname":str(room.payload.get("name","")),"user_count":str(room.actors.size())},true)
	var result := Rules.cycle(actor_value.bot_state,walking,allowed,int(clock_seconds.call()),values,companions.simulation.choose)
	actor_value.bot_state = result.state
	for effect in result.events:
		if effect.kind == "walk":
			var candidates: Array = []
			for x in range(maxi(0,actor_value.at.x-5),mini(room.geometry.width-1,actor_value.at.x+5)+1):
				for y in range(maxi(0,actor_value.at.y-5),mini(room.geometry.height-1,actor_value.at.y+5)+1):
					var tile: Dictionary = room.geometry.tiles.get(Vector2i(x,y),{})
					if not tile.is_empty() and int(tile.state) not in [Geometry.State.BLOCKED,Geometry.State.INVALID]: candidates.append(Vector2i(x,y))
			if not candidates.is_empty(): companions.simulation.set_goal(room,actor_value,candidates[int(choose_tile.call(candidates.size()))])
		elif effect.kind == "speech": say(room,actor_value,str(effect.message))
func say(room: Dictionary, actor_value: Dictionary, message: String) -> void:
	if authority.wired != null and authority.wired.enabled and authority.wired.runtime_host.active(int(room.id)) and authority.wired.runtime_host.companion_effects.intercept_speech(room,actor_value,message):return
	var recipients: Array = []
	for person in room.actors.values():
		if not person.get("ignore_bots",false): recipients.append(int(person.peer))
	room.revision += 1
	authority.runtime.event.emit(recipients,"rooms.bot_speech",{"roomId":int(room.id),"revision":int(room.revision),"userId":int(actor_value.id),"message":message,"bubble":int(actor_value.view.get("bubble",0))})
	if message in ["o/","_o/"]: authority.runtime.emit_room(int(room.id),"rooms.action",{"userId":int(actor_value.id),"action":1})
