extends Node2D
const Simulation = preload("res://scripts/particle_simulation.gd")
var simulation := Simulation.new()
var furniture
var system: Dictionary = {}
var last_state := -2147483648
var accumulator := 0.0
var clip := Control.new()
var drawing := Drawing.new()
var frame_cache: Dictionary = {}

class Drawing extends Node2D:
	var controller
	func _draw() -> void:
		if controller == null: return
		var offset := float(controller.system.get("offsetY",10))
		for particle in controller.simulation.live:
			var point: Vector3 = particle.position
			var location := Vector2(point.x-point.z,point.y+(point.x+point.z)/2-offset)
			var frames: Array = particle.frames
			var sprite: Dictionary = controller.sprite(str(frames[int(particle.age)%frames.size()])) if not frames.is_empty() else {}
			if sprite.is_empty(): draw_rect(Rect2(location-Vector2.ONE,Vector2(2,2)),Color.WHITE); continue
			location += Vector2(-sprite.x,-sprite.y)+sprite.trim
			draw_set_transform(location+Vector2(sprite.texture.get_width() if sprite.flip else 0,0),0,Vector2(-1,1) if sprite.flip else Vector2.ONE)
			draw_texture(sprite.texture,Vector2.ZERO,Color(1,1,1,float(particle.alpha)))
			draw_set_transform(Vector2.ZERO)

func configure(object) -> void:
	furniture = object
	for entry in furniture.data.get("logic",{}).get("particleSystems",[]):
		if int(entry.get("size",0)) == 64: system = entry; break
	z_as_relative = false
	clip.clip_contents = true; clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(clip); clip.add_child(drawing); drawing.controller = self
	simulation.rng.randomize()
	sync()

func sprite(name: String) -> Dictionary:
	if not frame_cache.has(name): frame_cache[name] = furniture.assets.sprite("furniture",furniture.library,name)
	return frame_cache[name]

func sync() -> void:
	if furniture.state != last_state:
		last_state = furniture.state; accumulator = 0
		var emitter := {}
		for entry in system.get("emitters",[]):
			if int(entry.id) == last_state: emitter = entry; break
		simulation.reset(emitter)
		set_process(not emitter.is_empty())
	visible = simulation.visible_burst and not simulation.done
	for index in range(furniture.layers.size()):
		var layer: Dictionary = furniture.layers[index]
		var node: Sprite2D = furniture.layer_sprites[index]
		var layer_id := int(layer.get("layer_id",-1))
		if layer_id == int(system.get("canvasId",-2)):
			clip.position = node.position
			var size := node.texture.get_size()
			clip.size = size
			drawing.position = -clip.position
			z_index = node.z_index; material = node.material; drawing.material = node.material; modulate = node.modulate
			node.visible = false
		if layer_id == int(simulation.definition.get("spriteId",-2)):
			var source: Dictionary = layer.sprite
			node.position.y = -float(source.y)+source.trim.y+float(layer.properties.get("y",0))+simulation.position.y
			node.visible = not simulation.visible_burst
	drawing.queue_redraw()

func advance(delta: float) -> void:
	accumulator += minf(.25,delta)
	while accumulator >= 1.0/30.0:
		accumulator -= 1.0/30.0; simulation.step()
	sync()
	if simulation.done: set_process(false)

func _process(delta: float) -> void:
	advance(delta)
