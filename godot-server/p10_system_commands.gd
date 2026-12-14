extends RefCounted
## Original presentation/cache commands. Installed authenticated stubs remain
## false fallbacks. Adjacent managers must expose a real native adapter.
const Mysql=preload("res://mysql.gd")
const KINDS=["CalendarCommand","ChangeNameCommand","ConnectCameraCommand","EventCommand","HappyHourCommand","MultiCommand","PluginsCommand","PromoteTargetOfferCommand","ShutdownCommand","TrashCommand","TestCommand","UpdateAchievements","UpdateBotsCommand","UpdateCalendarCommand","UpdateCatalogCommand","UpdateConfigCommand","UpdateGuildPartsCommand","UpdateHotelViewCommand","UpdateItemsCommand","UpdateNavigatorCommand","UpdatePetDataCommand","UpdatePluginsCommand","UpdatePollsCommand","UpdateTextsCommand","UpdateYoutubePlaylistsCommand","AddYoutubePlaylistCommand"]
const RELOADS=["UpdateAchievements","UpdateBotsCommand","UpdateCalendarCommand","UpdateCatalogCommand","UpdateConfigCommand","UpdateGuildPartsCommand","UpdateHotelViewCommand","UpdateItemsCommand","UpdateNavigatorCommand","UpdatePetDataCommand","UpdatePluginsCommand","UpdatePollsCommand","UpdateTextsCommand","UpdateYoutubePlaylistsCommand"]
var owner_ref: WeakRef
var owner:
	get:return owner_ref.get_ref()
var reload_handlers: Dictionary={}
var feature_handlers: Dictionary={}
func _init(parent):owner_ref=weakref(parent)
func invoke_handler(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	var handlers: Dictionary=reload_handlers if RELOADS.has(kind) else feature_handlers
	if not handlers.has(kind) or not handlers[kind] is Callable or not handlers[kind].is_valid():return {"error":"core_reload_adapter_required" if RELOADS.has(kind) else "core_feature_adapter_required","command":kind}
	var result: Variant=await handlers[kind].call(f,args,key)
	if not result is Dictionary:return {"error":"invalid_core_adapter_result","command":kind}
	if result.has("error"):result.committed=true;return result
	result.handled=true;result.success=result.get("success",true);result.backend="godot"
	return result
func execute(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if kind=="PluginsCommand":return await invoke_handler(f,kind,args,key)
	if kind in ["ConnectCameraCommand","TestCommand","TrashCommand"]:
		if kind=="TrashCommand":owner.commands.bank.whisper(int(f.uid),int(f.peer),int(f.roomId),"Sorry. Lulz mode removed |",34)
		return {"handled":false,"success":false,"unchanged":true,"originalStub":true}
	if kind=="CalendarCommand":return await calendar(f,args)
	if kind=="ChangeNameCommand":return await rename(f,kind,args,key)
	if kind in ["EventCommand","HappyHourCommand"]:return await broadcast(f,kind,args,key)
	var handlers: Dictionary=reload_handlers if RELOADS.has(kind) else feature_handlers
	if not handlers.has(kind) or not handlers[kind] is Callable or not handlers[kind].is_valid():return {"error":"core_reload_adapter_required" if RELOADS.has(kind) else "core_feature_adapter_required","command":kind}
	var begun: Dictionary=await owner.begin(f,kind,args,key,[])
	if begun.has("error"):return begun
	if begun.has("receipt"):return await invoke_handler(f,kind,args,key)
	var committed: Dictionary=await owner.commit(f,kind,args,key,{"operation":kind,"adapter":true,"ephemeral":true})
	if committed.has("error"):return committed
	return await invoke_handler(f,kind,args,key)
func rename(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	var begun: Dictionary=await owner.begin(f,kind,args,key,[])
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	var rows: Dictionary=await owner.database.query("SELECT id,allow_name_change FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 2 FOR UPDATE" % int(f.uid))
	if rows.has("error"):return await owner.abort()
	if rows.rows.size()!=1:return await owner.abort("account_settings_unavailable")
	var allowed: bool=str(rows.rows[0].allow_name_change)!="1"
	if (await owner.database.query("UPDATE users_settings SET allow_name_change='%d' WHERE id=%d AND user_id=%d" % [1 if allowed else 0,int(rows.rows[0].id),int(f.uid)])).has("error"):return await owner.abort()
	var result: Dictionary=await owner.commit(f,kind,args,key,{"allowed":allowed,"userId":int(f.uid)})
	if not result.has("error"):owner.commands.event.emit([int(f.peer)],"commands.name_change",{"allowed":allowed})
	return result
func calendar(f: Dictionary,args: PackedStringArray) -> Dictionary:
	if owner.calendar==null:return {"error":"core_calendar_authority_required"}
	var config: Dictionary=await owner.database.query("SELECT `key`,`value` FROM emulator_settings WHERE `key` IN('hotel.calendar.enabled','hotel.calendar.default')")
	if config.has("error"):return {"error":"database_unavailable"}
	var enabled:=false;var campaign: String=""
	for row in config.rows:
		if str(row.key)=="hotel.calendar.enabled":enabled=str(row.value) in ["1","true"]
		else:campaign=str(row.value)
	if not enabled:return await owner.unchanged(f)
	if args.size()>1:
		var permission: Dictionary=await owner.commands.permission(int(f.uid),int(f.roomId),{"permission":"cmd_calendar_staff"})
		if permission.has("error"):return permission
		if permission.get("allowed",false):campaign=args[1]
	var state: Dictionary=await owner.calendar.execute(int(f.uid),int(f.peer),"calendar.state",{})
	if state.has("error"):return state
	if not owner.current(f):return {"error":"room_session_required"}
	var selected: Array=state.get("campaigns",[]).filter(func(row):return str(row.name)==campaign)
	if selected.is_empty():return {"handled":false,"success":false,"unchanged":true}
	if int(selected[0].currentDay)<0:return await owner.unchanged(f)
	state.campaigns=selected
	owner.commands.event.emit([int(f.peer)],"commands.calendar",{"campaign":campaign,"state":state})
	return {"handled":true,"success":true,"campaign":campaign}
func broadcast(f: Dictionary,kind: String,args: PackedStringArray,key: String) -> Dictionary:
	if kind=="EventCommand" and args.size()<2:return {"handled":false,"success":false,"unchanged":true}
	if kind=="HappyHourCommand" and owner.progression==null:return {"error":"core_progression_authority_required"}
	var ids: Array=[]
	for uid in owner.social.sessions.keys():
		if int(uid)>0 and owner.social.peer(int(uid))>0:ids.append(int(uid))
	ids.sort()
	var begun: Dictionary=await owner.begin(f,kind,args,key,ids)
	if begun.has("error"):return begun
	if begun.has("receipt"):return begun.receipt
	var recipients: Array=[];var changed: Dictionary={}
	for uid in ids:
		if kind=="HappyHourCommand":
			var award: Dictionary=await owner.progression.awards.progress(int(uid),"HappyHour")
			if award.has("error"):return await owner.abort(str(award.error))
			changed[int(uid)]=[award]
		else:
			var settings: Dictionary=await owner.database.query("SELECT block_alerts FROM users_settings WHERE user_id=%d ORDER BY id LIMIT 1" % int(uid))
			if settings.has("error"):return await owner.abort()
			if not settings.rows.is_empty() and str(settings.rows[0].block_alerts)=="1":continue
		recipients.append(int(uid))
	var result: Dictionary=await owner.commit(f,kind,args,key,{"notified":recipients,"awards":changed})
	if result.has("error"):return result
	var payload: Dictionary={"ROOMNAME":str(f.room.payload.get("name","")),"ROOMID":str(f.roomId),"USERNAME":str(f.actor.name),"LOOK":str(f.actor.figure),"TIME":Time.get_datetime_string_from_unix_time(owner.moderation.now()),"MESSAGE":" ".join(args.slice(1))+" "}
	for uid in recipients:
		var peer: int=owner.social.peer(int(uid))
		if peer<=0:continue
		if kind=="HappyHourCommand":owner.commands.notice(peer,"Happy Hour!");await owner.progression.publish(int(uid),changed.get(int(uid),[]))
		else:owner.commands.event.emit([peer],"commands.hotel_event",payload)
	return result
