extends "res://scripts/avatar_compositor.gd"
## Original pet bundles, posture sequences, custom parts and indexed palettes.
var pet_types: Array = []
var library := "dog"
var palette_id := 0
var pet_color := Color.WHITE
var custom: Dictionary = {}
var visual: Dictionary = {}
var pet_data: Dictionary = {}
var palette_cache: Dictionary = {}
var pet_action := ""
var action_started := 0.0
var action_frame := -1
var rider: Node2D

func sync_rider(next: Node2D) -> void:
	if rider == next:return
	if is_instance_valid(rider) and rider.riding_pet == self:
		rider.riding_pet = null
		rider.queue_redraw()
	rider = next
	if is_instance_valid(rider):
		rider.riding_pet = self
		rider.queue_redraw()
	queue_redraw()

func _draw() -> void:
	if is_instance_valid(rider):
		drawn_layers = render_layers(direction,walking,maxi(0,rider.last_frame),posture)
		return
	super._draw()

func set_pet_action(value: String) -> void:
	var authored: Array = visual.get("postures",{}).get("postures",[])
	var next := value if value in ["pla","eat"] or authored.any(func(entry):return str(entry.get("id","")) == value) else ""
	if next == pet_action: return
	pet_action = next; action_started = clock; action_frame = -1; render_cache.clear(); queue_redraw()
func asset_direction(value: int) -> int:
	var directions: Dictionary = visual.get("directions",{})
	var angle := posmod(value*45,360); var best := 0; var nearest := INF
	for key in directions:
		var direction := int(key); var distance := float(posmod(direction*45-angle+360,360))
		if distance > 180: distance = 360-distance
		if distance < nearest: nearest = distance; best = direction
	return best

func configure(bank, _metadata: Dictionary) -> void:
	assets = bank
	unit_type = 2
	pet_types = Assets.json_file("res://data/pet_types.json")

func _process(delta: float) -> void:
	super._process(delta)
	if pet_action.is_empty() or walking: return
	var frame := int((clock-action_started)*8)
	if frame != action_frame:
		action_frame = frame; last_frame = frame; queue_redraw()
static func animation_frame(layer: Dictionary, phase: int) -> Dictionary:
	var frames: Array = []
	for sequence in layer.get("frameSequences",{}).values():
		var entries: Array = sequence.get("frames",{}).values()
		for repeat in range(maxi(1,int(sequence.get("loopCount",1)))): frames.append_array(entries)
	if frames.is_empty(): return {}
	var at := int(phase/maxi(1,int(layer.get("frameRepeat",1))))
	if int(layer.get("loopCount",0)) > 0 and at >= frames.size()*int(layer.loopCount): return frames[-1]
	return frames[posmod(at,frames.size())]
static func frame_offset(frame: Dictionary, direction: int) -> Vector2:
	var directional: Dictionary = frame.get("offsets",{}).get(str(direction),{})
	return Vector2(float(directional.get("x",frame.get("x",0))),float(directional.get("y",frame.get("y",0))))
func set_pet_gesture(value: String) -> void:
	expression = value; expression_until = clock+3.0; queue_redraw()

func set_figure(value: String) -> void:
	figure = value
	var fields := value.split(" ",false)
	if fields.size() < 3: return
	var type_id := int(fields[0])
	library = str(pet_types[type_id]) if type_id >= 0 and type_id < pet_types.size() else "dog"
	palette_id = int(fields[1])
	pet_color = Color.html(fields[2])
	custom.clear(); render_cache.clear(); palette_cache.clear()
	if fields.size() >= 4:
		for n in range(mini(int(fields[3]),20)):
			var offset := 4+n*3
			if fields.size() > offset+2: custom[int(fields[offset])] = {"part":int(fields[offset+1]),"palette":int(fields[offset+2])}
	pet_data = assets.bundle("pet",library).get("data",{})
	for entry in pet_data.get("visualizations",[]):
		if int(entry.get("size",0)) == 64: visual = entry
	queue_redraw()

func palette_sprite(key: String, palette: int) -> Dictionary:
	var cache_key := key+":"+str(palette)
	if palette_cache.has(cache_key): return palette_cache[cache_key]
	var sprite: Dictionary = assets.sprite("pet",library,key).duplicate()
	var definition: Dictionary = pet_data.get("assets",{}).get(key,{})
	var colors: Array = pet_data.get("palettes",{}).get(str(palette),{}).get("rgb",[])
	if not sprite.is_empty() and definition.get("usesPalette",false) and not colors.is_empty():
		var bitmap: Image = sprite.texture.get_image()
		for y in range(bitmap.get_height()):
			for x in range(bitmap.get_width()):
				var pixel := bitmap.get_pixel(x,y)
				if pixel.a <= 0: continue
				var index := clampi(roundi(pixel.g*255),0,colors.size()-1)
				var rgb: Array = colors[index]
				bitmap.set_pixel(x,y,Color(float(rgb[0])/255,float(rgb[1])/255,float(rgb[2])/255,pixel.a))
		sprite.texture = ImageTexture.create_from_image(bitmap)
	palette_cache[cache_key] = sprite
	return sprite

func render_layers(dir: int, moving: bool, phase: int, pose := "std") -> Array:
	dir = asset_direction(dir)
	if moving: phase = posmod(phase,4)*4 if is_instance_valid(rider) else int(clock*32)%16
	var selected_posture := "mv" if moving else pet_action if not pet_action.is_empty() and pose != "ded" else pose
	var gesture := expression if clock <= expression_until else ""
	if selected_posture == "ded": gesture = ""
	var signature := "%d:%s:%d:%s" % [dir,selected_posture,phase,gesture]
	if render_cache.has(signature): return render_cache[signature]
	var animation_id := 0
	for entry in visual.get("postures",{}).get("postures",[]):
		if entry.id == selected_posture: animation_id = int(entry.animationId)
	var animation: Dictionary = visual.get("animations",{}).get(str(animation_id),{})
	var gesture_animation: Dictionary = {}
	for entry in visual.get("gestures",[]):
		if str(entry.id) == gesture: gesture_animation = visual.get("animations",{}).get(str(int(entry.animationId)),{})
	var layers: Array = []
	# Nitro's authored layerCount contains body layers only. Furniture adds
	# a separate shadow and Pet adds an XP overlay; the last body is not sd.
	var body_layers := int(visual.get("layerCount",1))
	for index in range(body_layers+1):
		var shadow := index == body_layers
		var properties: Dictionary = visual.get("layers",{}).get(str(index),{}).duplicate()
		properties.merge(visual.get("directions",{}).get(str(dir),{}).get("layers",{}).get(str(index),{}),true)
		var posture_frame := animation_frame(animation.get("layers",{}).get(str(index),{}),phase)
		var gesture_frame := animation_frame(gesture_animation.get("layers",{}).get(str(index),{}),phase)
		# Nitro chooses the upper animation's image, while summing frame
		# offsets from both posture and gesture animation states.
		var selected_frame := gesture_frame if not gesture_frame.is_empty() else posture_frame
		var frame := 0 if shadow else int(selected_frame.get("id",0))
		var offset := frame_offset(posture_frame,dir)+frame_offset(gesture_frame,dir)+Vector2(float(properties.get("x",0)),float(properties.get("y",0)))
		if shadow:offset = Vector2.ZERO
		var letter := "sd" if shadow else String.chr(97+index)
		var key := "%s_64_%s_%d_%d" % [library,letter,dir,frame]
		var palette := 0 if shadow else palette_id
		if custom.has(index) and not shadow:
			if int(custom[index].part) >= 0: key += "_"+str(custom[index].part)
			if int(custom[index].palette) >= 0: palette = int(custom[index].palette)
		if shadow and not pet_data.get("assets",{}).has(key):
			key = "%s_64_sd_0_0" % library
		var sprite := palette_sprite(key,palette)
		if sprite.is_empty(): continue
		# The Nitro renderer flips around the asset origin. Mirroring only the
		# texture at its old left edge scatters the head, mane and tail.
		var art_position: Vector2 = Vector2(-sprite.x,-sprite.y)+sprite.trim
		if sprite.flip:art_position.x = -art_position.x-float(sprite.texture.get_width())
		# Original relativeDepth is -z/1000-index*.001, with shadow=1;
		# Godot paints increasing depth. Preserve that order and shadow alpha.
		var tint := Color.WHITE if shadow else pet_color
		tint.a *= 48.0/255.0 if shadow else float(properties.get("alpha",255))/255.0
		layers.append({"sprite":sprite,"texture":sprite.texture,"position":art_position+offset,"flip":sprite.flip,"color":tint,"part":letter,"asset":key,"group":"pet","depth":-1000.0 if shadow else float(properties.get("z",0))+index})
	layers.sort_custom(func(a,b):return a.depth < b.depth)
	if render_cache.size() >= 512: render_cache.clear()
	render_cache[signature] = layers
	return layers
