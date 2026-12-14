extends Node2D
const Depth = preload("res://scripts/depth.gd")
const Assets = preload("res://scripts/nitro_assets.gd")
## Generic original furniture layer renderer. Special visualizers tracked separately.
var assets
var library := ""
var direction := 2
var color_id := 0
var state := 0
var server_state := ""
var item_id := 0
var sprite_id := 0
var owner_id := 0
var extras := 0
var object_data: Dictionary = {}
var server_object_data: Dictionary = {}
var backend_interaction := ""
var backend_item_name := ""
var grid := Vector3.ZERO
var clock := 0.0
var roll_tween: Tween
var visual: Dictionary = {}
var visual_size := 64
var data: Dictionary = {}
var selected := false
var layers: Array = []
var layer_sprites: Array[Sprite2D] = []
var pick_bounds := Rect2()
var layer_depth_origin := Vector2.INF
var cached_animation_state := -2147483648
var cached_sequences: Dictionary = {}
var is_terrain := false
var has_animated_layers := false
var floor_candidate := false
var planet_system: Array = []
var particles
var ice_state := 0
var ice_due := 0
var vote_clock = preload("res://scripts/vote_counter_clock.gd").new()
static var blend_materials: Dictionary = {}
const GROUND := ["country_grass","xmas11_stonefloor","fantasy_c22_cobblestonefloor","kasja_sghibli_l_dirt","tiki_sand","xmas_c15_snow","country_soil","wildwest_floor2"]

func configure(bank, item: Dictionary) -> void:
	assets = bank
	var original_classname: String = assets.furniture_classname(item)
	library = original_classname.get_slice("*",0)
	library = assets.furniture_library(library)
	color_id = int(original_classname.get_slice("*",1))
	item_id = int(item.get("id",0))
	sprite_id = int(item.get("sprite_id",0))
	owner_id = int(item.get("owner_id",0))
	extras = int(item.get("extras",0))
	object_data = item.get("object_data",{}).duplicate(true)
	server_object_data = object_data.duplicate(true)
	backend_interaction = str(item.get("interaction_type",""))
	backend_item_name = str(item.get("item_name",""))
	direction = int(item.get("rot",item.get("direction",2)))
	grid = Vector3(float(item.get("x",0)),float(item.get("y",0)),float(item.get("z",0)))
	server_state = str(item.get("extra_data",item.get("state",0)))
	state = 0 if backend_interaction=="external_image" else int(server_state)
	var b: Dictionary = assets.bundle("furniture",library)
	if b.is_empty():
		return
	data = b.data
	if data.get("logicType","") == "furniture_es":state = 0
	decode_object_data(str(item.get("extra_data",item.get("state",0))),item.get("object_data",{}))
	var dimensions: Dictionary = data.get("logic",{}).get("model",{}).get("dimensions",{})
	planet_system = data.get("logic",{}).get("planetSystems",[])
	floor_candidate = grid.z <= 0 and planet_system.is_empty() and float(dimensions.get("z",1)) <= .05 and str(item.get("allow_walk","0")) == "1"
	is_terrain = grid.z <= 0 and library in GROUND
	visual_size = int(data.get("native_visual_size",64))
	for v in data.get("visualizations",[]):
		if int(v.get("size",0)) == visual_size:
			visual = v
	update_layers()
	for system in data.get("logic",{}).get("particleSystems",[]):
		if int(system.get("size",0)) == 64 and not system.get("emitters",[]).is_empty():
			particles = preload("res://scripts/furniture_particles.gd").new(); add_child(particles); particles.configure(self); break

func update_layers() -> void:
	layers.clear()
	has_animated_layers = false
	var directions: Array = visual.get("directions",{}).keys() if visual.get("directions",{}) is Dictionary else []
	var use_dir := direction
	if not directions.is_empty():
		var available: Array = []
		for d in directions:
			available.append(int(d.get("id",0)) if d is Dictionary else int(d))
		if not use_dir in available:
			use_dir = available[0]
	var layer_count: int = int(visual.get("layerCount",1))
	var base_layers: Array = entries(visual.get("layers",{}))
	var direction_layers: Array = []
	for d in entries(visual.get("directions",{})):
		if int(d.get("id",-1)) == use_dir:
			direction_layers = entries(d.get("layers",{}))
	var offsets := preload("res://scripts/furniture_motion.gd").planet_offsets(planet_system,clock)
	var animation_state := 0 if str(data.get("visualizationType","")) == "furniture_counter_clock" else state
	if animation_state != cached_animation_state:cache_animation(animation_state)
	for i in range(layer_count):
		var properties: Dictionary = {}
		for definitions in [base_layers,direction_layers]:
			for p in definitions:
				if int(p.get("id",-1)) == i:
					properties.merge(p,true)
		properties.merge(visual.get("colors",{}).get(str(color_id),{}).get("layers",{}).get(str(i),{}),true)
		var guild_values: Variant = object_data.get("values",[])
		if int(object_data.get("type",0)) == 2 and guild_values is Array and guild_values.size() >= 5 and str(properties.get("tag","")) in ["COLOR1","COLOR2"]:
			var guild_color: int = str(guild_values[3 if str(properties.tag) == "COLOR1" else 4]).hex_to_int()
			properties.color = guild_color if guild_color != 0 else (0xeeeeee if str(properties.tag) == "COLOR1" else 0x4b4b4b)
		if offsets.has(i):
			properties["x"] = offsets[i].x; properties["y"] = offsets[i].y; properties["z"] = offsets[i].z
		var frame := 0
		if cached_sequences.has(i):
			var sequence: PackedInt32Array = cached_sequences[i].frames
			if sequence.size() > 1:has_animated_layers = true
			frame = sequence[int(clock*12/float(cached_sequences[i].period))%sequence.size()]
		frame = digit_frame(str(properties.get("tag","")),frame)
		if str(data.get("visualizationType","")) == "furniture_vote_counter" and vote_clock.current == -1 and str(properties.get("tag","")) in ["ones_sprite","tens_sprite","hundreds_sprite"]: properties.alpha = 0
		frame = gift_frame(i,frame)
		var key := "%s_%d_%s_%d_%d" % [library,visual_size,String.chr(97+i),use_dir,frame]
		var sprite: Dictionary = assets.sprite("furniture",library,key)
		if int(object_data.get("type",0)) == 2 and guild_values is Array and guild_values.size() >= 5 and str(properties.get("tag","")) in ["BADGE","THUMBNAIL"]:
			var guild_badge: Texture2D = preload("res://scripts/group_badge.gd").texture(assets,str(guild_values[2]))
			if guild_badge != null:
				var original_width := int(sprite.texture.get_width()) if sprite.has("texture") else 39
				sprite = sprite.duplicate();sprite.erase("alpha");sprite.texture = preload("res://scripts/group_badge.gd").isometric(guild_badge,original_width,use_dir) if str(properties.get("tag","")) == "THUMBNAIL" else guild_badge
				if str(properties.get("tag","")) == "THUMBNAIL":sprite.flip = false;sprite.trim = Vector2.ZERO
				if not sprite.has("x"):sprite.x = 0.0;sprite.y = 0.0;sprite.flip = false;sprite.trim = Vector2.ZERO
		if str(data.get("visualizationType","")) == "furniture_mannequin" and str(properties.get("tag","")) == "avatar_image":
			var dynamic: Dictionary = preload("res://scripts/mannequin.gd").sprite(assets,str(object_data.get("values",{}).get("FIGURE","")),use_dir)
			if not dynamic.is_empty(): sprite = dynamic
		if sprite.is_empty() and frame != 0 and str(data.get("logicType","")) != "furniture_change_state_when_step_on" and str(data.get("visualizationType","")) not in ["furniture_gift_wrapped","furniture_gift_wrapped_fireworks"]:
			sprite = assets.sprite("furniture",library,"%s_%d_%s_%d_0" % [library,visual_size,String.chr(97+i),use_dir])
		if not sprite.is_empty():
			layers.append({"sprite":sprite,"properties":properties,"layer_id":i,"z":(-float(properties.get("z",0))/1000.0-i*0.001)*sqrt(0.5)})
	layers.sort_custom(func(a,b):return a.z > b.z)
	if floor_candidate and not library in GROUND:
		var dimensions: Dictionary = data.get("logic",{}).get("model",{}).get("dimensions",{})
		var maximum_height := (float(dimensions.get("x",1))+float(dimensions.get("y",1)))*16+16
		is_terrain = not layers.is_empty() and layers.all(func(layer):return layer.sprite.texture.get_height() <= maximum_height)
	if not planet_system.is_empty(): has_animated_layers = true
	apply_layers()
	set_process(has_animated_layers or vote_clock.active() or ice_due > 0)

func cache_animation(animation_state: int) -> void:
	cached_animation_state = animation_state
	cached_sequences.clear()
	var animation := {}
	for candidate in entries(visual.get("animations",{})):
		if int(candidate.get("id",0)) == animation_state:animation = candidate
	for layer in entries(animation.get("layers",{})):
		var sequence := PackedInt32Array()
		for group in entries(layer.get("frameSequences",{})):
			for frame in entries(group.get("frames",{})):
				for repetition in range(maxi(1,int(frame.get("randomRepeat",1)))):
					sequence.append(int(frame.get("id",0)))
		if not sequence.is_empty():
			cached_sequences[int(layer.get("id",-1))] = {"frames":sequence,"period":maxf(1,float(layer.get("frameRepeat",1)))}

func digit_frame(tag: String, fallback: int) -> int:
	if str(data.get("visualizationType","")) == "furniture_vote_counter":
		# Atlas frame names are integers. Nitro's fractional interpolation must
		# not generate nonexistent names such as ..._2_4.37 between ticks.
		match tag:
			"ones_sprite": return int(fmod(vote_clock.current,10))
			"tens_sprite": return int(fmod(vote_clock.current/10,10))
			"hundreds_sprite": return int(fmod(vote_clock.current/100,10))
	if str(data.get("visualizationType","")) == "furniture_counter_clock":
		match tag:
			"seconds_sprite": return maxi(0,state)%60%10
			"ten_seconds_sprite": return floori(maxi(0,state)%60/10.0)
			"minutes_sprite": return floori(maxi(0,state)/60.0)%10
			"ten_minutes_sprite": return floori(maxi(0,state)/600.0)%10
	if str(data.get("visualizationType","")) == "furniture_score_board":
		match tag:
			"ones_sprite": return maxi(0,state)%10
			"tens_sprite": return floori(maxi(0,state)/10.0)%10
			"hundreds_sprite": return floori(maxi(0,state)/100.0)%10
			"thousands_sprite": return floori(maxi(0,state)/1000.0)%10
	return fallback

func gift_frame(layer: int, fallback: int) -> int:
	var kind := str(data.get("visualizationType",""))
	if kind not in ["furniture_gift_wrapped","furniture_gift_wrapped_fireworks"]: return fallback
	var packet := floori(extras/1000.0); var ribbon := extras%1000
	if kind == "furniture_gift_wrapped_fireworks":
		if state != 0: return fallback
		if packet > 9: packet = 0
		if ribbon > 11: ribbon = 0
		if layer > 2: return fallback
	return packet if layer <= 1 else ribbon

func set_object_data(value: String, details: Dictionary) -> void:
	var previous := state
	decode_object_data(value,details)
	if state != previous and str(data.get("logicType","")) == "furniture_dice": clock = 0
	update_layers()

func own_avatar_move(target: Variant) -> void:
	if target == null or str(data.get("logicType","")) != "furniture_change_state_when_step_on": return
	var dimensions: Dictionary = data.get("logic",{}).get("model",{}).get("dimensions",{})
	var size_x := float(dimensions.get("x",0)); var size_y := float(dimensions.get("y",0))
	# Original client angles come from (packet rotation % 8)*45. Preserve
	# the original step-on handler's exact quarter-turn comparison.
	var facing := fmod(floor(direction*45)+45,360)/90
	if facing == 1 or facing == 3: var old := size_x; size_x = size_y; size_y = old
	var next := 1 if target.x >= grid.x and target.x < grid.x+size_x and target.y >= grid.y and target.y < grid.y+size_y else 0
	if state != next: state = next; clock = 0; update_layers()

func decode_object_data(value: String, details: Dictionary) -> void:
	if backend_interaction=="external_image":
		state = 0
		return
	server_state = value
	server_object_data = details.duplicate(true)
	object_data = details.duplicate(true)
	if data.get("logicType","") == "furniture_es":
		# Nitro's FurnitureIceStormLogic carries the animation and the original
		# ripple delay together. The raw room state remains authoritative.
		var encoded := maxi(0,int(value))
		ice_state = floori(encoded/1000.0)
		var delay := encoded%1000
		ice_due = Time.get_ticks_msec()+delay if delay > 0 else 0
		if ice_due == 0:state = ice_state
		return
	state = int(value)
	if int(details.get("type",0)) == 3: state = int(str(details.get("state",value)))
	elif backend_interaction == "vote_counter" and value.contains(","): state = 0 if value.get_slice(",",0) == "1" else 1
	if str(data.get("visualizationType","")) == "furniture_vote_counter":
		var result := 0
		if int(details.get("type",0)) == 3:
			result = int(details.get("result",0))
		elif value.contains(","):
			state = 0 if value.get_slice(",",0) == "1" else 1
			result = int(value.get_slice(",",1))
		else: state = 0
		vote_clock.update_total(result,Time.get_ticks_msec())
	if str(data.get("visualizationType","")) == "furniture_stickie":
		color_id = ["9CCEFF","FF9CFF","9CFF9C","FFFF33"].find(value.get_slice(" ",0))+1
		if color_id == 0: color_id = 4
	# Offline room snapshots and old generic registrations store the same
	# mannequin fields as GENDER:FIGURE:OUTFIT_NAME instead of a map packet.
	if str(data.get("visualizationType","")) == "furniture_mannequin" and object_data.get("values",{}).is_empty() and ":" in value:
		var fields := value.split(":",true,2)
		object_data = {"type":1,"values":{"GENDER":fields[0],"FIGURE":fields[1].strip_edges(),"OUTFIT_NAME":fields[2] if fields.size() > 2 else "Mi conjunto"}}

func apply_layers() -> void:
	layer_depth_origin = assets.depth_origin
	pick_bounds = Rect2()
	while layer_sprites.size() < layers.size():
		var node := Sprite2D.new()
		node.centered = false
		node.z_as_relative = false
		add_child(node)
		layer_sprites.append(node)
	for i in range(layer_sprites.size()):
		var node := layer_sprites[i]
		node.visible = i < layers.size()
		if not node.visible: continue
		var layer: Dictionary = layers[i]
		var s: Dictionary = layer.sprite
		node.texture = s.texture
		node.flip_h = s.flip
		node.position = Vector2(-s.x,-s.y)+s.trim+Vector2(layer.properties.get("x",0),layer.properties.get("y",0))
		if s.flip: node.position.x = s.x-node.texture.get_width()+s.trim.x
		var dimensions: Dictionary = data.get("logic",{}).get("model",{}).get("dimensions",{})
		if assets.outdoor and library in GROUND and i == 0 and int(dimensions.get("x",0)) == 2 and int(dimensions.get("y",0)) == 2:
			node.texture = assets.flat_ground(library,s.texture)
			node.position = Vector2(-68,-20)
		node.scale = Vector2.ONE*(64.0/visual_size)
		node.position *= 64.0/visual_size
		node.modulate = Color.hex((int(layer.properties.get("color",16777215))<<8)|255)
		if selected: node.modulate *= Color(1.15,1.15,1.05)
		node.modulate.a = float(layer.properties.get("alpha",255))/255.0
		var ink := str(layer.properties.get("ink",""))
		if ink in ["ADD","33","SUBTRACT"]:
			if not blend_materials.has(ink):
				var material := CanvasItemMaterial.new()
				material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD if ink in ["ADD","33"] else CanvasItemMaterial.BLEND_MODE_SUB
				blend_materials[ink] = material
			node.material = blend_materials[ink]
		else: node.material = null
		node.z_index = -4095 if is_terrain else Depth.index(grid,assets.depth_origin,layer.z)
		var bounds := Rect2(node.position,node.texture.get_size()*node.scale)
		pick_bounds = pick_bounds.merge(bounds) if pick_bounds.has_area() else bounds
	if is_instance_valid(particles): particles.sync()

func refresh_depth() -> void:
	if assets == null or is_terrain or layer_depth_origin == assets.depth_origin:return
	layer_depth_origin = assets.depth_origin
	for index in range(layers.size()):
		layer_sprites[index].z_index = Depth.index(grid,assets.depth_origin,layers[index].z)

static func entries(value: Variant) -> Array:
	if value is Array: return value
	var result: Array = []
	if value is Dictionary:
		for key in value:
			if value[key] is Dictionary:
				var item: Dictionary = value[key].duplicate()
				if not item.has("id"): item["id"] = int(key)
				result.append(item)
	return result

func _process(delta: float) -> void:
	var cadence := 30 if not planet_system.is_empty() else 12
	var before := int(clock*cadence)
	clock += delta
	var now := Time.get_ticks_msec()
	var ice_changed := ice_due > 0 and now >= ice_due
	if ice_changed:
		ice_due = 0
		state = ice_state
		clock = 0
	var vote_changed: bool = vote_clock.step(now)
	if ice_changed or vote_changed or (int(clock*cadence) != before and has_animated_layers):
		update_layers()

func roll_to(next_grid: Vector3,draw_target: Vector2,milliseconds: int) -> void:
	if roll_tween != null and roll_tween.is_valid():roll_tween.kill()
	grid = next_grid;update_layers()
	roll_tween = create_tween();roll_tween.tween_property(self,"position",draw_target,maxf(.001,float(milliseconds)/1000.0))

func _draw() -> void:
	# Individual CanvasItems allow layers to interleave with other furniture.
	apply_layers()

func hit_test(point: Vector2) -> bool:
	return not hit_layer(point).is_empty()

func hit_layer(point: Vector2) -> Dictionary:
	if not pick_bounds.has_point(point-position):return {}
	var found := {}
	# Absolute CanvasItem depth and child order determine the visible hit tag.
	for index in range(layer_sprites.size()-1,-1,-1):
		var node := layer_sprites[index]
		if index < layers.size() and str(layers[index].properties.get("ignoreMouse",false)).to_lower() in ["true","1"]: continue
		if not node.visible or node.modulate.a < .05: continue
		var relative := (point-position-node.position)/node.scale
		var bounds := Rect2(Vector2.ZERO,node.texture.get_size())
		if not bounds.has_point(relative): continue
		var x := int(relative.x)
		if node.flip_h:x = node.texture.get_width()-1-x
		var pixel := Vector2i(x,int(relative.y))
		var sprite: Dictionary = layers[index].sprite
		var opaque := false
		if node.texture == sprite.texture:
			opaque = Assets.sprite_alpha_at(sprite,pixel)
		else:
			var image: Image = node.texture.get_image()
			opaque = image != null and image.get_pixelv(pixel).a > .1
		if opaque and (found.is_empty() or node.z_index > int(found.z)):
			found = {"z":node.z_index,"canvas":node,"tag":str(layers[index].properties.get("tag","")),"layer":int(layers[index].layer_id)}
	return found
