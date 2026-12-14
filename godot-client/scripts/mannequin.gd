extends RefCounted
## Compose the installed clothing sprites into the original avatar_image layer.
const Avatar = preload("res://scripts/avatar_compositor.gd")
const Assets = preload("res://scripts/nitro_assets.gd")
const CLOTHING := ["ch","cc","ca","lg","sh","wa"]
static var metadata: Dictionary = {}
static var cache: Dictionary = {}

static func outfit(figure: String) -> String:
	var result := PackedStringArray()
	var parts := {}
	for component in figure.split("."):
		var type := component.get_slice("-",0)
		if type in CLOTHING: parts[type] = component
	for type in CLOTHING:
		if parts.has(type): result.append(parts[type])
	return ".".join(result)

static func sprite(bank, figure: String, direction: int) -> Dictionary:
	var clothes := outfit(figure)
	if clothes.is_empty(): return {}
	var key: String = bank.root+":"+clothes+":"+str(direction)
	if cache.has(key): return cache[key]
	if metadata.is_empty():
		metadata = {"sets":Assets.json_file("res://data/figure_sets.json"),"palettes":Assets.json_file("res://data/palettes.json"),"libraries":Assets.json_file("res://data/figure_libraries.json")}
	var avatar := Avatar.new()
	avatar.configure(bank,metadata)
	# The installed FigureData lacks Nitro's hd-99999 placeholder. Its original
	# face_U_placeholder (set 5033) supplies the matching neutral head/body.
	avatar.set_figure(clothes+".hd-5033")
	var layers: Array = avatar.render_layers(direction,false,0)
	var bounds := Rect2i()
	for layer in layers:
		var rect := Rect2i(Vector2i(layer.position),Vector2i(layer.texture.get_size()))
		bounds = rect if bounds.size == Vector2i.ZERO else bounds.merge(rect)
	if bounds.size == Vector2i.ZERO: avatar.free(); return {}
	var image := Image.create(bounds.size.x,bounds.size.y,false,Image.FORMAT_RGBA8)
	for layer in layers:
		var pixels: Image = layer.texture.get_image().duplicate()
		pixels.convert(Image.FORMAT_RGBA8)
		if layer.flip: pixels.flip_x()
		if layer.color != Color.WHITE:
			for y in range(pixels.get_height()):
				for x in range(pixels.get_width()): pixels.set_pixel(x,y,pixels.get_pixel(x,y)*layer.color)
		image.blend_rect(pixels,Rect2i(Vector2i.ZERO,pixels.get_size()),Vector2i(layer.position)-bounds.position)
	avatar.free()
	var used := image.get_used_rect()
	if used.size == Vector2i.ZERO: return {}
	var texture := ImageTexture.create_from_image(image.get_region(used))
	var result := {"texture":texture,"x":texture.get_width()/2.0,"y":texture.get_height(),"trim":Vector2.ZERO,"flip":false}
	if cache.size() >= 128: cache.erase(cache.keys()[0])
	cache[key] = result
	return result
