extends Control
const TEAM_COLORS := [Color("ea4841"),Color("4ba6eb"),Color("f1d548"),Color("65b841")]
const POWER_NAMES := ["","lghtbulb","spring","flashlght","cannon","pinbox","harlequin","bomb","drill","qstnmark"]
var controller
var art
var hover := Vector2i(-1,-1)
var view := Transform2D.IDENTITY
var room: Dictionary = {}
var now := 0.0
var effect_nodes: Dictionary = {}
var effect_material: CanvasItemMaterial

func _ready() -> void:
	clip_contents = true
	mouse_default_cursor_shape = CURSOR_POINTING_HAND
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST

func height_at(x: int, y: int) -> float:
	var rows: Array = room.get("map",{}).get("heightmap",[])
	if y < 0 or y >= rows.size() or x < 0 or x >= rows[y].length(): return 0
	return float(str(rows[y][x])) if str(rows[y][x]).is_valid_int() else 0.0

func point(x: float, y: float, z = null) -> Vector2:
	var map: Dictionary = room.get("map",{})
	var graphic: Dictionary = art.manifest.images.get(map.get("art",""),{})
	var base := (Vector2(760,520)-Vector2(graphic.get("width",0),graphic.get("height",0)))/2
	var offset: Array = map.get("offset",[0,0])
	var delta := Vector2.ZERO
	var fx := floori(x); var fy := floori(y); var u := x-fx; var v := y-fy
	for cell in [[fx,fy,(1-u)*(1-v)],[fx+1,fy,u*(1-v)],[fx,fy+1,(1-u)*v],[fx+1,fy+1,u*v]]:
		for region in map.get("visualRegions",[]):
			var bounds: Array = region.rect
			if cell[0] >= bounds[0] and cell[1] >= bounds[1] and cell[0] <= bounds[2] and cell[1] <= bounds[3]:
				delta += Vector2(region.offset[0],region.offset[1])*cell[2]; break
	return base+Vector2(offset[0]+(x-y)*16,offset[1]+(x+y)*8-float(z if z != null else height_at(roundi(x),roundi(y)))*map.get("heightUnit",8))+delta

func tile_at(position: Vector2) -> Vector2i:
	if room.get("map",{}).is_empty(): return Vector2i(-1,-1)
	var local := view.affine_inverse()*position
	var map: Dictionary = room.map
	var best := Vector2i(-1,-1); var distance := 1.01
	for y in range(int(map.height)):
		for x in range(int(map.width)):
			if not str(map.heightmap[y][x]).is_valid_int() and map.mask[y][x] != "1": continue
			var p := local-point(x,y)-Vector2.ONE
			var d := absf(p.x/16)+absf(p.y/8)
			if d < distance: best = Vector2i(x,y); distance = d
	return best

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion: hover = tile_at(event.position)
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var tile := tile_at(event.position)
		if tile.x >= 0: controller.command("move",{"x":tile.x,"y":tile.y})
		accept_event()

func sprite(name: String, position: Vector2, tint := Color.WHITE, centered := false) -> void:
	var s: Dictionary = art.sprite(name)
	if s.is_empty(): return
	if centered: position -= Vector2(s.size.x/2,s.size.y)
	draw_texture(s.texture,position.round(),tint)

func person(p: Dictionary, location: Vector2, frame: int) -> void:
	var effect: String = p.get("effect","normal")
	var moving: bool = p.get("walking",false)
	var curve := [0,-.5,-1,-1.2,-1,-.5,0] if moving else [0,-.3,-.4,-.5,-.4,-.1]
	var bounce: float = 7 if effect == "broken" else 0 if effect in ["stun","broken"] else curve[frame%curve.size()]*10-(7 if effect == "spring" else 0)-p.get("lift",0)
	var color: Color = TEAM_COLORS[int(p.team)]
	var shadow: Transform2D = view*Transform2D(0,Vector2(1,.4),0,location+Vector2(0,1))
	draw_set_transform_matrix(shadow); draw_circle(Vector2.ZERO,9,Color(0,0,0,.3))
	draw_set_transform_matrix(view)
	if effect != "broken": sprite("sh_wlk_bl_001_1_"+str([0,1,3][frame%3]),location+Vector2(-1,bounce-1),color,true)
	var actor = art.avatar(p.figure)
	for layer in actor.render_layers(int(p.direction),false,0,"sit"):
		var pos: Vector2 = location+Vector2(0,bounce+2)+layer.position*.5
		var scale := Vector2(-.5,.5) if layer.flip else Vector2(.5,.5)
		if layer.flip: pos.x += layer.texture.get_width()*.5
		draw_set_transform_matrix(view*Transform2D(0,scale,0,pos))
		draw_texture(layer.texture,Vector2.ZERO,layer.color)
	draw_set_transform_matrix(view)
	if effect in ["stun","broken"]: sprite("bb2_stunned_0_"+str(frame%4),location+Vector2(0,bounce-33),Color.WHITE,true)
	if str(p.id) == str(controller.state.get("me",0)):
		draw_colored_polygon(PackedVector2Array([location+Vector2(-4,bounce-63),location+Vector2(4,bounce-63),location+Vector2(0,bounce-57)]),Color.WHITE)

func sample() -> Dictionary:
	var source: Dictionary = controller.state.get("room",{}) if controller.state.get("room") != null else {}
	var result: Dictionary = source.duplicate()
	var frames: Array = controller.frames
	if frames.is_empty(): return result
	var a: Dictionary = frames[0]; var b: Dictionary = a
	var stamp := now-.2
	for frame in frames:
		if frame.at <= stamp: a = frame
		else: b = frame; break
		b = a
	var blend := clampf((stamp-a.at)/(b.at-a.at),0,1) if b.at > a.at else 0.0
	result.merge(a,true)
	var players: Array = []
	for player in a.players:
		var p: Dictionary = player.duplicate()
		var next: Dictionary = p
		for q in b.players:
			if str(q.id) == str(p.id): next = q; break
		var start := Vector2(p.x,p.y); var end := Vector2(next.x,next.y)
		var t := blend
		p.walking = start != end and t > 0 and t < 1
		if p.has("motion") and stamp >= p.motion.started and not p.get("effect","") in ["stun","broken","flying"]:
			start = Vector2(p.motion.from[0],p.motion.from[1]); end = Vector2(p.motion.to[0],p.motion.to[1])
			t = clampf((stamp-p.motion.started)/maxf(.001,p.motion.ends-p.motion.started),0,1)
			p.walking = t > 0 and t < 1
		if p.has("flight") and stamp >= p.flight.started and stamp < p.flight.ends:
			start = Vector2(p.flight.from[0],p.flight.from[1]); end = Vector2(p.flight.to[0],p.flight.to[1])
			t = clampf((stamp-p.flight.started)/maxf(.001,p.flight.ends-p.flight.started),0,1)
			p.lift = 40*sin(PI*t); p.walking = false
		p.render_x = lerpf(start.x,end.x,t); p.render_y = lerpf(start.y,end.y,t)
		p.render_z = lerpf(height_at(roundi(start.x),roundi(start.y)),height_at(roundi(end.x),roundi(end.y)),t)
		if start != end: p.direction = posmod(roundi(atan2(end.y-start.y,end.x-start.x)/(PI/4))+10,8)
		players.append(p)
	result.players = players
	return result

func _process(_delta: float) -> void:
	if controller == null: return
	now = controller.server_time()
	room = sample()
	update_effects()
	queue_redraw()

func update_effects() -> void:
	var active := {}
	if effect_material == null:
		effect_material = CanvasItemMaterial.new(); effect_material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	for effect in room.get("effects",[]):
		var key := "%s:%s:%s:%s" % [effect.type,effect.x,effect.y,effect.until]
		active[key] = true
		var name: String = POWER_NAMES[int(effect.type)]
		var prefix := "bb2_efct_pu_"+name+"_"
		var keys: Array = art.manifest.images.keys().filter(func(id):return id.begins_with(prefix))
		keys.sort()
		if keys.is_empty(): continue
		var age := clampf(now-(float(effect.until)-1),0,.999)
		var sprite_name: String = "bb2_efct_pu_%s_%d_0" % [name,int(effect.get("direction",0))] if int(effect.type) in [3,4] else keys[mini(keys.size()-1,floori(age*keys.size()))]
		var sprite: Dictionary = art.sprite(sprite_name)
		if sprite.is_empty(): continue
		if not effect_nodes.has(key):
			var node := Sprite2D.new(); node.centered = false; node.material = effect_material; node.z_index = 1
			add_child(node); effect_nodes[key] = node
		var node: Sprite2D = effect_nodes[key]
		node.texture = sprite.texture; node.position = view*point(effect.x,effect.y)
		node.scale = view.get_scale(); node.offset = Vector2(-sprite.size.x/2,-sprite.size.y)
	for key in effect_nodes.keys():
		if not active.has(key): effect_nodes[key].queue_free(); effect_nodes.erase(key)

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO,size),Color("216773"))
	if room.get("map",{}).is_empty(): return
	var map: Dictionary = room.map
	var bg: Dictionary = art.sprite(map.art)
	if bg.is_empty(): return
	var zoom := minf(size.x/bg.size.x,size.y/bg.size.y)
	var base: Vector2 = (Vector2(760,520)-bg.size)/2
	view = Transform2D(0,Vector2.ONE*zoom,0,(size-bg.size*zoom)/2-base*zoom)
	draw_set_transform_matrix(view)
	sprite(map.art,base)
	for tile in room.get("tiles",[]):
		if tile[2] >= 0 and tile[3] > 0: sprite("tile%d_%d" % [int(tile[2])+1,int(tile[3])],point(tile[0],tile[1])+Vector2(-14,-6))
	if hover.x >= 0:
		var p := point(hover.x,hover.y)+Vector2.ONE
		draw_polyline(PackedVector2Array([p+Vector2(0,-8),p+Vector2(16,0),p+Vector2(0,8),p+Vector2(-16,0),p+Vector2(0,-8)]),Color.WHITE,1)
	var entries: Array = []
	for power in room.get("powers",[]): entries.append({"depth":power.x+power.y,"power":power})
	for pin in room.get("pins",[]): entries.append({"depth":pin.x+pin.y,"pin":pin})
	for player in room.get("players",[]): entries.append({"depth":player.get("render_x",player.x)+player.get("render_y",player.y)+.1,"player":player})
	entries.sort_custom(func(a,b):return a.depth < b.depth)
	var frame := int(now*10)
	for entry in entries:
		if entry.has("player"):
			var p: Dictionary = entry.player
			person(p,point(p.get("render_x",p.x),p.get("render_y",p.y),p.get("render_z",height_at(roundi(p.x),roundi(p.y)))),frame)
		elif entry.has("pin"): sprite("s_bb2_pu_pins_a_0_1_1_0_0",point(entry.pin.x,entry.pin.y),Color.WHITE,true)
		else:
			var p: Dictionary = entry.power
			var prefix: String = "s_bb2_pu_"+POWER_NAMES[int(p.type)]+"_a_0_1_1_0_"
			var keys: Array = art.manifest.images.keys().filter(func(key):return key.begins_with(prefix))
			keys.sort_custom(func(a,b):return int(a.trim_prefix(prefix)) < int(b.trim_prefix(prefix)))
			sprite(keys[frame%keys.size()] if not keys.is_empty() else "bb2_pickup_0_"+str(int(p.type)-1),point(p.x,p.y),Color.WHITE,true)
	draw_set_transform_matrix(Transform2D.IDENTITY)
