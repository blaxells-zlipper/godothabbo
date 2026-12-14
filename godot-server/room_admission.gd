extends RefCounted
## Ephemeral original doorbell queue. Only a present rights holder can accept
## its exact current request; acceptance never bypasses bans, ownership or leases.
const Mysql = preload("res://mysql.gd")
const Rules = preload("res://room_catalog.gd")
var moderation;var rooms;var database;var social
var enabled := false
var waiting := {}
func _init(authority,active := false):
	moderation = authority;rooms = authority.rooms;database = authority.database;social = authority.social;enabled = active
	rooms.runtime.event.connect(func(_peers,topic,payload):
		if topic == "rooms.joined":cancel(int(payload.get("unit",{}).get("id",0))))
func peer_closed(uid: int,peer: int):
	if int(waiting.get(uid,{}).get("peer",0)) == peer:cancel(uid)
func cancel(uid: int):waiting.erase(uid)
func rights(uid: int,id: int) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != social.peer(uid) or int(member.get("room",0)) != id:return {"allowed":false}
	var found: Dictionary = await database.query("SELECT r.owner_id,r.guild_id,p.acc_anyroomowner,p.acc_placefurni,EXISTS(SELECT 1 FROM room_rights x WHERE x.room_id=r.id AND x.user_id=u.id) AS individual_rights FROM rooms r JOIN users u ON u.id=%d JOIN permissions p ON p.id=u.rank WHERE r.id=%d" % [uid,id])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.is_empty():return {"allowed":false}
	var row: Dictionary = found.rows[0];var allowed := int(row.owner_id) == uid or str(row.acc_anyroomowner) == "1" or str(row.acc_placefurni) == "1" or int(row.individual_rights) == 1
	if not allowed and int(row.guild_id) > 0 and rooms.groups != null and rooms.groups.enabled:
		var shared: Dictionary = await rooms.groups.rights(int(row.guild_id),uid)
		if shared.has("error"):return shared
		allowed = bool(shared.get("allowed",false))
	return {"allowed":allowed}
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_room_admission_not_enabled"}
	if social.peer(uid) != peer:return {"error":"native_admission_session_required"}
	if method == "admission.cancel":cancel(uid);return {"backend":"godot","cancelled":true}
	if method == "admission.ring":return await ring(uid,peer,params)
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("peer",0)) != peer:return {"error":"room_session_required"}
	var id := int(member.room);var allowed := await rights(uid,id)
	if allowed.has("error"):return allowed
	if not allowed.allowed:return {"error":"room_rights_required"}
	if method == "admission.queue":
		var requests: Array = []
		for request in waiting.values():
			if int(request.roomId) == id and social.peer(int(request.userId)) == int(request.peer):requests.append({"userId":int(request.userId),"username":str(request.username),"request":str(request.key)})
		return {"backend":"godot","roomId":id,"requests":requests}
	if method != "admission.decide":return {"error":"unknown_admission_method"}
	if not Rules.integer(params.get("userId")) or not params.get("accept") is bool or not params.get("request") is String:return {"error":"invalid_doorbell_decision"}
	var target := int(params.userId);var request: Dictionary = waiting.get(target,{})
	if request.is_empty() or int(request.roomId) != id or str(request.key) != str(params.request) or social.peer(target) != int(request.peer):return {"error":"doorbell_request_expired"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var ids: Array = [uid,target];ids.sort()
	for person in ids:
		var account: Dictionary = await moderation.account(int(person),true)
		if account.has("error"):return await moderation.abort(str(account.error))
	allowed = await rights(uid,id)
	if allowed.has("error"):return await moderation.abort()
	if not allowed.allowed:return await moderation.abort("room_rights_required")
	if not await moderation.audit(uid,target,0,"admission.accept" if params.accept else "admission.deny",str(id)):return await moderation.abort()
	if social.peer(uid) != peer or int(rooms.runtime.membership.get(uid,{}).get("room",0)) != id or social.peer(target) != int(request.peer) or not is_same(waiting.get(target),request):return await moderation.abort("doorbell_request_expired")
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if params.accept:
		var entered: Dictionary = await rooms.open(target,int(request.peer),id,"",null,true)
		if entered.has("error"):return entered
		waiting.erase(target)
		if social.peer(target) == int(request.peer):social.event.emit([int(request.peer)],"admission.accepted",{"room":entered})
	else:
		waiting.erase(target)
		if social.peer(target) == int(request.peer):social.event.emit([int(request.peer)],"admission.denied",{"roomId":id})
	return {"backend":"godot","accepted":bool(params.accept),"userId":target,"roomId":id}
func ring(uid: int,peer: int,params: Dictionary) -> Dictionary:
	if not Rules.integer(params.get("roomId")) or int(params.roomId) <= 0:return {"error":"invalid_room"}
	var id := int(params.roomId)
	if not await rooms.owns(id):return {"error":"room_authority_not_migrated"}
	var account: Dictionary = await moderation.account(uid)
	if account.has("error"):return account
	var admission: Dictionary = await rooms.admit(uid,id,"",database)
	if admission.get("error","") != "room_admission_pending":return admission if admission.has("error") else {"error":"doorbell_not_required"}
	var definition: Dictionary = await database.query("SELECT state FROM rooms WHERE id=%d" % id)
	if definition.has("error"):return {"error":"database_unavailable"}
	if definition.rows.is_empty() or str(definition.rows[0].state) != "locked":return {"error":"doorbell_unavailable"}
	var recipients: Array = []
	for actor in rooms.runtime.rooms.get(id,{}).get("actors",{}).values():
		var allowed := await rights(int(actor.id),id)
		if allowed.has("error"):return allowed
		if allowed.allowed and social.peer(int(actor.id)) == int(actor.peer):recipients.append(int(actor.peer))
	if recipients.is_empty():return {"error":"doorbell_no_rights_holder"}
	if social.peer(uid) != peer:return {"error":"native_admission_session_required"}
	var previous: Dictionary = waiting.get(uid,{})
	if int(previous.get("peer",0)) == peer and int(previous.get("roomId",0)) == id:return {"backend":"godot","waiting":true,"roomId":id,"request":str(previous.key)}
	var request := {"userId":uid,"peer":peer,"username":str(account.username),"roomId":id,"key":Crypto.new().generate_random_bytes(16).hex_encode()}
	waiting[uid] = request
	social.event.emit(recipients,"admission.requested",{"roomId":id,"userId":uid,"username":str(account.username),"request":str(request.key)})
	return {"backend":"godot","waiting":true,"roomId":id,"request":str(request.key)}
