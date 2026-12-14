extends RefCounted
## Actual room game scores and original end-of-game persistence. Excluded
## external minigames never enter this authority's game registry.
const Codec = preload("res://wired_game_codec.gd")
const Highscores = preload("res://wired_highscores.gd")
const Mysql = preload("res://mysql.gd")
const KINDS := ["wf_act_give_score","wf_act_give_score_tm","wf_act_give_score_pp","wf_act_custom_addhighscore","wf_act_reset_highscores","wf_act_end_game","wf_act_stop_counter"]
var host;var highscores;var progression
var stop_timer: Callable
var counters: Dictionary = {}
var blob_jobs: Array = []
var storage_ready := false
func _init(runtime):host = runtime;highscores = Highscores.new(host.database)
func ensure_storage() -> bool:
	if storage_ready:return true
	var found: Dictionary = await host.database.query("SELECT TABLE_NAME AS table_name,ENGINE AS engine FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME IN ('users','rooms','items','items_highscore_data','room_game_scores')")
	if found.has("error"):return false
	var engines := {}
	for row in found.rows:engines[str(row.table_name)] = str(row.engine).to_lower()
	for table in ["users","rooms","items","items_highscore_data","room_game_scores"]:
		if engines.get(table,"")!="innodb":return false
	storage_ready = true;return true
func unload(room_id: int):
	blob_jobs = blob_jobs.filter(func(task):return int(task.frame.roomId)!=room_id)
	for key in counters.keys():
		if str(key).begins_with(str(room_id)+":"):counters.erase(key)
func games(room: Dictionary) -> Dictionary:
	if not room.has("native_games"):room.native_games = {}
	if room.has("native_wired_teams"):
		if not room.native_games.has("WiredGame"):room.native_games.WiredGame = {"startTime":0,"endTime":0,"teams":room.native_wired_teams}
		else:room.native_games.WiredGame.teams = room.native_wired_teams
	return room.native_games
static func total(team: Dictionary) -> int:
	var value := int(team.get("score",0))
	for member in team.get("players",{}).values():value = Highscores.int32(value+int(member.get("score",0)))
	return value
func add_score(room: Dictionary,actor: Dictionary,amount: int) -> bool:
	var player: Dictionary = actor.get("native_game_player",{});var name := str(player.get("game",""));var all := games(room)
	if player.is_empty() or not all.has(name):return false
	var team: Dictionary = all[name].teams.get(str(player.get("teamColor","")),{})
	if team.is_empty() or not is_same(team.players.get(int(actor.id)),player):return false
	player.score = maxi(0,Highscores.int32(int(player.score)+amount))
	if int(player.score)>0:player.wiredScore = Highscores.int32(int(player.get("wiredScore",0))+amount)
	host.enqueue(int(room.id),"SCORE_ACHIEVED",actor,{"points":total(team),"amountAdded":amount})
	host.rooms.runtime.emit_room(int(room.id),"games.scores",{"game":name,"teamColor":str(player.teamColor),"teamScore":int(team.get("score",0)),"totalScore":total(team),"userId":int(actor.id),"score":int(player.score)})
	return true
func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room;var kind := str(job.interaction);var config: Dictionary = job.configuration
	var identity: Dictionary = host.states[int(job.roomId)].units.get(int(job.actorId),{});var actor: Dictionary = identity.get("actor",{});var human := int(identity.get("type",0))==1
	if kind=="wf_act_give_score":
		# The installed original increments a clone of its cap map and discards
		# the clone. Both count1 and count>1 therefore keep awarding each call.
		return {"executed":human and add_score(room,actor,int(config.get("score",0)))}
	if kind=="wf_act_give_score_tm":
		var key := str(room.id)+":"+str(job.itemId)
		if not counters.has(key):counters[key] = {}
		for name in games(room):
			var game: Dictionary = room.native_games[name];var start := int(game.startTime)
			if str(room.get("native_game_states",{}).get(name,"IDLE"))!="RUNNING" or int(counters[key].get(start,0))>=int(config.get("count",0)):continue
			var team: Dictionary = game.teams.get(str(config.get("team","RED")),{})
			if team.is_empty():continue
			team.score = Highscores.int32(int(team.get("score",0))+int(config.get("score",0)));counters[key][start] = int(counters[key].get(start,0))+1
		return {"executed":true}
	if kind=="wf_act_stop_counter":
		if not stop_timer.is_valid():return {"executed":false,"error":"game_timer_authority_required"}
		for id in config.get("itemIds",[]):
			var item: Dictionary = host.rooms.cached_item(room,int(id))
			if item.is_empty() or str(item.get("interaction_type",""))!="game_timer":continue
			var stopped: Dictionary = await stop_timer.call(room,item,int(Time.get_unix_time_from_system()))
			if stopped.has("error"):return stopped
			if not host.valid(frame):return {"executed":false,"retired":true}
		return {"executed":true}
	if kind=="wf_act_end_game":
		for name in games(room).keys():
			if str(room.get("native_game_states",{}).get(name,"IDLE"))=="IDLE":continue
			var ended: Dictionary = await end_game(room,str(name),int(Time.get_unix_time_from_system()))
			if ended.has("error"):return ended
			if not host.valid(frame):break
		return {"executed":false}
	if not human:return {"executed":false}
	return await board_effect(room,actor,kind,config,frame)
func lock(room: Dictionary) -> Dictionary:
	var ids := {};ids[int(room.payload.get("ownerId",0))] = true
	for actor in room.actors.values():ids[int(actor.id)] = true
	ids.erase(0);var ordered: Array = ids.keys();ordered.sort()
	for uid in ordered:
		var user: Dictionary = await host.database.query("SELECT id,online FROM users WHERE id=%d FOR UPDATE" % int(uid))
		if user.has("error"):return {"error":"database_unavailable"}
		if user.rows.size()!=1 or str(user.rows[0].online)!="0":return {"error":"game_account_owned_by_legacy"}
	var meta: Dictionary = await host.database.query("SELECT owner_id,users FROM rooms WHERE id=%d FOR UPDATE" % int(room.id))
	if meta.has("error"):return {"error":"database_unavailable"}
	if meta.rows.size()!=1 or int(meta.rows[0].users)>0 or int(meta.rows[0].owner_id)!=int(room.payload.get("ownerId",0)):return {"error":"room_authority_changed"}
	return {}
func current(room: Dictionary,generation: int) -> bool:return host.active(int(room.id)) and is_same(host.states[int(room.id)].room,room) and int(host.states[int(room.id)].generation)==generation
func members_current(room: Dictionary,members: Dictionary) -> bool:
	for uid in members:
		if not is_same(room.actors.get(int(uid)),members[uid].actor) or int(host.rooms.runtime.membership.get(int(uid),{}).get("generation",-1))!=int(members[uid].generation):return false
	return true
func abort(error: String) -> Dictionary:await host.database.rollback();return {"executed":false,"error":error}
func board_effect(room: Dictionary,actor: Dictionary,kind: String,config: Dictionary,frame: Dictionary) -> Dictionary:
	if room.get("mutating",false):return {"executed":false,"error":"room_operation_busy"}
	room.mutating = true;var result: Dictionary = await board_transaction(room,actor,kind,config,frame);room.mutating = false;return result
func board_transaction(room: Dictionary,actor: Dictionary,kind: String,config: Dictionary,frame: Dictionary) -> Dictionary:
	if not await ensure_storage():return {"executed":false,"error":"wired_game_transaction_storage_required"}
	if (await host.database.begin()).has("error"):return {"executed":false,"error":"database_unavailable"}
	var locked: Dictionary = await lock(room)
	if locked.has("error"):return await abort(str(locked.error))
	var changes: Array = [];var now := int(Time.get_unix_time_from_system())
	if kind=="wf_act_give_score_pp":
		var text := str(config.get("message",""))
		if not preload("res://room_furniture.gd").java_integer(text) or int(text)<-10000 or int(text)>10000:await host.database.rollback();return {"executed":false}
		var staged: Dictionary = await highscores.stage_points(room,int(actor.id),int(text),now)
		if staged.has("error"):return await abort(str(staged.error))
		if not staged.get("executed",false):await host.database.rollback();return {"executed":false}
		changes.append(staged)
	else:
		for item in highscores.boards(room):
			var staged: Dictionary = await highscores.stage_reset(item) if kind=="wf_act_reset_highscores" else await highscores.stage_insert(item,[int(actor.id)],1,true,now)
			if staged.has("error"):return await abort(str(staged.error))
			changes.append(staged)
	if not host.valid(frame):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):host.rooms.invalidate(int(room.id));return {"executed":false,"error":"database_commit_uncertain"}
	highscores.apply(changes);highscores.names[int(actor.id)] = str(actor.name)
	if host.valid(frame):publish_boards(room,now)
	return {"executed":true}
func publish_boards(room: Dictionary,now: int):
	var views: Array = []
	for item in highscores.boards(room):
		item.highscore = highscores.view(item,now);views.append(item.highscore)
	host.rooms.runtime.emit_room(int(room.id),"rooms.highscores",{"items":views})
static func blob(item: Dictionary) -> Dictionary:
	var parts := str(item.get("customparams","")).split(",");var value := {"points":0,"resets":true}
	if parts.size()!=2 or not preload("res://room_furniture.gd").java_integer(parts[0]):return value
	value.points = int(parts[0]);value.resets = parts[1].nocasecmp_to("true")==0;return value
func stage_blobs(room: Dictionary,starting: bool) -> Dictionary:
	var changes: Array = []
	for item in room.payload.get("furniture",[]):
		if str(item.get("interaction_type",""))!="wf_blob" or starting and not blob(item).resets:continue
		var state := "0" if starting else "1"
		var saved: Dictionary = await host.database.query("UPDATE items SET extra_data=%s WHERE id=%d AND room_id=%d" % [Mysql.sql_text(state),int(item.id),int(room.id)])
		if saved.has("error"):return {"error":"database_unavailable"}
		changes.append({"item":item,"state":state})
	return {"changes":changes}
func apply_blobs(room: Dictionary,changes: Array):
	for change in changes:
		change.item.extra_data = str(change.state)
		host.rooms.runtime.emit_room(int(room.id),"rooms.furniture",{"itemId":int(change.item.id),"state":str(change.state)})
static func blob_toggle_allowed(room: Dictionary,item: Dictionary,from_wired: bool) -> bool:
	return from_wired and not blob(item).resets and room.get("native_game_states",{}).values().any(func(state):return str(state) in ["RUNNING","PAUSED"])
func crossing(room: Dictionary,actor: Dictionary,item_id: int,entering: bool):
	if not entering or int(actor.get("unit_type",1))!=1 or actor.get("native_game_player",{}).is_empty() or blob_jobs.size()>=4096:return
	var item: Dictionary = host.rooms.cached_item(room,item_id)
	if str(item.get("interaction_type",""))!="wf_blob" or str(item.get("extra_data",""))!="0":return
	var frame: Dictionary = host.capture(int(room.id),"CALL_STACKS",actor)
	if not frame.is_empty():blob_jobs.append({"frame":host.actor_effects.transient(frame),"actor":actor,"item":item})
func needs_work(_now: int) -> bool:return not blob_jobs.is_empty()
func step(_now: int) -> Dictionary:
	if blob_jobs.is_empty():return {}
	var task: Dictionary = blob_jobs.pop_front();var frame: Dictionary = task.frame
	if not host.valid(frame):return {"retired":true}
	var room: Dictionary = host.states[int(frame.roomId)].room
	if room.get("mutating",false):blob_jobs.push_front(task);return {"error":"room_operation_busy"}
	room.mutating = true;var result: Dictionary = await consume_blob(room,task);room.mutating = false;return result
func consume_blob(room: Dictionary,task: Dictionary) -> Dictionary:
	var item: Dictionary = task.item;var actor: Dictionary = task.actor;var frame: Dictionary = task.frame
	if not is_same(host.rooms.cached_item(room,int(item.id)),item) or str(item.get("extra_data",""))!="0" or actor.get("native_game_player",{}).is_empty():return {"unchanged":true}
	if not await ensure_storage():return {"error":"wired_game_transaction_storage_required"}
	if (await host.database.begin()).has("error"):return {"error":"database_unavailable"}
	var locked: Dictionary = await lock(room)
	if locked.has("error"):return await abort(str(locked.error))
	var saved: Dictionary = await host.database.query("UPDATE items SET extra_data='1' WHERE id=%d AND room_id=%d AND extra_data='0'" % [int(item.id),int(room.id)])
	if saved.has("error"):return await abort("database_unavailable")
	if int(saved.get("affected",0))!=1 or not host.valid(frame):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):host.rooms.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	if not host.valid(frame):return {"retired":true}
	apply_blobs(room,[{"item":item,"state":"1"}]);add_score(room,actor,int(blob(item).points))
	return {"backend":"godot","consumed":true,"itemId":int(item.id)}
func start_game(room: Dictionary,name: String,now: int,emit_trigger:=false) -> Dictionary:
	return await game_change(room,name,now,true,emit_trigger)
func end_game(room: Dictionary,name: String,now: int,emit_trigger:=false) -> Dictionary:
	return await game_change(room,name,now,false,emit_trigger)
func game_change(room: Dictionary,name: String,now: int,starting: bool,emit_trigger: bool) -> Dictionary:
	if room.get("mutating",false):return {"error":"room_operation_busy"}
	if not host.active(int(room.id)) or not games(room).has(name):return {"error":"room_game_authority_required"}
	room.mutating = true;var result: Dictionary = await game_transaction(room,name,now,starting,emit_trigger);room.mutating = false;return result
func game_transaction(room: Dictionary,name: String,now: int,starting: bool,emit_trigger: bool) -> Dictionary:
	if not await ensure_storage():return {"error":"wired_game_transaction_storage_required"}
	if not host.active(int(room.id)) or not is_same(host.states[int(room.id)].room,room):return {"error":"room_session_required"}
	var generation := int(host.states[int(room.id)].generation);var game: Dictionary = games(room)[name]
	var members := {};var teams: Dictionary = game.teams.duplicate(true)
	for team in teams.values():
		for uid in team.players:
			if room.actors.has(int(uid)):members[int(uid)] = {"actor":room.actors[int(uid)],"generation":int(host.rooms.runtime.membership.get(int(uid),{}).get("generation",-1))}
	var room_owner := int(room.payload.get("ownerId",0))
	if room.actors.has(room_owner):members[room_owner] = {"actor":room.actors[room_owner],"generation":int(host.rooms.runtime.membership.get(room_owner,{}).get("generation",-1))}
	if (await host.database.begin()).has("error"):return {"error":"database_unavailable"}
	var locked: Dictionary = await lock(room)
	if locked.has("error"):return await abort(str(locked.error))
	var changes: Array = [];var awards: Array = [];var winner := "";var totals := 0
	var highest := -2147483648
	if not starting:
		for colour in teams:
			var team: Dictionary = teams[colour];var score := total(team);totals = Highscores.int32(totals+score)
			if winner.is_empty() or score>highest:winner = str(colour);highest = score
			for uid in team.players:
				var member: Dictionary = team.players[uid]
				var sql := "INSERT INTO room_game_scores(room_id,game_start_timestamp,game_name,user_id,team_id,score,team_score) VALUES(%d,%d,%s,%d,%d,%d,%d)" % [int(room.id),int(game.startTime),Mysql.sql_text("com.eu.habbo.habbohotel.games.wired.WiredGame" if name=="WiredGame" else str(game.get("className",name))),int(uid),Codec.TEAMS.find(str(colour)),int(member.score),int(team.get("score",0))]
				if (await host.database.query(sql)).has("error"):return await abort("database_unavailable")
		if totals<=0:winner = ""
		if not winner.is_empty():
			for colour in teams:
				var team: Dictionary = teams[colour];var score := total(team);var won := str(colour)==winner
				if team.players.is_empty() or not won and score<=0:continue
				for item in highscores.boards(room):
					var staged: Dictionary = await highscores.stage_insert(item,team.players.keys(),score,won,now)
					if staged.has("error"):return await abort(str(staged.error))
					changes.append(staged)
		var owner := int(room.payload.get("ownerId",0))
		if host.authority.social.peer(owner)>0 and progression!=null:
			var author: Dictionary = await progression.awards.progress(owner,"GameAuthorExperience",totals)
			if author.has("error"):return await abort(str(author.error))
			awards.append(author)
			# Original Game.onEnd progresses owner once per winner, not winner.
			if not winner.is_empty():
				for _uid in teams[winner].players:
					var player_award: Dictionary = await progression.awards.progress(owner,"GamePlayerExperience",1)
					if player_award.has("error"):return await abort(str(player_award.error))
					awards.append(player_award)
	var blobs: Dictionary = await stage_blobs(room,starting)
	if blobs.has("error"):return await abort(str(blobs.error))
	if not current(room,generation) or not members_current(room,members):return await abort("room_session_required")
	if (await host.database.commit()).has("error"):host.rooms.invalidate(int(room.id));return {"error":"database_commit_uncertain"}
	highscores.apply(changes)
	if not current(room,generation) or not members_current(room,members):return {"backend":"godot","retired":true}
	for uid in members:highscores.names[int(uid)] = str(members[uid].actor.get("name",""))
	if starting:
		game.startTime = now;game.endTime = 0
		for team in game.teams.values():
			team.score = 0
			for member in team.players.values():member.score = 0;member.wiredScore = 0
	else:game.endTime = now
	if not room.has("native_game_states"):room.native_game_states = {}
	room.native_game_states[name] = "RUNNING" if starting or name=="WiredGame" else "IDLE"
	apply_blobs(room,blobs.changes)
	if not starting:
		if host.rooms.get("room_games")!=null:host.rooms.room_games.stopped(room,name)
		publish_boards(room,now)
		if not winner.is_empty():
			for colour in teams:
				for uid in teams[colour].players:
					if room.actors.has(int(uid)):host.enqueue(int(room.id),"CUSTOM",room.actors[int(uid)],{},"wf_trg_game_team_win" if str(colour)==winner else "wf_trg_game_team_lose")
		if progression!=null and not awards.is_empty():await progression.publish(int(room.payload.ownerId),awards)
	if emit_trigger and current(room,generation):host.enqueue(int(room.id),"GAME_STARTS" if starting else "GAME_ENDS",{})
	return {"backend":"godot","game":name,"started":starting,"winner":winner,"totalPoints":totals}
