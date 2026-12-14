extends RefCounted
## Original EffectMap, body replacements, held objects and animated FX layers.
var libraries: Dictionary = {}
var materials: Dictionary = {}
static var sprite_points: Dictionary = {}

static func carry_end(bitmap: Image,bounds: Rect2i) -> Vector2:
	# A bent arm's lowest row is often the elbow. Start at the shoulder and
	# follow connected skin pixels to the end of the posed arm.
	var width := bounds.size.x
	var distances := PackedInt32Array();distances.resize(width*bounds.size.y);distances.fill(-1)
	var frontier := PackedInt32Array()
	for x in range(width):
		if bitmap.get_pixelv(bounds.position+Vector2i(x,0)).a > .5:
			distances[x] = 0;frontier.append(x)
	var farthest := 0
	var index := 0
	while index < frontier.size():
		var pixel := frontier[index];index += 1
		var at := Vector2i(pixel%width,pixel/width)
		for step in [Vector2i(-1,0),Vector2i(1,0),Vector2i(0,-1),Vector2i(0,1),Vector2i(-1,-1),Vector2i(1,-1),Vector2i(-1,1),Vector2i(1,1)]:
			var next: Vector2i = at+step
			if not Rect2i(Vector2i.ZERO,bounds.size).has_point(next):continue
			var cell := next.y*width+next.x
			if distances[cell] >= 0 or bitmap.get_pixelv(bounds.position+next).a <= .5:continue
			distances[cell] = distances[pixel]+1;farthest = maxi(farthest,distances[cell]);frontier.append(cell)
	var total := Vector2.ZERO
	var count := 0
	for pixel in frontier:
		if distances[pixel] < farthest-2:continue
		total += Vector2(bounds.position)+Vector2(float(pixel%width)+.5,float(pixel/width)+.5);count += 1
	return total/float(count) if count > 0 else Vector2(bounds.get_center())

func animation(assets, id: int) -> Dictionary:
	if libraries.is_empty():
		var map = preload("res://scripts/nitro_assets.gd").json_file(assets.root.path_join("gamedata/EffectMap.json"))
		for entry in map.get("effects",[]):
			if str(entry.id).is_valid_int(): libraries[int(entry.id)] = str(entry.lib)
	var library: String = libraries.get(id,"")
	if library.is_empty(): return {}
	var all: Dictionary = assets.bundle("effect",library).get("data",{}).get("animations",{})
	for data in all.values():
		if str(data.get("name","")) == "fx."+str(id): return {"library":library,"animation":data}
	return {"library":library,"animation":all.values()[0]} if not all.is_empty() else {}

func pose(assets, id: int, moving: bool, phase: int, parts: Array) -> Dictionary:
	var result := {"parts":parts,"choreography":[],"library":"","sprites":[],"offset":Vector2.ZERO,"length":1}
	var data := animation(assets,id)
	if data.is_empty(): return result
	result.library = data.library
	var definition: Dictionary = data.animation
	var frame := {}
	var frames: Array = definition.get("frames",[])
	for override in definition.get("overrides",[]):
		if override.get("override","") == ("mv" if moving else "std"): frames = override.get("frames",[])
	result.length = maxi(1,frames.size())
	if not frames.is_empty(): frame = frames[posmod(phase,frames.size())]
	result.choreography = frame.get("bodyparts",[])
	result.parts = parts.duplicate(true)
	for remove in definition.get("removes",[]): result.parts = result.parts.filter(func(part):return part.type != remove.id)
	for add in definition.get("adds",[]):
		result.parts = result.parts.filter(func(part):return part.type != add.id)
		result.parts.append({"type":add.id,"id":add.get("base",""),"library":data.library,"color":Color.WHITE,"index":0})
	for body in result.choreography:
		for replacement in body.get("items",[]):
			var original: Array = result.parts.filter(func(part):return part.type == replacement.id)
			var color: Color = original[0].color if not original.is_empty() else Color.WHITE
			result.parts = result.parts.filter(func(part):return part.type != replacement.id)
			result.parts.append({"type":replacement.id,"id":replacement.base,"library":data.library,"color":color,"index":0})
	for sprite in definition.get("sprites",[]):
		var layer := {}
		for entry in frame.get("fxs",[]):
			if entry.id == sprite.id: layer = entry; break
		if sprite.id == "avatar": result.offset = Vector2(layer.get("dx",0),layer.get("dy",0))
		else: result.sprites.append({"definition":sprite,"frame":layer})
	return result

func mounted_pose(assets, id: int, moving: bool, ride_phase: int, effect_phase: int, parts: Array) -> Dictionary:
	var riding := pose(assets,77,moving,ride_phase,parts)
	# Riding adds reins aligned to rightitem without a separate item timeline.
	# Its carrying arm supplies that action (the archive contains crr, not std).
	for body in riding.choreography:
		if body.id == "rightarm":
			var reins: Dictionary = body.duplicate(true); reins.id = "rightitem"; reins.erase("items")
			riding.choreography = riding.choreography.duplicate(); riding.choreography.append(reins)
			break
	if id not in [26,27]: return riding
	# The class weapon and its particles remain active while Riding supplies
	# the saddle pose. Keep each replacement tied to its original archive.
	var result := pose(assets,id,moving,effect_phase,riding.parts)
	var bodies: Array = riding.choreography.duplicate(true)
	for body in bodies: body.source_library = riding.library
	for effect_body in result.choreography:
		var index := -1
		for n in range(bodies.size()):
			if bodies[n].id == effect_body.id: index = n; break
		var combined: Dictionary = {} if index < 0 else bodies[index].duplicate(true)
		combined.merge(effect_body,true); combined.source_library = result.library
		if index < 0: bodies.append(combined)
		else: bodies[index] = combined
	result.choreography = bodies; result.offset += riding.offset
	return result

static func sprite_point(layer: Dictionary, edge: String) -> Vector2:
	var texture: Texture2D = layer.texture
	var key := "%d:%s" % [texture.get_instance_id(),edge]
	if not sprite_points.has(key):
		var bitmap := preload("res://scripts/nitro_assets.gd").sprite_pixels(layer.sprite) if layer.has("sprite") else texture.get_image()
		var point := texture.get_size()*.5
		if bitmap != null:
			var bounds := bitmap.get_used_rect()
			if bounds.has_area() and edge == "carry":point = carry_end(bitmap,bounds)
			elif bounds.has_area():
				var row := bounds.position.y if edge == "tip" else bounds.end.y-3 if edge == "hand" else bounds.position.y+int(bounds.size.y*.47)
				var weights := 0.0
				var sum := Vector2.ZERO
				for y in range(maxi(0,row),mini(row+3,bitmap.get_height())):
					for x in range(bounds.position.x,bounds.end.x):
						var alpha := bitmap.get_pixel(x,y).a
						if alpha <= .5:continue
						weights += alpha
						sum += Vector2(x+.5,y+.5)*alpha
				if weights > 0:point = sum/weights
		if sprite_points.size() >= 512:sprite_points.erase(sprite_points.keys()[0])
		sprite_points[key] = point
	var point: Vector2 = sprite_points[key]
	if layer.flip:point.x = texture.get_width()-point.x
	return layer.position+point

static func hand_layer(layers: Array,hand: String) -> Dictionary:
	var group := "rightarm" if hand == "rh" else "leftarm"
	for layer in layers:
		if layer.group == group and layer.part == hand:return layer
	return {}

static func hand_point(layer: Dictionary) -> Vector2:
	return sprite_point(layer,"carry" if str(layer.asset).begins_with("h_crr_") else "hand")

static func right_hand(layers: Array) -> Variant:
	var layer := hand_layer(layers,"rh")
	return null if layer.is_empty() else hand_point(layer)

static func weapon_tip(layers: Array) -> Variant:
	for layer in layers:
		if str(layer.asset).contains("_ri_fx26_1_") or str(layer.asset).contains("_ri_fx27_1_"):
			return sprite_point(layer,"tip")
	return null

static func align_rear_weapon(layers: Array) -> void:
	for layer in layers:
		if not layer.rear_weapon:continue
		var hand: Variant = right_hand(layers)
		if hand is Vector2:layer.position += hand-sprite_point(layer,"grip")
		return

static func rear_grip_patch(layers: Array) -> Dictionary:
	if not layers.any(func(layer):return bool(layer.get("rear_weapon",false))):return {}
	var layer := hand_layer(layers,"rh")
	if layer.is_empty():return {}
	var dimensions: Vector2 = layer.texture.get_size()
	var point := hand_point(layer)-Vector2(layer.position)
	var start := (point-Vector2(3,2)).floor()
	var visible := Rect2(start,Vector2(6,5)).intersection(Rect2(Vector2.ZERO,dimensions))
	if not visible.has_area():return {}
	var source := visible
	if layer.flip:source.position.x = dimensions.x-visible.end.x
	return {"layer":layer,"source":source,"visible":visible}

func layers(assets, state: Dictionary, direction: int,staff_tip: Variant = null) -> Array:
	var result: Array = []
	for sprite in state.get("sprites",[]):
		var definition: Dictionary = sprite.definition; var frame: Dictionary = sprite.frame
		var offset := {}
		for entry in definition.get("directionList",[]):
			if int(entry.id) == direction: offset = entry; break
		var facing := posmod((direction if bool(definition.get("directions",false)) else 0)+int(frame.get("dd",0)),8)
		var key := "h_%s_%d_%d" % [definition.get("member",""),facing,int(frame.get("frame",0))]
		var source: Dictionary = assets.sprite("effect",state.library,key)
		if source.is_empty(): continue
		var position: Vector2 = Vector2(-source.x-32,-source.y)+source.trim+Vector2(offset.get("dx",0),offset.get("dy",0))+Vector2(frame.get("dx",0),frame.get("dy",0))
		if state.library == "TotemMix" and str(definition.id) in ["fx26_2","fx26_3"]:
			if not staff_tip is Vector2:continue
			position = staff_tip-Vector2(0,11)-source.texture.get_size()*.5
		var ink := int(definition.get("ink",0))
		if not materials.has(ink):
			var material := CanvasItemMaterial.new()
			material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD if ink == 33 else CanvasItemMaterial.BLEND_MODE_MIX
			materials[ink] = material
		result.append({"texture":source.texture,"position":position,"flip":source.flip,"material":materials[ink],"depth":int(offset.get("dz",0))})
	return result
