extends RefCounted
## Native equivalent of PNGCamera's four original packet routes.
const Mysql = preload("res://mysql.gd")
const Receipts = preload("res://native_receipts.gd")
const Roots = preload("res://native_rewards.gd")
const Rules = preload("res://room_catalog.gd")
const MAX_BYTES := 256 * 1024
const MAX_CHUNK := 5100
const MAX_SIDE := 480
const URL_ROOT := "native-camera/"
signal event(recipients: Array,topic: String,payload: Dictionary)
var moderation
var rooms
var database
var wallet
var progression
var receipts
var rewards
var uploads := {}

func _init(authority,economy,progress):
	moderation = authority;rooms = authority.rooms;database = authority.database;wallet = economy;progression = progress
	receipts = Receipts.new(database);rewards = Roots.new(database)

func peer_closed(uid: int,peer: int) -> void:
	if int(uploads.get(uid,{}).get("peer",0))==peer:uploads.erase(uid)

static func valid_id(id: Variant) -> bool:
	if not id is String or id.length()!=32:return false
	for character in id:
		if character not in "0123456789abcdef":return false
	return true

static func url(id: String) -> String:return URL_ROOT+id+".png"
static func id_from_data(extra: String) -> String:
	if not extra.strip_edges().begins_with("{"):return ""
	var parsed := JSON.new()
	if parsed.parse(extra)!=OK:return ""
	var metadata: Variant = parsed.data
	if not metadata is Dictionary or not metadata.get("w") is String:return ""
	var source := str(metadata.w)
	if not source.begins_with(URL_ROOT) or not source.ends_with(".png"):return ""
	var id := source.trim_prefix(URL_ROOT).trim_suffix(".png")
	return id if valid_id(id) else ""

func live(uid: int,peer: int,room_id: int) -> bool:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	return int(member.get("peer",0))==peer and int(member.get("room",0))==room_id and moderation.social.peer(uid)==peer and rooms.runtime.rooms.get(room_id,{}).get("actors",{}).has(uid)

func original_settings() -> Dictionary:
	var found: Dictionary = await database.query("SELECT `key`,value FROM emulator_settings WHERE `key` IN ('camera.enabled','camera.price.credits','camera.price.points','camera.price.points.publish','camera.publish.delay','camera.item_id','camera.extradata')")
	if found.has("error"):return {"error":"database_unavailable"}
	var values := {}
	for row in found.rows:values[str(row.key)] = str(row.value)
	return {"enabled":str(values.get("camera.enabled","0")) in ["1","true"],"credits":maxi(0,int(values.get("camera.price.credits",0))),"points":maxi(0,int(values.get("camera.price.points",0))),"publishPoints":maxi(0,int(values.get("camera.price.points.publish",0))),"publishDelay":maxi(0,int(values.get("camera.publish.delay",0))),"base":int(values.get("camera.item_id",0)),"template":str(values.get("camera.extradata",""))}

func context(uid: int,peer: int,lock := false) -> Dictionary:
	var room_id := int(rooms.runtime.membership.get(uid,{}).get("room",0))
	if room_id<=0 or not live(uid,peer,room_id):return {"error":"camera_room_session_required"}
	var configured := await original_settings()
	if configured.has("error"):return configured
	if not configured.enabled:return {"error":"camera_disabled"}
	var result: Dictionary = await database.query("SELECT u.credits,p.acc_camera,r.owner_id,r.users FROM users u JOIN permissions p ON p.id=u.rank JOIN rooms r ON r.id=%d WHERE u.id=%d AND u.disabled='0' AND u.online='0'%s" % [room_id,uid," FOR UPDATE OF u,r" if lock else ""])
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.is_empty() or int(result.rows[0].users)!=0 or not live(uid,peer,room_id):return {"error":"camera_room_session_required"}
	if str(result.rows[0].acc_camera)!="1":return {"error":"camera_permission"}
	configured.roomId = room_id;configured.isOwner = int(result.rows[0].owner_id)==uid;configured.balance = int(result.rows[0].credits)
	return configured

func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if moderation.social.peer(uid)!=peer:return {"error":"camera_session_required"}
	match method:
		"camera.chunk":return append_chunk(uid,peer,params)
		"camera.finish":return await finish_upload(uid,peer,params)
		"camera.buy","camera.publish":return await purchase(uid,peer,method,params)
		"camera.gallery":return await gallery(uid,params)
		"camera.view":return await view_photo(uid,peer,params)
		"camera.thumbnail":return await read_thumbnail(uid,peer)
	var state := await context(uid,peer)
	if state.has("error"):return state
	match method:
		"camera.state":
			var current: Dictionary = await database.query("SELECT id FROM world_native_camera_images WHERE server_scope=%s AND user_id=%d AND room_id=%d ORDER BY created_at DESC,id DESC LIMIT 1" % [Mysql.sql_text(str(rooms.scope)),uid,int(state.roomId)])
			if current.has("error"):return {"error":"database_unavailable"}
			if not live(uid,peer,int(state.roomId)):return {"error":"camera_room_session_required"}
			return {"backend":"godot","roomId":state.roomId,"credits":state.credits,"points":state.points,"publishPoints":state.publishPoints,"thumbnailAllowed":state.isOwner,"pointsType":0,"latestCaptureId":"" if current.rows.is_empty() else str(current.rows[0].id)}
		"camera.begin":return begin_upload(uid,peer,state,params)
	return {"error":"unknown_camera_method"}

func begin_upload(uid: int,peer: int,state: Dictionary,params: Dictionary) -> Dictionary:
	var amount: Variant = params.get("bytes")
	var kind := str(params.get("kind",""))
	if kind not in ["photo","thumbnail"] or not Rules.integer(amount) or int(amount)<33 or int(amount)>MAX_BYTES:return {"error":"camera_invalid_upload"}
	if kind=="thumbnail" and not state.isOwner:return {"error":"camera_thumbnail_owner_required"}
	var token := Crypto.new().generate_random_bytes(16).hex_encode()
	var now: int = moderation.now()
	var generation := int(rooms.runtime.membership.get(uid,{}).get("generation",0))
	uploads[uid] = {"token":token,"peer":peer,"room":int(state.roomId),"generation":generation,"kind":kind,"expected":int(amount),"bytes":PackedByteArray(),"chunks":0,"last":"","expires":now+75}
	return {"backend":"godot","uploadId":token,"chunkBytes":MAX_CHUNK}

func active_upload(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var entry: Dictionary = uploads.get(uid,{})
	if entry.is_empty() or int(entry.peer)!=peer or params.get("uploadId")!=entry.token:return {}
	var generation := int(rooms.runtime.membership.get(uid,{}).get("generation",0))
	if moderation.now()>int(entry.expires) or generation!=int(entry.generation) or not live(uid,peer,int(entry.room)):
		uploads.erase(uid)
		return {}
	return entry

func append_chunk(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var entry := active_upload(uid,peer,params)
	if entry.is_empty():return {"error":"camera_upload_expired"}
	if entry.get("finished",false):return {"error":"camera_upload_finished"}
	var raw: Variant = params.get("data")
	var index: Variant = params.get("index")
	if not raw is String or raw.is_empty() or raw.length()>MAX_CHUNK*4/3 or not Rules.integer(index):return {"error":"camera_invalid_chunk"}
	if int(index)==int(entry.chunks)-1 and raw==entry.last:return {"backend":"godot","next":entry.chunks}
	if int(index)!=int(entry.chunks):return {"error":"camera_invalid_chunk"}
	var data := Marshalls.base64_to_raw(raw)
	if data.is_empty() or data.size()>MAX_CHUNK or Marshalls.raw_to_base64(data)!=raw or entry.bytes.size()+data.size()>int(entry.expected):return {"error":"camera_invalid_chunk"}
	entry.bytes.append_array(data);entry.chunks += 1;entry.last = raw
	return {"backend":"godot","next":entry.chunks}

static func normalized_png(data: PackedByteArray,kind: String) -> PackedByteArray:
	if data.size()<33 or data.size()>MAX_BYTES or data.slice(0,16)!=PackedByteArray([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]):return PackedByteArray()
	var width := int(data[16])<<24 | int(data[17])<<16 | int(data[18])<<8 | int(data[19])
	var height := int(data[20])<<24 | int(data[21])<<16 | int(data[22])<<8 | int(data[23])
	if width<1 or width>MAX_SIDE or height<1 or height>MAX_SIDE:return PackedByteArray()
	if data[24]!=8 or data[25] not in [2,6]:return PackedByteArray()
	# The native client sends RGB pixels. Drop ancillary chunks before libpng
	# so arbitrary embedded profiles or text never enter the image decoder.
	var clean := data.slice(0,8)
	var offset := 8
	var ending := false
	while offset+12<=data.size():
		var length := int(data[offset])<<24 | int(data[offset+1])<<16 | int(data[offset+2])<<8 | int(data[offset+3])
		var end := offset+12+length
		if length<0 or end>data.size():return PackedByteArray()
		var name := data.slice(offset+4,offset+8).get_string_from_ascii()
		if name in ["IHDR","IDAT","IEND"]:clean.append_array(data.slice(offset,end))
		elif (data[offset+4]&32)==0:return PackedByteArray()
		offset=end
		if name=="IEND":
			ending=length==0 and end==data.size()
			break
	if not ending:return PackedByteArray()
	var image := Image.new()
	if image.load_png_from_buffer(clean)!=OK or image.is_empty() or image.get_size()!=Vector2i(width,height):return PackedByteArray()
	if kind=="thumbnail":image.resize(120,120,Image.INTERPOLATE_LANCZOS)
	var normalized := image.save_png_to_buffer()
	return normalized if normalized.size()<=MAX_BYTES else PackedByteArray()

func finish_upload(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var entry := active_upload(uid,peer,params)
	if entry.is_empty():return {"error":"camera_upload_expired"}
	if entry.get("finished",false):return entry.result
	if entry.bytes.size()!=int(entry.expected):return {"error":"camera_upload_incomplete"}
	var state := await context(uid,peer)
	if state.has("error"):return state
	if int(state.roomId)!=int(entry.room) or active_upload(uid,peer,params).is_empty():return {"error":"camera_room_session_required"}
	if str(entry.kind)=="thumbnail" and not state.isOwner:return {"error":"camera_thumbnail_owner_required"}
	var png := normalized_png(entry.bytes,str(entry.kind))
	if png.is_empty():return {"error":"camera_invalid_image"}
	var token := str(entry.token)
	var stamp: int = moderation.now()
	var scope := Mysql.sql_text(str(rooms.scope))
	var statement := "INSERT INTO world_native_camera_images(id,server_scope,user_id,room_id,created_at,png) VALUES(%s,%s,%d,%d,%d,UNHEX('%s')) ON DUPLICATE KEY UPDATE id=id" % [Mysql.sql_text(token),scope,uid,int(entry.room),stamp,png.hex_encode()]
	if str(entry.kind)=="thumbnail":
		statement = "INSERT INTO world_native_camera_thumbnails(server_scope,room_id,user_id,created_at,png) VALUES(%s,%d,%d,%d,UNHEX('%s')) ON DUPLICATE KEY UPDATE user_id=VALUES(user_id),created_at=VALUES(created_at),png=VALUES(png)" % [scope,int(entry.room),uid,stamp,png.hex_encode()]
	if (await database.query(statement)).has("error"):return {"error":"database_unavailable"}
	entry.bytes.clear();entry.last = "";entry.finished = true
	entry.result = {"backend":"godot","captureId":token,"roomId":int(entry.room),"thumbnail":str(entry.kind)=="thumbnail"}
	return entry.result

func purchase(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var id: Variant = params.get("captureId")
	var nonce: Variant = params.get("request")
	if not valid_id(id) or not Receipts.valid(nonce):return {"error":"camera_invalid_purchase"}
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var actor: Dictionary = await moderation.account(uid,true,false)
	if actor.has("error"):return await moderation.abort(str(actor.error))
	var identity := {"captureId":str(id)}
	var previous: Dictionary = await receipts.lookup(uid,str(nonce),method,identity)
	if previous.has("error"):return await moderation.abort(str(previous.error))
	if previous.has("receipt"):
		await database.rollback();return previous.receipt
	var state := await context(uid,peer,true)
	if state.has("error"):return await moderation.abort(str(state.error))
	var image: Dictionary = await database.query("SELECT room_id,created_at FROM world_native_camera_images WHERE id=%s AND server_scope=%s AND user_id=%d" % [Mysql.sql_text(str(id)),Mysql.sql_text(str(rooms.scope)),uid])
	if image.has("error"):return await moderation.abort()
	if image.rows.is_empty() or int(image.rows[0].room_id)!=int(state.roomId):return await moderation.abort("camera_capture_not_found")
	var result: Dictionary
	if method=="camera.buy":result = await buy(uid,str(id),int(image.rows[0].created_at),state)
	else:result = await publish(uid,str(id),state)
	if result.has("error"):
		await database.rollback();return result
	result.backend = "godot";result.captureId = str(id)
	if not live(uid,peer,int(state.roomId)):return await moderation.abort("camera_room_session_required")
	if (await receipts.save(uid,str(nonce),method,identity,result)).has("error"):return await moderation.abort()
	if (await database.commit()).has("error"):return {"error":"database_commit_uncertain"}
	if wallet!=null:
		var balance: Dictionary = await wallet.wallet(uid)
		if not balance.has("error") and moderation.social.peer(uid)==peer:event.emit([peer],"economy.wallet",balance)
	if result.has("itemId") and moderation.social.peer(uid)==peer:event.emit([peer],"inventory.changed",{"userId":uid})
	if progression!=null and not result.get("awards",[]).is_empty():await progression.publish(uid,result.awards)
	return result

func debit(uid: int,state: Dictionary,credits: int,points: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT amount FROM users_currency WHERE user_id=%d AND type=0 FOR UPDATE" % uid)
	if found.has("error"):return {"error":"database_unavailable"}
	if int(state.balance)<credits or (0 if found.rows.is_empty() else int(found.rows[0].amount))<points:return {"error":"camera_insufficient_balance"}
	if credits>0 and (await rewards.credits(uid,-credits)).has("error"):return {"error":"database_unavailable"}
	if points>0 and (await rewards.points(uid,0,-points)).has("error"):return {"error":"database_unavailable"}
	return {}

func buy(uid: int,id: String,stamp: int,state: Dictionary) -> Dictionary:
	var item: Dictionary = await database.query("SELECT id FROM items_base WHERE id=%d AND type='i' AND interaction_type='external_image'" % int(state.base))
	if item.has("error"):return {"error":"database_unavailable"}
	if item.rows.size()!=1 or state.template.is_empty():return {"error":"camera_original_item_missing"}
	var charged := await debit(uid,state,int(state.credits),int(state.points))
	if charged.has("error"):return charged
	var inserted: Dictionary = await database.query("INSERT INTO items(user_id,item_id,room_id,extra_data) VALUES(%d,%d,0,'')" % [uid,int(state.base)])
	if inserted.has("error"):return {"error":"database_unavailable"}
	var item_id := int(inserted.insert_id)
	var extra: String = state.template.replace("%timestamp%",str(stamp)).replace("%id%",str(item_id)).replace("%room_id%",str(state.roomId)).replace("%url%",url(id))
	if id_from_data(extra)!=id:return {"error":"camera_original_item_configuration_invalid"}
	var saved: Dictionary = await database.query("UPDATE items SET extra_data=%s WHERE id=%d AND user_id=%d" % [Mysql.sql_text(extra),item_id,uid])
	if saved.has("error"):return {"error":"database_unavailable"}
	var awards: Array = []
	if progression!=null and progression.enabled:
		var award: Dictionary = await progression.awards.progress(uid,"CameraPhotoCount")
		if award.has("error"):return award
		if award.has("progress"):awards.append(award)
	return {"itemId":item_id,"credits":state.credits,"points":state.points,"awards":awards}

func publish(uid: int,id: String,state: Dictionary) -> Dictionary:
	var existing: Dictionary = await database.query("SELECT id,timestamp FROM camera_web WHERE user_id=%d ORDER BY timestamp DESC,id DESC LIMIT 1 FOR UPDATE" % uid)
	if existing.has("error"):return {"error":"database_unavailable"}
	var now: int = moderation.now()
	if not existing.rows.is_empty() and now-int(existing.rows[0].timestamp)<int(state.publishDelay):
		return {"error":"camera_publish_wait","retryAfter":int(state.publishDelay)-now+int(existing.rows[0].timestamp)}
	var charged := await debit(uid,state,0,int(state.publishPoints))
	if charged.has("error"):return charged
	var inserted: Dictionary = await database.query("INSERT INTO camera_web(user_id,room_id,timestamp,url) VALUES(%d,%d,%d,%s)" % [uid,int(state.roomId),now,Mysql.sql_text(url(id))])
	if inserted.has("error"):return {"error":"database_unavailable"}
	return {"publicationId":int(inserted.insert_id),"points":state.publishPoints}

func gallery(_uid: int,params: Dictionary) -> Dictionary:
	var before: Variant = params.get("before",0)
	if not Rules.integer(before) or int(before)<0 or int(before)>2147483647:return {"error":"camera_invalid_page"}
	var filter := " AND p.id<%d" % int(before) if int(before)>0 else ""
	var found: Dictionary = await database.query("SELECT p.id,p.user_id,p.room_id,p.timestamp,i.id AS captureId,u.username FROM camera_web p JOIN world_native_camera_images i ON p.user_id=i.user_id AND p.url=CONCAT('native-camera/',i.id,'.png') JOIN users u ON u.id=p.user_id WHERE i.server_scope=%s%s ORDER BY p.id DESC LIMIT 21" % [Mysql.sql_text(str(rooms.scope)),filter])
	if found.has("error"):return {"error":"database_unavailable"}
	var more: bool = found.rows.size()>20
	if more:found.rows.pop_back()
	return {"backend":"godot","photos":found.rows,"next":int(found.rows[-1].id) if more else 0}

func view_photo(uid: int,peer: int,params: Dictionary) -> Dictionary:
	var id: Variant = params.get("captureId")
	var item_id: Variant = params.get("itemId",0)
	var allowed_by_item := false
	if Rules.integer(item_id) and int(item_id)>0 and int(item_id)<=2147483647:
		var room_id := int(rooms.runtime.membership.get(uid,{}).get("room",0))
		var allowed_room := room_id if live(uid,peer,room_id) else 0
		var item: Dictionary = await database.query("SELECT i.extra_data FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d AND b.type='i' AND b.interaction_type='external_image' AND ((i.room_id=0 AND i.user_id=%d) OR (i.room_id=%d AND i.room_id>0))" % [int(item_id),uid,allowed_room])
		if item.has("error"):return {"error":"database_unavailable"}
		if item.rows.is_empty() or allowed_room>0 and not live(uid,peer,room_id):return {"error":"camera_photo_not_visible"}
		id = id_from_data(str(item.rows[0].extra_data))
		allowed_by_item = true
	if not valid_id(id):return {"error":"camera_photo_not_visible"}
	var access := "" if allowed_by_item else " AND (user_id=%d OR EXISTS(SELECT 1 FROM camera_web WHERE url=%s))" % [uid,Mysql.sql_text(url(str(id)))]
	var found: Dictionary = await database.query("SELECT TO_BASE64(png) AS contents,room_id FROM world_native_camera_images WHERE id=%s AND server_scope=%s%s LIMIT 1" % [Mysql.sql_text(str(id)),Mysql.sql_text(str(rooms.scope)),access])
	return presented(found)

func read_thumbnail(uid: int,peer: int) -> Dictionary:
	var room_id := int(rooms.runtime.membership.get(uid,{}).get("room",0))
	if not live(uid,peer,room_id):return {"error":"camera_room_session_required"}
	var found: Dictionary = await database.query("SELECT TO_BASE64(png) AS contents,room_id FROM world_native_camera_thumbnails WHERE server_scope=%s AND room_id=%d" % [Mysql.sql_text(str(rooms.scope)),room_id])
	if not live(uid,peer,room_id):return {"error":"camera_room_session_required"}
	return presented(found)

static func presented(result: Dictionary) -> Dictionary:
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.is_empty():return {"error":"camera_photo_not_visible"}
	return {"backend":"godot","png":str(result.rows[0].contents).replace("\n",""),"roomId":int(result.rows[0].room_id)}
