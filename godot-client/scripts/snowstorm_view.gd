extends Control
const HUD_FONT = preload("res://assets/Ubuntu-b.ttf")
var controller
var art
var tracks: Dictionary = {}
var state: Dictionary = {}
var view := Transform2D.IDENTITY
var camera := Vector2.ZERO
var zoom := 1.6
var overview := false
var hover := Vector2i(-1,-1)
var pressed_at := 0
var points: Array = []
var floor_mesh: ArrayMesh
var floor_map := ""
var sprite_cache: Dictionary = {}
var now := 0.0
var empty_until := 0

func hud_rect(name: String) -> Rect2:
	var scale := .8 if size.x < 600 else 1.0
	match name:
		"exit": return Rect2(Vector2(10,10),Vector2(68,50)*scale)
		"ammo": return Rect2(Vector2(10,(size.y-260*scale)/2),Vector2(57,202)*scale)
		"make": return Rect2(Vector2(10,(size.y-260*scale)/2+202*scale),Vector2(57,58)*scale)
		"score": return Rect2(Vector2(size.x-12-188*scale,10),Vector2(188,147)*scale)
		_: return Rect2(Vector2(10,size.y-10-73*scale),Vector2(171,73)*scale)

func _ready() -> void:
	clip_contents = true
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mouse_default_cursor_shape = CURSOR_POINTING_HAND

static func iso(x: float, y: float) -> Vector2: return Vector2((x-y)*16,(x+y)*8)

func accept(data: Dictionary) -> void:
	var old_room = state.get("room")
	var room = data.get("room")
	if room is not Dictionary: state = data; return
	if old_room is not Dictionary or old_room.id != room.id or old_room.arena != room.arena: tracks.clear()
	for p in room.players:
		var id := str(p.id)
		if not tracks.has(id): tracks[id] = {"position":Vector2(p.x,p.y),"direction":int(p.direction),"route":[],"last":0.0,"walking":false}
		var track: Dictionary = tracks[id]
		for sample in p.get("trail",[]):
			if sample[0] <= track.last: continue
			append(track,Vector2(sample[1],sample[2])); track.last = sample[0]
		append(track,Vector2(p.x,p.y))
		track.target_direction = int(p.direction)
	state = data

func append(track: Dictionary, point: Vector2) -> void:
	var last: Vector2 = track.route.back() if not track.route.is_empty() else track.position
	if last.distance_to(point) > .0001: track.route.append(point)

func _process(delta: float) -> void:
	if controller == null: return
	now = controller.server_time()
	for id in tracks:
		var track: Dictionary = tracks[id]
		var remaining := 3.34*minf(.15,delta)
		track.walking = false
		while remaining > 0 and not track.route.is_empty():
			var target: Vector2 = track.route[0]
			var d: Vector2 = target-track.position
			if d.length() < .0001: track.route.pop_front(); continue
			var step := minf(d.length(),remaining)
			track.position += d.normalized()*step
			track.direction = posmod(roundi(atan2(d.y,d.x)/(PI/4))+10,8)
			track.walking = true; remaining -= step
			if step >= d.length(): track.route.pop_front()
		if not track.walking: track.direction = track.get("target_direction",track.direction)
	var own: Dictionary = controller.me()
	if not own.is_empty():
		var target: Vector2 = tracks.get(str(own.id),{}).get("position",Vector2(own.x,own.y))
		camera = camera.lerp(iso(target.x,target.y)+Vector2(0,-25),minf(1,delta*9))
	queue_redraw()

func tile_at(position: Vector2) -> Vector2i:
	var p := view.affine_inverse()*position
	return Vector2i(roundi(p.x/32+p.y/16),roundi(p.y/16-p.x/32))

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion: hover = tile_at(event.position)
	if not event is InputEventMouseButton: return
	if event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN] and event.pressed:
		zoom = clampf(zoom*(1.12 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1/1.12),.5,3); accept_event(); return
	if event.pressed: pressed_at = Time.get_ticks_msec(); return
	if not event.button_index in [MOUSE_BUTTON_LEFT,MOUSE_BUTTON_RIGHT]: return
	if hud_rect("exit").has_point(event.position): controller.request_exit(); accept_event(); return
	if hud_rect("make").has_point(event.position): controller.command("make"); accept_event(); return
	var tile := tile_at(event.position)
	var own: Dictionary = controller.me()
	var target := {}
	for entry in points:
		var screen: Vector2 = view*entry.location
		if absf(screen.x-event.position.x) < 20*zoom and event.position.y > screen.y-49*zoom and event.position.y < screen.y+5*zoom and entry.player.team != own.get("team",-1): target = entry.player
	if event.button_index == MOUSE_BUTTON_LEFT and (not target.is_empty() or event.shift_pressed):
		if int(own.get("ammo",0)) <= 0: empty_until = Time.get_ticks_msec()+1800; accept_event(); return
		var params := {"x":roundi(target.x) if not target.is_empty() else tile.x,"y":roundi(target.y) if not target.is_empty() else tile.y,"lob":2 if Time.get_ticks_msec()-pressed_at > 500 else 1 if event.shift_pressed else 0}
		controller.command("throw",params)
	else: controller.command("move",{"x":tile.x,"y":tile.y})
	accept_event()

func stop_position() -> Vector2:
	var own: Dictionary = controller.me()
	var track: Dictionary = tracks.get(str(own.get("id",0)),{})
	return track.get("position",Vector2(own.get("x",0),own.get("y",0)))

func build_floor(map: Dictionary) -> void:
	var outside: Dictionary = {}; var pending: Array[Vector2i] = []
	var width := int(map.width); var height := int(map.height)
	for y in range(height):
		for x in range(width):
			if (x == 0 or y == 0 or x == width-1 or y == height-1) and map.tiles[y][x] == "x":
				outside[Vector2i(x,y)] = true; pending.append(Vector2i(x,y))
	var index := 0
	while index < pending.size():
		var cell: Vector2i = pending[index]; index += 1
		for step in [Vector2i.UP,Vector2i.DOWN,Vector2i.LEFT,Vector2i.RIGHT]:
			var next: Vector2i = cell+step
			if next.x >= 0 and next.y >= 0 and next.x < width and next.y < height and map.tiles[next.y][next.x] == "x" and not outside.has(next):
				outside[next] = true; pending.append(next)
	var water: Dictionary = {}
	for y in range(height):
		for x in range(width):
			if map.tiles[y][x] in ["x","w"] and not outside.has(Vector2i(x,y)): water[Vector2i(x,y)] = true
	var vertices := PackedVector3Array(); var colors := PackedColorArray(); var indices := PackedInt32Array()
	for y in range(height):
		for x in range(width):
			if outside.has(Vector2i(x,y)): continue
			var bridge: bool = not water.has(Vector2i(x,y)) and ((water.has(Vector2i(x-1,y)) and water.has(Vector2i(x+1,y))) or (water.has(Vector2i(x,y-1)) and water.has(Vector2i(x,y+1))))
			var color := Color("d4eff4") if water.has(Vector2i(x,y)) else Color("d9b55c") if bridge else Color.WHITE
			var p := iso(x,y)
			var base := vertices.size()
			for delta in [Vector2(0,-8),Vector2(16,0),Vector2(0,8),Vector2(-16,0)]: vertices.append(Vector3(p.x+delta.x,p.y+delta.y,0)); colors.append(color)
			indices.append_array(PackedInt32Array([base,base+1,base+2,base,base+2,base+3]))
	var arrays := []; arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices; arrays[Mesh.ARRAY_COLOR] = colors; arrays[Mesh.ARRAY_INDEX] = indices
	floor_mesh = ArrayMesh.new()
	if not vertices.is_empty(): floor_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
	floor_map = str(map.id)

func atlas_sprite(name: String, layer: String, direction: int, frame: int, position: Vector2, alpha := 1.0) -> void:
	var key := "%s:%s:%d:%d" % [name,layer,direction,frame]
	if not sprite_cache.has(key):
		var meta: Dictionary = art.manifest.get(name,{})
		if meta.is_empty(): return
		var visual := {}
		for definition in meta.visualizations:
			if int(definition.size) == 64: visual = definition; break
		var directions: Dictionary = visual.get("directions",{"0":{}})
		if not directions.has(str(direction)): direction = int(directions.keys()[0])
		var asset_key := "%s_64_%s_%d_%d" % [name,layer,direction,frame]
		var asset: Dictionary = meta.assets.get(asset_key,meta.assets.get("%s_64_%s_%d_0" % [name,layer,direction],{}))
		if asset.is_empty(): return
		var region: Dictionary = meta.spritesheet.frames.get(name+"_"+asset.get("source",asset_key),{}).get("frame",{})
		var flip := false
		if region.is_empty() and name == "snst_fence" and direction == 2:
			asset_key = "%s_64_%s_0_%d" % [name,layer,frame]
			asset = meta.assets.get(asset_key,meta.assets.get("%s_64_%s_0_0" % [name,layer],{}))
			region = meta.spritesheet.frames.get(name+"_"+asset.get("source",asset_key),{}).get("frame",{}); flip = true
		if region.is_empty(): return
		var texture := AtlasTexture.new(); texture.atlas = art.image(name+".png"); texture.region = Rect2(region.x,region.y,region.w,region.h)
		sprite_cache[key] = {"texture":texture,"position":Vector2(-asset.x,-asset.y),"scale":1.0 if name == "snst_fence" else .5,"flip":flip}
	var s: Dictionary = sprite_cache[key]
	var scale: float = s.scale
	draw_set_transform_matrix(view*Transform2D(0,Vector2(-scale,scale) if s.flip else Vector2.ONE*scale,0,position))
	draw_texture(s.texture,s.position,Color(1,1,1,alpha))
	draw_set_transform_matrix(view)

func object(o: Dictionary, room: Dictionary) -> void:
	if o.get("background",false) or o.asset == "hidden": return
	var p := iso(o.x,o.y)
	if o.asset == "machine":
		var stock := clampi(floori(room.get("machines",{}).get("%d,%d" % [o.x,o.y],{}).get("stock",0)),0,5)
		for layer in ["sd","a","b"]:
			var name := "s_snowball_machine_32_sd" if layer == "sd" else "s_snowball_machine_32_%s_0_%d" % [layer,stock if layer == "a" else 1 if stock == 1 else 0]
			var asset: Dictionary = art.manifest.machine.get(name,{})
			var texture: Texture2D = art.image(name+".png")
			if texture != null and not asset.is_empty(): draw_texture(texture,p-Vector2(asset.x,asset.y),Color(1,1,1,.18 if layer == "sd" else 1))
		return
	var meta: Dictionary = art.manifest.get(o.asset,{})
	if meta.is_empty(): return
	var visual := {}
	for entry in meta.visualizations:
		if int(entry.size) == 64: visual = entry; break
	atlas_sprite(o.asset,"sd",int(o.get("direction",0)),0,p,.25)
	var layers := range(int(visual.get("layerCount",0)))
	layers.sort_custom(func(a,b):return visual.get("layers",{}).get(str(a),{}).get("z",0) < visual.get("layers",{}).get(str(b),{}).get("z",0))
	for layer in layers:
		var hit: Dictionary = room.get("objectHits",{}).get("%d,%d" % [o.x,o.y],{})
		var frame := mini(2,int(hit.get("count",0))) if o.asset == "snst_tree1" and layer == 1 else 0
		atlas_sprite(o.asset,String.chr(97+layer),int(o.get("direction",0)),frame,p)
	if o.height > 1 and o.asset != "snst_tree1":
		for level in range(1,int(o.height)): atlas_sprite(o.asset,"a",int(o.get("direction",0)),0,p-Vector2(0,level*13))

func uniform(p: Dictionary, location: Vector2) -> void:
	var team: Dictionary = art.manifest.uniforms[int(p.team)]
	var action := "std"; var animation := ""; var frame := 0
	if p.stun > now: action = "swdie"; frame = clampi(floori((now-(p.stun-5))*5),0,1)+(2 if p.get("fallBack",false) else 0); animation = "SnowWarDieBack" if p.get("fallBack",false) else "SnowWarDieFront"
	elif p.making > now: action = "swpick"; animation = "SnowWarPick"
	elif now-p.lastThrow < .4: action = "swthrow"; frame = 0 if now-p.lastThrow < .12 else 1; animation = "SnowWarThrow"
	elif p.get("walking",false): action = "swrun"; frame = [3,2,1,0][int(now*10)%4]; animation = "SnowWarRun"
	var dir := int(p.direction); var body_dir := 6-dir if dir in [4,5,6] else dir; var flip := dir in [4,5,6]
	var key := "sh_%s_ch_%d_%d_%d" % [action,20000+int(p.team),body_dir,frame]
	var asset: Dictionary = team.get(key,{})
	for _n in range(4):
		if not asset.has("link"): break
		flip = flip != bool(asset.get("flip",false)); key = asset.link; asset = team.get(key,{})
	if asset.is_empty(): return
	var texture: Texture2D = art.image(asset.file)
	if texture == null: return
	var alpha := .5+.3*sin(now*16) if p.immune > now else 1.0
	draw_set_transform_matrix(view*Transform2D(0,Vector2(-1,1) if flip else Vector2.ONE,0,location))
	draw_texture(texture,Vector2(-16-asset.offset[0],-asset.offset[1]),Color(1,1,1,alpha))
	draw_set_transform_matrix(view)
	if action == "swdie" and frame%2 == 1: return
	var offsets = art.manifest.animationOffsets.get(animation,{})
	var delta := Vector2.ZERO
	var direction_offsets = offsets.get(str(frame%2 if action == "swdie" else frame),{}) if offsets is Dictionary else offsets[frame] if frame < offsets.size() else {}
	var offset = direction_offsets.get(str(dir),[0,0]) if direction_offsets is Dictionary else direction_offsets[dir] if dir < direction_offsets.size() else [0,0]
	delta = Vector2(offset[0],offset[1])*.5
	var head_basis := Transform2D(0,Vector2.ONE,0,location+Vector2(0,-20)+delta)
	if action == "swdie":
		var side := int(key.get_slice("_",4))
		var poses := [[1,-22,0],[20,-10,63],[-5,-20,0],[-20,8,-117]] if side == 0 else [[5,-21,0],[20,8,117],[-5,-20,0],[-20,-10,-63]]
		var pose: Array = poses[frame]
		head_basis = Transform2D(0,Vector2(-1,1) if flip else Vector2.ONE,0,location)*Transform2D(deg_to_rad(pose[2]),Vector2(pose[0],pose[1]))
		dir = side
	var actor = art.avatar(p.figure)
	var neck: Vector2 = art.head_neck(dir)
	for layer in actor.render_layers(dir,false,0):
		if layer.group != "head": continue
		var pos: Vector2 = (layer.position-neck)*.5
		if layer.flip: pos.x += layer.texture.get_width()*.5
		draw_set_transform_matrix(view*head_basis*Transform2D(0,Vector2(-.5,.5) if layer.flip else Vector2.ONE*.5,0,pos))
		draw_texture(layer.texture,Vector2.ZERO,layer.color*Color(1,1,1,alpha))
	draw_set_transform_matrix(view)

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO,size),Color("f7fcfd"))
	var room: Dictionary = controller.state.room if controller != null and controller.state.get("room") is Dictionary else {}
	var map: Dictionary = room.get("map",{})
	if map.is_empty(): return
	if floor_map != str(map.id): build_floor(map)
	view = Transform2D(0,Vector2.ONE*zoom,0,size/2-camera*zoom)
	draw_set_transform_matrix(view)
	if floor_mesh != null: draw_mesh(floor_mesh,null)
	if hover.x >= 0:
		var p := iso(hover.x,hover.y)
		draw_colored_polygon(PackedVector2Array([p+Vector2(0,-8),p+Vector2(16,0),p+Vector2(0,8),p+Vector2(-16,0)]),Color(.5,.8,1,.4))
	var entries: Array = []; points.clear()
	for o in map.objects: entries.append({"depth":o.x+o.y+.1,"object":o})
	for source in room.players:
		var p: Dictionary = source.duplicate()
		var track: Dictionary = tracks.get(str(p.id),{})
		var pos: Vector2 = track.get("position",Vector2(p.x,p.y))
		p.walking = track.get("walking",false); p.direction = track.get("direction",p.direction)
		entries.append({"depth":pos.x+pos.y+.5,"player":p,"location":iso(pos.x,pos.y)})
	entries.sort_custom(func(a,b):return a.depth < b.depth)
	for entry in entries:
		if entry.has("object"): object(entry.object,room)
		else:
			var p: Dictionary = entry.player
			var pos: Vector2 = entry.location
			uniform(p,pos); points.append(entry)
			if str(p.id) == str(controller.state.get("me",0)):
				draw_colored_polygon(PackedVector2Array([pos+Vector2(-3,-67),pos+Vector2(3,-67),pos+Vector2(0,-59)]),Color("78cdf1"))
	for ball in room.get("balls",[]):
		var t := clampf((now-ball.start)/maxf(.001,ball.end-ball.start),0,1)
		var pos := iso(lerpf(ball.sx,ball.tx,t),lerpf(ball.sy,ball.ty,t))
		var z: float = (6 if ball.lob == 2 else 4 if ball.lob == 1 else .6)*sin(PI*t)
		var texture: Texture2D = art.image("snowball_small.png")
		if texture != null: draw_texture(texture,pos-Vector2(3,15+z*13))
	for splash in room.get("splashes",[]):
		var texture: Texture2D = art.image("snowball_splash_%d.png" % clampi(1+floori((now-splash.at)*7),1,3))
		if texture != null: draw_texture(texture,iso(splash.x,splash.y)-Vector2(0,splash.z*13)-texture.get_size()/2)
	draw_set_transform_matrix(Transform2D.IDENTITY)
	draw_hud(room)

func ui_image(file: String, rect: Rect2, alpha := 1.0) -> void:
	var texture: Texture2D = art.image(file+".png")
	if texture != null: draw_texture_rect(texture,rect,false,Color(1,1,1,alpha))

func ui_text(text: String, position: Vector2, width: float, font_size: int, outline := Color("155775")) -> void:
	var font: Font = HUD_FONT
	var x := position.x+(width-font.get_string_size(text,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size).x)/2
	for offset in [Vector2(-1,0),Vector2(1,0),Vector2(0,-1),Vector2(0,1)]: draw_string(font,Vector2(x,position.y)+offset,text,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size,outline)
	draw_string(font,Vector2(x,position.y),text,HORIZONTAL_ALIGNMENT_LEFT,-1,font_size,Color.WHITE)

func draw_hud(room: Dictionary) -> void:
	var own: Dictionary = controller.me()
	if own.is_empty(): return
	var scale: float = hud_rect("ammo").size.x/57
	var timer := hud_rect("score")
	ui_image("ui_exit_up",hud_rect("exit"))
	ui_image("ui_timer_and_points",timer)
	var scores: Array = room.get("score",[0,0])
	ui_text(str(int(scores[0])),timer.position+Vector2(29,66)*scale,56*scale,roundi(21*scale))
	ui_text(str(int(scores[1])),timer.position+Vector2(104,66)*scale,56*scale,roundi(21*scale),Color("e46c66"))
	var remaining := maxi(0,ceili(float(room.get("ends",0))-now))
	ui_text("%d:%02d" % [remaining/60,remaining%60],timer.position+Vector2(0,126)*scale,188*scale,roundi(25*scale))
	var ammo_rect := hud_rect("ammo")
	ui_image("ui_ball_indicator_bg",ammo_rect)
	var ammo := clampi(int(own.get("ammo",0)),0,5)
	for index in range(ammo): ui_image("ui_ball",Rect2(ammo_rect.position+Vector2(14,14+(4-index)*36)*scale,Vector2(30,30)*scale))
	var making: bool = ammo < 5 and own.get("stun",0) <= now and own.get("making",0) > now
	if making: ui_image("load_%d" % (int(now*10)%8+1),Rect2(ammo_rect.position+Vector2(14,14+(4-ammo)*36)*scale,Vector2(30,30)*scale))
	elif ammo == 0 and Time.get_ticks_msec() < empty_until: ui_image("ui_no_balls_%d" % [1,2,3,4,3,2][int(now*13)%6],Rect2(ammo_rect.position+Vector2(14,14)*scale,Vector2(29,173)*scale))
	ui_image("ui_make_balls_up",hud_rect("make"),.55 if ammo >= 5 or making else 1)
	var own_rect := hud_rect("own")
	ui_image("ui_me_bg",own_rect)
	ui_image("ui_me_health_%d" % clampi(int(own.get("hp",5)),0,5),Rect2(own_rect.position+Vector2(73,14)*scale,Vector2(8,46)*scale))
	ui_text(str(int(own.get("score",0))),own_rect.position+Vector2(100,46)*scale,57*scale,roundi(23*scale))
	var actor = art.avatar(own.figure)
	var neck: Vector2 = art.head_neck(2)
	for layer in actor.render_layers(2,false,0):
		if layer.group != "head": continue
		var p: Vector2 = own_rect.position+Vector2(33,61)*scale+(layer.position-neck)*scale
		if layer.flip: p.x += layer.texture.get_width()*scale
		draw_set_transform(p,0,Vector2(-scale,scale) if layer.flip else Vector2.ONE*scale)
		draw_texture(layer.texture,Vector2.ZERO,layer.color)
	draw_set_transform_matrix(Transform2D.IDENTITY)
	if room.get("status","") == "countdown": ui_text(str(maxi(1,ceili(room.get("starts",now)-now))),Vector2(0,size.y*.5),size.x,85,Color("b27a20"))
