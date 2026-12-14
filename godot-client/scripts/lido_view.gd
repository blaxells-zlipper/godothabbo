extends Control
const Motion = preload("res://scripts/minigame_motion.gd")
var controller
var art
var hover := Vector2i(-1,-1)
var view := Transform2D.IDENTITY
var area := "diving"
var now := 0.0
var held_keys: Dictionary = {}
var run_revision := 0
var suit_prompted: Dictionary = {}
var scenery: Dictionary = {}
var waterline := INF
var monitor_mode := false
var monitor: SubViewport

func _ready() -> void:
	clip_contents = true
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mouse_default_cursor_shape = CURSOR_POINTING_HAND
	if not monitor_mode:
		monitor = SubViewport.new(); monitor.size = Vector2i(722,558)
		monitor.render_target_update_mode = SubViewport.UPDATE_DISABLED
		add_child(monitor)
		var scene = get_script().new()
		scene.monitor_mode = true; scene.controller = controller; scene.art = art; scene.size = Vector2(722,558)
		monitor.add_child(scene)

func _process(_delta: float) -> void:
	if controller == null: return
	now = controller.server_time()
	queue_redraw()

func hold_run(key: String, pressed: bool) -> void:
	var was := not held_keys.is_empty()
	if pressed: held_keys[key] = true
	else: held_keys.erase(key)
	if was != not held_keys.is_empty():
		run_revision += 1
		controller.command("run",{"pressed":not held_keys.is_empty(),"revision":run_revision})

func key_input(event: InputEventKey) -> void:
	if event.echo: return
	if controller.window.gui_get_focus_owner() is LineEdit: return
	var keys := {KEY_A:"a",KEY_D:"d",KEY_W:"w",KEY_E:"e",KEY_S:"s",KEY_Z:"z",KEY_X:"x",KEY_SPACE:"space"}
	if not keys.has(event.keycode): return
	var dive = controller.state.get("dive")
	if dive is not Dictionary or int(dive.user) != int(controller.state.get("me",0)): return
	var key: String = keys[event.keycode]
	if key in ["a","d"]: hold_run(key,event.pressed)
	if event.pressed: controller.command("key",{"key":key})
	controller.window.set_input_as_handled()

func height_at(room: Dictionary, x: int, y: int):
	if y < 0 or y >= room.heights.size() or x < 0 or x >= room.heights[y].length(): return null
	var value := str(room.heights[y][x])
	return float(value) if value.is_valid_int() else null

func point(room: Dictionary, x: float, y: float, z = null) -> Vector2:
	var g: Dictionary = room.geometry
	if z == null: z = height_at(room,roundi(x),roundi(y))
	return Vector2(g.offsetx+16+(x-y)*g.factorx/2,g.offsety-2+(x+y)*g.factory/2-float(z if z != null else 0)*g.factorh)

func tile_at(screen: Vector2) -> Vector2i:
	if area == "tower": return Vector2i(-1,-1)
	var local := view.affine_inverse()*screen
	if area == "pool" and Rect2(35,95,60,65).has_point(local): return Vector2i(0,25)
	if area == "diving" and Rect2(548,177,22,40).has_point(local): return Vector2i(26,4)
	var room: Dictionary = art.manifest.rooms[area]
	var best := Vector2i(-1,-1); var distance := 1.25
	for y in range(room.heights.size()):
		for x in range(room.heights[y].length()):
			if height_at(room,x,y) == null: continue
			var delta := local-point(room,x,y)
			var d := absf(delta.x/16)+absf(delta.y/8)
			if d < distance: best = Vector2i(x,y); distance = d
	return best

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion: hover = tile_at(event.position)
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var tile := tile_at(event.position)
		if tile.x >= 0: controller.command("move",{"x":tile.x,"y":tile.y})
		accept_event()

func sprite(name: String, position: Vector2, color := Color.WHITE, flip := false, basis := Transform2D.IDENTITY) -> void:
	var s: Dictionary = art.sprite(name)
	if s.is_empty(): return
	flip = flip != s.flip
	draw_set_transform_matrix(view*basis*Transform2D(0,Vector2(-1,1) if flip else Vector2.ONE,0,position.round()))
	var bottom: float = (basis*position).y-s.reg.y+s.size.y
	if waterline < bottom:
		var height := maxf(0,s.size.y-(bottom-waterline))
		if height > 0: draw_texture_rect_region(s.texture,Rect2(-s.reg,Vector2(s.size.x,height)),Rect2(0,0,s.size.x,height),color)
	else: draw_texture(s.texture,-s.reg,color)
	draw_set_transform_matrix(view)

func layers(room: Dictionary) -> Array:
	if scenery.has(room.area): return scenery[room.area].duplicate()
	var result: Array = []
	for f in room.furniture:
		var p := point(room,f.x,f.y,f.z)
		for layer in ["a","b"]:
			var name := "%s_%s_0_%d_0" % [f.sprite,layer,int(f.dir)]
			if not art.sprite(name).is_empty(): result.append({"name":name,"position":p+Vector2(-16,2),"depth":(f.x+f.y)*1000+(1 if layer == "b" else 0)})
	for e in room.elements:
		if e.get("id","") in ["floor","vesi1","vesi2","cam1","pool_clickarea","noswimthere","hiliter"] or str(e.member).begins_with("splash") or str(e.member).begins_with("big_splash") or e.member == "ClickAreaMask": continue
		var depth: float = e.get("locZ",e.y*125)
		if e.member == "verhot auki":
			var image: Dictionary = art.sprite(e.member)
			if not image.is_empty(): depth = (e.y-image.reg.y+image.size.y-room.geometry.offsety+2+7*room.geometry.factorh)/8*1000+500
		result.append({"name":e.member,"position":Vector2(e.x,e.y),"flip":e.get("flipH",false),"depth":depth})
	scenery[room.area] = result
	return result.duplicate()

func pose(player: Dictionary, location: Vector2, action := "std", frame := 0, up := true, dir := 2) -> void:
	var cast: int = [0,1,2,3,2,1,0,7][posmod(dir,8)]
	var flip := dir in [4,5,6]
	var actor = art.avatar(player.figure)
	var skin := Color("efc994")
	for part in actor.parts:
		if part.type == "hd" or part.type == "bd": skin = part.color; break
	var basis := Transform2D(0,Vector2(1,1 if up else -1),0,location+Vector2(0,0 if up else 0))
	var resolve := func(part: String) -> String:
		for key in ["sh_%s_%s_s01_%d_%d" % [action,part,cast,frame],"sh_%s_%s_s01_%d_0" % [action,part,cast],"sh_std_%s_s01_%d_0" % [part,cast]]:
			if not art.sprite(key).is_empty(): return key
		return ""
	var part_basis := basis*Transform2D(0,Vector2(-1,1) if flip else Vector2.ONE,0,Vector2(26 if flip else -26,-56))
	for part in ["bd","lh"]: sprite(resolve.call(part),Vector2(10,52),skin,false,part_basis)
	var head_dir := 6 if action == "jus" and frame == 2 else dir
	var neck: Vector2 = art.head_neck(head_dir)
	for layer in actor.render_layers(head_dir,false,0):
		if layer.group != "head": continue
		var pos: Vector2 = (layer.position-neck)*.5+Vector2(0,-29)
		if layer.flip: pos.x += layer.texture.get_width()*.5
		draw_set_transform_matrix(view*basis*Transform2D(0,Vector2(-.5,.5) if layer.flip else Vector2.ONE*.5,0,pos))
		draw_texture(layer.texture,Vector2.ZERO,layer.color)
	for part in ["ch","rh"]: sprite(resolve.call(part),Vector2(10,52),Color(player.get("suit","#de3d35")) if part == "ch" else skin,false,part_basis)
	draw_set_transform_matrix(view)

func person(player: Dictionary, room: Dictionary) -> void:
	var motion := Motion.lido_position(player,now)
	var pos: Vector2 = motion.position
	var z0 = height_at(room,roundi(motion.from.x),roundi(motion.from.y))
	var z1 = height_at(room,roundi(motion.to.x),roundi(motion.to.y))
	var z := lerpf(float(z0 if z0 != null else 0),float(z1 if z1 != null else 0),motion.t)
	var p := point(room,pos.x,pos.y,z)
	var frame := int(now*10)%4 if motion.walking else 0
	if player.get("swimsuit",false):
		waterline = p.y-18 if z < 7 else INF
		pose(player,p,("swm" if motion.walking else "sws") if z < 7 else ("wlk" if motion.walking else "std"),frame,true,motion.direction)
		waterline = INF
	else:
		var actor = art.avatar(player.figure)
		for layer in actor.render_layers(motion.direction,motion.walking,frame):
			var position: Vector2 = p+layer.position*.5
			if layer.flip: position.x += layer.texture.get_width()*.5
			draw_set_transform_matrix(view*Transform2D(0,Vector2(-.5,.5) if layer.flip else Vector2.ONE*.5,0,position))
			draw_texture(layer.texture,Vector2.ZERO,layer.color)
		draw_set_transform_matrix(view)
	if str(player.id) == str(controller.state.get("me",0)):
		draw_colored_polygon(PackedVector2Array([p+Vector2(-4,-55),p+Vector2(4,-55),p+Vector2(0,-49)]),Color("ffec73"))

func dive(d: Dictionary) -> void:
	var player := {}
	for p in controller.state.get("players",[]):
		if int(p.id) == int(d.user): player = p; break
	if player.is_empty(): return
	if d.phase == "splash":
		person(player,art.manifest.rooms.diving)
		var name := "big_splash_%d" % clampi(floori((now-d.phaseAt)*13),0,19)
		var image: Dictionary = art.manifest.images.get(name,{})
		if not image.is_empty():
			var p := point(art.manifest.rooms.diving,player.x,player.y)
			var center: Array = image.surfaceCenter
			sprite(name,p+Vector2(image.reg[0]-center[0],image.reg[1]-center[1]-18),Color(1,1,1,.8))
	else:
		var action: String = d.action
		var maximum := (4 if d.up else 7) if action.ends_with("a") else (6 if d.up else 5) if action.ends_with("d") else 3 if action.ends_with("s") else 1
		var frame := int(now*10)%4 if d.phase == "run" else int(maxf(0,now-d.get("poseAt",now))*10)%(maximum+1) if d.phase == "air" else 0
		if action == "jmp": frame = 2 if d.velocity > 0 else 0
		pose(player,Vector2(d.x,d.y+(26 if d.up else -26)),action,frame,d.up,4 if d.up else 0)

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO,size),Color("152a32"))
	if controller == null: return
	var own: Dictionary = controller.me()
	if own.is_empty(): return
	var d = controller.state.get("dive")
	if d is Dictionary:
		var own_dive: bool = int(d.user) == int(own.id)
		d = Motion.lido_dive(d,float(controller.state.get("tick",controller.stamp)),now,not held_keys.is_empty() if own_dive else null)
	area = d.view if monitor_mode and d is Dictionary else "tower" if d is Dictionary and int(d.user) == int(own.id) and d.view == "tower" else own.area
	var scene_size := Vector2(722,558 if area == "tower" else 493)
	var scale := clampf(minf(size.x/scene_size.x,size.y/scene_size.y),.25,2.5)
	view = Transform2D(0,Vector2.ONE*scale,0,(size-scene_size*scale)/2)
	draw_set_transform_matrix(view)
	if area == "tower":
		draw_rect(Rect2(Vector2.ZERO,scene_size),Color("9dceff"))
		for e in art.manifest.tower.elements: sprite(e.member,Vector2(e.x,e.y-64))
		for index in range(3): sprite("pilvi"+str(index+1),Vector2(fmod(now*5+index*231,950)-100,30+index*45),Color(1,1,1,.8))
		if d is Dictionary: dive(d)
	else:
		var room: Dictionary = art.manifest.rooms[area]
		for e in room.elements:
			if e.get("id","") == "floor": sprite(e.member,Vector2(e.x,e.y))
		for e in room.elements:
			if e.get("id","") in ["vesi1","vesi2"]: sprite(e.member,Vector2(e.x,e.y),Color(1,1,1,.68))
		var entries: Array = layers(room)
		for p in ([] if monitor_mode else controller.state.get("players",[])):
			if p.area != own.area or (d is Dictionary and int(p.id) == int(d.user)): continue
			var pos: Vector2 = Motion.lido_position(p,now).position
			entries.append({"depth":(pos.x+pos.y)*1000+500,"player":p})
		entries.sort_custom(func(a,b):return a.depth < b.depth)
		for entry in entries:
			if entry.has("player"): person(entry.player,room)
			else: sprite(entry.name,entry.position,Color.WHITE,entry.get("flip",false))
		if area == "diving" and d is Dictionary and d.view == "diving": dive(d)
		if area == "diving" and not monitor_mode:
			monitor.render_target_update_mode = SubViewport.UPDATE_ALWAYS if d is Dictionary else SubViewport.UPDATE_DISABLED
			if d is Dictionary:
				var source := Rect2(clampf(d.x-54,0,614),clampf(d.y-55,0,456),108,102)
				draw_texture_rect_region(monitor.get_texture(),Rect2(607,22,108,102),source)
			else:
				draw_rect(Rect2(607,22,108,102),Color("29363c"))
				draw_string(ThemeDB.fallback_font,Vector2(616,56),"LIDO DIVING",HORIZONTAL_ALIGNMENT_LEFT,100,12,Color("e5f9ff"))
				var last = controller.state.get("lastDive")
				if last is Dictionary and last.until > now:
					var sum := 0.0
					var votes = last.get("votes",{})
					if votes is Dictionary:
						for value in votes.values(): sum += float(value)
					var score := "%.1f / 10" % (sum/votes.size()) if votes.size() > 0 else "Sin votos"
					draw_string(ThemeDB.fallback_font,Vector2(611,80),str(last.name),HORIZONTAL_ALIGNMENT_LEFT,100,10,Color.WHITE)
					draw_string(ThemeDB.fallback_font,Vector2(620,102),score,HORIZONTAL_ALIGNMENT_LEFT,100,12,Color.WHITE)
	draw_set_transform_matrix(Transform2D.IDENTITY)
