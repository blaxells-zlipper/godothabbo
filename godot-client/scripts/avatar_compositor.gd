extends Node2D
## Native composition using original geometry and per-part animation tables.
const Assets = preload("res://scripts/nitro_assets.gd")
const Depth = preload("res://scripts/depth.gd")
var assets
var sets: Dictionary
var palettes: Dictionary
var libraries: Dictionary
var geometry: Dictionary = {}
var animations: Dictionary = {}
var figure := "hd-180-1.hr-100-45.ch-210-66.lg-270-82.sh-290-80"
var wanted_figure := ""
var direction := 2
var head_direction := -1
var walking := false
var actor_name := "Visitante"
var user_id := -1
var unit_type := 1
var parts: Array = []
var clock := 0.0
var last_frame := -1
var speech := ""
var speech_time := 0.0
var speech_kind := "talk"
var speech_layout: TextParagraph
var speech_layout_key := ""
var speech_box := Vector2.ZERO
var speech_style := 0
var original_bubble
var posture := "std"
var posture_height := 0.0
var tile := Vector3.ZERO
var target := Vector3.ZERO
var origin := Vector3.ZERO
var interpolation := 1.0
var step_seconds := .5
var step_age := 0.0
const WALK_PACKET_GRACE := .12
const WALK_PREVIEW_TIMEOUT := .9
const WALK_CORRECTION_TIME := .10
var walk_preview := false
var preview_start := Vector3.ZERO
var preview_direction := 0
var preview_head := 0
var walk_correction := 0.0
var stride := 0.0
var drawn_layers: Array = []
var is_local := false
var dance := 0
var sign_id := -1
var sign_until := 0.0
var additions = preload("res://scripts/avatar_additions.gd").new()
var addition_sprites: Array[Sprite2D] = []
var typing := false
var idle := false:
	set(value):
		idle = value; additions.set_idle(value,clock); queue_redraw()
var mounted := false
var riding_pet: Node2D
var effect_id := 0
var hand_started := 0.0
var hand_item := 0:
	set(value):
		hand_item = value; hand_started = clock
		queue_redraw()
var expression := ""
var expression_until := 0.0
var chat_emotion := 0
var chat_emotion_until := 0.0
var render_cache: Dictionary = {}
var _draw_signature := ""
var effects = preload("res://scripts/avatar_effects.gd").new()
var effect_sprites: Array[Sprite2D] = []
var effect_state: Dictionary = {}
const FLIP_TYPES := {"lh":"rh","rh":"lh","lhs":"rhs","rhs":"lhs","ls":"rs","rs":"ls","lc":"rc","rc":"lc"}
const ANGLES := [45,90,135,180,225,270,315,0]

func configure(bank, metadata: Dictionary) -> void:
	assets = bank
	sets = metadata.sets
	palettes = metadata.palettes
	libraries = metadata.libraries
	if not bank.avatar_geometry.is_empty():
		geometry = bank.avatar_geometry
		animations = bank.avatar_animations
	else:
		for g in Assets.json_file("res://data/HabboAvatarGeometry.json").geometry.types: geometry[g.id] = g.bodyParts
		for a in Assets.json_file("res://data/HabboAvatarAnimations.json").animations: animations[a.id] = a
		bank.avatar_geometry = geometry
		bank.avatar_animations = animations
	if bank.avatar_actions.is_empty():
		for action in Assets.json_file(bank.root.path_join("gamedata/HabboAvatarActions.json")).actions:
			bank.avatar_actions[action.id] = action
	if bank.avatar_active_parts.is_empty():
		for part_set in Assets.json_file("res://data/HabboAvatarPartSets.json").partSets.activePartSets:
			bank.avatar_active_parts[part_set.id] = part_set.activeParts.map(func(part):return str(part.setType))
	set_figure(figure)

func perform_action(value: int) -> void:
	# Original AvatarAction.EXPRESSION_MAP and getExpressionTimeout, in seconds.
	expression = {1:"wav",2:"blow",3:"laugh",4:"cry",6:"dance",7:"respect"}.get(value,"")
	expression_until = clock+{1:5.0,2:1.4,3:2.0,4:2.0,6:.7,7:2.0}.get(value,0.0)
	queue_redraw()

func show_sign(value: int) -> void:
	sign_id = value; sign_until = clock+5.0
	queue_redraw()

func visual_sign() -> int: return sign_id if clock <= sign_until else -1

func set_figure(value: String) -> void:
	figure = value
	wanted_figure = value
	parts.clear()
	render_cache.clear()
	drawn_layers = []
	var hidden: Array = []
	for component in figure.split("."):
		var ids = component.split("-")
		if ids.size() < 2 or not sets.has(ids[0]): continue
		var definition: Dictionary = sets[ids[0]]
		var selected: Dictionary = definition.sets.get(ids[1], {})
		for layer in selected.get("hiddenLayers",[]): hidden.append(layer.partType if layer is Dictionary else str(layer))
		for p in selected.get("parts", []):
			var color := Color.WHITE
			var ci := int(p.get("colorindex",0))+1
			if ci > 1 and ids.size() > ci and p.type != "ey" and bool(p.get("colorable",true)):
				color = Color.html(palettes.get(str(int(definition.palette)),{}).get(ids[ci],"FFFFFF"))
			parts.append({"type":p.type,"id":int(p.id),"color":color,"index":int(p.get("index",0))})
	parts = parts.filter(func(p):return not p.type in hidden)
	# hd already contains body/hands. Duplicated naked layers covered clothing.
	if parts.filter(func(p):return p.type == "bd").is_empty():
		parts.append({"type":"bd","id":1,"color":Color.html("FFCB98"),"index":0})
	queue_redraw()

func update_position(value: Vector3, next: Vector3, dir: int, moving: bool) -> void:
	if moving and walking and next.is_equal_approx(target):
		direction = posmod(dir,8)
		return
	if not walking:stride = 0.0
	walk_correction = 0.0
	origin = tile if interpolation < 1.0 else value
	target = next
	interpolation = 0.0 if moving else 1.0
	step_age = 0.0
	if not moving: tile = value
	walking = moving
	direction = posmod(dir,8)
	if not moving: last_frame = 0
	queue_redraw()

func prepare_walk_frame(dir: int,phase: int) -> void:
	var previous_head := head_direction
	var previous_effect := effect_state
	head_direction = dir
	render_layers(dir,true,phase)
	head_direction = previous_head
	effect_state = previous_effect

func preview_walk(next: Vector3, dir: int) -> void:
	if walk_preview:return
	preview_start = tile
	preview_direction = direction
	preview_head = head_direction
	walk_preview = true
	update_position(tile,next,dir,true)
	head_direction = direction

func cancel_walk_preview() -> void:
	if not walk_preview:return
	head_direction = preview_head
	confirm_walk(preview_start,preview_start,preview_direction,false)

func confirm_walk(value: Vector3, next: Vector3, dir: int, moving: bool) -> void:
	var was_preview := walk_preview
	var finishing := walking or walk_correction > 0.0
	walk_preview = false
	var drawn := tile
	if moving and was_preview and value.distance_to(preview_start) < .05:
		# Position and gait continue from the displayed step at confirmation.
		origin = drawn; target = next; step_age = 0.0; interpolation = 0.0
		walk_correction = 0.0; walking = true; direction = posmod(dir,8); queue_redraw()
	else:
		var finishes_route := next.is_equal_approx(target)
		update_position(value,next,dir,moving)
		if not moving and (was_preview or finishing and finishes_route) and drawn.distance_to(next) < .7 and not drawn.is_equal_approx(next):
			origin = drawn; tile = drawn; walk_correction = WALK_CORRECTION_TIME

func render_tile() -> Vector3:
	# Original status parser adds sit/absolute-lay height for presentation only.
	return tile+Vector3(0,0,posture_height if posture in ["sit","lay"] else 0.0)

func _process(delta: float) -> void:
	clock += delta
	var previous := tile
	advance_step(delta)
	if walking:
		# The step fraction is rebased at every server acknowledgement. The
		# animation follows distance already shown, so its phase stays continuous.
		stride = fposmod(stride+maxf(absf(tile.x-previous.x),absf(tile.y-previous.y)),1.0)
	var frame := mini(3,int(stride*4)) if walking else 0
	if dance > 0 or not expression.is_empty(): frame = int(clock*8)%64
	if expression_until < clock: expression = ""
	if chat_emotion_until < clock: chat_emotion = 0
	var signature := "%d:%d:%d:%s:%s:%d:%s:%d:%d" % [direction,head_direction,frame,posture,expression,dance,str(mounted),effect_id,int(clock*10) if effect_id > 0 else 0]+":"+str(chat_emotion)+":"+str(visual_hand_item())+":"+hand_action()+":"+str(idle)+":"+str(visual_sign())
	if signature != _draw_signature:
		_draw_signature = signature
		last_frame = frame
		queue_redraw()
	z_index = Depth.index(render_tile(),assets.depth_origin,-0.011 if is_local else -0.01)
	z_as_relative = false
	if speech_time > 0:
		speech_time = maxf(0,speech_time-delta)
		queue_redraw()
	if original_bubble == null:
		original_bubble = preload("res://scripts/original_chat_bubble.gd").new();original_bubble.actor = self;add_child(original_bubble)
	original_bubble.sync()
	update_additions()

func advance_step(delta: float) -> void:
	if walk_correction > 0.0:
		walk_correction = maxf(0,walk_correction-delta)
		tile = target.lerp(origin,walk_correction/WALK_CORRECTION_TIME)
		return
	if not walking:return
	step_age += delta
	var duration := maxf(.05,step_seconds)
	if walk_preview:
		if step_age > WALK_PREVIEW_TIMEOUT:
			cancel_walk_preview()
			return
		interpolation = .32*(1.0-exp(-3.0*step_age/duration))
		tile = origin.lerp(target,interpolation)
		return
	interpolation = minf(1.0,step_age/duration)
	tile = origin.lerp(target,interpolation)
	# Keep the terminal stride visible across the short network interval until
	# the next waypoint. A confirmed stop still switches to idle immediately.
	if step_age >= duration+WALK_PACKET_GRACE:walking = false

func update_additions() -> void:
	var layers: Array = additions.layers(assets,typing,posture,direction,64,clock)
	while addition_sprites.size() < layers.size():
		var sprite := Sprite2D.new(); sprite.centered = false; sprite.z_index = 1
		add_child(sprite); addition_sprites.append(sprite)
	for index in range(addition_sprites.size()):
		var sprite := addition_sprites[index]; sprite.visible = index < layers.size()
		if not sprite.visible: continue
		var layer: Dictionary = layers[index]
		sprite.texture = layer.texture; sprite.position = layer.position; sprite.modulate.a = float(layer.alpha)

static func distance(g: Dictionary, angle: float) -> float:
	var transformed_z := float(g.get("x",0))*sin(angle)+float(g.get("z",0))*cos(angle)
	return absf(10-transformed_z-float(g.get("radius",0)))

func figure_library(type: String, id: int) -> String:
	var library: String = libraries.get(type+"-"+str(id),"")
	# FigureMap skips some back-hair entries even though their frames ship in
	# the same library as the matching front hair (for example hr-115).
	if library.is_empty() and type == "hrb":return libraries.get("hr-"+str(id),"")
	# CarryItem 1063 resolves to piece 157. The supplied FigureMap omits it,
	# but hh_human_item contains its original assets and sprite-sheet frames.
	if library.is_empty() and type == "ri" and id == 157: return "hh_human_item"
	return library

func visual_hand_item() -> int:
	return 0 if hand_item >= 999999999 and clock-hand_started > 1.5 else hand_item

func hand_action() -> String:
	var elapsed := maxf(0,clock-hand_started)
	return "UseItem" if hand_item > 0 and hand_item <= 999 and elapsed > 5 and fposmod(elapsed,10) < 1 else "CarryItem"

func carry_parameter(action_id := "CarryItem") -> int:
	if visual_hand_item() <= 0: return 0
	var fallback := 1
	for parameter in assets.avatar_actions.get(action_id,{}).get("params",[]):
		if str(parameter.id) == str(hand_item): return int(parameter.value)
		if str(parameter.id) == "default": fallback = int(parameter.value)
	return fallback

func gesture_offset(action_id: String, group: String, dir: int, phase: int) -> Vector2:
	var frames: Array = animations.get(action_id,{}).get("offsets",{}).get("frames",[])
	if frames.is_empty(): return Vector2.ZERO
	for direction_frame in frames[posmod(phase,frames.size())].get("directions",[]):
		if int(direction_frame.id) != dir: continue
		for body in direction_frame.get("bodyParts",[]):
			if str(body.id) == group: return Vector2(float(body.get("dx",0)),float(body.get("dy",0)))
	return Vector2.ZERO

func render_layers(dir: int, moving: bool, phase: int, pose := "std") -> Array:
	var gesture := expression
	if pose in ["wav","blow","laugh","respect","cry","dance"]: gesture = pose; pose = "std"
	var gesture_id: String = {"wav":"Wave","blow":"Blow","laugh":"Laugh","respect":"Respect"}.get(gesture,"")
	var gesture_parts: Array = assets.avatar_active_parts.get(assets.avatar_actions.get(gesture_id,{}).get("activePartSet",""),[])
	var visual_dance := 2 if gesture == "dance" else dance
	var sign_value := visual_sign()
	if sign_value >= 0: visual_dance = 0
	# Nitro AvatarImage.appendAction remaps server bed axes to the two
	# horizontal sprite facings. Looking up lay/0 silently fell back to std.
	if pose == "lay" and not moving: dir = 4 if dir == 0 else 2
	# Active hitty-rank-effects.js filters decorative rank enable 102.
	var display_effect := 0 if effect_id == 102 else effect_id
	var class_on_mount := mounted and display_effect in [26,27]
	var fx_id := display_effect if class_on_mount else 77 if mounted else display_effect
	var fx_phase := phase if mounted and not class_on_mount else int(clock*10)
	if mounted: effect_state = effects.mounted_pose(assets,display_effect,moving,phase,int(clock*10),parts)
	else: effect_state = effects.pose(assets,fx_id,moving,fx_phase,parts) if fx_id > 0 else {"parts":parts,"choreography":[],"library":"","sprites":[],"offset":Vector2.ZERO,"length":1}
	if not gesture_parts.is_empty() and not mounted:
		effect_state.parts = effect_state.parts.filter(func(part):return not str(part.type) in gesture_parts)
		for part in parts:
			if str(part.type) in gesture_parts: effect_state.parts.append(part)
	var active_hand := hand_action()
	var carried := carry_parameter(active_hand)
	const RIGHT_HAND := ["rh","rhs","rs","rc","ri"]
	if carried > 0:
		# CarryItem (205) precedes AvatarEffect (220), Dance (230) and Move
		# (600). Restore just its active right-hand set, preserving other FX.
		effect_state.parts = effect_state.parts.filter(func(part):return not str(part.type) in RIGHT_HAND)
		for part in parts:
			if str(part.type) in RIGHT_HAND: effect_state.parts.append(part)
		effect_state.parts.append({"type":"ri","id":carried,"color":Color.WHITE,"index":0})
	const LEFT_HAND := ["lh","lhs","ls","lc","li"]
	var sign_parts: Array = LEFT_HAND.duplicate() if sign_value >= 0 else []
	# Earlier precedence wins per active part. Wave/Respect also own the
	# left-item group; Lay owns the arms but excludes the appended sign item.
	if not gesture_id.is_empty() and int(assets.avatar_actions.get(gesture_id,{}).get("precedence",999)) < int(assets.avatar_actions.get("Sign",{}).get("precedence",210)):
		sign_parts = sign_parts.filter(func(part):return not part in gesture_parts)
	if pose == "lay" and not moving:
		var lay_parts: Array = assets.avatar_active_parts.get("figure",[])
		sign_parts = sign_parts.filter(func(part):return not part in lay_parts)
	if not sign_parts.is_empty():
		# Sign (210) uses authored left-arm sprites, ahead of dance/FX/move.
		effect_state.parts = effect_state.parts.filter(func(part):return not str(part.type) in sign_parts)
		for part in parts:
			if str(part.type) in sign_parts: effect_state.parts.append(part)
		if "li" in sign_parts: effect_state.parts.append({"type":"li","id":sign_value,"color":Color.WHITE,"index":0})
	var cache_key := "%d:%s:%d:%s:%d:%d:%s:%d:%d" % [dir,str(moving),phase,pose,head_direction,visual_dance,str(mounted),fx_id,posmod(fx_phase,int(effect_state.length))]+":"+str(chat_emotion)+":"+str(visual_hand_item())+":"+active_hand+":"+gesture+":"+str(idle)+":"+str(sign_value)
	if render_cache.has(cache_key): return render_cache[cache_key]
	var result: Array = []
	var geometry_type := "sitting" if pose == "sit" else "horizontal" if pose == "lay" else "vertical"
	var groups: Array = geometry.get(geometry_type,geometry.get("vertical",[])).duplicate()
	var angle := deg_to_rad(ANGLES[posmod(dir,8)])
	var choreography: Array = []
	if visual_dance > 0 and not moving:
		for animation in assets.bundle("effect","Dance"+str(visual_dance)).get("data",{}).get("animations",{}).values():
			var frames: Array = animation.get("frames",[])
			if not frames.is_empty(): choreography = frames[posmod(phase,frames.size())].get("bodyparts",[])
	if mounted:
		for animation in assets.bundle("effect","Riding").get("data",{}).get("animations",{}).values():
			for override in animation.get("overrides",[]):
				if override.get("override","") != ("mv" if moving else "std"): continue
				var frames: Array = override.get("frames",[])
				if not frames.is_empty(): choreography = frames[posmod(phase,frames.size())].get("bodyparts",[])
	if not effect_state.choreography.is_empty(): choreography = effect_state.choreography
	groups.sort_custom(func(a,b):return distance(a,angle) > distance(b,angle))
	for group in groups:
		var dance_part := {}
		for body_part in choreography:
			if body_part.id == group.id: dance_part = body_part
		var body_dir: int = head_direction if group.id == "head" and head_direction >= 0 and pose != "lay" else dir
		body_dir = posmod(body_dir+int(dance_part.get("dd",0)),8)
		var mirrored: bool = body_dir in [4,5,6]
		var native_dir: int = {4:2,5:1,6:0}.get(body_dir,body_dir)
		var items: Array = group.get("items",[]).duplicate()
		items.sort_custom(func(a,b):return distance(a,angle) > distance(b,angle))
		for item in items:
			var matching: Array = effect_state.parts.filter(func(p):return p.type == item.id)
			matching.sort_custom(func(a,b):return a.index < b.index)
			for part in matching:
				if mounted and part.type == "sh": continue
				if body_dir == 7 and part.type in ["fc","ey"]: continue
				var type: String = FLIP_TYPES.get(part.type,part.type) if mirrored else part.type
				var library: String = part.get("library",figure_library(type,int(part.id)))
				if str(part.type) in sign_parts:
					library = libraries.get(str(part.type)+"-"+str(part.id),libraries.get("li-0","") if part.type == "li" else "")
				var effect_part: bool = part.has("library")
				var part_mirrored := mirrored
				var part_direction := native_dir
				if effect_part and library != "Riding": part_mirrored = false; part_direction = body_dir
				var part_base := str(part.id)
				var replaced_part := false
				for body_override in choreography:
					var source_library := str(body_override.get("source_library",effect_state.library))
					for replacement in body_override.get("items",[]):
						if replacement.id == part.type:
							replaced_part = true
							library = source_library if not source_library.is_empty() else "Riding"
							part_base = str(replacement.base)
				if library.is_empty(): continue
				var action: String = pose
				var frame := 0
				var action_id: String = "Move" if moving else {"sit":"Sit","lay":"Lay","wav":"Wave","laugh":"Laugh","blow":"Blow","respect":"Respect"}.get(pose,"")
				for p in animations.get(action_id,{}).get("parts",[]):
					if p.setType != part.type: continue
					var sequence: Array = []
					for f in p.get("frames",[]):
						for repeat in range(maxi(1,int(f.get("repeats",1)))): sequence.append(f)
					if not sequence.is_empty():
						var f: Dictionary = sequence[posmod(phase,sequence.size())]
						frame = int(f.number)
						action = f.get("assetPartDefinition",pose)
				if not dance_part.is_empty():
					action = assets.avatar_actions.get(dance_part.get("action","Default"),{}).get("assetPartDefinition","std")
					frame = int(dance_part.get("frame",0))
				if part.type in gesture_parts and not replaced_part:
					action = str(assets.avatar_actions[gesture_id].assetPartDefinition); frame = 0
					for animated in animations.get(gesture_id,{}).get("parts",[]):
						if animated.setType != part.type: continue
						var sequence: Array = []
						for cell in animated.get("frames",[]):
							for repeat in range(maxi(1,int(cell.get("repeats",1)))): sequence.append(cell)
						if not sequence.is_empty():
							var cell: Dictionary = sequence[posmod(phase,sequence.size())]
							action = str(cell.get("assetPartDefinition",action)); frame = int(cell.number)
				# A chat face must never replace the body's sit/lay/walk action.
				if carried > 0 and str(part.type) in RIGHT_HAND and (pose != "lay" or part.type == "ri"):
					library = figure_library(type,int(part.id))
					part_base = str(part.id); effect_part = false
					part_mirrored = mirrored; part_direction = native_dir
					action = str(assets.avatar_actions.get(active_hand,{}).get("assetPartDefinition","crr")); frame = 0
				# Horizontal face sprites keep their original lay canvas/anchor.
				if pose != "lay" and not effect_part and not replaced_part and part.type in ["hd","ey","fc"] and part.type not in gesture_parts and chat_emotion in [1,2,3,4]:
					action = {1:"sml",2:"agr",3:"srp",4:"sad"}[chat_emotion]; frame = 0
				if idle and part.type == "ey" and pose != "lay" and not effect_part and chat_emotion == 0:
					action = "eyb"; frame = 0
				# Nitro preserves authored rear facings for these one-sided actions;
				# applying the ordinary mirrored arm swaps loses the wave/kiss.
				if mirrored and part.type in gesture_parts and not effect_part and not replaced_part:
					var authored_back: bool = (action == "wav" and part.type in ["lh","ls","lc"]) or (action == "drk" and part.type in ["rh","rs","rc"]) or (action == "blw" and part.type == "rh") or (action == "respect" and part.type == "lh")
					if authored_back:
						type = str(part.type); library = libraries.get(type+"-"+str(part.id),"")
						part_direction = body_dir; part_mirrored = false
				if str(part.type) in sign_parts:
					type = str(part.type); part_base = str(part.id)
					library = libraries.get(type+"-"+part_base,libraries.get("li-0","") if type == "li" else "")
					effect_part = false; part_direction = body_dir; part_mirrored = false
					action = "sig"; frame = 0
					for animated in animations.get("Sign",{}).get("parts",[]):
						if animated.setType == part.type and not animated.get("frames",[]).is_empty():
							action = str(animated.frames[0].get("assetPartDefinition","sig")); frame = int(animated.frames[0].number)
				var sprite: Dictionary = {}
				var asset_key := ""
				if mirrored and not effect_part and not replaced_part and display_effect in [26,27] and group.id == "rightarm" and action == "crr":
					var authored_library := figure_library(str(part.type),int(part.id))
					asset_key = "h_crr_%s_%s_%d_0" % [part.type,part_base,body_dir]
					if not authored_library.is_empty():sprite = assets.sprite("figure",authored_library,asset_key)
					if not sprite.is_empty():part_mirrored = false
				if sprite.is_empty():
					for spec in [[action,frame],[action,0],["std",frame if moving else 0],["std",0]]:
						asset_key = "h_%s_%s_%s_%d_%d" % [spec[0],type,part_base,part_direction,spec[1]]
						sprite = assets.sprite("effect" if effect_part or library == "Riding" else "figure",library,asset_key)
						if not sprite.is_empty():break
				# Several original held-item libraries only contain facings 0–5.
				# Reuse the matching mirrored/back view without replacing clothing.
				var rear_weapon := false
				if sprite.is_empty() and effect_part and part.type in ["ri","li"] and body_dir in [6,7]:
					for spec in [[action,frame],[action,0],["std",0]]:
						var reference := 0 if body_dir == 6 or display_effect in [26,27] else 3
						asset_key = "h_%s_%s_%s_%d_%d" % [spec[0],type,part_base,reference,spec[1]]
						sprite = assets.sprite("effect",library,asset_key)
						if not sprite.is_empty():
							part_mirrored = body_dir == 6
							rear_weapon = part.type == "ri" and display_effect in [26,27]
							break
				if sprite.is_empty(): continue
				var tex: Texture2D = sprite.texture
				# AvatarImageCache's canvas.height-16 and AvatarVisualization's
				# -image.height+scale/4 cancel at scale 64. No extra -10 offset:
				# it lifted every body part above the authoritative floor/shadow.
				var pos: Vector2 = Vector2(-sprite.x-33,-sprite.y)+sprite.trim+Vector2(dance_part.get("dx",0),dance_part.get("dy",0))+effect_state.offset+gesture_offset(gesture_id,str(group.id),body_dir,phase)
				# Nitro adds half a tile in screen space for the original sit/lay sprite sheets.
				if pose in ["sit","lay"] and not moving:pos.y += 32.0
				if part_mirrored: pos.x = -pos.x-tex.get_width()
				result.append({"sprite":sprite,"texture":tex,"position":pos,"flip":part_mirrored != bool(sprite.flip),"color":part.color,"part":part.type,"asset":asset_key,"group":group.id,"rear_weapon":rear_weapon})
	effects.align_rear_weapon(result)
	if render_cache.size() >= 512: render_cache.clear()
	render_cache[cache_key] = result
	return result

func hit_test(point: Vector2) -> bool:
	if assets == null:return false
	var relative := to_local(point)
	for layer in shown_layers():
		if layer.color.a <= .1:continue
		var pixel: Vector2 = relative-layer.position
		var texture: Texture2D = layer.texture
		if not Rect2(Vector2.ZERO,texture.get_size()).has_point(pixel):continue
		var bitmap := Assets.sprite_pixels(layer.sprite)
		if bitmap == null:continue
		var x := int(pixel.x)
		if layer.flip:x = bitmap.get_width()-1-x
		if bitmap.get_pixel(x,int(pixel.y)).a > .1:return true
	return false

func shown_layers() -> Array:
	return drawn_layers if not drawn_layers.is_empty() else render_layers(direction,walking,maxi(0,last_frame),posture)

func draw_layer(layer: Dictionary, offset := Vector2.ZERO) -> void:
	var p: Vector2 = layer.position+offset
	if layer.flip: draw_set_transform(p+Vector2(layer.texture.get_width(),0),0,Vector2(-1,1))
	else: draw_set_transform(p)
	draw_texture(layer.texture,Vector2.ZERO,layer.color)

func _draw() -> void:
	if assets == null: return
	var layers := render_layers(direction,walking,maxi(0,last_frame),posture)
	drawn_layers = layers
	var horse_layers := []
	var horse_offset := Vector2.ZERO
	if mounted and is_instance_valid(riding_pet):
		horse_layers = riding_pet.render_layers(direction,walking,maxi(0,last_frame),riding_pet.posture)
		horse_offset = riding_pet.position-position
		for layer in horse_layers:
			if layer.depth < 30.0:draw_layer(layer,horse_offset)
	else:
		var shadow_y := posture_height*32.0 if unit_type != 2 and posture in ["sit","lay"] else 0.0
		draw_set_transform(Vector2(0,1+shadow_y),0,Vector2(1,0.38))
		draw_circle(Vector2.ZERO,13,Color(0,0,0,0.22))
	for layer in layers:draw_layer(layer)
	var grip := effects.rear_grip_patch(layers) if unit_type != 2 and direction in [6,7] else {}
	if not grip.is_empty():
		var layer: Dictionary = grip.layer
		var visible: Rect2 = grip.visible
		var point: Vector2 = layer.position+visible.position
		var transform_x := visible.size.x if layer.flip else 0.0
		draw_set_transform(point+Vector2(transform_x,0),0,Vector2(-1 if layer.flip else 1,1))
		draw_texture_rect_region(layer.texture,Rect2(Vector2.ZERO,visible.size),grip.source,layer.color)
	for layer in horse_layers:
		if layer.depth >= 30.0:draw_layer(layer,horse_offset)
	draw_set_transform(Vector2.ZERO)
	var staff_tip: Variant = effects.weapon_tip(layers) if effect_state.get("library","") == "TotemMix" else null
	var extra: Array = effects.layers(assets,effect_state,direction,staff_tip)
	while effect_sprites.size() < extra.size():
		var node := Sprite2D.new(); node.centered = false; add_child(node); effect_sprites.append(node)
	for index in range(effect_sprites.size()):
		var node := effect_sprites[index]; node.visible = index < extra.size()
		if not node.visible: continue
		var layer: Dictionary = extra[index]
		node.texture = layer.texture; node.position = layer.position; node.flip_h = layer.flip; node.material = layer.material
		node.z_index = clampi(layer.depth,-5,5); node.show_behind_parent = layer.depth < 0
