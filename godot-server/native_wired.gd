extends RefCounted
## Native Wired configuration authority. Runtime adapters register separately;
## public furniture payloads never contain wired_data or private selections.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Settings = preload("res://wired_settings.gd")
var rooms;var moderation;var database;var social;var receipts
var codec := Settings.new()
var enabled := false
var configuration_committed: Callable
var runtime_host

func _init(authority, active := false):
	moderation = authority;rooms = authority.rooms;database = authority.database;social = authority.social;enabled = active;receipts = Receipts.new(database)
	runtime_host = preload("res://wired_runtime.gd").new(self)
	configuration_committed = runtime_host.configure

func current(uid: int, peer: int, room_id: int, generation: int) -> bool:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	return social.peer(uid) == peer and int(member.get("peer",-1)) == peer and int(member.get("room",0)) == room_id and int(member.get("generation",-1)) == generation and rooms.runtime.rooms.has(room_id)

func decorate(item: Dictionary) -> Dictionary:
	var value: Dictionary = preload("res://wired_physics.gd").decorate(item,enabled)
	var id := int(item.get("room_id",0))
	if runtime_host.active(id) and runtime_host.stacks.rooms[id].nodes.has(int(item.id)):value.extra_data = str(runtime_host.stacks.rooms[id].nodes[int(item.id)].state)
	return value

func access(uid: int, room_id: int) -> Dictionary:
	var user: Dictionary = await moderation.account(uid,true,false)
	if user.has("error"):return user
	var found: Dictionary = await database.query("SELECT owner_id,guild_id,users FROM rooms WHERE id=%d FOR UPDATE" % room_id)
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"error":"room_not_found"}
	var room: Dictionary = found.rows[0]
	if int(room.users) > 0:return {"error":"room_owned_by_legacy_service"}
	var permission: Dictionary = await database.query("SELECT acc_anyroomowner,acc_superwired FROM permissions WHERE id=%d FOR SHARE" % int(user.rank))
	var rights: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1 FOR SHARE" % [room_id,uid])
	if permission.has("error") or rights.has("error"):return {"error":"database_unavailable"}
	if not await rooms.owns(room_id):return {"error":"room_authority_not_migrated"}
	var allowed: bool = int(room.owner_id) == uid or not permission.rows.is_empty() and str(permission.rows[0].acc_anyroomowner) == "1" or not rights.rows.is_empty()
	if not allowed and int(room.guild_id) > 0 and rooms.groups != null and rooms.groups.enabled:
		var shared: Dictionary = await rooms.groups.rights(int(room.guild_id),uid)
		if shared.has("error"):return shared
		allowed = bool(shared.allowed)
	return {"ownerId":int(room.owner_id),"superWired":not permission.rows.is_empty() and str(permission.rows[0].acc_superwired) == "1"} if allowed else {"error":"room_rights_required"}

func execute(uid: int, peer: int, method: String, params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_wired_not_enabled"}
	if method not in ["wired.read","wired.save"]:return {"error":"wired_method_not_supported"}
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	var room_id := int(member.get("room",0));var generation := int(member.get("generation",-1))
	if not current(uid,peer,room_id,generation):return {"error":"room_session_required"}
	if not Settings.integer(params.get("itemId")) or int(params.itemId) <= 0:return {"error":"invalid_furniture"}
	var saving := method == "wired.save";var key: String = str(params.get("request",""))
	if saving:
		if not Receipts.valid(params.get("request")):return {"error":"invalid_operation_request"}
		var version: Variant = params.get("version")
		if not version is String or version.length() != 64 or version.to_lower() != version or not version.is_valid_hex_number(false):return {"error":"wired_version_required"}
	var room: Dictionary = rooms.runtime.rooms[room_id]
	if room.get("mutating",false):return {"error":"room_operation_busy"}
	room.mutating = true
	var result := await transact(uid,peer,method,params,room_id,generation,room,key)
	room.mutating = false
	if result.get("error") == "database_commit_uncertain":rooms.invalidate(room_id)
	return result

func abort(error := "database_unavailable") -> Dictionary:
	await database.rollback();return {"error":error}

func transact(uid: int, peer: int, method: String, params: Dictionary, room_id: int, generation: int, room: Dictionary, key: String) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var rights := await access(uid,room_id)
	if rights.has("error"):return await abort(str(rights.error))
	var found: Dictionary = await database.query("SELECT i.id,i.wired_data,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i" % [int(params.itemId),room_id])
	if found.has("error"):return await abort()
	if found.rows.is_empty():return await abort("furniture_not_found")
	var item: Dictionary = found.rows[0];var kind := str(item.interaction_type)
	if method=="wired.save" and kind in ["wf_act_remove_furni_inventory","wf_act_give_reward"] and not rights.superWired:return await abort("wired_super_permission_required")
	if not codec.definitions.has(kind):return await abort("wired_settings_authority_pending")
	var metadata: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('hotel.wired.furni.selection.count','hotel.wired.max_delay','hotel.wired.message.max_length')")
	var physical: Dictionary = await database.query("SELECT i.id,i.x,i.y,i.z,i.rot,i.extra_data,b.interaction_type FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % room_id)
	if metadata.has("error") or physical.has("error"):return await abort()
	if physical.rows.size() > 5000:return await abort("room_streaming_pending")
	var limit := 5;var delay := 20;var message := 100
	for setting in metadata.rows:
		if setting.key == "hotel.wired.furni.selection.count":limit = int(setting.value)
		if setting.key == "hotel.wired.max_delay":delay = int(setting.value)
		if setting.key == "hotel.wired.message.max_length":message = int(setting.value)
	var live := Settings.room_index(room.payload.get("furniture",[]))
	# Ephemeral state (e.g. a pressed plate) belongs to the physical runtime,
	# while membership/geometry is checked against locked original SQL rows.
	for physical_item in physical.rows:
		var cached: Dictionary = live.get(int(physical_item.id),{})
		if not cached.is_empty() and int(cached.x) == int(physical_item.x) and int(cached.y) == int(physical_item.y) and int(cached.rot) == int(physical_item.rot):physical_item.extra_data = str(cached.extra_data)
		if runtime_host.active(room_id) and runtime_host.stacks.rooms[room_id].nodes.has(int(physical_item.id)):physical_item.extra_data = str(runtime_host.stacks.rooms[room_id].nodes[int(physical_item.id)].state)
	if not current(uid,peer,room_id,generation):return await abort("room_session_required")
	var stored := str(item.get("wired_data",""))
	if method == "wired.read":
		var configuration: Dictionary = runtime_host.configuration(room_id,int(item.id))
		if configuration.is_empty():configuration = codec.decode(kind,stored,physical.rows)
		if configuration.has("error"):return await abort(str(configuration.error))
		if configuration.has("itemIds"):configuration.itemIds = configuration.itemIds.filter(func(id):return physical.rows.any(func(row):return int(row.id) == int(id)))
		if configuration.has("settings"):configuration.settings = configuration.settings.filter(func(snapshot):return physical.rows.any(func(row):return int(row.id) == int(snapshot.item_id)))
		await database.rollback()
		return {"backend":"godot","itemId":int(item.id),"roomId":room_id,"interaction":kind,"kind":str(codec.definitions[kind].kind),"version":stored.sha256_text(),"form":codec.form(kind,configuration),"maximumSelection":limit,"maximumDelay":delay,"maximumMessage":message}
	# Canonical fields also prevent forged snapshots/actor context from changing
	# receipt identity or influencing a later replay.
	var parameters: Variant = params.get("intParams",[]);var selection: Variant = params.get("furniIds",[]);var text: Variant = params.get("stringParam","");var requested_delay: Variant = params.get("delay",0)
	if not parameters is Array or not selection is Array or not text is String or not parameters.all(Settings.integer) or not selection.all(Settings.integer) or not Settings.integer(requested_delay):return await abort("wired_settings_invalid_request")
	var identity := {"roomId":room_id,"itemId":int(item.id),"version":str(params.version),"intParams":parameters.map(func(value):return int(value)),"stringParam":str(text),"furniIds":selection.map(func(value):return int(value)),"delay":int(requested_delay)}
	var previous: Dictionary = await receipts.lookup(uid,key,"wired.save",identity)
	if previous.has("error"):return await abort(str(previous.error))
	if previous.has("receipt"):await database.rollback();return previous.receipt
	if stored.sha256_text() != str(params.version):return await abort("wired_configuration_changed")
	var request := params
	var exact_filter := kind in ["wf_act_make_fast_walk","wf_act_give_score_pp","wf_act_reset_highscores"]
	if kind in preload("res://wired_effects.gd").KINDS+["wf_act_rotate_user","wf_act_move_furni_xyz","wf_act_give_enable","wf_act_make_dance","wf_act_show_message_room","wf_act_make_pet","wf_act_give_experience"] or exact_filter:
		request = params.duplicate(true)
		if not rights.superWired or exact_filter:
			var words: Dictionary = await database.query("SELECT `key`,replacement FROM wordfilter ORDER BY `key`")
			var normalization: Dictionary = await database.query("SELECT value FROM emulator_settings WHERE `key`='hotel.wordfilter.normalise'")
			if words.has("error") or normalization.has("error"):return await abort()
			var filter := preload("res://room_text.gd").new();filter.words = words.rows
			filter.normalise = not normalization.rows.is_empty() and str(normalization.rows[0].value) == "1"
			var filtered := filter.filter(str(text))
			var fallback := "0" if kind=="wf_act_give_score_pp" else ""
			request.stringParam = (fallback if preload("res://room_text.gd").java_length(filtered)>100 else filtered) if exact_filter else preload("res://room_text.gd").java_cut(filtered,maxi(0,message))
		else:message = maxi(message,preload("res://room_text.gd").java_length(str(text)))
	var prepared := codec.save(kind,request,physical.rows,limit,message,delay)
	if prepared.has("error"):return await abort(str(prepared.error))
	var written: Dictionary = await database.query("UPDATE items SET wired_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(str(prepared.stored)),int(item.id),room_id])
	if written.has("error"):return await abort()
	if kind=="wf_act_give_reward" and (await database.query("DELETE FROM wired_rewards_given WHERE wired_item=%d" % int(item.id))).has("error"):return await abort()
	var result := {"backend":"godot","itemId":int(item.id),"roomId":room_id,"interaction":kind,"version":str(prepared.stored).sha256_text(),"form":codec.form(kind,prepared.configuration)}
	if (await receipts.save(uid,key,"wired.save",identity,result)).has("error"):return await abort()
	if not current(uid,peer,room_id,generation):return await abort("room_session_required")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if not current(uid,peer,room_id,generation):rooms.invalidate(room_id);return {"error":"wired_session_changed_after_commit"}
	if configuration_committed.is_valid():configuration_committed.call(room_id,int(item.id),prepared.configuration)
	return result
