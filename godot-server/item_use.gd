extends RefCounted
## Current-room item redemption. SQL grants and consumption share one immutable
## receipt; geometry/paint and notifications appear only after confirmed COMMIT.
const Mysql = preload("res://mysql.gd")
const Catalog = preload("res://room_catalog.gd")
const Furniture = preload("res://room_furniture.gd")
const Inventory = preload("res://room_inventory.gd")
const Receipts = preload("res://native_receipts.gd")
const Currency = preload("res://currency_exchange.gd")
const Surface = preload("res://catalog_surface_delivery.gd")
const Mutation = preload("res://p05_room_mutation.gd")
var economy_owner: WeakRef
var economy:
	get:return economy_owner.get_ref()
var database
var rooms
var social
var rewards
var awards
var exchange
var surfaces
var receipts
var enabled := false
var busy := false
var publish_awards: Callable
var unix_seconds: Callable = func():return int(Time.get_unix_time_from_system())
func _init(owner):
	economy_owner = weakref(owner);database = owner.database;rooms = owner.rooms;social = owner.social
	exchange = Currency.new(database,null);exchange.can_own = rooms.owns;exchange.scope = rooms.scope
	surfaces = Surface.new(database,null);surfaces.rooms = rooms;receipts = Receipts.new(database)
func authenticated(uid: int,peer: int) -> bool:return uid>0 and peer>0 and int(social.peer(uid))==peer
static func valid(params: Dictionary) -> bool:
	return Catalog.integer(params.get("itemId")) and int(params.itemId)>0 and Catalog.integer(params.get("roomId")) and int(params.roomId)>0 and params.get("action") is String and str(params.action) in ["exchange","paint"]
static func identity(params: Dictionary) -> Dictionary:return {"itemId":int(params.itemId),"roomId":int(params.roomId),"action":str(params.action)}
func live_frame(uid: int,peer: int,room_id: int) -> Dictionary:
	var member: Dictionary = rooms.runtime.membership.get(uid,{})
	if int(member.get("room",0))!=room_id or int(member.get("peer",-1))!=peer:return {"error":"room_session_required"}
	var room: Dictionary = rooms.runtime.rooms.get(room_id,{})
	if room.is_empty() or not room.actors.has(uid):return {"error":"room_session_required"}
	return {"member":member.duplicate(true),"room":room}
func current(uid: int,peer: int,frame: Dictionary) -> bool:
	return authenticated(uid,peer) and rooms.runtime.membership.get(uid,{})==frame.member and is_same(rooms.runtime.rooms.get(int(frame.member.room)),frame.room)
func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	if not enabled:return {"error":"native_item_use_not_enabled"}
	if not authenticated(uid,peer):return {"error":"native_economy_session_required"}
	if method not in ["economy.items.preview","economy.items.redeem"]:return {"error":"unknown_item_use_method"}
	if not valid(params):return {"error":"invalid_item_use"}
	if method.ends_with("redeem") and not Receipts.valid(params.get("request")):return {"error":"invalid_operation_request"}
	if busy:return {"error":"item_use_busy"}
	busy = true
	var result: Dictionary = await perform(uid,peer,method,params)
	busy = false;return result
func perform(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var redeem := method.ends_with("redeem");var key := str(params.get("request",""));var original := identity(params)
	# Recovery intentionally precedes room membership and item existence: both
	# may be gone after a successful consume whose acknowledgement was lost.
	if redeem:
		var previous: Dictionary = await receipts.lookup(uid,key,"item-redeem",original)
		if previous.has("error"):return previous
		if previous.has("receipt"):return await finish(uid,peer,previous.receipt)
	var frame := live_frame(uid,peer,int(params.roomId))
	if frame.has("error"):return frame
	if not await rooms.owns(int(params.roomId)):return {"error":"room_authority_not_migrated"}
	if not current(uid,peer,frame):return {"error":"room_session_required"}
	if not redeem:return await preview(uid,peer,params,frame,false)
	if rewards==null:return {"error":"item_reward_authority_required"}
	var room: Dictionary = frame.room
	if room.get("mutating",false):return {"error":"furniture_busy"}
	room.mutating = true
	if (await database.begin()).has("error"):room.mutating = false;return {"error":"database_unavailable"}
	var account: Dictionary = await economy.account(uid,true)
	if account.has("error"):return await abort(room,str(account.error))
	var previous: Dictionary = await receipts.lookup(uid,key,"item-redeem",original)
	if previous.has("error"):return await abort(room,str(previous.error))
	if previous.has("receipt"):
		await database.rollback();room.mutating = false;return await finish(uid,peer,previous.receipt)
	if not current(uid,peer,frame):return await abort(room,"room_session_required")
	var checked: Dictionary = await preview(uid,peer,params,frame,true)
	if checked.has("error"):return await abort(room,str(checked.error))
	exchange.rewards = rewards;exchange.can_own = rooms.owns;exchange.scope = rooms.scope
	surfaces.awards = awards if awards!=null else rewards.catalog_special.awards
	var staged: Dictionary = {}
	if str(params.action)=="exchange":
		staged = await removal_geometry(room,int(params.itemId))
		if staged.has("error"):return await abort(room,str(staged.error))
	var applied: Dictionary = await exchange.stage(uid,int(params.roomId),int(params.itemId),int(unix_seconds.call())) if str(params.action)=="exchange" else await surfaces.apply_stage(uid,int(params.roomId),int(params.itemId),int(unix_seconds.call()))
	if applied.has("error"):return await abort(room,str(applied.error))
	var receipt: Dictionary = {"backend":"godot","itemId":int(params.itemId),"roomId":int(params.roomId),"action":str(params.action),"removedItemId":int(applied.removedItemId),"awards":applied.get("awards",[])}
	for field in ["amount","currencyId","credits","points","pointsType","surface","paint","baseId"]:
		if applied.has(field):receipt[field] = applied[field]
	var recorded: Dictionary = await receipts.save(uid,key,"item-redeem",original,receipt)
	if recorded.has("error"):return await abort(room,str(recorded.error))
	if not current(uid,peer,frame):return await abort(room,"room_session_required")
	var committed: Dictionary = await database.commit();room.mutating = false
	if committed.has("error"):
		rooms.invalidate(int(params.roomId));return {"error":"database_commit_uncertain","request":key}
	if is_same(rooms.runtime.rooms.get(int(params.roomId)),room):
		if str(params.action)=="exchange":project_removal(room,staged,int(params.itemId),uid)
		else:
			var field := str({"floor":"floor","wallpaper":"wall","landscape":"landscape"}.get(str(applied.surface),""))
			if not field.is_empty():room.payload[field] = str(applied.paint)
			rooms.runtime.emit_room(int(params.roomId),"rooms.paint",{"roomId":int(params.roomId),"surface":str(applied.surface),"paint":str(applied.paint)})
	if authenticated(uid,peer):economy.event.emit([peer],"inventory.removed",{"userId":uid,"itemId":int(params.itemId),"itemIds":[int(params.itemId)]})
	return await finish(uid,peer,receipt)
func abort(room: Dictionary,error: String) -> Dictionary:
	await database.rollback();room.mutating = false;return {"error":error}

func preview(uid: int,peer: int,params: Dictionary,frame: Dictionary,lock: bool) -> Dictionary:
	var user: Dictionary = await database.query("SELECT u.id,u.online,u.disabled,p.acc_anyroomowner,p.acc_placefurni FROM users u LEFT JOIN permissions p ON p.id=u.rank WHERE u.id=%d%s" % [uid," FOR UPDATE OF u" if lock else ""])
	if user.has("error"):return {"error":"database_unavailable"}
	if user.rows.size()!=1 or str(user.rows[0].disabled)!="0":return {"error":"account_unavailable"}
	if str(user.rows[0].online)!="0":return {"error":"account_owned_by_legacy_service"}
	var found: Dictionary = await database.query("SELECT %s,EXISTS(SELECT 1 FROM world_native_trade_items t WHERE t.item_id=i.id) AS reserved FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.id=%d%s" % [Inventory.COLUMNS,int(params.itemId)," FOR UPDATE OF i" if lock else ""])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1:return {"error":"item_use_missing"}
	var item: Dictionary = found.rows[0];var parsed := Currency.value(str(item.item_name));var canonical := ""
	if not parsed.has("error"):canonical = "exchange"
	elif parsed.error!="currency_furniture_required":return parsed
	elif not Surface.paint_field(Surface.kind(item)).is_empty():canonical = "paint"
	if canonical.is_empty():return {"error":"item_use_unavailable"}
	if canonical!=str(params.action):return {"error":"item_action_mismatch"}
	if int(item.user_id)!=uid:return {"error":"item_owner_required"}
	if int(item.get("reserved",0))!=0:return {"error":"furniture_reserved_for_trade"}
	if int(item.room_id)!=(0 if canonical=="paint" else int(params.roomId)):return {"error":"inventory_item_required" if canonical=="paint" else "currency_furniture_room_required"}
	var room: Dictionary = await database.query("SELECT id,owner_id,guild_id,users FROM rooms WHERE id=%d%s" % [int(params.roomId)," FOR UPDATE" if lock else ""])
	if room.has("error"):return {"error":"database_unavailable"}
	if room.rows.size()!=1:return {"error":"room_not_found"}
	if int(room.rows[0].users)>0:return {"error":"room_owned_by_legacy_service"}
	if canonical=="paint":
		var rights: Dictionary = await database.query("SELECT 1 FROM room_rights WHERE room_id=%d AND user_id=%d LIMIT 1%s" % [int(params.roomId),uid," FOR UPDATE" if lock else ""])
		if rights.has("error"):return {"error":"database_unavailable"}
		var shared := false
		if int(room.rows[0].guild_id)>0 and rooms.groups!=null and rooms.groups.enabled:
			var allowed: Dictionary = await rooms.groups.rights(int(room.rows[0].guild_id),uid)
			if allowed.has("error"):return allowed
			shared = bool(allowed.allowed)
		var permission: Dictionary = user.rows[0]
		if int(room.rows[0].owner_id)!=uid and rights.rows.is_empty() and not shared and str(permission.acc_anyroomowner)!="1" and str(permission.acc_placefurni)!="1":return {"error":"room_rights_required"}
	if not current(uid,peer,frame):return {"error":"room_session_required"}
	var result := {"backend":"godot","action":canonical,"name":str(item.get("public_name",item.item_name)),"itemId":int(item.id),"roomId":int(params.roomId)}
	if canonical=="exchange":result.amount = int(parsed.amount);result.currencyId = int(parsed.currencyId)
	else:result.paint = str(item.extra_data);result.surface = Surface.kind(item)
	return result

func removal_geometry(room: Dictionary,item_id: int) -> Dictionary:
	var found: Dictionary = await database.query("SELECT %s FROM items i JOIN items_base b ON b.id=i.item_id WHERE i.room_id=%d ORDER BY i.id LIMIT 5001 FOR UPDATE OF i" % [Inventory.COLUMNS,int(room.id)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()>5000:return {"error":"room_streaming_pending"}
	var values: Array = [];var former := {}
	for raw in found.rows:
		if int(raw.id)==item_id:former = raw.duplicate(true);continue
		if not preload("res://furniture_resource_policy.gd").available(raw):continue
		var item: Dictionary = rooms.decorate(raw,false)
		if str(item.interaction_type)=="monsterplant_seed":item = rooms.inventory.initialized_seed(item,room)
		if str(item.interaction_type)=="pet_toy":
			var live: Dictionary = room.get("pet_item_instances",{}).get(int(item.id),{})
			if not live.is_empty():item.extra_data = str(live.extra_data)
		values.append(Mutation.merge_runtime_flags(item,rooms.cached_item(room,int(item.id))))
	if former.is_empty():return {"error":"currency_furniture_missing"}
	var geometry = room.geometry.clone_layout();var built := Furniture.rebuild(geometry,values)
	if built.has("error"):return built
	var presented: Array = []
	for item in values:
		var view := Inventory.view(item)
		if rooms.football.supported(str(view.interaction_type)):rooms.football.decorate(int(room.id),view)
		presented.append(view)
	return {"items":presented,"geometry":geometry,"surfaces":built.surfaces,"former":former,"affected":Furniture.cells(former,Vector2i(int(former.x),int(former.y)),int(former.rot))}
func project_removal(room: Dictionary,staged: Dictionary,item_id: int,uid: int):
	room.payload.furniture = staged.items;room.geometry = staged.geometry;room.surfaces = staged.surfaces
	var removed: Dictionary = staged.former.duplicate(true);removed.room_id = 0
	rooms.walk_effects.item_changed(room,staged.former,removed)
	if rooms.wired!=null and rooms.wired.enabled:rooms.wired.runtime_host.transfer(int(room.id),"rooms.pickup",removed)
	rooms.runtime.index_pressure(room);rooms.runtime.refresh_occupancy(room)
	rooms.runtime.emit_room(int(room.id),"rooms.item",{"itemId":item_id,"ownerId":uid,"removed":true})
	rooms.runtime.refresh_pressure(room,Time.get_ticks_msec()/1000.0,true);rooms.inventory.refresh_actors(room,staged.affected)
func finish(uid: int,peer: int,receipt: Dictionary) -> Dictionary:
	if not authenticated(uid,peer):return {"error":"native_economy_session_required"}
	if publish_awards.is_valid() and not receipt.get("awards",[]).is_empty():await publish_awards.call(uid,receipt.awards)
	var balance: Dictionary = await economy.wallet(uid)
	if not authenticated(uid,peer):return {"error":"native_economy_session_required"}
	if balance.has("error"):return {"error":"purchase_committed_refresh_required","purchase":receipt}
	if authenticated(uid,peer):economy.event.emit([peer],"economy.wallet",balance)
	return {"backend":"godot","purchase":receipt,"wallet":balance}
