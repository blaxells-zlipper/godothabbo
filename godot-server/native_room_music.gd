extends RefCounted
## Original jukebox inventory and playlist authority. Playback belongs to the
## loaded room and follows a server clock while each client mixes its own audio.
const Mysql = preload("res://mysql.gd")
const Numbers = preload("res://room_catalog.gd")
const DISC := "SELECT i.id,i.user_id,i.room_id,i.extra_data FROM items i JOIN items_base b ON b.id=i.item_id AND b.interaction_type='musicdisc'"
var rooms_ref: WeakRef
var rooms:
	get:return rooms_ref.get_ref()
var runtime
var database
var social
var progression
var clock := func():return Time.get_ticks_msec()

func _init(authority,messenger,achievements = null):
	rooms_ref = weakref(authority)
	runtime = authority.runtime
	database = authority.database
	social = messenger
	progression = achievements
	runtime.cycle.connect(cycle)

static func song_id(data: String) -> int:
	var fields := data.split("\n",true,7)
	if fields.size()<7 or not fields[6].is_valid_int():return 0
	return maxi(0,int(fields[6]))

func frame(uid: int,peer: int) -> Dictionary:
	var member: Dictionary = runtime.membership.get(uid,{})
	var room: Dictionary = runtime.rooms.get(int(member.get("room",0)),{})
	if peer<=0 or int(member.get("peer",0))!=peer or social.peer(uid)!=peer or room.is_empty() or room.get("payload",{}).get("world",false) or not room.actors.has(uid):
		return {"error":"room_session_required"}
	return {"uid":uid,"peer":peer,"member":member.duplicate(),"room":room,"id":int(room.id)}

func current(f: Dictionary) -> bool:
	return social.peer(int(f.uid))==int(f.peer) and runtime.membership.get(int(f.uid),{})==f.member and is_same(runtime.rooms.get(int(f.id)),f.room)

func rights(f: Dictionary,lock := false) -> Dictionary:
	var result: Dictionary = await database.query("SELECT r.owner_id,r.guild_id,r.users,u.online,u.disabled,p.acc_anyroomowner,EXISTS(SELECT 1 FROM room_rights rr WHERE rr.user_id=u.id AND rr.room_id=r.id) AS room_rights FROM rooms r JOIN users u ON u.id=%d LEFT JOIN permissions p ON p.id=u.rank WHERE r.id=%d%s" % [int(f.uid),int(f.id)," FOR UPDATE OF r,u" if lock else ""])
	if result.has("error"):return {"error":"database_unavailable"}
	if result.rows.is_empty() or str(result.rows[0].disabled)!="0" or str(result.rows[0].online)!="0" or int(result.rows[0].users)>0:return {"error":"room_session_required"}
	var row: Dictionary = result.rows[0]
	var editable := int(row.owner_id)==int(f.uid) or str(row.acc_anyroomowner)=="1" or int(row.room_rights)>0
	if not editable and int(row.guild_id)>0 and rooms.groups!=null and rooms.groups.enabled:
		var shared: Dictionary = await rooms.groups.rights(int(row.guild_id),int(f.uid))
		if shared.has("error"):return shared
		editable = bool(shared.get("allowed",false))
	return {"canEdit":editable}

func jukebox(room: Dictionary) -> Dictionary:
	var candidates: Array = room.payload.get("furniture",[]).filter(func(item):return str(item.get("interaction_type",""))=="jukebox")
	if candidates.is_empty():return {}
	var binding: Dictionary = await database.query("SELECT trax_item_id FROM room_trax WHERE room_id=%d ORDER BY trax_item_id LIMIT 2" % int(room.id))
	if binding.has("error"):return {"error":"database_unavailable"}
	for row in binding.rows:
		for item in candidates:
			if int(item.id)==int(row.trax_item_id):return item
	candidates.sort_custom(func(a,b):return int(a.id)<int(b.id))
	return candidates.front()

func capacity(box: Dictionary) -> int:
	return 20 if str(box.get("item_name",""))=="jukebox_big" else 10

func track_rows(ids: Array) -> Dictionary:
	var ids_sql: PackedStringArray = []
	for item in ids:
		var id := song_id(str(item.extra_data))
		if id>0 and not ids_sql.has(str(id)):ids_sql.append(str(id))
	if ids_sql.is_empty():return {"tracks":{}}
	var found: Dictionary = await database.query("SELECT id,code,name,author,track,length FROM soundtracks WHERE id IN (%s)" % ",".join(ids_sql))
	if found.has("error"):return {"error":"database_unavailable"}
	var indexed := {}
	for row in found.rows:
		if int(row.length)>0 and int(row.length)<=7200 and not str(row.track).is_empty():indexed[int(row.id)] = row
	return {"tracks":indexed}

func discs(found: Array,definitions: Dictionary) -> Array:
	var result: Array = []
	for row in found:
		var id := song_id(str(row.extra_data))
		if not definitions.has(id):continue
		var track: Dictionary = definitions[id]
		result.append({"itemId":int(row.id),"ownerId":int(row.user_id),"songId":id,"name":str(track.name),"author":str(track.author),"length":int(track.length)})
	return result

func playlist(box: int) -> Dictionary:
	# Arcturus persists the original insertion sequence in this unindexed table.
	var listed: Dictionary = await database.query(DISC+" JOIN trax_playlist p ON p.item_id=i.id WHERE p.trax_item_id=%d AND i.room_id=-1 LIMIT 21" % box)
	if listed.has("error"):return {"error":"database_unavailable"}
	var definitions := await track_rows(listed.rows)
	if definitions.has("error"):return definitions
	return {"songs":discs(listed.rows,definitions.tracks),"tracks":definitions.tracks}

func inventory(uid: int) -> Dictionary:
	var listed: Dictionary = await database.query(DISC+" WHERE i.user_id=%d AND i.room_id=0 AND NOT EXISTS(SELECT 1 FROM world_native_trade_items tr WHERE tr.item_id=i.id) ORDER BY i.id LIMIT 200" % uid)
	if listed.has("error"):return {"error":"database_unavailable"}
	var definitions := await track_rows(listed.rows)
	return definitions if definitions.has("error") else {"songs":discs(listed.rows,definitions.tracks)}

func view(room: Dictionary) -> Dictionary:
	var state: Dictionary = room.get("jukebox_playback",{})
	if state.is_empty():return {"playing":false,"sequence":int(room.get("jukebox_sequence",0))}
	var song: Dictionary = state.track.duplicate()
	song.erase("code")
	return {"playing":true,"itemId":int(state.box),"diskId":int(state.songs[state.index].itemId),"song":song,"positionMs":maxi(0,int(clock.call())-int(state.started)),"sequence":int(state.sequence)}

func state(f: Dictionary,with_playlist: bool) -> Dictionary:
	# Empty rooms require no SQL on initial admission.
	var box := await jukebox(f.room)
	if box.has("error"):return box
	if not current(f):return {"error":"room_session_required"}
	advance(f.room)
	var result := {"backend":"godot","roomId":int(f.id),"jukeboxId":int(box.get("id",0)),"playback":view(f.room)}
	if not with_playlist or box.is_empty():return result
	var allowed := await rights(f)
	if allowed.has("error"):return allowed
	var songs := await playlist(int(box.id))
	if songs.has("error"):return songs
	var own := await inventory(int(f.uid))
	if own.has("error"):return own
	if not current(f):return {"error":"room_session_required"}
	result.merge({"canEdit":bool(allowed.canEdit),"capacity":capacity(box),"playlist":songs.songs,"inventory":own.songs},true)
	return result

func open_click(uid: int,peer: int,item: Dictionary) -> Dictionary:
	var f := frame(uid,peer)
	if f.has("error"):return f
	var result := await state(f,true)
	if result.has("error"):return result
	if int(result.jukeboxId)!=int(item.id):return {"error":"jukebox_not_active"}
	result.musicEditor = true
	return result

func execute(uid: int,peer: int,method: String,params: Dictionary) -> Dictionary:
	var f := frame(uid,peer)
	if f.has("error"):return f
	if method=="rooms.music.state":return await state(f,bool(params.get("editor",false)))
	if method=="rooms.music.preview":return await preview(f,params.get("itemId"))
	if method not in ["rooms.music.add","rooms.music.remove","rooms.music.toggle"]:return {"error":"unknown_music_method"}
	if not Numbers.integer(params.get("jukeboxId")) or int(params.jukeboxId)<=0:return {"error":"invalid_jukebox"}
	if method=="rooms.music.toggle" and not params.get("playing") is bool:return {"error":"invalid_playback_state"}
	if method!="rooms.music.toggle" and (not Numbers.integer(params.get("itemId")) or int(params.itemId)<=0):return {"error":"invalid_music_disc"}
	if f.room.get("mutating",false):return {"error":"room_operation_busy"}
	f.room.mutating = true
	var result := await change(f,method,params)
	f.room.mutating = false
	return result

func preview(f: Dictionary,disk: Variant) -> Dictionary:
	if not Numbers.integer(disk) or int(disk)<=0:return {"error":"invalid_music_disc"}
	var found: Dictionary = await database.query(DISC+" WHERE i.id=%d AND i.user_id=%d AND i.room_id=0" % [int(disk),int(f.uid)])
	if found.has("error"):return {"error":"database_unavailable"}
	if found.rows.size()!=1:return {"error":"inventory_music_disc_required"}
	var tracks := await track_rows(found.rows)
	if tracks.has("error"):return tracks
	var song: Dictionary = tracks.tracks.get(song_id(str(found.rows[0].extra_data)),{})
	if not current(f):return {"error":"room_session_required"}
	if song.is_empty():return {"error":"soundtrack_unavailable"}
	return {"backend":"godot","roomId":int(f.id),"song":song}

func rollback(error := "database_unavailable") -> Dictionary:
	await database.rollback()
	return {"error":error}

func change(f: Dictionary,method: String,params: Dictionary) -> Dictionary:
	if (await database.begin()).has("error"):return {"error":"database_unavailable"}
	var allowed := await rights(f,true)
	if allowed.has("error"):return await rollback(str(allowed.error))
	if not allowed.canEdit:return await rollback("room_rights_required")
	var box := await jukebox(f.room)
	if box.has("error"):return await rollback(str(box.error))
	if int(box.get("id",0))!=int(params.jukeboxId):return await rollback("jukebox_not_active")
	var id := int(box.id)
	var locked: Dictionary = await database.query("SELECT i.id FROM items i JOIN items_base b ON b.id=i.item_id AND b.interaction_type='jukebox' WHERE i.id=%d AND i.room_id=%d FOR UPDATE OF i" % [id,int(f.id)])
	if locked.has("error"):return await rollback()
	if locked.rows.is_empty() or not current(f):return await rollback("jukebox_not_active")
	var songs := await playlist(id)
	if songs.has("error"):return await rollback(str(songs.error))
	var old: Dictionary = f.room.get("jukebox_playback",{})
	var affected := {}
	var award := {}
	var should_play := not old.is_empty()
	if method=="rooms.music.toggle":
		should_play = bool(params.playing)
		if should_play and songs.songs.is_empty():return await rollback("jukebox_empty")
		if not should_play and not old.is_empty():
			award = await stage_award(old)
			if award.has("error"):return await rollback(str(award.error))
	else:
		affected = await change_playlist(f,id,capacity(box),songs,method,int(params.itemId))
		if affected.has("error"):return await rollback(str(affected.error))
		songs = await playlist(id)
		if songs.has("error"):return await rollback(str(songs.error))
		should_play = should_play and not songs.songs.is_empty()
		if not should_play and not old.is_empty():
			award = await stage_award(old)
			if award.has("error"):return await rollback(str(award.error))
	if not current(f):return await rollback("room_session_required")
	if (await database.commit()).has("error"):
		rooms.invalidate(int(f.id))
		return {"error":"database_commit_uncertain"}
	if not current(f):return {"error":"room_session_required"}
	install(f.room,box,songs,should_play,int(f.uid))
	if not award.is_empty():await progression.publish(int(old.starter),[award])
	if affected.has("owner"):
		var owner := int(affected.owner)
		var peer: int = social.peer(owner)
		if peer>0:runtime.event.emit([peer],"inventory.changed",{"userId":owner})
		runtime.emit_room(int(f.id),"rooms.music.playlist",{})
	return await state(f,true)

func change_playlist(f: Dictionary,box: int,limit: int,songs: Dictionary,method: String,disk: int) -> Dictionary:
	var saved: Dictionary = await database.query(DISC+" WHERE i.id=%d FOR UPDATE OF i" % disk)
	if saved.has("error"):return {"error":"database_unavailable"}
	if saved.rows.size()!=1:return {"error":"music_disc_not_found"}
	var item: Dictionary = saved.rows[0]
	var owner := int(item.user_id)
	var selected: bool = songs.songs.any(func(entry):return int(entry.itemId)==disk)
	if method=="rooms.music.add":
		if selected and owner==int(f.uid):return {}
		if int(item.room_id)!=0 or owner!=int(f.uid):return {"error":"inventory_music_disc_required"}
		if songs.songs.size()>=limit:return {"error":"jukebox_playlist_full"}
		var linked: Dictionary = await database.query("SELECT trax_item_id FROM trax_playlist WHERE item_id=%d LIMIT 1" % disk)
		var reserved: Dictionary = await database.query("SELECT 1 FROM world_native_trade_items WHERE item_id=%d FOR UPDATE" % disk)
		var definition := await track_rows([item])
		if linked.has("error") or reserved.has("error") or definition.has("error"):return {"error":"database_unavailable"}
		if not linked.rows.is_empty() or not reserved.rows.is_empty():return {"error":"music_disc_reserved"}
		if not definition.tracks.has(song_id(str(item.extra_data))):return {"error":"soundtrack_unavailable"}
		if (await database.query("INSERT INTO trax_playlist(trax_item_id,item_id) VALUES(%d,%d)" % [box,disk])).has("error"):return {"error":"database_unavailable"}
		if (await database.query("UPDATE items SET room_id=-1 WHERE id=%d AND room_id=0" % disk)).has("error"):return {"error":"database_unavailable"}
	else:
		if int(item.room_id)==0:return {}
		if not selected or int(item.room_id)!=-1:return {"error":"jukebox_music_disc_missing"}
		if (await database.query("DELETE FROM trax_playlist WHERE trax_item_id=%d AND item_id=%d" % [box,disk])).has("error"):return {"error":"database_unavailable"}
		if (await database.query("UPDATE items SET room_id=0 WHERE id=%d AND room_id=-1" % disk)).has("error"):return {"error":"database_unavailable"}
	return {"owner":owner}

func stage_award(previous: Dictionary) -> Dictionary:
	if progression==null or not progression.enabled:return {}
	var minutes := (int(clock.call())-int(previous.cycle_started))/60000
	if minutes<=0:return {}
	return await progression.awards.progress(int(previous.starter),"MusicPlayer",minutes)

func install(room: Dictionary,box: Dictionary,list: Dictionary,playing: bool,starter: int) -> void:
	var old: Dictionary = room.get("jukebox_playback",{})
	if not playing:
		if not old.is_empty():stop(room,int(box.id))
		return
	var stamp := int(clock.call())
	var state := {"box":int(box.id),"index":0,"songs":list.songs,"tracks":list.tracks,"track":{},"started":stamp,"sequence":int(room.get("jukebox_sequence",0))+1,"starter":starter,"cycle_started":stamp}
	if not old.is_empty() and int(old.box)==int(box.id):
		state.starter = old.starter
		state.cycle_started = old.cycle_started
		var current_disk := int(old.songs[old.index].itemId)
		for i in list.songs.size():
			if int(list.songs[i].itemId)!=current_disk:continue
			state.index = i
			state.started = old.started
			state.sequence = old.sequence
			break
		if state.sequence != old.sequence:state.index = posmod(int(old.index),list.songs.size())
	state.track = state.tracks[int(state.songs[state.index].songId)]
	room.jukebox_playback = state
	room.jukebox_sequence = state.sequence
	if old.is_empty():publish_furniture(room,int(box.id),"1")
	if old.is_empty() or int(old.sequence)!=int(state.sequence):publish_playback(room)

func stop(room: Dictionary,id: int) -> void:
	room.erase("jukebox_playback")
	room.jukebox_sequence = int(room.get("jukebox_sequence",0))+1
	publish_furniture(room,id,"0")
	publish_playback(room)

func publish_furniture(room: Dictionary,id: int,value: String) -> void:
	var item: Dictionary = rooms.cached_item(room,id)
	if not item.is_empty():item.extra_data = value
	runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":id,"state":value})

func publish_playback(room: Dictionary) -> void:
	runtime.emit_room(int(room.id),"rooms.music.playback",{"playback":view(room)})

func cycle(room_id: int,_odd: bool) -> void:
	advance(runtime.rooms.get(room_id,{}))

func advance(room: Dictionary) -> void:
	var state: Dictionary = room.get("jukebox_playback",{})
	if state.is_empty() or room.get("mutating",false):return
	if rooms.cached_item(room,int(state.box)).is_empty():
		stop(room,int(state.box))
		return
	var stamp := int(clock.call())
	if stamp-int(state.started)<int(state.track.length)*1000:return
	# Keep the original playlist phase even when a room cycle wakes up late.
	var total := 0
	for song in state.songs:total += int(song.length)*1000
	if total<=0:return
	state.started += floori(float(stamp-int(state.started))/float(total))*total
	while stamp-int(state.started)>=int(state.track.length)*1000:
		state.started += int(state.track.length)*1000
		state.index = posmod(int(state.index)+1,state.songs.size())
		state.track = state.tracks[int(state.songs[state.index].songId)]
	state.sequence = int(state.sequence)+1
	room.jukebox_sequence = state.sequence
	publish_playback(room)

func stage_transfer(room: Dictionary,method: String,item: Dictionary) -> Dictionary:
	if str(item.get("interaction_type",""))!="jukebox":return {}
	var id := int(item.id)
	if method=="rooms.pickup":
		var removed: Dictionary = await database.query("DELETE FROM room_trax WHERE room_id=%d AND trax_item_id=%d" % [int(room.id),id])
		if removed.has("error"):return {"error":"database_unavailable"}
		if int(room.get("jukebox_playback",{}).get("box",0))==id:
			var award := await stage_award(room.jukebox_playback)
			if award.has("error"):return award
			return {"stopped":true,"starter":int(room.jukebox_playback.starter),"awards":award}
	if method=="rooms.place":
		var box := await jukebox(room)
		if box.has("error"):return box
		if box.is_empty() and (await database.query("INSERT INTO room_trax(room_id,trax_item_id) VALUES(%d,%d)" % [int(room.id),id])).has("error"):
			return {"error":"database_unavailable"}
	return {}

func finish_transfer(room: Dictionary,item: Dictionary,staged: Dictionary) -> void:
	if not staged.get("stopped",false):return
	stop(room,int(item.id))
	if not staged.awards.is_empty():await progression.publish(int(staged.starter),[staged.awards])
