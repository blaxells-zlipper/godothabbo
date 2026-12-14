extends RefCounted
## Banzai tile ownership, enclosed-area capture, and room teleporters.
const Pieces = preload("res://room_game_pieces.gd")
const NEIGHBOURS := [Vector2i.UP,Vector2i.DOWN,Vector2i.LEFT,Vector2i.RIGHT]
const POINTS := {"steal":"hotel.banzai.points.tile.steal","fill":"hotel.banzai.points.tile.fill","lock":"hotel.banzai.points.tile.lock"}
var host_ref: WeakRef
var host:
	get:return host_ref.get_ref()
func _init(games):host_ref = weakref(games)

static func colour_id(colour: String) -> int:return Pieces.Colours.find(colour)+1

func start(room: Dictionary) -> void:
	for tile in host.pieces(room,"battlebanzai_tile"):host.publish(room,tile,1)
	for ball in host.pieces(room,"battlebanzai_sphere"):host.publish(room,ball,1)
	room.banzai_tiles = {}
	for tile in host.pieces(room,"battlebanzai_tile"):room.banzai_tiles[Pieces.at(tile)] = tile

func step(room: Dictionary,actor: Dictionary,item: Dictionary) -> void:
	if not host.running(room,Pieces.Banzai) or str(actor.get("native_game_player",{}).get("game",""))!=Pieces.Banzai or not room.get("banzai_tiles",{}).has(Pieces.at(item)):return
	var state := int(item.extra_data)
	if state%3==2:return
	var team := str(actor.native_game_player.teamColor)
	var offset := colour_id(team)*3
	var next := state+1 if state-offset in [0,1] else offset
	var key := "steal" if next==offset else "lock" if next%3==2 else "fill"
	host.publish(room,item,next)
	host.score(room,actor,int(host.settings.get(POINTS[key],1 if key=="lock" else 0)))
	if key!="lock":return
	host.award(room,int(actor.id),"BattleBallTilesLocked")
	var enclosed := largest_enclosure(room.banzai_tiles,Pieces.at(item),offset+2)
	for tile in enclosed:
		host.publish(room,room.banzai_tiles[tile],offset+2)
	if not enclosed.is_empty():
		host.score(room,actor,int(host.settings.get(POINTS.lock,1))*enclosed.size())
		host.award(room,int(actor.id),"BattleBallTilesLocked",enclosed.size())
	if room.banzai_tiles.values().all(func(tile):return int(tile.extra_data)%3==2):host.round_full(room)

static func largest_enclosure(tiles: Dictionary,anchor: Vector2i,locked_state: int) -> Array:
	var largest := [];var searched := {}
	for delta in NEIGHBOURS:
		var origin: Vector2i = anchor+delta
		if searched.has(origin) or not tiles.has(origin) or int(tiles[origin].extra_data)%3==2:continue
		var frontier := [origin];var found := {origin:true};var closed := true;var cursor := 0
		while cursor<frontier.size():
			var current: Vector2i = frontier[cursor];cursor += 1
			for offset in NEIGHBOURS:
				var at: Vector2i = current+offset
				if not tiles.has(at):
					closed = false;continue
				var state := int(tiles[at].extra_data)
				if state==locked_state:continue
				if state%3==2:
					closed = false;continue
				if found.has(at):continue
				found[at] = true;frontier.append(at)
		searched.merge(found)
		if closed and frontier.size()>largest.size():largest = frontier
	return largest

func scoreboard(room: Dictionary) -> void:
	var winner: String = host.winner(room,Pieces.Banzai)
	if winner.is_empty():return
	for sphere in host.pieces(room,"battlebanzai_sphere"):host.publish(room,sphere,colour_id(winner)+2)

func stop(room: Dictionary,winner: String) -> void:
	for tile in host.pieces(room,"battlebanzai_tile"):
		if int(tile.extra_data)==1:host.publish(room,tile,0)
	if not winner.is_empty():
		for sphere in host.pieces(room,"battlebanzai_sphere"):host.publish(room,sphere,6+colour_id(winner))
	room.erase("banzai_tiles")

func teleporter(room: Dictionary,actor: Dictionary,source: Dictionary) -> void:
	if actor.get("p17_travel",false) or actor.has("ordinary_mount") or actor.get("mount_managed",false):return
	var others: Array = host.pieces(room,"battlebanzai_random_teleport").filter(func(item):return int(item.id)!=int(source.id))
	if others.is_empty():return
	var target: Dictionary = others[int(host.random.call(others.size()))]
	actor.p17_travel = true
	host.publish(room,source,1)
	host.schedule(room,actor,"banzai_teleport",500,{"source":int(source.id),"target":int(target.id)})

func teleport(room: Dictionary,actor: Dictionary,job: Dictionary) -> void:
	actor.erase("p17_travel")
	var source: Dictionary = host.cached(room,int(job.source))
	var target: Dictionary = host.cached(room,int(job.target))
	if not source.is_empty():host.publish(room,source,0)
	if source.is_empty() or target.is_empty() or actor.at!=Pieces.at(source):return
	host.teleport(room,actor,target)
	host.blink(room,int(target.id))
