extends Node2D
var anchor_override := Vector2.INF
## Original normal/additive animation atlases, with no browser canvas involved.
static var definitions: Dictionary = {}
static var sheets: Dictionary = {}
static var recent: Array[String] = []
static var sheet_sizes: Dictionary = {}
static var sheet_bytes := 0
static var additive_material: CanvasItemMaterial
static var decode_queue: Array[String] = []
static var decode_task := -1
static var decoding := ""
static var decoded: Array = [null]
static var unavailable: Dictionary = {}
var definition: Dictionary = {}
var base_path := ""
var direction := 0
var elapsed_ms := 0.0
var repeat := true
var running := true
var manual := false
var threaded_sheets := false
var keep_previous_sheet := false
var layer_nodes: Array[Sprite2D] = []
var signature := ""

func open(path: String) -> bool:
	path = path.replace("\\","/")
	if not definitions.has(path): definitions[path] = preload("res://scripts/nitro_assets.gd").json_file(path)
	var data = definitions[path]
	if not data is Dictionary or data.get("format","") != "hitty-vfx-atlas-v1": return false
	definition = data
	base_path = path.get_base_dir()
	signature = ""
	return true

static func sheet(path: String) -> Texture2D:
	if not sheets.has(path):
		var bitmap := Image.load_from_file(path)
		if bitmap == null or bitmap.is_empty(): return null
		remember_sheet(path,bitmap)
	else:
		recent.erase(path); recent.append(path)
	return sheets.get(path)

static func remember_sheet(path: String,bitmap: Image) -> void:
	if sheets.has(path):return
	sheets[path] = ImageTexture.create_from_image(bitmap)
	sheet_sizes[path] = bitmap.get_width()*bitmap.get_height()*4
	sheet_bytes += int(sheet_sizes[path]);recent.append(path)
	while recent.size() > 1 and (recent.size() > 32 or sheet_bytes > 128*1024*1024):
		var oldest: String = recent.pop_front()
		sheet_bytes -= int(sheet_sizes[oldest]);sheet_sizes.erase(oldest);sheets.erase(oldest)

static func queue_decode(path: String, urgent := true) -> void:
	if sheets.has(path) or unavailable.has(path) or decoding == path:return
	if decode_queue.has(path):
		if not urgent:return
		decode_queue.erase(path)
	if urgent:decode_queue.push_front(path)
	else:decode_queue.push_back(path)

static func pump_decodes() -> void:
	if decode_task >= 0:
		if not WorkerThreadPool.is_task_completed(decode_task):return
		WorkerThreadPool.wait_for_task_completion(decode_task);decode_task = -1
		var image: Image = decoded[0]
		if image != null and not image.is_empty():remember_sheet(decoding,image)
		else:unavailable[decoding] = true
		decoded[0] = null;decoding = ""
	if not decode_queue.is_empty():
		decoding = decode_queue.pop_front()
		var path := decoding
		decode_task = WorkerThreadPool.add_task(func():decoded[0] = Image.load_from_file(path))

func warm(direction_index := 0) -> void:
	if definition.is_empty():return
	var facings: Array = definition.directions
	for layer in facings[posmod(direction_index,facings.size())].layers:queue_decode(base_path.path_join(layer.image),false)

func reset_for_reuse() -> void:
	hide()
	set_process(false)
	definition = {}
	base_path = ""
	signature = ""
	anchor_override = Vector2.INF
	direction = 0
	elapsed_ms = 0.0
	repeat = true
	position = Vector2.ZERO
	scale = Vector2.ONE
	for sprite in layer_nodes:
		sprite.hide()
		sprite.texture = null
		sprite.remove_meta("vfx_sheet")

func _process(delta: float) -> void:
	if definition.is_empty(): return
	if running and not manual: elapsed_ms += delta*1000
	var duration := maxf(1,definition.duration_ms)
	if not repeat and elapsed_ms >= duration:
		visible = false
		return
	visible = true
	var frame := mini(int(definition.frame_count)-1,int(fposmod(maxf(0,elapsed_ms),duration)/duration*definition.frame_count))
	var directions: Array = definition.directions
	var facing: Dictionary = directions[posmod(direction,directions.size())]
	var key := base_path+":"+str(facing.get("direction",direction))+":"+str(frame)
	if signature == key: return
	var layers: Array = facing.layers
	if keep_previous_sheet and threaded_sheets:
		var waiting := false
		for layer in layers:
			var path := base_path.path_join(str(layer.image))
			if not sheets.has(path) and not unavailable.has(path):
				queue_decode(path);waiting = true
		if waiting:return
	while layer_nodes.size() < layers.size():
		var node := Sprite2D.new()
		node.centered = false
		node.region_enabled = true
		node.region_filter_clip_enabled = true
		add_child(node)
		layer_nodes.append(node)
	var width: int = int(definition.frame_size[0])
	var height: int = int(definition.frame_size[1])
	var ready := true
	for index in range(layer_nodes.size()):
		var node := layer_nodes[index]
		node.visible = index < layers.size()
		if not node.visible: continue
		var layer: Dictionary = layers[index]
		var path := base_path.path_join(str(layer.image))
		if str(node.get_meta("vfx_sheet","")) != path:
			var texture: Texture2D = sheets.get(path) if threaded_sheets else sheet(path)
			if texture == null:
				if threaded_sheets and not unavailable.has(path):queue_decode(path);ready = false
				node.hide();continue
			node.texture = texture;node.set_meta("vfx_sheet",path)
			if layer.get("blend","") == "add" and additive_material == null:
				additive_material = CanvasItemMaterial.new();additive_material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
			node.material = additive_material if layer.get("blend","") == "add" else null
		node.region_rect = Rect2((frame%int(definition.columns))*width,(frame/int(definition.columns))*height,width,height)
		var anchor := Vector2(facing.anchor[0],facing.anchor[1]) if anchor_override == Vector2.INF else anchor_override
		node.position = -anchor*Vector2(width,height)
	if ready:signature = key
