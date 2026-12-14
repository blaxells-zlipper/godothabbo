extends RefCounted
## Original Nitro bundle reader. No conversion or browser renderer involved.
var root: String
var bundles: Dictionary = {}
var recent: Array[String] = []
var frames: Dictionary = {}
var bundle_frames: Dictionary = {}
var failed: Dictionary = {}
var decode_count := 0
var depth_origin := Vector2.ZERO
var outdoor := false
var avatar_geometry: Dictionary = {}
var avatar_animations: Dictionary = {}
var avatar_actions: Dictionary = {}
var avatar_active_parts: Dictionary = {}
var ground_textures: Dictionary = {}
var furniture_metadata: Dictionary = {}
var wall_furniture_metadata: Dictionary = {}
const LIMIT := 96
const PREFETCH_BATCH := 8
var furniture_job := -1
var furniture_prepared: Dictionary = {}
var furniture_inflight: Dictionary = {}
var furniture_job_output: Dictionary = {}
var async_furniture_decodes := 0

static func furniture_library(name: String) -> String:
	# Legacy database class names predate the underscore names of these
	# original Nitro archives. Keep their IDs and resolve only these aliases.
	return {"post.it":"post_it","post.it.vd":"post_it_vd"}.get(name,name)

func furniture_classname(item: Dictionary) -> String:
	# The original client receives sprite_id, then resolves FurnitureData.
	# SQL item_name is the server's identity, not necessarily its visual library.
	# Keep it unchanged for interactions, ownership and receipts.
	var wall := str(item.get("type","")).to_lower() == "i" or not str(item.get("wall_position",item.get("wall_pos",""))).is_empty()
	if wall and wall_furniture_metadata.is_empty():
		var loaded: Variant = json_file("res://data/wall_furniture.json")
		if loaded is Dictionary:wall_furniture_metadata = loaded
	elif not wall and furniture_metadata.is_empty():
		var loaded: Variant = json_file("res://data/furniture.json")
		if loaded is Dictionary:furniture_metadata = loaded
	var definitions: Dictionary = wall_furniture_metadata if wall else furniture_metadata
	var definition: Dictionary = definitions.get(str(int(item.get("sprite_id",item.get("spriteId",0)))),{})
	return str(definition.get("classname",item.get("item_name",item.get("classname",""))))

func _init() -> void:
	var configured_root := OS.get_environment("HITTY_CLASSIC_ASSETS")
	var pack_root := external("res://../Pack Habbo/cdm.habbo.be/assets")
	root = configured_root if not configured_root.is_empty() else pack_root
	if configured_root.is_empty() and not DirAccess.dir_exists_absolute(pack_root):
		root = external("res://").path_join(ProjectSettings.get_setting("hitty/asset_root"))

static func external(path: String) -> String:
	const PACK_PREFIX := "res://../Pack Habbo/"
	if path.begins_with(PACK_PREFIX):
		var original_content := OS.get_environment("HITTY_CLASSIC_CONTENT")
		if not original_content.is_empty():return original_content.path_join(path.trim_prefix(PACK_PREFIX))
	# The exported PCK is a virtual filesystem. External original bundles are
	# relative to this executable, independent of cwd or a mounted QA pack.
	if OS.has_feature("editor") or not path.begins_with("res://"):return ProjectSettings.globalize_path(path)
	return OS.get_executable_path().get_base_dir().path_join(path.trim_prefix("res://")).simplify_path()

static func json_file(path: String) -> Variant:
	var f = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	var parser := JSON.new()
	return parser.data if parser.parse(f.get_as_text()) == OK else null

func remember(key: String, resource: Dictionary) -> Dictionary:
	bundles[key] = resource;recent.erase(key);recent.append(key)
	while recent.size() > LIMIT:
		var oldest = recent.pop_front();bundles.erase(oldest)
		for frame_key in bundle_frames.get(oldest,[]):frames.erase(frame_key)
		bundle_frames.erase(oldest)
	return resource

func release() -> void:
	stop_furniture_prefetch()
	bundles.clear();recent.clear();frames.clear();bundle_frames.clear();failed.clear();ground_textures.clear()

func furniture_bundle_pending(item: Dictionary) -> bool:
	var library := furniture_library(furniture_classname(item).get_slice("*",0))
	var key := "furniture/"+library
	return not library.is_empty() and library != "s_snowball_machine" and not bundles.has(key) and not failed.has(key) and not furniture_prepared.has(library)

func prefetch_furniture(items: Dictionary,keys: Array) -> void:
	if furniture_job != -1:
		if not WorkerThreadPool.is_task_completed(furniture_job):return
		WorkerThreadPool.wait_for_task_completion(furniture_job)
		furniture_job = -1
		for library in furniture_job_output:
			var result: Dictionary = furniture_job_output[library]
			if result.has("error"):failed["furniture/"+library] = result.error
			elif not bundles.has("furniture/"+library):
				furniture_prepared[library] = result
				async_furniture_decodes += 1
		furniture_inflight.clear()
		furniture_job_output.clear()
	var candidates := {}
	for id in keys:
		var library := furniture_library(furniture_classname(items[id]).get_slice("*",0))
		candidates[library] = true
	for library in furniture_prepared.keys():
		if not candidates.has(library):furniture_prepared.erase(library)
	if furniture_prepared.size() >= PREFETCH_BATCH or candidates.is_empty():return
	var paths := {}
	for library in candidates:
		var key := "furniture/"+str(library)
		if library.is_empty() or library == "s_snowball_machine" or failed.has(key) or bundles.has(key) or furniture_prepared.has(library):continue
		paths[library] = root.path_join(key+".nitro")
		if paths.size()+furniture_prepared.size() == PREFETCH_BATCH:break
	if paths.is_empty():return
	furniture_inflight = paths
	furniture_job_output = {}
	furniture_job = WorkerThreadPool.add_task(decode_furniture_batch.bind(paths,furniture_job_output),false,"Prepare outdoor Nitro atlases")

func stop_furniture_prefetch() -> void:
	if furniture_job != -1:
		WorkerThreadPool.wait_for_task_completion(furniture_job)
		furniture_job = -1
	furniture_inflight.clear()
	furniture_prepared.clear()
	furniture_job_output.clear()

static func decode_furniture_batch(paths: Dictionary,output: Dictionary) -> void:
	for library in paths:
		output[library] = decode_nitro(paths[library],"furniture")

func bundle(category: String, library: String) -> Dictionary:
	var key = category + "/" + library
	if failed.has(key): return {}
	if bundles.has(key):
		recent.erase(key)
		recent.append(key)
		return bundles[key]
	var path = root.path_join(key + ".nitro")
	if category == "furniture" and library == "s_snowball_machine":path = "res://assets/recovered-furniture/s_snowball_machine.nitro"
	if category == "room" and FileAccess.file_exists(root.path_join(key+"/"+library+".json")):
		var room_data = json_file(root.path_join(key+"/"+library+".json"))
		var image_path := root.path_join(key+"/"+library+".png")
		if not room_data is Dictionary or not FileAccess.file_exists(image_path):
			failed[key] = "incomplete expanded room";return {}
		var room_image := Image.new()
		if room_image.load_png_from_buffer(FileAccess.get_file_as_bytes(image_path)) != OK or room_image.is_empty():
			failed[key] = "invalid expanded room image";return {}
		return remember(key,{"data":room_data,"texture":ImageTexture.create_from_image(room_image)})
	var result: Dictionary
	if category == "furniture" and furniture_prepared.has(library):
		result = furniture_prepared[library]
		furniture_prepared.erase(library)
	else:
		result = decode_nitro(path,category)
	decode_count += 1
	if result.has("error"):
		failed[key] = result.error
		return {}
	var image: Image = result.get("source_image")
	result.erase("source_image")
	if image != null:
		result["texture"] = ImageTexture.create_from_image(image)
	return remember(key,result)

static func decode_nitro(path: String,category: String) -> Dictionary:
	if not FileAccess.file_exists(path):return {"error":"missing"}
	var file := FileAccess.open(path,FileAccess.READ)
	if file == null or file.get_length() < 2:return {"error":"truncated archive"}
	file.big_endian = true
	var count := file.get_16()
	if count < 1 or count > 32:return {"error":"invalid archive"}
	var result := {}
	for index in range(count):
		if file.get_length()-file.get_position() < 2:return {"error":"truncated entry name"}
		var name_size := file.get_16()
		if name_size == 0 or file.get_length()-file.get_position() < name_size+4:return {"error":"truncated entry header"}
		var filename := file.get_buffer(name_size).get_string_from_utf8()
		var size := file.get_32()
		if size > file.get_length()-file.get_position():return {"error":"truncated archive"}
		var compressed := file.get_buffer(size)
		if compressed.size() < 2:return {"error":"empty entry"}
		var raw: PackedByteArray
		if compressed[0] == 0x78:
			raw = compressed.decompress_dynamic(128*1024*1024,FileAccess.COMPRESSION_DEFLATE)
		elif compressed[0] == 0x1f and compressed[1] == 0x8b:
			raw = compressed.decompress_dynamic(128*1024*1024,FileAccess.COMPRESSION_GZIP)
		else:return {"error":"unsupported compression"}
		if filename.ends_with(".json"):
			var parser := JSON.new()
			if parser.parse(raw.get_string_from_utf8()) != OK or not parser.data is Dictionary:return {"error":"invalid metadata"}
			result["data"] = parser.data
		elif filename.ends_with(".png"):
			var image := Image.new()
			if image.load_png_from_buffer(raw) != OK:continue
			result["source_image"] = image
			if category in ["figure","effect","pet"]:result["pixels"] = image
			elif category == "furniture":
				var alpha := BitMap.new()
				alpha.create_from_image_alpha(image,.1)
				result["alpha"] = alpha
	if not result.has("data") or (not result.has("source_image") and not result.get("data",{}).has("animations")):
		return {"error":"incomplete archive"}
	return result

func flat_ground(key: String, texture: Texture2D) -> Texture2D:
	if ground_textures.has(key): return ground_textures[key]
	var input := texture.get_image()
	if input == null or input.get_width() < 60: return texture
	var output := Image.create(136,72,false,Image.FORMAT_RGBA8)
	var center := input.get_width()/2.0
	var half_height := input.get_height()/2.0
	for y in range(72):
		for x in range(136):
			var dx := (x+.5-68)/68.0
			var dy := (y+.5-36)/36.0
			if absf(dx)+absf(dy) > 1: continue
			var sx := clampi(roundi(center+dx*(center-3)),0,input.get_width()-1)
			var sy := clampi(roundi(half_height+dy*(half_height-4)),0,input.get_height()-1)
			output.set_pixel(x,y,input.get_pixel(sx,sy))
	var result := ImageTexture.create_from_image(output)
	ground_textures[key] = result
	return result

func sprite(category: String, library: String, asset_name: String) -> Dictionary:
	var key = category + "/" + library + ":" + asset_name
	if frames.has(key):
		var bundle_key := category+"/"+library
		recent.erase(bundle_key);recent.append(bundle_key)
		return frames[key]
	var b = bundle(category, library)
	if b.is_empty() or not b.has("texture"):
		return {}
	var data: Dictionary = b.data
	var resolved := asset_name
	var alias_flip := false
	var visited := {}
	for n in range(16):
		if visited.has(resolved): return {}
		visited[resolved] = true
		var alias: Dictionary = data.get("aliases",{}).get(resolved,{})
		if alias.is_empty(): break
		alias_flip = alias_flip != bool(alias.get("flipH",false))
		resolved = str(alias.get("link",resolved))
	var asset: Dictionary = data.get("assets", {}).get(resolved, {})
	var source: String = asset.get("source", resolved)
	var sheet_frames: Dictionary = data.get("spritesheet", {}).get("frames", {})
	var frame: Dictionary = sheet_frames.get(library + "_" + source, sheet_frames.get(source, sheet_frames.get(source+".png",sheet_frames.get(library+"_"+source+".png",{}))))
	if frame.is_empty():
		return {}
	var r: Dictionary = frame.frame
	var area := Rect2i(int(r.x),int(r.y),int(r.h if frame.get("rotated",false) else r.w),int(r.w if frame.get("rotated",false) else r.h))
	if not area.has_area() or not Rect2i(Vector2i.ZERO,Vector2i(b.texture.get_size())).encloses(area):return {}
	var tex: Texture2D
	var source_pixels: Image = b.get("pixels")
	if frame.get("rotated", false):
		var img: Image = (source_pixels if source_pixels != null else b.texture.get_image()).get_region(area)
		img.rotate_90(COUNTERCLOCKWISE)
		tex = ImageTexture.create_from_image(img)
		if source_pixels != null:source_pixels = img;area = Rect2i(Vector2i.ZERO,img.get_size())
	else:
		var atlas = AtlasTexture.new()
		atlas.atlas = b.texture
		atlas.region = Rect2(r.x, r.y, r.w, r.h)
		tex = atlas
	var trim: Dictionary = frame.get("spriteSourceSize", {})
	var result = {"texture":tex, "x":float(asset.get("x",0)), "y":float(asset.get("y",0)), "flip":bool(asset.get("flipH",false)) != alias_flip, "trim":Vector2(trim.get("x",0),trim.get("y",0))}
	if source_pixels != null:result.merge({"pixels":source_pixels,"pixel_region":area})
	if b.has("alpha") and not frame.get("rotated",false):
		result.merge({"alpha":b.alpha,"pixel_region":area})
	frames[key] = result
	var bundle_key := category+"/"+library
	if not bundle_frames.has(bundle_key):bundle_frames[bundle_key] = []
	bundle_frames[bundle_key].append(key)
	return result

static func sprite_alpha_at(sprite: Dictionary,pixel: Vector2i) -> bool:
	var alpha: BitMap = sprite.get("alpha")
	if alpha != null:
		var area: Rect2i = sprite.pixel_region
		return alpha.get_bitv(area.position+pixel)
	var bitmap := sprite_pixels(sprite)
	return bitmap != null and bitmap.get_pixelv(pixel).a > .1

static func sprite_pixels(sprite: Dictionary) -> Image:
	if sprite.has("hit_pixels"):return sprite.hit_pixels
	var source: Image = sprite.get("pixels")
	if source == null:return sprite.texture.get_image()
	var crop := source.get_region(sprite.pixel_region)
	sprite.hit_pixels = crop
	return crop
