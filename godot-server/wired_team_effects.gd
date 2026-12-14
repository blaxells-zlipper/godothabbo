extends RefCounted
## Original room WiredGame membership and installed colour-team teleports.
## This ephemeral room game is unrelated to the excluded external minigames.
const Settings = preload("res://wired_settings.gd")
const Geometry = preload("res://room_geometry.gd")
const TELEPORTS := {"wf_act_teleport_red":"RED","wf_act_teleport_green":"GREEN","wf_act_teleport_blue":"BLUE","wf_act_teleport_yellow":"YELLOW"}
const KINDS := ["wf_act_join_team","wf_act_leave_team","wf_act_teleport_red","wf_act_teleport_green","wf_act_teleport_blue","wf_act_teleport_yellow"]
var host
func _init(runtime):host = runtime
static func player(actor: Dictionary) -> Dictionary:return actor.get("native_game_player",{})
func create_game(room: Dictionary):
	if not room.has("native_wired_teams"):room.native_wired_teams = {}
	if not room.has("native_game_states"):room.native_game_states = {}
	room.native_game_states.WiredGame = "RUNNING"
func playing(actor: Dictionary,value: bool):
	# Original GuideSessionPartnerIsPlaying is private to the participant.
	host.rooms.runtime.event.emit([int(actor.peer)],"games.playing",{"playing":value,"game":"WiredGame"})
func leave(room: Dictionary,actor: Dictionary) -> bool:
	var membership := player(actor)
	if membership.is_empty() or str(membership.get("game","")) != "WiredGame":return false
	create_game(room)
	var team: Dictionary = room.native_wired_teams.get(str(membership.teamColor),{})
	if not team.is_empty():team.players.erase(int(actor.id))
	membership.score = 0;membership.wiredScore = 0;actor.erase("native_game_player")
	playing(actor,false);host.rooms.walk_effects.give(room,actor,0)
	return true
func unload(room_id: int):
	if not host.states.has(room_id):return
	var room: Dictionary = host.states[room_id].room
	var current: bool = is_same(host.rooms.runtime.rooms.get(room_id),room)
	for actor in room.actors.values():
		if current:leave(room,actor)
		else:
			var membership := player(actor)
			if str(membership.get("game","")) == "WiredGame":membership.score = 0;membership.wiredScore = 0;actor.erase("native_game_player")
func execute(job: Dictionary,frame: Dictionary,now: int) -> Dictionary:
	if not host.valid(frame):return {"executed":false,"retired":true}
	var room: Dictionary = host.states[int(job.roomId)].room;var kind := str(job.interaction)
	if TELEPORTS.has(kind):return teleport(job,frame,room,str(TELEPORTS[kind]),now)
	var identity: Dictionary = host.states[int(job.roomId)].units.get(int(job.actorId),{})
	if identity.is_empty() or int(identity.type) != 1:return {"executed":false}
	var actor: Dictionary = identity.actor
	if kind == "wf_act_leave_team":return {"executed":leave(room,actor)}
	var colour := str(job.configuration.get("teamColor","RED"));var membership := player(actor)
	if colour not in Settings.TEAMS:return {"executed":false}
	if not membership.is_empty() and str(membership.get("game","")) != "WiredGame":return {"executed":false,"error":"room_game_authority_pending"}
	create_game(room)
	if not membership.is_empty() and str(membership.teamColor) == colour:return {"executed":true}
	if not membership.is_empty():leave(room,actor)
	if not room.native_wired_teams.has(colour):room.native_wired_teams[colour] = {"players":{},"score":0}
	membership = {"game":"WiredGame","teamColor":colour,"score":0,"wiredScore":0}
	actor.native_game_player = membership;room.native_wired_teams[colour].players[int(actor.id)] = membership
	host.rooms.walk_effects.give(room,actor,39+Settings.TEAMS.find(colour));playing(actor,true)
	return {"executed":true}
func teleport(job: Dictionary,frame: Dictionary,room: Dictionary,colour: String,now: int) -> Dictionary:
	var selected: Array = host.actor_effects.selection(job,room)
	if selected.is_empty():return {"executed":false}
	var item: Dictionary = selected[host.stacks.random.randi_range(0,selected.size()-1)]
	var point := Vector2i(int(item.x),int(item.y));var tile: Dictionary = room.geometry.tiles.get(point,{})
	if tile.is_empty():return {"executed":true}
	var actors: Array = room.actors.values().filter(func(actor):return str(player(actor).get("teamColor","")) == colour and not actor.get("wired_teleporting",false))
	if host.actor_effects.pending.size()+actors.size()*2 > 4096:return {"executed":false,"error":"wired_event_capacity"}
	# The original chooses a single target for the entire team. If every
	# neighbour is blocked it retains that tile, rather than dropping players.
	var destination: Variant = host.actor_effects.destination(room,point)
	if destination != null:point = destination;tile = room.geometry.tiles[point]
	var delay := int(host.states[int(room.id)].get("teleportDelay",500))
	for actor in actors:
		host.rooms.runtime.set_idle(room,actor,false)
		actor.wired_visual_effect = 4;actor.erase("effect_due")
		host.rooms.runtime.emit_room(int(room.id),"rooms.effect",{"userId":int(actor.id),"effect":4})
		var member_frame := {"roomId":int(room.id),"generation":int(frame.generation),"actorIndex":host.unit_index(int(room.id),actor),"context":{}}
		host.actor_effects.schedule(member_frame,"restore_effect",now+delay+1000)
		# Unlike the single-user helper the installed team helpers schedule no
		# teleport lock and always stop/teleport even on the current target tile.
		host.actor_effects.pending.append({"frame":host.actor_effects.transient(member_frame),"kind":"team_teleport","due":now+delay,"target":point,"height":float(tile.stack)})
	return {"executed":true}
